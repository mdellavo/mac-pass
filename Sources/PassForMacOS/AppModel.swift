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
    /// `StoreList` as JSON: the stores to switch between (names and paths only).
    static let stores = "stores"
    /// Set once favorites and recents were copied to the current store's own keys.
    static let storesMigrated = "storesMigrated"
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
    /// Locking (and launching) leaves the app locked until Touch ID or the login password.
    static let unlockWithTouchID = "unlockWithTouchID"
    /// Windows are left out of screenshots, recordings and screen sharing (`NSWindow.sharingType`).
    static let hideFromScreenCapture = "hideFromScreenCapture"
    /// Off by default: fetching icons tells sites (and your network) which sites you use.
    static let siteIcons = "siteIcons"
    /// Sync (pull, then push) once when the app opens.
    static let syncOnLaunch = "syncOnLaunch"
    /// Sync (pull, then push) shortly after each change the app makes to the store.
    static let pushAfterChanges = "pushAfterChanges"
    /// `BreachCheck` raw value; off by default.
    static let breachCheck = "breachCheck"
    /// Path of the offline Pwned Passwords file.
    static let breachFile = "breachFile"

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
        unlockWithTouchID: true,
        hideFromScreenCapture: true,
        siteIcons: false,
        breachCheck: BreachCheck.off.rawValue,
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
    static let editorPassword = "editor-password"
    static let attachment = "attachment"
    static func field(_ id: Int) -> String { "field-\(id)" }
}

enum LockReason {
    case launch, manual, screenLocked, idle

    var message: String {
        switch self {
        case .launch: "Pass for macOS is locked."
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
    /// The selected entry or folder was deleted or moved out of the store.
    case removed(name: String, wasFolder: Bool)
    /// The Trash row in the tree: recently deleted entries.
    case trash
    /// A recently deleted entry, from git history.
    case deleted(DeletedEntry)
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
    private(set) var detail: DetailState = .empty {
        didSet { learnSiteHost(from: detail) }
    }
    /// The health report (names and issue labels only), cleared on lock.
    private(set) var health: HealthState = .idle
    /// Entries deleted in git history and not in the store today, newest first (names only).
    private(set) var deletedEntries: [DeletedEntry] = []
    /// The deleted entry whose "Delete Permanently" sheet is open.
    var scrubRequest: DeletedEntry?
    /// Rewritten history waiting to be force pushed (remote, branch and commit hashes only).
    private(set) var pendingForcePush: ForcePush? = AppModel.loadPendingForcePush()
    @ObservationIgnored private var healthTask: Task<Void, Never>?
    /// Entry path → site host from `url:` fields seen in opened entries and the health report.
    /// In memory only; used to pick site icons.
    private(set) var siteHosts: [String: String] = [:]
    /// Site host → icon, once loaded.
    private(set) var siteIcons: [String: NSImage] = [:]
    @ObservationIgnored private var requestedIcons: Set<String> = []
    @ObservationIgnored private let iconCache = SiteIconCache(directory: SiteIconCache.defaultDirectory)
    private(set) var diagnostics: [DiagnosticCheck] = []
    /// Keys the store encrypts for that expired or expire soon (`KeyExpiryCheck`), for the line
    /// under the tree. Names and dates only.
    private(set) var keyExpiryWarnings: [KeyExpiryWarning] = []
    /// Warnings dismissed from the tree until the next launch, by fingerprint.
    var dismissedKeyWarnings: Set<String> = []
    private var lastKeyExpiryCheck: Date?
    /// Reveal keys (see `RevealKey`) currently showing their plain text.
    private(set) var revealed: Set<String> = []
    private(set) var clipboardNotice: ClipboardNotice?
    /// Holds snippets of decrypted (non-secret) text, so it is cleared on lock and on every query change.
    private(set) var contentSearch: ContentSearchState = .idle
    /// The stores to switch between. Loaded before favorites and recents, which it may migrate.
    private(set) var storeList: StoreList = AppModel.loadStoreList() {
        didSet { if let data = try? JSONEncoder().encode(storeList) { UserDefaults.standard.set(data, forKey: SettingsKey.stores) } }
    }
    /// Entry paths, in the order they were starred. Each store has its own.
    private(set) var favorites: [String] = UserDefaults.standard.stringArray(forKey: AppModel.storeKey(SettingsKey.favorites)) ?? [] {
        didSet { UserDefaults.standard.set(favorites, forKey: Self.storeKey(SettingsKey.favorites)) }
    }
    /// Most recently used entry paths, newest first. Each store has its own.
    private(set) var recents: [String] = UserDefaults.standard.stringArray(forKey: AppModel.storeKey(SettingsKey.recents)) ?? [] {
        didSet { UserDefaults.standard.set(recents, forKey: Self.storeKey(SettingsKey.recents)) }
    }
    /// Open folders of the stores switched away from, to restore when switching back (this run only).
    @ObservationIgnored private var expandedFoldersByStore: [String: Set<String>] = [:]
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
    /// Why a background sync (at launch, or after a change) failed, shown under the tree until
    /// dismissed or a sync succeeds.
    var syncProblem: SyncProblem?
    /// Bumped by each store change; a background push runs only for the latest one.
    @ObservationIgnored private var pushRequest = 0
    /// The Incoming and Outgoing sheet: commits to pull and to push, with entry names only.
    var showRemoteChanges = false {
        didSet { if !showRemoteChanges { remoteChanges = nil; remoteChangesProblem = nil } }
    }
    private(set) var remoteChanges: GitInfo.PendingChanges?
    /// The New or Clone Store sheet.
    var showStoreSetup = false
    /// The folder whose keys the Who Can Read sheet is changing (`""` for the whole store).
    var recipientsRequest: RecipientsRequest?
    /// Entries re-encrypted so far, while `pass init -p` runs.
    private(set) var reencryptProgress: (done: Int, total: Int)?
    /// The Replace a Key sheet.
    var showKeyRotation = false
    /// Why the sheet's fetch failed; the lists then show the last fetch.
    private(set) var remoteChangesProblem: String?
    private(set) var isFetchingRemoteChanges = false
    /// Per-file git states for the tree (paths only, nothing decrypted).
    private(set) var gitTree = GitTreeStatus()
    /// What a store change or git command is doing ("Moving…", "Pushing…"), while it runs.
    private(set) var storeActivity: String?
    /// The rename, move, new folder or commit sheet to show.
    var editRequest: EditRequest?
    /// The entry or folder waiting for delete confirmation.
    var deleteRequest: StoreNode?
    /// The entry editor sheet, for a new entry or the open one.
    var entryEditor: EntryEditorRequest?
    /// What the editor is editing. Holds a secret, so it lives here (not in view state) and is
    /// cleared when the editor closes and when the app locks.
    var editorDraft = EntryDraft()
    @ObservationIgnored private var editorStamp: FileStamp?
    /// The template a new entry started from (`EntryTemplate.id`).
    private(set) var editorTemplateID = EntryTemplate.login.id
    /// The password the editor generated, to tell whether the user changed it. A secret: cleared
    /// with the draft.
    @ObservationIgnored private var editorGeneratedPassword = ""
    /// The entry waiting for "Replace Password" to be confirmed.
    var replacePasswordRequest: StoreNode?
    /// The standalone generator sheet.
    var showGenerator = false
    /// The generator's current value. Not stored anywhere; cleared on close and lock.
    var generatedValue = ""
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
        didSet { if selection != oldValue && !retargetingSelection { selectionChanged() } }
    }
    /// True when the open entry's file changed on disk after it was decrypted.
    private(set) var entryChangedOnDisk = false
    var searchText = "" {
        didSet { if searchText != oldValue { cancelContentSearch() } }
    }
    var showDiagnostics = false
    /// Show entries as raw text instead of fields. Remembered between launches.
    var showRawContents = UserDefaults.standard.bool(forKey: SettingsKey.showRawContents) {
        didSet { UserDefaults.standard.set(showRawContents, forKey: SettingsKey.showRawContents) }
    }

    @ObservationIgnored private(set) var nodeIndex: [String: StoreNode] = [:]
    @ObservationIgnored private var decryptTask: Task<Void, Never>?
    @ObservationIgnored private var historyTask: Task<Void, Never>?
    /// Set while a rename moves the selection, so the open entry is kept, not decrypted again.
    @ObservationIgnored private var retargetingSelection = false
    /// Fingerprint of the open entry's encrypted file when it was decrypted.
    @ObservationIgnored private var openEntryStamp: FileStamp?
    @ObservationIgnored private var reloadTask: Task<Void, Never>?
    @ObservationIgnored private var reloadAgain = false
    @ObservationIgnored private var gitRefreshTask: Task<Void, Never>?
    /// Renames not yet applied to finished content-search results (they need the new tree).
    @ObservationIgnored private var pendingResultRenames: [PathRename] = []
    /// Renames waiting for the next scan. They are applied in the same update that installs the
    /// new tree: moving the selection before the tree has the new path makes the sidebar drop it.
    @ObservationIgnored private var pendingRenames: [PathRename] = []
    @ObservationIgnored private var deferredRenames: [PathRename] = []
    /// After Touch ID succeeds, it is not asked for again until this time (or a lock).
    @ObservationIgnored private var authenticatedUntil: Date?
    @ObservationIgnored private var authenticationInFlight: Task<Bool, Never>?
    /// Nothing is decrypted while locked. Set at launch and by `lock` when unlocking needs
    /// Touch ID (`SettingsKey.unlockWithTouchID`); cleared only by `unlock`.
    private(set) var isLocked = false
    private(set) var lockReason: LockReason = .launch
    #if DEBUG
    /// Demo checks answer the Touch ID prompt with this instead of the system dialog.
    @ObservationIgnored var demoAuthenticator: ((String) async -> Bool)?
    #endif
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
    @ObservationIgnored var openHealthWindow: (() -> Void)?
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
    /// Whether anything decrypted (or typed secret) is in memory: the open entry, a decrypted old or
    /// deleted version, the editor, Large Type or QR, or a generated value.
    var hasDecryptedContent: Bool {
        switch detail {
        case .loaded, .loading: return true
        default:
            return historyVersion != nil || entryEditor != nil || presentedSecret != nil
                || !generatedValue.isEmpty || !editorGeneratedPassword.isEmpty
        }
    }

    /// Bumped by every `lock`. Work that awaited something (Touch ID, pass, gpg) compares it before
    /// showing or copying a secret, so a lock in the meantime wins.
    @ObservationIgnored private(set) var lockGeneration = 0

    // MARK: Lifecycle

    func bootstrap() async {
        guard !didBootstrap else { return }
        didBootstrap = true
        if unlockRequiresAuthentication {
            isLocked = true
            lockReason = .launch
        }
        autoLock = AutoLockMonitor(model: self)
        quickAccessPanel = QuickAccessPanelController(model: self)
        hotKey = GlobalHotKey { [weak self] in self?.quickAccessPanel?.toggle() }
        applyAppBehavior()
        watchStore()
        await reloadStore()
        await runDiagnostics()
        if hasSetupErrors { showDiagnostics = true } else { Task { await syncOnLaunch() } }
        #if DEBUG
        if let demo = DemoDirector(model: self) { Task { await demo.run() } }
        #endif
    }

    /// Re-reads settings from UserDefaults, then rescans and rechecks.
    func applySettings() {
        let previousStore = configuration.storeURL
        (configuration, backend) = Self.loadSettings()
        if configuration.storeURL.standardizedFileURL != previousStore.standardizedFileURL {
            storeDidSwitch(from: previousStore)
        }
        // Pending force pushes belong to a store.
        pendingForcePush = Self.loadPendingForcePush()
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
            // A scan that started before the rename may not have the new path yet: keep those
            // renames for the next scan (once), apply the rest now.
            let newIndex = snapshot.index()
            let ready = pendingRenames.filter {
                newIndex[$0.isFolder ? $0.to + "/" : $0.to] != nil || (deferredRenames.contains($0) && storeActivity == nil)
            }
            deferredRenames = pendingRenames.filter { !ready.contains($0) }
            pendingRenames = deferredRenames
            if !ready.isEmpty { applyRenames(ready) }
            self.snapshot = snapshot
            nodeIndex = snapshot.index()
            storeError = nil
            remapContentSearchResults()
            if let selection, !selection.hasPrefix(DeletedEntry.idPrefix) { // Trash items are checked in refreshGitState
                if let node = nodeIndex[selection] {
                    retargetDetail(to: node)
                    checkOpenEntryOnDisk()
                } else {
                    let wasFolder = selection.hasSuffix("/")
                    let name = (wasFolder ? String(selection.dropLast()) : selection).split(separator: "/").last.map(String.init) ?? selection
                    self.selection = nil
                    detail = .removed(name: name, wasFolder: wasFolder)
                }
            }
            await refreshGitState()
        } catch {
            gitStatus = nil
            gitTree = GitTreeStatus()
            snapshot = nil
            nodeIndex = [:]
            var isFolder: ObjCBool = false
            if !FileManager.default.fileExists(atPath: configuration.storeURL.path, isDirectory: &isFolder) || !isFolder.boolValue {
                storeError = "The password store folder \((configuration.storeURL.path as NSString).abbreviatingWithTildeInPath) was moved, renamed or deleted. Put it back or choose another in Settings, then refresh."
            } else {
                storeError = error.localizedDescription
            }
            selection = nil
            clearDetail()
        }
    }

