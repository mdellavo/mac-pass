import Foundation
import Observation
import PassCore

enum DecryptBackend: String, CaseIterable, Identifiable {
    case pass, gpg
    var id: String { rawValue }
    var title: String { self == .pass ? "pass show" : "gpg directly" }
}

enum SettingsKey {
    static let storePath = "storePath"
    static let toolDirectory = "toolDirectory"
    static let backend = "backend"
    static let showRawContents = "showRawContents"
}

/// What the detail pane shows.
enum DetailState {
    case empty
    case folder(StoreNode)
    case loading(StoreNode)
    case loaded(StoreNode, DecryptedContent)
    case failed(StoreNode, PassError)
}

@MainActor
@Observable
final class AppModel {
    private(set) var configuration: PassConfiguration
    private(set) var backend: DecryptBackend
    private(set) var snapshot: StoreSnapshot?
    private(set) var storeError: String?
    private(set) var isScanning = false
    private(set) var detail: DetailState = .empty
    private(set) var diagnostics: [DiagnosticCheck] = []
    /// Incremented to hide every revealed secret (e.g. when the app loses focus).
    private(set) var concealGeneration = 0

    var selection: StoreNode.ID?
    var searchText = ""
    var showDiagnostics = false
    /// Show entries as raw text instead of fields. Remembered between launches.
    var showRawContents = UserDefaults.standard.bool(forKey: SettingsKey.showRawContents) {
        didSet { UserDefaults.standard.set(showRawContents, forKey: SettingsKey.showRawContents) }
    }

    @ObservationIgnored private var nodeIndex: [String: StoreNode] = [:]
    @ObservationIgnored private var decryptTask: Task<Void, Never>?
    @ObservationIgnored private var didBootstrap = false

    init() {
        (configuration, backend) = Self.loadSettings()
    }

    var nodes: [StoreNode] { snapshot?.nodes ?? [] }
    var searchResults: [StoreNode] { StoreSearch.filter(snapshot?.entries ?? [], query: searchText) }
    var hasSetupErrors: Bool { diagnostics.contains { $0.status == .error } }

    // MARK: Lifecycle

    func bootstrap() async {
        guard !didBootstrap else { return }
        didBootstrap = true
        await reloadStore()
        await runDiagnostics()
        if hasSetupErrors { showDiagnostics = true }
    }

    /// Re-reads settings from UserDefaults, then rescans and rechecks.
    func applySettings() {
        (configuration, backend) = Self.loadSettings()
        selection = nil
        clearDetail()
        Task {
            await reloadStore()
            await runDiagnostics()
        }
    }

    func reloadStore() async {
        isScanning = true
        defer { isScanning = false }
        let root = configuration.storeURL
        do {
            let snapshot = try await Task.detached(priority: .userInitiated) { try StoreScanner.scan(root) }.value
            self.snapshot = snapshot
            nodeIndex = snapshot.index()
            storeError = nil
            if let selection, nodeIndex[selection] == nil {
                self.selection = nil
                clearDetail()
            }
        } catch {
            snapshot = nil
            nodeIndex = [:]
            storeError = error.localizedDescription
            clearDetail()
        }
    }

    func runDiagnostics() async {
        diagnostics = await Diagnostics.run(configuration: configuration)
    }

    // MARK: Selection and decryption

    func selectionChanged() {
        decryptTask?.cancel()
        decryptTask = nil
        guard let selection, let node = nodeIndex[selection] else {
            detail = .empty
            return
        }
        switch node.kind {
        case .folder: detail = .folder(node)
        case .entry: decrypt(node)
        }
    }

    func retry() { selectionChanged() }

    func recipients(for folder: StoreNode) -> GPGIDFile? {
        StorePaths.recipients(forFolder: folder.path, in: configuration.storeURL)
    }

    func concealAll() { concealGeneration &+= 1 }

    private func decrypt(_ node: StoreNode) {
        detail = .loading(node)
        let decryptor = makeDecryptor()
        decryptTask = Task { [weak self] in
            do {
                let data = try await decryptor.decrypt(entry: node.path)
                let content = EntryParser.parse(data)
                guard !Task.isCancelled else { return }
                self?.detail = .loaded(node, content)
            } catch is CancellationError {
                // A newer selection replaced this one.
            } catch let error as PassError {
                guard !Task.isCancelled else { return }
                self?.detail = .failed(node, error)
            } catch {
                guard !Task.isCancelled else { return }
                self?.detail = .failed(node, .commandFailed(status: -1, message: error.localizedDescription))
            }
        }
    }

    /// Drops decrypted content from the model.
    private func clearDetail() {
        decryptTask?.cancel()
        decryptTask = nil
        detail = .empty
    }

    private func makeDecryptor() -> any EntryDecryptor {
        switch backend {
        case .pass where configuration.tools.pass != nil: PassCLIDecryptor(configuration: configuration)
        default: GPGDecryptor(configuration: configuration)
        }
    }

    // MARK: Settings

    private static func loadSettings() -> (PassConfiguration, DecryptBackend) {
        let defaults = UserDefaults.standard
        let storePath = defaults.string(forKey: SettingsKey.storePath)?.trimmingCharacters(in: .whitespaces) ?? ""
        let toolDirectory = defaults.string(forKey: SettingsKey.toolDirectory)?.trimmingCharacters(in: .whitespaces) ?? ""
        let backend = DecryptBackend(rawValue: defaults.string(forKey: SettingsKey.backend) ?? "") ?? .pass

        let storeURL = storePath.isEmpty
            ? PassConfiguration.defaultStoreURL()
            : URL(fileURLWithPath: NSString(string: storePath).expandingTildeInPath, isDirectory: true)
        let tools = ToolLocator.locate(preferredDirectories: toolDirectory.isEmpty ? [] : [toolDirectory])
        return (PassConfiguration(storeURL: storeURL, tools: tools), backend)
    }
}
