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
    // Security
    static let clipboardClearSeconds = "clipboardClearSeconds"
    static let clearClipboardOnLock = "clearClipboardOnLock"
    static let revealHideSeconds = "revealHideSeconds"
    static let hideNotes = "hideNotes"
    static let lockOnScreenLock = "lockOnScreenLock"
    static let idleLockMinutes = "idleLockMinutes"
    static let clearAgentOnLock = "clearAgentOnLock"

    /// Defaults for settings read through UserDefaults. `@AppStorage` declarations repeat them.
    static var defaults: [String: Any] { [
        clipboardClearSeconds: 45,
        clearClipboardOnLock: true,
        revealHideSeconds: 30,
        hideNotes: false,
        lockOnScreenLock: true,
        idleLockMinutes: 5,
        clearAgentOnLock: false,
    ] }
}

/// Keys for the reveal state of the open entry.
enum RevealKey {
    static let password = "password"
    static let notes = "notes"
    static let raw = "raw"
    static func field(_ id: Int) -> String { "field-\(id)" }
}

enum LockReason {
    case manual, screenLocked, idle

    var message: String {
        switch self {
        case .manual: "You locked MacPass."
        case .screenLocked: "MacPass locked when the screen locked or the Mac went to sleep."
        case .idle: "MacPass locked after a period of inactivity."
        }
    }
}

/// What the detail pane shows.
enum DetailState {
    case empty
    case folder(StoreNode)
    case loading(StoreNode)
    case loaded(StoreNode, DecryptedContent)
    case failed(StoreNode, PassError)
    case locked(StoreNode, LockReason)
}

/// The "copied" banner.
struct ClipboardNotice: Equatable {
    let id = UUID()
    let label: String
    /// When the clipboard will be cleared; `nil` if auto-clear is off.
    let clearsAt: Date?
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
    /// Reveal keys (see `RevealKey`) currently showing their plain text.
    private(set) var revealed: Set<String> = []
    private(set) var clipboardNotice: ClipboardNotice?

    var selection: StoreNode.ID?
    var searchText = ""
    var showDiagnostics = false
    /// Show entries as raw text instead of fields. Remembered between launches.
    var showRawContents = UserDefaults.standard.bool(forKey: SettingsKey.showRawContents) {
        didSet { UserDefaults.standard.set(showRawContents, forKey: SettingsKey.showRawContents) }
    }

    @ObservationIgnored private var nodeIndex: [String: StoreNode] = [:]
    @ObservationIgnored private var decryptTask: Task<Void, Never>?
    @ObservationIgnored private var revealTimers: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    @ObservationIgnored private var didBootstrap = false
    @ObservationIgnored let clipboard = SecureClipboard()
    @ObservationIgnored private var autoLock: AutoLockMonitor?

    init() {
        UserDefaults.standard.register(defaults: SettingsKey.defaults)
        (configuration, backend) = Self.loadSettings()
        clipboard.onRelease = { [weak self] in
            self?.noticeTask?.cancel()
            self?.clipboardNotice = nil
        }
    }

    var nodes: [StoreNode] { snapshot?.nodes ?? [] }
    var searchResults: [StoreNode] { StoreSearch.filter(snapshot?.entries ?? [], query: searchText) }
    var hasSetupErrors: Bool { diagnostics.contains { $0.status == .error } }

    /// The open entry, if it decrypted to text.
    var currentEntry: PassEntry? {
        if case .loaded(_, .text(let entry)) = detail { entry } else { nil }
    }

    /// Whether there is decrypted content (or a decryption in progress) to lock away.
    var hasDecryptedContent: Bool {
        switch detail {
        case .loaded, .loading: true
        default: false
        }
    }

    // MARK: Lifecycle

    func bootstrap() async {
        guard !didBootstrap else { return }
        didBootstrap = true
        autoLock = AutoLockMonitor(model: self)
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
        concealAll()
        guard let selection, let node = nodeIndex[selection] else {
            detail = .empty
            return
        }
        switch node.kind {
        case .folder: detail = .folder(node)
        case .entry: decrypt(node)
        }
    }

    /// Decrypts the selected entry again (after an error or a lock).
    func retry() { selectionChanged() }

    func recipients(for folder: StoreNode) -> GPGIDFile? {
        StorePaths.recipients(forFolder: folder.path, in: configuration.storeURL)
    }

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
                // A newer selection or a lock replaced this one.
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
        concealAll()
        detail = .empty
    }

    private func makeDecryptor() -> any EntryDecryptor {
        switch backend {
        case .pass where configuration.tools.pass != nil: PassCLIDecryptor(configuration: configuration)
        default: GPGDecryptor(configuration: configuration)
        }
    }

    // MARK: Reveal

    func isRevealed(_ key: String) -> Bool { revealed.contains(key) }

    func toggleReveal(_ key: String) {
        if revealed.contains(key) { conceal(key) } else { reveal(key) }
    }

    /// Shows a secret, hiding it again after the configured delay.
    func reveal(_ key: String) {
        revealed.insert(key)
        revealTimers[key]?.cancel()
        let seconds = UserDefaults.standard.integer(forKey: SettingsKey.revealHideSeconds)
        guard seconds > 0 else { return }
        revealTimers[key] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.conceal(key)
        }
    }

    func conceal(_ key: String) {
        revealed.remove(key)
        revealTimers.removeValue(forKey: key)?.cancel()
    }

    /// Hides every revealed secret (selection change, app deactivation, lock).
    func concealAll() {
        revealed.removeAll()
        revealTimers.values.forEach { $0.cancel() }
        revealTimers.removeAll()
    }

    // MARK: Clipboard

    func copy(_ value: String, label: String) {
        let seconds = UserDefaults.standard.integer(forKey: SettingsKey.clipboardClearSeconds)
        clipboard.copy(value, clearAfter: seconds > 0 ? .seconds(seconds) : nil)

        noticeTask?.cancel()
        clipboardNotice = ClipboardNotice(label: label, clearsAt: seconds > 0 ? .now.addingTimeInterval(TimeInterval(seconds)) : nil)
        if seconds <= 0 {
            // No countdown to show, so the banner goes away by itself.
            noticeTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                self?.clipboardNotice = nil
            }
        }
    }

    func copyPassword() {
        guard let entry = currentEntry else { return }
        copy(entry.password, label: "Password")
    }

    func copyUsername() {
        guard let field = currentEntry?.username else { return }
        copy(field.value, label: field.key.capitalized)
    }

    func copyURL() {
        guard let field = currentEntry?.url else { return }
        copy(field.value, label: "URL")
    }

    func clearClipboard() { clipboard.clearIfOwned() }

    // MARK: Lock

    /// Wipes decrypted content from the window and, depending on settings, the clipboard
    /// and gpg-agent's passphrase cache. Selecting the entry again decrypts it again.
    func lock(_ reason: LockReason) {
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: SettingsKey.clearClipboardOnLock) { clipboard.clearIfOwned() }

        if defaults.bool(forKey: SettingsKey.clearAgentOnLock) {
            let configuration = configuration
            Task.detached { try? await GPGAgent.forgetPassphrases(configuration: configuration) }
        }

        decryptTask?.cancel()
        decryptTask = nil
        concealAll()
        switch detail {
        case .loaded(let node, _), .loading(let node):
            detail = .locked(node, reason)
        default:
            break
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