    /// Checks everything again: re-arms the file watcher (following a re-pointed symlink),
    /// rescans the store, refreshes git details and the setup check, and decrypts the open entry
    /// again if its file changed on disk.
    func refresh() async {
        watchStore()
        await reloadStore()
        await runDiagnostics()
        if entryChangedOnDisk {
            retry()
        } else if let node = openNode {
            await loadMetadata(for: node)
        }
    }

    /// The entry or folder currently shown, if any.
    private var openNode: StoreNode? {
        switch detail {
        case .folder(let node), .loading(let node), .loaded(let node, _), .failed(let node, _), .locked(let node, _): node
        case .empty, .removed, .trash, .deleted: nil
        }
    }

    // MARK: Store changes

    private func storeDidChange(_ change: StoreChange) {
        pendingRenames += change.renames
        if change.rootChanged { watchStore() } // re-arm on the configured path
        if change.entriesChanged || change.rootChanged || change.needsFullRescan {
            scheduleReload()
        } else if change.gitChanged {
            scheduleGitRefresh()
        }
    }

    /// Reloads one at a time; changes that arrive during a reload trigger one more.
    private func scheduleReload() {
        if reloadTask != nil { reloadAgain = true; return }
        reloadTask = Task { [weak self] in
            repeat {
                self?.reloadAgain = false
                await self?.reloadStore()
            } while self?.reloadAgain == true
            self?.reloadTask = nil
        }
    }

