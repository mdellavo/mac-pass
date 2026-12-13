import AppKit
import Foundation
import LocalAuthentication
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
    // App
    static let showInMenuBar = "showInMenuBar"
    static let showInDock = "showInDock"
    static let quickAccessHotKey = "quickAccessHotKey"
    // Favorites and recents (entry paths only, never contents)
    static let favorites = "favorites"
    static let recents = "recents"
    static let rememberRecents = "rememberRecents"
    static let skipContentSearchConfirmation = "skipContentSearchConfirmation"
    static let requireAuthentication = "requireAuthentication"
    static let autoTypeSequence = "autoTypeSequence"

    /// Defaults for settings read through UserDefaults. `@AppStorage` declarations repeat them.
    static var defaults: [String: Any] { [
        clipboardClearSeconds: 45,
        clearClipboardOnLock: true,
        revealHideSeconds: 30,
        hideNotes: false,
        lockOnScreenLock: true,
        idleLockMinutes: 5,
        clearAgentOnLock: false,
        showInMenuBar: true,
        showInDock: true,
        quickAccessHotKey: HotKeyPreset.shiftCommandSpace.rawValue,
        rememberRecents: true,
        requireAuthentication: AuthenticationRequirement.off.rawValue,
        autoTypeSequence: AutoType.defaultSequence,
    ] }
}

/// When to ask for Touch ID (or the login password) before showing or copying a secret.
enum AuthenticationRequirement: String, CaseIterable, Identifiable {
    case off, reveal, revealAndCopy
    var id: String { rawValue }
    var title: String {
        switch self {
        case .off: "Never"
        case .reveal: "Before showing secrets"
        case .revealAndCopy: "Before showing or copying secrets"
        }
    }

    static var current: Self {
        Self(rawValue: UserDefaults.standard.string(forKey: SettingsKey.requireAuthentication) ?? "") ?? .off
    }
}

/// Keys for the reveal state of the open entry.
enum RevealKey {
    static let password = "password"
    static let notes = "notes"
    static let raw = "raw"
    static let history = "history"
    static let attachment = "attachment"
    static func field(_ id: Int) -> String { "field-\(id)" }
}

enum LockReason {
    case manual, screenLocked, idle