    /// A commit, fetch or push only touches `.git`: refresh the git line and the open entry's
    /// history, at most about once a second.
    private func scheduleGitRefresh() {
        guard gitRefreshTask == nil else { return }
        gitRefreshTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard let self else { return }
            await self.refreshGitState()
            if let node = self.openNode, node.kind == .entry { await self.loadMetadata(for: node) }
            self.gitRefreshTask = nil
        }
    }

    /// Moves everything remembered by path along with a rename: the selection (keeping the open
    /// entry as it is), favorites, recents and expanded folders.
    /// The fingerprint of the open entry's file when it was decrypted, for the editor.
    var openEntryStampForEditing: FileStamp? { openEntryStamp }

    /// Shows an entry the app just wrote, from the text it wrote: no second decryption (and
    /// no passphrase prompt), and the fingerprint keeps the watcher from flagging the change.
    func showSaved(_ path: String, content: PassEntry, stamp: FileStamp?) {
        guard let node = nodeIndex[path] else { return }
        reveal(inTree: path)
        retargetingSelection = true
        selection = path
        retargetingSelection = false
        decryptTask?.cancel()
        concealAll()
        entryMetadata = nil
        entryHistory = []
        showHistory = false
        clearHistoryVersion()
        detail = .loaded(node, .text(content))
        openEntryStamp = stamp
        entryChangedOnDisk = false
        noteUsed(path)
        Task { await loadMetadata(for: node) }
    }

    /// Queues a rename the app is about to make, for the scan that first sees it.
    func expectRename(_ rename: PathRename) { pendingRenames.append(rename) }

    func forgetRename(_ rename: PathRename) {
        pendingRenames.removeAll { $0 == rename }
        deferredRenames.removeAll { $0 == rename }
    }

    private func applyRenames(_ renames: [PathRename]) {
        func follow(_ id: String) -> String { PathRename.apply(renames, to: id) }
        func unique(_ ids: [String]) -> [String] { var seen = Set<String>(); return ids.filter { seen.insert($0).inserted } }
        let movedFavorites = unique(favorites.map(follow))
        if movedFavorites != favorites { favorites = movedFavorites }
        let movedRecents = unique(recents.map(follow))
        if movedRecents != recents { recents = movedRecents }
        expandedFolders = Set(expandedFolders.map(follow))
        if let selection {
            let moved = follow(selection)
            if moved != selection {
                retargetingSelection = true
                self.selection = moved
                retargetingSelection = false
                reveal(inTree: moved)
            }
        }
        if case .finished = contentSearch { pendingResultRenames += renames }
    }

    /// Points the detail at the node with the new path after a rename, keeping its contents.
    private func retargetDetail(to node: StoreNode) {
        guard let current = openNode, current != node else { return }
        switch detail {
        case .folder: detail = .folder(node)
        case .loaded(_, let content): detail = .loaded(node, content)
        case .failed(_, let error): detail = .failed(node, error)
        case .locked(_, let reason): detail = .locked(node, reason)
        case .loading, .empty, .removed, .trash, .deleted: return
        }
        if node.kind == .entry { Task { await loadMetadata(for: node) } }
    }

    /// Shows the "changed on disk" banner when the open entry's encrypted file differs from
    /// the one that was decrypted.
    private func checkOpenEntryOnDisk() {
        guard case .loaded(let node, _) = detail, let stamp = openEntryStamp,
              let url = try? StorePaths.fileURL(forEntry: node.path, in: configuration.storeURL) else { return }
        let (changed, updated) = stamp.compare(with: url)
        if let updated, !changed { openEntryStamp = updated }
        if changed { entryChangedOnDisk = true }
    }

    private func remapContentSearchResults() {
        guard case .finished(let results, let failures) = contentSearch else { pendingResultRenames = []; return }
        let renames = pendingResultRenames
        pendingResultRenames = []
        let remapped = results.compactMap { result -> ContentSearchResult? in
            guard let node = nodeIndex[PathRename.apply(renames, to: result.node.id)] else { return nil }
            return ContentSearchResult(node: node, matches: result.matches)
        }
        if remapped != results { contentSearch = .finished(results: remapped, failures: failures) }
    }

    /// Rescans when files in the store change (pass in Terminal, git pull, sync tools).
    private func watchStore() {
        watcher?.stop()
        let watcher = StoreWatcher(url: configuration.storeURL) { [weak self] change in
            Task { @MainActor in self?.storeDidChange(change) }
        }
        watcher.start()
        self.watcher = watcher
    }

    func runDiagnostics() async {
        diagnostics = await Diagnostics.run(configuration: configuration)
        await refreshKeyExpiry()
    }

    func refreshKeyExpiry() async {
        let configuration = configuration
        let warnings = await KeyExpiryCheck.check(configuration: configuration)
        guard configuration == self.configuration else { return } // the store changed meanwhile
        keyExpiryWarnings = warnings
        lastKeyExpiryCheck = .now
    }

    /// Checks again when the app comes back after a while, so a key that expires while the app
    /// stays open is noticed. Reads the keyring only.
    func refreshKeyExpiryIfStale() {
        guard didBootstrap, let last = lastKeyExpiryCheck, Date.now.timeIntervalSince(last) > 6 * 3600 else { return }
        Task { await refreshKeyExpiry() }
    }

    /// The warnings still shown under the tree.
    var visibleKeyExpiryWarnings: [KeyExpiryWarning] {
        keyExpiryWarnings.filter { !dismissedKeyWarnings.contains($0.fingerprint) }
    }

    // MARK: Selection and decryption

    func selectionChanged() {
        decryptTask?.cancel()
        decryptTask = nil
        concealAll()
        entryMetadata = nil
        entryChangedOnDisk = false
        openEntryStamp = nil
        entryHistory = []
        showHistory = false
        clearHistoryVersion()
        if let selection, selection.hasPrefix(DeletedEntry.idPrefix) {
            if selection == DeletedEntry.trashID {
                detail = .trash
            } else if let entry = deletedEntries.first(where: { $0.id == selection }) {
                detail = .deleted(entry)
            } else {
                detail = .empty
            }
            return
        }
        guard let selection, let node = nodeIndex[selection] else {
            detail = .empty
            return
        }
        switch node.kind {
        case .folder: detail = .folder(node)
        case .entry:
            if isLocked { detail = .locked(node, lockReason) } else { decrypt(node) }
        }
    }

    /// Decrypts the selected entry again (after an error or a lock).
    func retry() { selectionChanged() }

    func recipients(for folder: StoreNode) -> GPGIDFile? {
        StorePaths.recipients(forFolder: folder.path, in: configuration.storeURL)
    }

    private func decrypt(_ node: StoreNode) {
        detail = .loading(node)
        entryChangedOnDisk = false
        openEntryStamp = (try? StorePaths.fileURL(forEntry: node.path, in: configuration.storeURL)).flatMap(FileStamp.read)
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

    func showHealthReport() {
        openHealthWindow?()
        NSApp.activate()
    }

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
        guard await unlock() else { throw CancellationError() }
        if field == .password, !(await authorize(.copy, reason: "copy a password")) { throw CancellationError() }
        let generation = lockGeneration
        let data = try await makeDecryptor().decrypt(entry: node.path)
        guard lockGeneration == generation else { throw CancellationError() } // locked while decrypting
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
        if isLocked {
            Task { if await unlock() { startContentSearch() } }
            return
        }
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
        guard await unlock(), await authorize(.copy, reason: "type a password") else { throw CancellationError() }
        let generation = lockGeneration
        let data = try await makeDecryptor().decrypt(entry: node.path)
        guard lockGeneration == generation else { throw CancellationError() } // locked while decrypting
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
        let generation = lockGeneration
        Task { [weak self] in
            guard let self, await self.authenticate(reason: reason), self.lockGeneration == generation else { return }
            perform(self)
        }
    }

    /// Asks for Touch ID or the login password, unless the grace period still applies.
    /// Concurrent requests share one prompt. Returns false if cancelled or unavailable.
    func authorize(_ action: ProtectedAction, reason: String) async -> Bool {
        guard needsAuthentication(action) else { return true }
        let generation = lockGeneration
        return await authenticate(reason: reason) && lockGeneration == generation
    }

    private func authenticate(reason: String) async -> Bool {
        if let authenticationInFlight { return await authenticationInFlight.value }
        let task = Task<Bool, Never> { @MainActor in
            #if DEBUG
            if let demoAuthenticator { return await demoAuthenticator(reason) }
            #endif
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
        let generation = lockGeneration
        authenticationInFlight = task
        let granted = await task.value
        authenticationInFlight = nil
        // A prompt answered after a lock doesn't start a grace period.
        if granted, lockGeneration == generation { authenticatedUntil = .now.addingTimeInterval(Self.authenticationGracePeriod) }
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

        lockGeneration += 1
        decryptTask?.cancel()
        decryptTask = nil
        concealAll()
        cancelContentSearch()
        cancelHealthReport()
        showHistory = false
        clearHistoryVersion()
        authenticatedUntil = nil
        closeEditor()
        showGenerator = false
        generatedValue = ""
        if unlockRequiresAuthentication {
            isLocked = true
            lockReason = reason
        }
        switch detail {
        case .loaded(let node, _), .loading(let node), .failed(let node, _):
            detail = .locked(node, reason)
        default:
            break
        }
    }

    var unlockRequiresAuthentication: Bool {
        UserDefaults.standard.bool(forKey: SettingsKey.unlockWithTouchID)
    }

    /// Whether Lock does anything: there is something decrypted, or the app is unlocked and
    /// locking would require Touch ID again.
    var canLock: Bool {
        hasDecryptedContent || (unlockRequiresAuthentication && !isLocked)
    }

    /// Asks for Touch ID (or the login password) if locked, then decrypts the selected entry.
    /// Returns whether the app is unlocked. Always prompts: `lock` cleared the grace period.
    @discardableResult
    func unlock() async -> Bool {
        guard isLocked else { return true }
        guard await authenticate(reason: "unlock your passwords") else { return false }
        isLocked = false
        if case .locked = detail { retry() }
        return true
    }

    /// Changing a security setting to something weaker while locked needs Touch ID, so the
    /// Settings window is not a way around the lock. Returns whether to apply the change.
    func allowWeakeningSecurity() async -> Bool {
        await unlock()
    }

    #if DEBUG
    /// Demo capture only: unlocks without Touch ID.
    func demoUnlock() {
        isLocked = false
        if case .locked = detail { retry() }
    }
    #endif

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

// MARK: - Editing the store and git

/// A sheet for changing the store.
enum EditRequest: Identifiable {
    case rename(StoreNode)
    case move(StoreNode)
    case newFolder(parent: String)
    case duplicate(StoreNode)
    case commit

    var id: String {
        switch self {
        case .duplicate(let node): "duplicate:" + node.id
        case .rename(let node): "rename:" + node.id
        case .move(let node): "move:" + node.id
        case .newFolder(let parent): "folder:" + parent
        case .commit: "commit"
        }
    }
}

extension AppModel {
    func refreshGitState() async {
        gitStatus = await GitInfo.status(configuration: configuration)
        gitTree = gitStatus == nil ? GitTreeStatus() : await GitSync.treeStatus(configuration: configuration) ?? GitTreeStatus()
        if showRemoteChanges { remoteChanges = await GitInfo.pendingChanges(configuration: configuration) }
        let deleted = gitStatus == nil ? [] : await DeletedEntries.list(configuration: configuration)
        if deleted != deletedEntries { deletedEntries = deleted }
        // A deleted entry that was restored (here or elsewhere) leaves the Trash.
        if case .deleted(let entry) = detail, !deleted.contains(entry) {
            selection = deleted.isEmpty ? nil : DeletedEntry.trashID
        }
    }

    var isGitRepository: Bool { gitStatus != nil }
    var canEditStore: Bool { snapshot != nil && storeActivity == nil }
    var canSync: Bool { isGitRepository && storeActivity == nil }

    /// The selected entry or folder.
    var selectedNode: StoreNode? { selection.flatMap { nodeIndex[$0] } }

    /// Where New Folder puts things: inside the selected folder, beside the selected entry,
    /// or at the top level.
    var folderForNewItems: String {
        guard let node = selectedNode else { return "" }
        return node.kind == .folder ? node.path : node.parentPath
    }

    /// Every folder path in tree order, for the Move sheet.
    var allFolders: [StoreNode] {
        var result: [StoreNode] = []
        func visit(_ nodes: [StoreNode]) {
            for node in nodes where node.kind == .folder {
                result.append(node)
                visit(node.children ?? [])
            }
        }
        visit(nodes)
        return result
    }

    var deleteMethod: StoreEditor.DeleteMethod { StoreEditor(configuration: configuration).deleteMethod }

    // MARK: Store changes

    func rename(_ node: StoreNode, to name: String) async throws {
        try await relocate(node, to: try StoreEdit.renamedPath(node, to: name), activity: "Renaming “\(node.name)”…")
    }

    func move(_ node: StoreNode, into folder: String) async throws {
        try await relocate(node, to: try StoreEdit.movedPath(node, into: folder), activity: "Moving “\(node.name)”…")
        // Show where it went.
        if !folder.isEmpty { reveal(inTree: folder + "/"); setExpanded(folder + "/", true) }
    }

    private func relocate(_ node: StoreNode, to path: String, activity: String) async throws {
        try StoreEdit.checkDestination(node, to: path, in: configuration.storeURL)
        // Queued before pass runs: the watcher may rescan as soon as the files move, before
        // pass has finished committing, and that scan must already know where things went.
        let rename = PathRename(from: node.path, to: path, isFolder: node.kind == .folder)
        expectRename(rename)
        do {
            try await perform(activity) { try await StoreEditor(configuration: self.configuration).move(node, to: path) }
        } catch {
            forgetRename(rename)
            throw error
        }
        await reloadStore()
        storeChanged()
    }

    func suggestedDuplicateName(for node: StoreNode) -> String {
        StoreEdit.duplicateName(for: node, in: configuration.storeURL)
    }

    /// Asks to replace the open entry's password (see `replaceCurrentPassword`).
    func requestReplacePassword() {
        guard case .loaded(let node, .text) = detail, canReplaceCurrentPassword else { return }
        replacePasswordRequest = node
    }

    /// Copies an entry or folder with `pass cp` under a new name in the same folder, and selects
    /// the copy.
    func duplicate(_ node: StoreNode, as name: String) async throws {
        let path = StoreEdit.join(node.parentPath, try StoreEdit.validateName(name))
        try await perform("Duplicating “\(node.name)”…") {
            try await StoreEditor(configuration: self.configuration).copy(node, to: path)
        }
        await reloadStore()
        storeChanged()
        let id = node.kind == .folder ? path + "/" : path
        reveal(inTree: id)
        selection = id
    }

    /// Handles items dropped on a folder in the tree (`""` is the top level). Ids that are not
    /// in the store (text dragged in from elsewhere) are ignored.
    func drop(_ ids: [String], into folder: String) -> Bool {
        let dragged = ids.compactMap { nodeIndex[$0] }
        // Something inside a dragged folder moves with it: moving it again would fail.
        let folders = dragged.filter { $0.kind == .folder }.map { $0.path + "/" }
        let nodes = dragged.filter { node in !folders.contains { node.path.hasPrefix($0) && node.path + "/" != $0 } }
            .filter { $0.parentPath != folder && !($0.kind == .folder && $0.path == folder) }
        guard !nodes.isEmpty, canEditStore else { return false }
        Task {
            // Move the rest even if one fails, then report what didn't move.
            var failures: [(StoreNode, Error)] = []
            for node in nodes {
                do { try await move(node, into: folder) } catch { failures.append((node, error)) }
            }
            if !folder.isEmpty { setExpanded(folder + "/", true) }
            if let (node, error) = failures.first {
                report(failures.count == 1 ? "Couldn’t Move “\(node.name)”" : "Couldn’t Move \(failures.count) Items", error)
            }
        }
        return true
    }

    /// Creates an empty folder and selects it.
    func createFolder(named name: String, in parent: String) async throws {
        let path = try StoreEditor(configuration: configuration).createFolder(named: name, in: parent)
        if !parent.isEmpty { setExpanded(parent + "/", true) }
        await reloadStore()
        selection = path + "/"
    }

    /// Deletes an entry or a folder with everything in it, after confirmation in the UI.
    func delete(_ node: StoreNode) async {
        do {
            try await perform("Deleting “\(node.name)”…") { try await StoreEditor(configuration: self.configuration).delete(node) }
        } catch {
            report("Couldn’t Delete “\(node.name)”", error)
            return
        }
        func isGone(_ id: String) -> Bool {
            node.kind == .entry ? id == node.path : id.hasPrefix(node.path + "/")
        }
        favorites.removeAll(where: isGone)
        recents.removeAll(where: isGone)
        expandedFolders = expandedFolders.filter { !isGone($0) }
        if let selection, isGone(selection) || selection == node.id { self.selection = nil }
        await reloadStore()
        storeChanged()
    }

    // MARK: Git

    func pendingChanges() async throws -> [String] {
        try await GitSync(configuration: configuration).pendingChanges()
    }

    func commit(message: String) async throws {
        try await perform("Committing…") { try await GitSync(configuration: self.configuration).commitAll(message: message) }
        await refreshGitState()
        storeChanged()
    }

    func fetch() { runGit("Fetching…", failure: "Couldn’t Fetch") { try await $0.fetch() } }
    func pull() { runGit("Pulling…", failure: "Couldn’t Pull") { try await $0.pull() } }
    func push() { runGit("Pushing…", failure: "Couldn’t Push") { try await $0.push() } }

    /// Pull (fast-forward only), then push, as one step.
    func sync() {
        guard canSync else { return }
        let sync = GitSync(configuration: configuration)
        Task {
            do {
                try await perform("Syncing…") { _ = try await sync.sync() }
                syncProblem = nil
            } catch {
                report("Couldn’t Sync", error)
            }
            await reloadStore()
        }
    }

    /// Syncs once at launch when the setting is on. Only git runs: it moves encrypted files, so
    /// nothing is decrypted and it works while the app is locked. A failure (offline, or both sides
    /// changed) shows quietly under the tree, not as an alert.
    func syncOnLaunch() async {
        guard UserDefaults.standard.bool(forKey: SettingsKey.syncOnLaunch) else { return }
        await refreshGitState()
        guard canSyncWithRemote else { return }
        let sync = GitSync(configuration: configuration)
        do {
            try await perform("Syncing…") { _ = try await sync.sync() }
            syncProblem = nil
        } catch {
            syncProblem = SyncProblem(summary: "Sync at launch failed", title: "Couldn’t Sync at Launch", error: error)
        }
        await reloadStore()
    }

    /// Call after each change the app makes to the store (save, rename, move, duplicate, delete,
    /// restore, commit). With "Push after each change" on, it syncs (pull, then push) a moment
    /// later, once for a burst of changes such as a drop of several items. Only git runs, so it
    /// works while locked; a failure shows under the tree, never as an alert, and is not retried.
    func storeChanged() {
        guard UserDefaults.standard.bool(forKey: SettingsKey.pushAfterChanges) else { return }
        pushRequest += 1
        let request = pushRequest
        Task {
            try? await Task.sleep(for: .seconds(2))
            // A later change asked again: that one pushes. Never cancel a push that started.
            guard request == pushRequest else { return }
            await pushAfterChange()
        }
    }

    private func pushAfterChange() async {
        // Let another store change or git command finish first (bounded: give up after a minute).
        for _ in 0..<120 where storeActivity != nil {
            try? await Task.sleep(for: .milliseconds(500))
        }
        await refreshGitState()
        guard UserDefaults.standard.bool(forKey: SettingsKey.pushAfterChanges), storeActivity == nil,
              canSyncWithRemote, (gitStatus?.ahead ?? 0) > 0 else { return }
        let sync = GitSync(configuration: configuration)
        do {
            try await perform("Pushing…") { _ = try await sync.sync() }
            syncProblem = nil
        } catch {
            syncProblem = SyncProblem(summary: "Push after change failed", title: "Couldn’t Push Your Change", error: error)
        }
        await reloadStore()
    }

    /// Shows the full reason a background sync failed.
    func showSyncProblem() {
        guard let syncProblem else { return }
        actionErrorTitle = syncProblem.title
        actionError = syncProblem.message
    }

    /// Opens the Incoming and Outgoing sheet: shows what the last fetch knows straight away, then
    /// fetches (git only, nothing decrypted) and updates the lists. A failed fetch is shown in the
    /// sheet, not as an alert.
    func showIncomingAndOutgoing() {
        showRemoteChanges = true
        remoteChangesProblem = nil
        Task {
            remoteChanges = await GitInfo.pendingChanges(configuration: configuration)
            await fetchRemoteChanges()
        }
    }

    func fetchRemoteChanges() async {
        guard showRemoteChanges, canSync, !isFetchingRemoteChanges else { return }
        isFetchingRemoteChanges = true
        defer { isFetchingRemoteChanges = false }
        let sync = GitSync(configuration: configuration)
        do {
            try await perform("Fetching…") { try await sync.fetch() }
            remoteChangesProblem = nil
        } catch {
            remoteChangesProblem = error.localizedDescription
        }
        await refreshGitState()
        if showRemoteChanges { remoteChanges = await GitInfo.pendingChanges(configuration: configuration) }
    }

    /// Sync needs a remote branch, and nothing waiting to be force pushed (the histories differ then).
    var canSyncWithRemote: Bool { canSync && gitStatus?.ahead != nil && pendingForcePush == nil }

    private func runGit(_ activity: String, failure: String, _ body: @escaping @Sendable (GitSync) async throws -> Void) {
        guard canSync else { return }
        let sync = GitSync(configuration: configuration)
        Task {
            do {
                try await perform(activity) { try await body(sync) }
            } catch {
                report(failure, error)
            }
            await reloadStore()
        }
    }

    // MARK: Helpers

    @discardableResult
    private func perform<T: Sendable>(_ activity: String, _ body: @escaping @Sendable () async throws -> T) async throws -> T {
        guard storeActivity == nil else { throw StoreEditError.failed("Wait for “\(storeActivity ?? "")” to finish.") }
        storeActivity = activity
        defer { storeActivity = nil }
        return try await body()
    }

    func report(_ title: String, _ error: Error) {
        actionErrorTitle = title
        actionError = [error.localizedDescription, (error as? LocalizedError)?.recoverySuggestion]
            .compactMap { $0 }.joined(separator: "\n\n")
    }
}

// MARK: - Adding and editing entries

enum EntryEditorRequest: Identifiable {
    case new(folder: String)
    case edit(StoreNode)

    var id: String {
        switch self {
        case .new(let folder): "new:" + folder
        case .edit(let node): "edit:" + node.id
        }
    }
}

enum EntryEditError: Error, LocalizedError {
    case changedOnDisk
    case notEditable

    var errorDescription: String? {
        switch self {
        case .changedOnDisk: "This entry was changed on disk after you started editing."
        case .notEditable: "Only text entries can be edited."
        }
    }

    var recoverySuggestion: String? {
        switch self {
        case .changedOnDisk: "Cancel, reload the entry, and make your changes again, so the other change isn’t lost."
        case .notEditable: nil
        }
    }
}

/// Generator settings (not secret), in UserDefaults so they persist.
enum GeneratorSettings {
    static let mode = "generatorMode" // "password" or "passphrase"
    static let length = "generatorLength"
    static let uppercase = "generatorUppercase"
    static let lowercase = "generatorLowercase"
    static let digits = "generatorDigits"
    static let symbols = "generatorSymbols"
    static let avoidAmbiguous = "generatorAvoidAmbiguous"
    static let words = "generatorWords"
    static let separator = "generatorSeparator"
    static let capitalize = "generatorCapitalize"
    static let includeNumber = "generatorIncludeNumber"

    static var defaults: [String: Any] {
        let password = PasswordGenerator.Options()
        let passphrase = PassphraseGenerator.Options()
        return [mode: "password", length: password.length, uppercase: true, lowercase: true, digits: true,
                symbols: true, avoidAmbiguous: false, words: passphrase.words, separator: passphrase.separator,
                capitalize: false, includeNumber: false]
    }

    static var isPassphrase: Bool { UserDefaults.standard.string(forKey: mode) == "passphrase" }

    /// "a 20-character password" or "a 6-word passphrase", from the current settings.
    static var summary: String {
        isPassphrase ? "a \(passphraseOptions.words)-word passphrase" : "a \(passwordOptions.length)-character password"
    }

    static var passwordOptions: PasswordGenerator.Options {
        let d = UserDefaults.standard
        return .init(length: d.integer(forKey: length), uppercase: d.bool(forKey: uppercase), lowercase: d.bool(forKey: lowercase),
                     digits: d.bool(forKey: digits), symbols: d.bool(forKey: symbols), avoidAmbiguous: d.bool(forKey: avoidAmbiguous))
    }

    static var passphraseOptions: PassphraseGenerator.Options {
        let d = UserDefaults.standard
        return .init(words: d.integer(forKey: words), separator: d.string(forKey: separator) ?? "-",
                     capitalize: d.bool(forKey: capitalize), includeNumber: d.bool(forKey: includeNumber))
    }

    static func generate() -> (value: String, bits: Double) {
        isPassphrase
            ? (PassphraseGenerator.generate(passphraseOptions), PassphraseGenerator.entropy(passphraseOptions))
            : (PasswordGenerator.generate(passwordOptions), PasswordGenerator.entropy(passwordOptions))
    }
}

extension AppModel {
    /// Opens the editor for a new entry in `folder`, with a generated password to start from.
    func newEntry(in folder: String) {
        Task {
            guard await unlock() else { return }
            let password = GeneratorSettings.generate().value
            editorDraft = EntryDraft(password: password, details: EntryTemplate.login.details)
            editorGeneratedPassword = password
            editorTemplateID = EntryTemplate.login.id
            editorStamp = nil
            conceal(RevealKey.editorPassword)
            entryEditor = .new(folder: folder)
        }
    }

    /// Opens the editor for the open entry. It shows the password, so it counts as revealing.
    func editCurrentEntry() {
        guard case .loaded(let node, .text(let entry)) = detail else { return }
        guard !entryChangedOnDisk else {
            report("Reload Before Editing", EntryEditError.changedOnDisk)
            return
        }
        let stamp = openEntryStampForEditing
        whenAuthorized(.reveal, reason: "edit an entry") { model in
            model.editorDraft = EntryDraft(text: entry.raw)
            model.editorStamp = stamp
            model.conceal(RevealKey.editorPassword)
            model.entryEditor = .edit(node)
        }
    }

    var canEditCurrentEntry: Bool {
        if case .loaded(_, .text) = detail { return canEditStore && !isLocked }
        return false
    }

    /// Clears the draft (it holds a secret) and closes the editor.
    func closeEditor() {
        entryEditor = nil
        editorDraft = EntryDraft()
        editorGeneratedPassword = ""
        editorTemplateID = EntryTemplate.login.id
        editorStamp = nil
        generatedValue = ""
        conceal(RevealKey.editorPassword)
    }

    /// Saves the draft with pass insert, then shows the saved entry without decrypting it again.
    func saveEntry(named name: String, in folder: String) async throws {
        guard let request = entryEditor else { return }
        let draft = editorDraft
        try draft.validate()
        let path: String
        let replacing: Bool
        switch request {
        case .new:
            path = StoreEdit.join(folder, try StoreEdit.validateName(name))
            replacing = false
        case .edit(let node):
            path = node.path
            replacing = true
        }
        let file = try StorePaths.fileURL(forEntry: path, in: configuration.storeURL)
        if replacing, let editorStamp, editorStamp.compare(with: file).changed { throw EntryEditError.changedOnDisk }

        var saved = draft
        if case .new = request { saved.details = EntryTemplate.removingEmptyFields(from: draft.details) }
        let text = saved.text
        let generation = lockGeneration
        try await perform("Saving “\((path as NSString).lastPathComponent)”…") {
            try await StoreEditor(configuration: self.configuration).insert(path, text: text, replacing: replacing)
        }
        let stamp = FileStamp.read(file)
        closeEditor()
        await reloadStore()
        storeChanged()
        // Saved, but the app locked meanwhile: don't put the text back on screen.
        guard lockGeneration == generation else { return }
        showSaved(path, content: EntryParser.parse(text: text), stamp: stamp)
    }

    /// Generates a new value for the generator sheet or the editor's generator.
    @discardableResult
    func regenerate() -> Double {
        let (value, bits) = GeneratorSettings.generate()
        generatedValue = value
        return bits
    }
}


// MARK: - Health report and site icons

/// Whether, and how, the health report checks passwords against known breaches.
enum BreachCheck: String, CaseIterable, Identifiable {
    case off, online, offline
    var id: String { rawValue }
    var title: String {
        switch self {
        case .off: "Off"
        case .online: "Have I Been Pwned"
        case .offline: "Offline File"
        }
    }

    static var current: Self {
        Self(rawValue: UserDefaults.standard.string(forKey: SettingsKey.breachCheck) ?? "") ?? .off
    }
}

enum HealthState {
    case idle
    case running(HealthAudit.Progress)
    case finished(HealthReport)
    case failed(String)

    var isRunning: Bool { if case .running = self { true } else { false } }
}

extension AppModel {
    /// Decrypts every entry (a few at a time, after unlocking) and builds the report. Only names
    /// and issue labels are kept; with the breach check on, only 5-character hash prefixes leave the Mac.
    func startHealthReport() {
        guard let entries = snapshot?.entries, !entries.isEmpty else { return }
        if isLocked {
            Task { if await unlock() { startHealthReport() } }
            return
        }
        let breaches: (any BreachLookup)?
        switch BreachCheck.current {
        case .off:
            breaches = nil
        case .online:
            breaches = PwnedPasswordsAPI()
        case .offline:
            guard let path = UserDefaults.standard.string(forKey: SettingsKey.breachFile), !path.isEmpty else {
                health = .failed("Choose the Pwned Passwords file for the offline breach check, or turn the breach check off.")
                return
            }
            breaches = OfflinePwnedFile(url: URL(fileURLWithPath: path))
        }
        cancelHealthReport()
        let decryptor = makeDecryptor()
        let configuration = configuration
        health = .running(.decrypting(done: 0, total: entries.count))
        let onProgress: @Sendable (HealthAudit.Progress) -> Void = { [weak self] progress in
            Task { @MainActor in
                guard let self, self.health.isRunning else { return } // a late update
                self.health = .running(progress)
            }
        }
        healthTask = Task { [weak self] in
            let lastChanged = await Self.lastChangeDates(of: entries, configuration: configuration)
            do {
                var report = try await HealthAudit.run(entries: entries, decryptor: decryptor, lastChanged: lastChanged,
                                                       options: .init(breaches: breaches), onProgress: onProgress)
                // Recipients only, without decrypting: a failure just leaves this part out.
                onProgress(.checkingKeys)
                if let mismatches = try? await RecipientCheck.run(entries: entries.map(\.path), configuration: configuration) {
                    report.setKeyMismatches(mismatches, nodes: Dictionary(entries.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a }))
                }
                report.keyWarnings = await KeyExpiryCheck.check(configuration: configuration)
                guard !Task.isCancelled, let self else { return }
                self.health = .finished(report)
                for (path, host) in report.hosts where self.siteHosts[path] != host { self.siteHosts[path] = host }
            } catch {
                guard !Task.isCancelled else { return }
                self?.health = .idle // the passphrase prompt was dismissed
            }
        }
    }

    func cancelHealthReport() {
        healthTask?.cancel()
        healthTask = nil
        health = .idle
    }

    /// Git's last commit for each entry, falling back to the file's modification date (no git,
    /// or not committed yet).
    nonisolated static func lastChangeDates(of entries: [StoreNode], configuration: PassConfiguration) async -> [String: Date] {
        var dates = await GitInfo.lastChangeDates(configuration: configuration)
        for entry in entries where dates[entry.path] == nil {
            if let url = try? StorePaths.fileURL(forEntry: entry.path, in: configuration.storeURL),
               let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate {
                dates[entry.path] = modified
            }
        }
        return dates
    }

    // MARK: Site icons

    /// The site an entry is for: its `url:` (once seen) or its name, when that is a domain.
    func siteHost(for node: StoreNode) -> String? {
        guard node.kind == .entry else { return nil }
        return siteHosts[node.path] ?? SiteHost.guess(fromEntryName: node.name)
    }

    fileprivate func learnSiteHost(from detail: DetailState) {
        guard case .loaded(let node, .text(let entry)) = detail,
              let host = entry.url.flatMap({ SiteHost.from(url: $0.value) }), siteHosts[node.path] != host else { return }
        siteHosts[node.path] = host
    }

    /// Loads the icon for `host` from the cache or the site, once per launch. Only with the
    /// setting on.
    func loadSiteIcon(_ host: String) {
        guard UserDefaults.standard.bool(forKey: SettingsKey.siteIcons), SiteIconCache.canFetch(host),
              requestedIcons.insert(host).inserted else { return }
        let cache = iconCache
        Task { [weak self] in
            guard let data = await cache.icon(for: host), let image = NSImage(data: data) else { return }
            guard UserDefaults.standard.bool(forKey: SettingsKey.siteIcons) else { return } // turned off meanwhile
            self?.siteIcons[host] = image
        }
    }

    /// Forgets loaded icons and deletes the cache (when the setting is turned off, or on request).
    func clearSiteIcons() {
        siteIcons = [:]
        requestedIcons = []
        let cache = iconCache
        Task { await cache.clear() }
    }
}

// MARK: - Templates and replacing passwords

extension AppModel {
    /// Switches a new entry to `template`. The details are replaced only while they are still
    /// another template's untouched text; the password is generated or cleared only while it is
    /// still the one the editor generated (or empty).
    func applyTemplate(_ template: EntryTemplate) {
        guard case .new = entryEditor, template.id != editorTemplateID else { return }
        let previous = EntryTemplate.named(editorTemplateID)
        let details = editorDraft.details
        if details.isEmpty || details == previous.details {
            editorDraft.details = template.details
        }
        let password = editorDraft.password
        let untouched = password.isEmpty || password == editorGeneratedPassword
        if untouched {
            if template.generatesPassword {
                if password.isEmpty {
                    let generated = GeneratorSettings.generate().value
                    editorDraft.password = generated
                    editorGeneratedPassword = generated
                }
            } else {
                editorDraft.password = ""
            }
        }
        editorTemplateID = template.id
    }

    var canReplaceCurrentPassword: Bool { canEditCurrentEntry }

    /// Replaces the open entry's password with a new one from the generator settings and keeps
    /// every other line exactly as it is (like `pass generate --in-place`, but with the app's
    /// generator and the text on stdin). Refused if the file changed since it was opened.
    func replaceCurrentPassword(copyAfterwards: Bool) {
        guard case .loaded(let node, .text(let entry)) = detail, canReplaceCurrentPassword else { return }
        guard !entryChangedOnDisk else {
            report("Reload Before Changing the Password", EntryEditError.changedOnDisk)
            return
        }
        let stamp = openEntryStampForEditing
        Task {
            var draft = EntryDraft(text: entry.raw)
            draft.password = GeneratorSettings.generate().value
            let text = draft.text
            let generation = lockGeneration
            do {
                let file = try StorePaths.fileURL(forEntry: node.path, in: configuration.storeURL)
                if let stamp, stamp.compare(with: file).changed { throw EntryEditError.changedOnDisk }
                try await perform("Changing the password of “\(node.name)”…") {
                    try await StoreEditor(configuration: self.configuration).insert(node.path, text: text, replacing: true)
                }
                let newStamp = FileStamp.read(file)
                await reloadStore()
                storeChanged()
                // Saved, but the app locked meanwhile: neither show nor copy the new password.
                guard lockGeneration == generation else { return }
                showSaved(node.path, content: EntryParser.parse(text: text), stamp: newStamp)
                if copyAfterwards { copy(draft.password, label: "Password", sensitive: true) }
            } catch {
                report("Couldn’t Change the Password", error)
            }
        }
    }
}