    var message: String {
        switch self {
        case .manual: "You locked Pass for macOS."
        case .screenLocked: "Pass for macOS locked when the screen locked or the Mac went to sleep."
        case .idle: "Pass for macOS locked after a period of inactivity."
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

/// Progress of the opt-in search inside entries.
enum ContentSearchState: Equatable {
    case idle
    case running(done: Int, total: Int)
    case finished(results: [ContentSearchResult], failures: Int)
}

/// A secret shown in the Large Type / QR code sheet.
struct PresentedSecret: Identifiable {
    enum Mode { case largeType, qrCode }
    let id = UUID()
    let label: String
    let value: String
    var mode: Mode
}

/// An older version of the open entry, decrypted on request in the History sheet.
enum HistoryVersionState {
    case loading(EntryHistory.Version)
    case loaded(EntryHistory.Version, DecryptedContent)
    case failed(EntryHistory.Version, PassError)

    var version: EntryHistory.Version {
        switch self {
        case .loading(let v), .loaded(let v, _), .failed(let v, _): v
        }
    }
}

/// Non-secret details about the open entry.
struct EntryMetadata {
    let path: String
    let modified: Date?
    let lastCommit: GitInfo.Commit?
    let recipients: GPGIDFile?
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
    /// Holds snippets of decrypted (non-secret) text, so it is cleared on lock and on every query change.
    private(set) var contentSearch: ContentSearchState = .idle
    /// Entry paths, in the order they were starred.
    private(set) var favorites: [String] = UserDefaults.standard.stringArray(forKey: SettingsKey.favorites) ?? [] {
        didSet { UserDefaults.standard.set(favorites, forKey: SettingsKey.favorites) }
    }
    /// Most recently used entry paths, newest first.
    private(set) var recents: [String] = UserDefaults.standard.stringArray(forKey: SettingsKey.recents) ?? [] {
        didSet { UserDefaults.standard.set(recents, forKey: SettingsKey.recents) }
    }
    private(set) var entryMetadata: EntryMetadata?
    /// Git versions of the open entry (commit details only, nothing decrypted).
    private(set) var entryHistory: [EntryHistory.Version] = []
    /// The old version shown in the History sheet. Holds decrypted content, so it is cleared
    /// with the selection and on lock.
    private(set) var historyVersion: HistoryVersionState?
    var showHistory = false {
        didSet { if !showHistory { clearHistoryVersion() } }
    }
    private(set) var gitStatus: GitInfo.Status?
    var presentedSecret: PresentedSecret?
    /// Folder ids expanded in the sidebar tree.
    private(set) var expandedFolders: Set<String> = []
    /// Lets the demo capture (debug builds) type into Quick Access.
    var demoQuickQuery: String?
    /// A one-off error from an action that has no screen of its own (e.g. a context-menu copy).
    var actionError: String?
    /// Title for `actionError`'s alert.
    var actionErrorTitle = "Couldn’t Copy"
    /// The app you were in before this one: where Auto-Type types.
    private(set) var autoTypeTarget: NSRunningApplication?

    var selection: StoreNode.ID? {
        didSet { if selection != oldValue { selectionChanged() } }
    }
    var searchText = "" {
        didSet { if searchText != oldValue { cancelContentSearch() } }
    }
    var showDiagnostics = false
    /// Show entries as raw text instead of fields. Remembered between launches.
    var showRawContents = UserDefaults.standard.bool(forKey: SettingsKey.showRawContents) {
        didSet { UserDefaults.standard.set(showRawContents, forKey: SettingsKey.showRawContents) }
    }

    @ObservationIgnored private var nodeIndex: [String: StoreNode] = [:]
    @ObservationIgnored private var decryptTask: Task<Void, Never>?
    @ObservationIgnored private var historyTask: Task<Void, Never>?
    /// After Touch ID succeeds, it is not asked for again until this time (or a lock).
    @ObservationIgnored private var authenticatedUntil: Date?
    @ObservationIgnored private var authenticationInFlight: Task<Bool, Never>?
    static let authenticationGracePeriod: TimeInterval = 5 * 60
    @ObservationIgnored private var revealTimers: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    @ObservationIgnored private var didBootstrap = false
    @ObservationIgnored let clipboard = SecureClipboard()
    @ObservationIgnored private var autoLock: AutoLockMonitor?
    @ObservationIgnored private var watcher: StoreWatcher?
    @ObservationIgnored private var contentSearchTask: Task<Void, Never>?
    @ObservationIgnored private var quickAccessPanel: QuickAccessPanelController?
    @ObservationIgnored private var hotKey: GlobalHotKey?
    /// Opens the main window. Captured from SwiftUI's `openWindow` when the window first appears.
    @ObservationIgnored var openMainWindow: (() -> Void)?
    /// Opens the Settings window. Captured from SwiftUI's `openSettings`.
    @ObservationIgnored var openSettingsWindow: (() -> Void)?
    /// True while Quick Access is decrypting, so its panel stays open during a pinentry prompt.
    private(set) var quickAccessBusy = false
    /// Whether the Quick Access shortcut could be registered.
    private(set) var hotKeyRegistered = true

    init() {
        UserDefaults.standard.register(defaults: SettingsKey.defaults)
        (configuration, backend) = Self.loadSettings()
        trackAutoTypeTarget()
        clipboard.onRelease = { [weak self] in
            self?.noticeTask?.cancel()
            self?.clipboardNotice = nil
        }
    }

    var nodes: [StoreNode] { snapshot?.nodes ?? [] }
    var searchQuery: SearchQuery { SearchQuery.parse(searchText) }
    var searchResults: [SearchResult] { StoreSearch.search(snapshot?.entries ?? [], query: searchQuery) }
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
        quickAccessPanel = QuickAccessPanelController(model: self)
        hotKey = GlobalHotKey { [weak self] in self?.quickAccessPanel?.toggle() }
        applyAppBehavior()
        watchStore()
        await reloadStore()
        await runDiagnostics()
        if hasSetupErrors { showDiagnostics = true }
        #if DEBUG
        if let demo = DemoDirector(model: self) { Task { await demo.run() } }
        #endif
    }

    /// Re-reads settings from UserDefaults, then rescans and rechecks.
    func applySettings() {
        (configuration, backend) = Self.loadSettings()
        selection = nil
        clearDetail()
        cancelContentSearch()
        watchStore()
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
            gitStatus = await GitInfo.status(configuration: configuration)
        } catch {
            gitStatus = nil
            snapshot = nil
            nodeIndex = [:]
            storeError = error.localizedDescription
            clearDetail()
        }
    }

    /// Rescans when files in the store change (pass in Terminal, git pull, sync tools).
    private func watchStore() {
        watcher?.stop()
        let watcher = StoreWatcher(url: configuration.storeURL) { [weak self] in
            Task { @MainActor in await self?.reloadStore() }
        }
        watcher.start()
        self.watcher = watcher
    }

    func runDiagnostics() async {
        diagnostics = await Diagnostics.run(configuration: configuration)
    }

    // MARK: Selection and decryption

    func selectionChanged() {
        decryptTask?.cancel()
        decryptTask = nil
        concealAll()
        entryMetadata = nil
        entryHistory = []
        showHistory = false
        clearHistoryVersion()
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
                self?.noteUsed(node.path)
                await self?.loadMetadata(for: node)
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

    private func loadMetadata(for node: StoreNode) async {
        let configuration = configuration
        let file = try? StorePaths.fileURL(forEntry: node.path, in: configuration.storeURL)
        let modified = file.flatMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
        let commit = await GitInfo.lastCommit(forEntry: node.path, configuration: configuration)
        let recipients = StorePaths.recipients(forFolder: node.parentPath, in: configuration.storeURL)
        guard selection == node.id else { return }
        entryMetadata = EntryMetadata(path: node.path, modified: modified, lastCommit: commit, recipients: recipients)
        let history = commit == nil ? [] : await EntryHistory.versions(forEntry: node.path, configuration: configuration)
        guard selection == node.id else { return }
        entryHistory = history
    }

    // MARK: History

    /// Decrypts the entry as it was at `version` (gpg reads it from `git show` through a pipe).
    func selectHistoryVersion(_ version: EntryHistory.Version) {
        historyTask?.cancel()
        conceal(RevealKey.history)
        historyVersion = .loading(version)
        let configuration = configuration
        historyTask = Task { [weak self] in
            do {
                let data = try await EntryHistory.decrypt(version, configuration: configuration)
                guard !Task.isCancelled else { return }
                self?.historyVersion = .loaded(version, EntryParser.parse(data))
            } catch is CancellationError {
            } catch let error as PassError {
                guard !Task.isCancelled else { return }
                self?.historyVersion = .failed(version, error)
            } catch {
                guard !Task.isCancelled else { return }
                self?.historyVersion = .failed(version, .commandFailed(status: -1, message: error.localizedDescription))
            }
        }
    }

    private func clearHistoryVersion() {
        historyTask?.cancel()
        historyTask = nil
        historyVersion = nil
        if revealed.contains(RevealKey.history) { conceal(RevealKey.history) }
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

    // MARK: App behaviour (M4)

    /// Applies Dock visibility and the Quick Access shortcut from settings.
    func applyAppBehavior() {
        AppBehavior.applyDockVisibility()
        let preset = HotKeyPreset(rawValue: UserDefaults.standard.string(forKey: SettingsKey.quickAccessHotKey) ?? "") ?? .off
        hotKeyRegistered = hotKey?.register(preset) ?? false
    }

    func showMainWindow() {
        openMainWindow?()
        NSApp.activate()
    }

    func showQuickAccess() { quickAccessPanel?.show() }

    /// Selects an entry in the main window and brings it forward.
    func open(_ id: StoreNode.ID) {
        searchText = ""
        reveal(inTree: id)
        selection = id
        showMainWindow()
    }

    func setExpanded(_ folderID: String, _ expanded: Bool) {
        if expanded { expandedFolders.insert(folderID) } else { expandedFolders.remove(folderID) }
    }

    /// Expands every folder above a node so it is visible in the tree.
    func reveal(inTree id: StoreNode.ID) {
        var path = id.hasSuffix("/") ? String(id.dropLast()) : id
        while let slash = path.lastIndex(of: "/") {
            path = String(path[..<slash])
            expandedFolders.insert(path + "/")
        }
    }

    #if DEBUG
    /// Shows the copy banner without touching the clipboard (demo capture only).
    func demoShowCopyNotice(_ label: String) {
        clipboardNotice = ClipboardNotice(label: label, clearsAt: .now.addingTimeInterval(45))
    }

    func demoHideCopyNotice() { clipboardNotice = nil }
    #endif

    /// Entries offered before anything is typed in Quick Access.
    var quickAccessSuggestions: [StoreNode] {
        var seen = Set<String>()
        return (favoriteNodes + recentNodes).filter { seen.insert($0.id).inserted }
    }

    enum QuickCopyField { case password, username, oneTimeCode }

    enum QuickCopyError: LocalizedError {
        case binary, noUsername, noOneTimeCode
        var errorDescription: String? {
            switch self {
            case .binary: "This entry isn’t text."
            case .noUsername: "This entry has no username field."
            case .noOneTimeCode: "This entry has no one-time password."
            }
        }
    }

    /// Decrypts an entry just long enough to copy one value, without showing it anywhere.
    /// Returns the label of what was copied.
    func quickCopy(_ node: StoreNode, _ field: QuickCopyField) async throws -> String {
        quickAccessBusy = true
        defer { quickAccessBusy = false }
        if field == .password, !(await authorize(.copy, reason: "copy a password")) { throw CancellationError() }
        let data = try await makeDecryptor().decrypt(entry: node.path)
        guard case .text(let entry) = EntryParser.parse(data) else { throw QuickCopyError.binary }
        switch field {
        case .password:
            copy(entry.password, label: "Password") // authorized above
            noteUsed(node.path)
            return "Password"
        case .username:
            guard let username = entry.username else { throw QuickCopyError.noUsername }
            copy(username.value, label: username.displayName)
            noteUsed(node.path)
            return username.displayName
        case .oneTimeCode:
            guard let otp = entry.otp else { throw QuickCopyError.noOneTimeCode }
            copy(try TOTP(otp.value).code(), label: "One-time code")
            noteUsed(node.path)
            return "One-time code"
        }
    }

    // MARK: Content search

    /// Decrypts every entry to search non-secret fields and notes. Only started by the user.
    func startContentSearch() {
        guard let entries = snapshot?.entries, !entries.isEmpty,
              !searchQuery.isEmpty else { return }
        cancelContentSearch()
        let query = searchText
        let decryptor = makeDecryptor()
        contentSearch = .running(done: 0, total: entries.count)
        let onProgress: @Sendable (ContentSearch.Progress) -> Void = { [weak self] progress in
            Task { @MainActor in self?.updateContentSearchProgress(progress) }
        }
        contentSearchTask = Task { [weak self] in
            do {
                let outcome = try await ContentSearch.run(entries: entries, query: query, decryptor: decryptor,
                                                          onProgress: onProgress)
                guard !Task.isCancelled else { return }
                self?.contentSearch = .finished(results: outcome.results, failures: outcome.failures)
            } catch {
                guard !Task.isCancelled else { return }
                self?.contentSearch = .idle
            }
        }
    }

    private func updateContentSearchProgress(_ progress: ContentSearch.Progress) {
        guard case .running = contentSearch else { return } // a late update after finishing or cancelling
        contentSearch = .running(done: progress.done, total: progress.total)
    }

    func cancelContentSearch() {
        contentSearchTask?.cancel()
        contentSearchTask = nil
        contentSearch = .idle
    }

    // MARK: Reveal

    func isRevealed(_ key: String) -> Bool { revealed.contains(key) }

    func toggleReveal(_ key: String) {
        if revealed.contains(key) { conceal(key); return }
        whenAuthorized(.reveal, reason: "show a secret") { $0.reveal(key) }
    }

    // MARK: Auto-Type

    /// Remembers the last app you used other than this one, pinentry and the system's
    /// authentication dialogs, as the place Auto-Type types into.
    private func trackAutoTypeTarget() {
        if let front = NSWorkspace.shared.frontmostApplication, Self.canAutoType(into: front) { autoTypeTarget = front }
        NotificationCenter.default.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                               object: NSWorkspace.shared, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated {
                if let app, Self.canAutoType(into: app) { self?.autoTypeTarget = app }
            }
        }
    }

    static func canAutoType(into app: NSRunningApplication) -> Bool {
        guard app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              app.activationPolicy == .regular else { return false }
        let id = app.bundleIdentifier?.lowercased() ?? ""
        return !id.contains("pinentry") && !["com.apple.securityagent", "com.apple.coreautha",
                                             "com.apple.localauthenticationuiagent", "com.apple.loginwindow"].contains(id)
    }

    var autoTypeTargetName: String? { autoTypeTarget?.localizedName }

    /// Types the open entry's username and password (or its `autotype:` sequence) into the
    /// previous app.
    func autoTypeCurrent() {
        guard let entry = currentEntry else { return }
        let target = autoTypeTarget
        whenAuthorized(.copy, reason: "type a password") { model in
            Task { await model.runAutoType(entry, into: target) }
        }
    }

    /// Quick Access: decrypts the entry, then types it into the app that was frontmost.
    /// `beforeTyping` closes the panel once decryption has finished.
    func quickAutoType(_ node: StoreNode, beforeTyping: () -> Void) async throws {
        let target = autoTypeTarget
        quickAccessBusy = true
        defer { quickAccessBusy = false }
        guard await authorize(.copy, reason: "type a password") else { throw CancellationError() }
        let data = try await makeDecryptor().decrypt(entry: node.path)
        guard case .text(let entry) = EntryParser.parse(data) else { throw QuickCopyError.binary }
        _ = try autoTypeActions(entry) // report sequence problems in the panel, before closing it
        noteUsed(node.path)
        beforeTyping()
        await runAutoType(entry, into: target)
    }

    private func autoTypeActions(_ entry: PassEntry) throws -> [AutoType.Action] {
        let fallback = UserDefaults.standard.string(forKey: SettingsKey.autoTypeSequence) ?? AutoType.defaultSequence
        return try AutoType.actions(for: entry, default: fallback.isEmpty ? AutoType.defaultSequence : fallback)
    }

    private func runAutoType(_ entry: PassEntry, into target: NSRunningApplication?) async {
        do {
            guard let target, !target.isTerminated else { throw AutoTyper.Failure.noTarget }
            try await AutoTyper.perform(try autoTypeActions(entry), into: target)
        } catch is CancellationError {
        } catch {
            NSSound.beep()
            actionErrorTitle = "Couldn’t Auto-Type"
            actionError = error.localizedDescription
            showMainWindow()
        }
    }

    // MARK: Touch ID

    enum ProtectedAction { case reveal, copy }

    /// Whether `action` needs Touch ID right now under the current setting.
    func needsAuthentication(_ action: ProtectedAction) -> Bool {
        let requirement = AuthenticationRequirement.current
        let required = switch action {
        case .reveal: requirement != .off
        case .copy: requirement == .revealAndCopy
        }
        guard required else { return false }
        if let authenticatedUntil, authenticatedUntil > .now { return false }
        return true
    }

    /// Runs `perform` now, or after Touch ID (or the login password) succeeds.
    func whenAuthorized(_ action: ProtectedAction, reason: String, perform: @escaping @MainActor (AppModel) -> Void) {
        guard needsAuthentication(action) else { perform(self); return }
        Task { [weak self] in
            guard let self, await self.authenticate(reason: reason) else { return }
            perform(self)
        }
    }

    /// Asks for Touch ID or the login password, unless the grace period still applies.
    /// Concurrent requests share one prompt. Returns false if cancelled or unavailable.
    func authorize(_ action: ProtectedAction, reason: String) async -> Bool {
        guard needsAuthentication(action) else { return true }
        return await authenticate(reason: reason)
    }

    private func authenticate(reason: String) async -> Bool {
        if let authenticationInFlight { return await authenticationInFlight.value }
        let task = Task<Bool, Never> { @MainActor in
            let context = LAContext()
            var error: NSError?
            guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
                actionErrorTitle = "Couldn’t Authenticate"
                actionError = "Touch ID and password authentication aren’t available: \(error?.localizedDescription ?? "unknown error"). Turn off the Touch ID setting in Settings → Security to continue."
                return false
            }
            do {
                // The system shows "Pass for macOS is trying to <reason>."
                try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
                return true
            } catch {
                return false // cancelled or failed: the system already told the user
            }
        }
        authenticationInFlight = task
        let granted = await task.value
        authenticationInFlight = nil
        if granted { authenticatedUntil = .now.addingTimeInterval(Self.authenticationGracePeriod) }
        return granted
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
        presentedSecret = nil
        revealed.removeAll()
        revealTimers.values.forEach { $0.cancel() }
        revealTimers.removeAll()
    }

    // MARK: Clipboard

    /// Copies through `SecureClipboard`. `sensitive` marks passwords and secret fields, which
    /// may need Touch ID first (Settings → Security).
    func copy(_ value: String, label: String, sensitive: Bool = false) {
        if sensitive, needsAuthentication(.copy) {
            whenAuthorized(.copy, reason: "copy a secret") { $0.copy(value, label: label) }
            return
        }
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
        copy(entry.password, label: "Password", sensitive: true)
    }

    func copyUsername() {
        guard let field = currentEntry?.username else { return }
        copy(field.value, label: field.displayName)
    }

    func copyURL() {
        guard let field = currentEntry?.url else { return }
        copy(field.value, label: "URL")
    }

    func clearClipboard() { clipboard.clearIfOwned() }

    /// The open entry's one-time password generator, if it has a usable one.
    var currentTOTP: TOTP? {
        currentEntry?.otp.flatMap { try? TOTP($0.value) }
    }

    func copyOneTimeCode() {
        guard let totp = currentTOTP else { return }
        copy(totp.code(), label: "One-time code")
    }

    func present(_ value: String, label: String, mode: PresentedSecret.Mode) {
        whenAuthorized(.reveal, reason: "show a secret") {
            $0.presentedSecret = PresentedSecret(label: label, value: value, mode: mode)
        }
    }

    func presentPasswordInLargeType() {
        guard let entry = currentEntry else { return }
        present(entry.password, label: "Password", mode: .largeType)
    }

    // MARK: Favorites and recents

    func isFavorite(_ path: String) -> Bool { favorites.contains(path) }

    func toggleFavorite(_ path: String) {
        if let index = favorites.firstIndex(of: path) { favorites.remove(at: index) } else { favorites.append(path) }
    }

    /// Favorites that still exist in the store.
    var favoriteNodes: [StoreNode] { favorites.compactMap { nodeIndex[$0] } }

    var recentNodes: [StoreNode] { recents.compactMap { nodeIndex[$0] } }

    private func noteUsed(_ path: String) {
        guard UserDefaults.standard.bool(forKey: SettingsKey.rememberRecents) else { return }
        recents = Array(([path] + recents.filter { $0 != path }).prefix(10))
    }

    func clearRecents() { recents = [] }

    /// Selected entry path, if an entry is selected.
    var selectedEntryPath: String? {
        guard let selection, let node = nodeIndex[selection], node.kind == .entry else { return nil }
        return node.path
    }

    /// Copies from an entry that is not open (context menu), reporting failures in an alert.
    func copyFromList(_ node: StoreNode, _ field: QuickCopyField) {
        Task {
            do { _ = try await quickCopy(node, field) } catch is CancellationError {} catch {
                actionErrorTitle = "Couldn’t Copy"
                actionError = error.localizedDescription
            }
        }
    }

    func fileURL(for node: StoreNode) -> URL {
        node.kind == .folder
            ? configuration.storeURL.appendingPathComponent(node.path, isDirectory: true)
            : configuration.storeURL.appendingPathComponent(node.path + ".gpg")
    }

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
        cancelContentSearch()
        showHistory = false
        clearHistoryVersion()
        authenticatedUntil = nil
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