/// A background sync that failed: a short line under the tree, the details on click.
struct SyncProblem: Equatable {
    let summary: String
    let title: String
    let message: String

    init(summary: String, title: String, error: Error) {
        self.summary = summary
        self.title = title
        message = [error.localizedDescription, (error as? LocalizedError)?.recoverySuggestion]
            .compactMap { $0 }.joined(separator: "\n\n")
    }
}

// MARK: - Restoring an earlier version

extension AppModel {
    /// Whether the version shown in the History sheet can replace the open entry.
    var canRestoreHistoryVersion: Bool {
        guard case .loaded = historyVersion, case .loaded = detail else { return false }
        return canEditStore && !isLocked && !entryChangedOnDisk
    }

    /// Writes an earlier version back over the open entry with `pass insert` (re-encrypted for the
    /// folder's current keys and committed, so the version it replaces stays in history). The
    /// version is decrypted again from git, byte for byte, so binary entries work too. Refused if
    /// the file changed since it was opened.
    func restoreHistoryVersion(_ version: EntryHistory.Version) {
        guard case .loaded(let node, _) = detail, canRestoreHistoryVersion else { return }
        let stamp = openEntryStampForEditing
        let generation = lockGeneration
        let configuration = configuration
        Task {
            do {
                let file = try StorePaths.fileURL(forEntry: node.path, in: configuration.storeURL)
                if let stamp, stamp.compare(with: file).changed { throw EntryEditError.changedOnDisk }
                let data = try await perform("Restoring “\(node.name)” from \(version.date.formatted(date: .abbreviated, time: .shortened))…") {
                    try await StoreEditor(configuration: configuration).restore(version, over: node.path)
                }
                let newStamp = FileStamp.read(file)
                showHistory = false
                await reloadStore()
                storeChanged()
                // Restored, but the app locked meanwhile: don't put the text back on screen.
                guard lockGeneration == generation, selection == node.id else { return }
                if case .text(let entry) = EntryParser.parse(data) {
                    showSaved(node.path, content: entry, stamp: newStamp)
                } else {
                    retry()
                }
            } catch {
                report("Couldn’t Restore the Earlier Version", error)
            }
        }
    }
}

// MARK: - Recently deleted

extension AppModel {
    /// Decrypts the last version of a deleted entry for viewing (as history does): it lives in
    /// `historyVersion`, masked until revealed, and is cleared on lock and selection change.
    func showLastVersion(of entry: DeletedEntry) {
        Task {
            guard await unlock() else { return }
            selectHistoryVersion(entry.lastVersion)
        }
    }

    func restorePath(for entry: DeletedEntry) -> String {
        DeletedEntries.restorePath(for: entry, in: configuration.storeURL)
    }

    /// Restores a deleted entry with `pass insert` (re-encrypted for the folder's current keys and
    /// committed) under its old name, or "name restored" if that is taken, and selects it.
    func restore(_ entry: DeletedEntry) {
        Task {
            guard await unlock() else { return }
            let path = restorePath(for: entry)
            do {
                try await perform("Restoring “\(entry.name)”…") {
                    try await StoreEditor(configuration: self.configuration).restore(entry, to: path)
                }
            } catch {
                report("Couldn’t Restore “\(entry.name)”", error)
                return
            }
            await reloadStore()
            storeChanged()
            await refreshGitState()
            reveal(inTree: path)
            selection = path
        }
    }
}

// MARK: - Permanent deletion

enum ScrubOutcome {
    case done(ScrubResult)
    /// History was rewritten here, but the force push failed; it waits in `pendingForcePush`.
    case notPushed(ScrubResult, Error)
}

extension AppModel {
    private static var pendingForcePushKey: String {
        "pendingForcePush." + (UserDefaults.standard.string(forKey: SettingsKey.storePath) ?? "")
    }

    fileprivate static func loadPendingForcePush() -> ForcePush? {
        UserDefaults.standard.data(forKey: pendingForcePushKey).flatMap { try? JSONDecoder().decode(ForcePush.self, from: $0) }
    }

    private func setPendingForcePush(_ push: ForcePush?) {
        pendingForcePush = push
        if let push, let data = try? JSONEncoder().encode(push) {
            UserDefaults.standard.set(data, forKey: Self.pendingForcePushKey)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.pendingForcePushKey)
        }
    }

    /// Checks the store and says what permanently deleting `entry` would do. Changes nothing.
    func planScrub(_ entry: DeletedEntry) async throws -> ScrubPlan {
        try await GitSync(configuration: configuration).planScrub(entry)
    }

    /// Erases `entry` from the store's git history (`GitSync.scrub`), then force pushes with a
    /// lease if the remote has it. Asks for Touch ID (or the login password) first when unlocking
    /// uses it, since this can't be undone.
    func permanentlyDelete(_ entry: DeletedEntry, plan: ScrubPlan) async throws -> ScrubOutcome {
        if isLocked || unlockRequiresAuthentication {
            guard await authenticate(reason: "permanently delete “\(entry.name)” from the store’s history") else {
                throw CancellationError()
            }
        }
        let sync = GitSync(configuration: configuration)
        guard storeActivity == nil else { throw StoreEditError.failed("Wait for “\(storeActivity ?? "")” to finish.") }
        // Whatever happens, show the store as it is afterwards.
        defer { Task { await reloadStore() } }
        storeActivity = "Erasing “\(entry.name)” from history…"
        let result: ScrubResult
        do {
            result = try await sync.scrub(plan)
            storeActivity = nil
        } catch ScrubError.incomplete(let message) {
            // The history was rewritten before the failure: the push still has to happen.
            storeActivity = nil
            if let push = plan.forcePush { setPendingForcePush(push) }
            if selection == entry.id { selection = DeletedEntry.trashID }
            throw ScrubError.incomplete(message)
        } catch {
            storeActivity = nil
            throw error
        }
        if selection == entry.id { selection = DeletedEntry.trashID }
        guard let push = result.forcePush else { return .done(result) }
        setPendingForcePush(push)
        do {
            try await perform("Force pushing to \(push.upstreamName)…") { try await sync.forcePush(push) }
            setPendingForcePush(nil)
            return .done(result)
        } catch {
            return .notPushed(result, error)
        }
    }

    /// Retries the force push after a permanent deletion.
    func forcePushPending() {
        guard let push = pendingForcePush, canSync else { return }
        let sync = GitSync(configuration: configuration)
        Task {
            do {
                try await perform("Force pushing to \(push.upstreamName)…") { try await sync.forcePush(push) }
                setPendingForcePush(nil)
            } catch {
                report("Couldn’t Force Push", error)
            }
            await reloadStore()
        }
    }

    /// Forgets the pending force push (the remote keeps the old history).
    func discardPendingForcePush() { setPendingForcePush(nil) }
}

// MARK: - Setting up a store

extension AppModel {
    /// Creates a store with `pass init` (and `pass git init`), then switches to it.
    func createStore(at url: URL, keys: [String], git: Bool) async throws -> StoreSetup.Outcome {
        let configuration = configuration
        let outcome = try await perform("Creating the store…") {
            try await StoreSetup.create(at: url, keys: keys, git: git, configuration: configuration)
        }
        useStore(at: url)
        return outcome
    }

    /// Clones a store with `git clone`, then switches to it. Only git runs: nothing is decrypted.
    func cloneStore(from remote: String, to url: URL) async throws -> StoreSetup.Outcome {
        let configuration = configuration
        let outcome = try await perform("Cloning the store…") {
            try await StoreSetup.clone(remote, to: url, configuration: configuration)
        }
        useStore(at: url)
        return outcome
    }

    /// Points the app at a store: the default location clears the setting, as pass would find it anyway.
    func useStore(at url: URL) {
        switchStore(to: storeList.add(path: url.path, defaultStore: PassConfiguration.defaultStoreURL()))
    }

    /// Where a new store goes by default: pass's own location, unless something is already there.
    var suggestedNewStoreURL: URL {
        let url = PassConfiguration.defaultStoreURL()
        let isFree = (try? StoreSetup.checkDestination(url)) != nil // nil: it threw, so something is there
        return isFree ? url : url.deletingLastPathComponent().appendingPathComponent(".password-store-new", isDirectory: true)
    }
}

// MARK: - Several stores

extension AppModel {
    /// The `storePath` setting, normalized: `""` for pass's default store.
    static var currentStorePath: String {
        StoreList.normalize(UserDefaults.standard.string(forKey: SettingsKey.storePath) ?? "",
                            defaultStore: PassConfiguration.defaultStoreURL())
    }

    /// The UserDefaults key for a per-store setting of the current store.
    static func storeKey(_ base: String) -> String {
        StoreList.scopedKey(base, storePath: currentStorePath)
    }

    /// Reads the store list, adds the current store if it's missing, and the first time moves
    /// favorites and recents to the current store's own keys (so they stay with that store).
    static func loadStoreList() -> StoreList {
        let defaults = UserDefaults.standard
        var list = defaults.data(forKey: SettingsKey.stores).flatMap { try? JSONDecoder().decode(StoreList.self, from: $0) }
            ?? StoreList()
        let path = currentStorePath
        if !defaults.bool(forKey: SettingsKey.storesMigrated) {
            if !path.isEmpty {
                for key in [SettingsKey.favorites, SettingsKey.recents] {
                    let scoped = StoreList.scopedKey(key, storePath: path)
                    if defaults.object(forKey: scoped) == nil, let values = defaults.stringArray(forKey: key) {
                        defaults.set(values, forKey: scoped)
                    }
                }
            }
            defaults.set(true, forKey: SettingsKey.storesMigrated)
        }
        list.add(path: path, defaultStore: PassConfiguration.defaultStoreURL())
        if let data = try? JSONEncoder().encode(list) { defaults.set(data, forKey: SettingsKey.stores) }
        return list
    }

    /// The store shown now.
    var currentStore: StoreList.Store {
        storeList.store(withPath: Self.currentStorePath)
            ?? StoreList.Store(name: StoreList.defaultName(for: configuration.storeURL), path: Self.currentStorePath)
    }

    var canSwitchStore: Bool { storeActivity == nil }

    /// Switches the app to another store. Nothing decrypted from the old one survives: the open
    /// entry, editor, old versions, search results and health report are all dropped.
    func switchStore(to store: StoreList.Store) {
        guard canSwitchStore else { return }
        if storeList.store(withPath: store.path) == nil {
            storeList.add(path: store.path, name: store.name, defaultStore: PassConfiguration.defaultStoreURL())
        }
        if store.path.isEmpty {
            UserDefaults.standard.removeObject(forKey: SettingsKey.storePath)
        } else {
            UserDefaults.standard.set(store.path, forKey: SettingsKey.storePath)
        }
        applySettings()
    }

    /// Adds a folder that already holds a store, and switches to it.
    func addExistingStore(at url: URL) {
        useStore(at: url)
    }

    func renameStore(_ store: StoreList.Store, to name: String) {
        storeList.rename(path: store.path, to: name)
    }

    /// Forgets a store (never the one shown): its files stay where they are. Its favorites and
    /// recents go with it.
    func removeStore(_ store: StoreList.Store) {
        guard store.path != Self.currentStorePath else { return }
        storeList.remove(path: store.path)
        guard !store.path.isEmpty else { return } // the default store's keys are the plain ones
        for key in [SettingsKey.favorites, SettingsKey.recents] {
            UserDefaults.standard.removeObject(forKey: StoreList.scopedKey(key, storePath: store.path))
        }
        UserDefaults.standard.removeObject(forKey: "pendingForcePush." + store.path)
    }

    func moveStores(fromOffsets source: IndexSet, toOffset destination: Int) {
        storeList.move(fromOffsets: source, toOffset: destination)
    }

    /// After the store changed (switcher, Settings or setup): drop everything that belonged to
    /// the old one, and load the new one's favorites and recents.
    func storeDidSwitch(from previous: URL) {
        expandedFoldersByStore[previous.standardizedFileURL.path] = expandedFolders
        expandedFolders = expandedFoldersByStore[configuration.storeURL.standardizedFileURL.path] ?? []
        storeList.add(path: Self.currentStorePath, defaultStore: PassConfiguration.defaultStoreURL())
        closeEditor()
        entryEditor = nil
        editRequest = nil
        deleteRequest = nil
        scrubRequest = nil
        replacePasswordRequest = nil
        showHistory = false
        showRemoteChanges = false
        recipientsRequest = nil
        showKeyRotation = false
        cancelHealthReport()
        siteHosts = [:]
        deletedEntries = []
        syncProblem = nil
        keyExpiryWarnings = []
        searchText = ""
        favorites = UserDefaults.standard.stringArray(forKey: Self.storeKey(SettingsKey.favorites)) ?? []
        recents = UserDefaults.standard.stringArray(forKey: Self.storeKey(SettingsKey.recents)) ?? []
    }
}

// MARK: - Who can read a folder

struct RecipientsRequest: Identifiable {
    /// `""` is the store's top level.
    let folder: String
    var id: String { folder }
}

extension AppModel {
    var canChangeRecipients: Bool { canEditStore && configuration.tools.pass != nil && configuration.tools.gpg != nil }

    func entriesToReencrypt(inFolder folder: String) -> Int {
        Recipients.entryFiles(inFolder: folder, storeRoot: configuration.storeURL).count
    }

    /// Changes who a folder's entries are encrypted for with `pass init -p`, after Touch ID (or the
    /// login password): adding a key lets its owner read every entry there. pass decrypts and
    /// re-encrypts each entry itself (gpg may ask for the passphrase); nothing decrypted reaches
    /// the app. Progress is counted from the files pass rewrites.
    func changeRecipients(ofFolder folder: String, to recipients: [String]) async throws {
        let place = folder.isEmpty ? "the whole store" : "“\(folder)”"
        try await authorizeReencryption(reason: "change who can read \(place)")
        try await reencrypt(folder: folder, recipients: recipients)
        await afterReencrypting()
    }

    /// Re-encrypts a folder for the keys its `.gpg-id` already names, so entries encrypted for
    /// other keys (`RecipientCheck`) match it again. pass skips entries that already match.
    func reencryptFolder(_ folder: String) async throws {
        guard let file = StorePaths.recipients(forFolder: folder, in: configuration.storeURL), file.folderPath == folder,
              !file.recipients.isEmpty else {
            throw StoreEditError.failed("“\(folder.isEmpty ? "The store" : folder)” has no .gpg-id of its own.")
        }
        try await changeRecipients(ofFolder: folder, to: file.recipients)
        await recheckKeys()
    }

    /// Replaces a key in every `.gpg-id` that names it (`KeyRotation.plan`), one folder after
    /// another, after a single Touch ID check. Stops at the first failure; folders already done stay
    /// done (each is its own commit), and the error says which.
    func replaceKey(_ changes: [KeyRotation.Change], onFolder: @escaping (Int) -> Void) async throws {
        try await authorizeReencryption(reason: "replace a key across the store")
        var done: [String] = []
        for (index, change) in changes.enumerated() {
            onFolder(index)
            do {
                try await reencrypt(folder: change.folder, recipients: change.recipients)
            } catch {
                await afterReencrypting()
                throw KeyRotationError(done: done, failed: change.folder, underlying: error)
            }
            done.append(change.folder)
        }
        await afterReencrypting()
    }

    private func authorizeReencryption(reason: String) async throws {
        if isLocked || unlockRequiresAuthentication {
            guard await authenticate(reason: reason) else { throw CancellationError() }
        }
    }

    /// `pass init -p` with a progress count from the files pass rewrites.
    private func reencrypt(folder: String, recipients: [String]) async throws {
        let place = folder.isEmpty ? "the whole store" : "“\(folder)”"
        let files = Recipients.entryFiles(inFolder: folder, storeRoot: configuration.storeURL)
        let start = Date()
        reencryptProgress = (0, files.count)
        let poll = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(300))
                let done = Recipients.rewritten(files, since: start)
                self?.reencryptProgress = (min(done, files.count), files.count)
            }
        }
        defer {
            poll.cancel()
            reencryptProgress = nil
        }
        let configuration = configuration
        try await perform("Re-encrypting \(place)…") {
            try await StoreEditor(configuration: configuration).setRecipients(recipients, forFolder: folder)
        }
    }

    private func afterReencrypting() async {
        // The open entry was rewritten by us with the same contents: not a change to warn about.
        if let node = openNode, let file = try? StorePaths.fileURL(forEntry: node.path, in: configuration.storeURL) {
            openEntryStamp = FileStamp.read(file)
            entryChangedOnDisk = false
        }
        await reloadStore()
        if let node = openNode { await loadMetadata(for: node) }
        storeChanged()
    }

    /// Runs the recipient check again and updates a finished health report with it.
    func recheckKeys() async {
        guard case .finished = health, let entries = snapshot?.entries else { return }
        let configuration = configuration
        guard let mismatches = try? await RecipientCheck.run(entries: entries.map(\.path), configuration: configuration),
              case .finished(var report) = health else { return }
        report.setKeyMismatches(mismatches, nodes: Dictionary(entries.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a }))
        health = .finished(report)
    }
}

/// Replacing a key stopped partway: `done` folders have the new key, `failed` and the rest don't.
struct KeyRotationError: Error, LocalizedError {
    let done: [String]
    let failed: String
    let underlying: Error

    var errorDescription: String? {
        let name = { (folder: String) in folder.isEmpty ? "the top level" : "“\(folder)”" }
        var text = "Couldn’t re-encrypt \(name(failed)): \(underlying.localizedDescription)"
        if !done.isEmpty { text += " Already done: \(done.map(name).joined(separator: ", "))." }
        return text
    }

    var recoverySuggestion: String? {
        "Fix the problem, then open Replace a Key again: it lists only the folders still to do."
    }
}
