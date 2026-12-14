import CoreServices
import Foundation

/// An entry or folder that moved within the store, as store-relative paths without `.gpg`
/// (`web/github` → `work/github`, or folder `web` → `sites`).
public struct PathRename: Sendable, Equatable {
    public let from: String
    public let to: String
    public let isFolder: Bool

    public init(from: String, to: String, isFolder: Bool) {
        self.from = from
        self.to = to
        self.isFolder = isFolder
    }

    /// Follows a sidebar id (an entry path, or a folder path ending in `/`) through renames,
    /// in order. Ids the renames do not touch come back unchanged.
    public static func apply(_ renames: [PathRename], to id: String) -> String {
        var id = id
        for rename in renames {
            if id.hasSuffix("/") {
                let path = String(id.dropLast())
                guard rename.isFolder else { continue }
                if path == rename.from { id = rename.to + "/" }
                else if path.hasPrefix(rename.from + "/") { id = rename.to + path.dropFirst(rename.from.count) + "/" }
            } else if rename.isFolder {
                if id.hasPrefix(rename.from + "/") { id = rename.to + id.dropFirst(rename.from.count) }
            } else if id == rename.from {
                id = rename.to
            }
        }
        return id
    }
}

/// What a batch of file-system events means for the store.
public struct StoreChange: Sendable, Equatable {
    /// Moves within the store, in the order they happened.
    public var renames: [PathRename] = []
    /// Something outside `.git` changed: entries, folders or `.gpg-id` files.
    public var entriesChanged = false
    /// Something inside `.git` changed (commit, fetch, push): the git status may be stale.
    public var gitChanged = false
    /// The store folder itself was moved, renamed or deleted.
    public var rootChanged = false
    /// The system dropped or coalesced events, so renames may be missing: rescan everything.
    public var needsFullRescan = false

    public init() {}

    public var isEmpty: Bool { !entriesChanged && !gitChanged && !rootChanged && !needsFullRescan }

    /// One FSEvents event.
    public struct Event: Sendable {
        public let path: String
        public let flags: FSEventStreamEventFlags
        public let id: FSEventStreamEventId

        public init(path: String, flags: FSEventStreamEventFlags, id: FSEventStreamEventId) {
            self.path = path
            self.flags = flags
            self.id = id
        }

        func has(_ flag: Int) -> Bool { flags & FSEventStreamEventFlags(flag) != 0 }
        var isRename: Bool { has(kFSEventStreamEventFlagItemRenamed) }
        var isDirectory: Bool { has(kFSEventStreamEventFlagItemIsDir) }
    }

    /// Classifies a batch of events for the store at `root` (a resolved absolute path).
    ///
    /// A move inside the store arrives as two rename events with consecutive ids: first the old
    /// path (which no longer exists), then the new one. Anything else that is renamed, such as a
    /// move to the Trash or an editor's temporary file being swapped in, is just a change.
    public static func classify(_ events: [Event], root: String,
                                exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> StoreChange {
        var change = StoreChange()
        var index = 0
        while index < events.count {
            let event = events[index]
            if event.has(kFSEventStreamEventFlagRootChanged) {
                change.rootChanged = true
            }
            if event.has(kFSEventStreamEventFlagMustScanSubDirs) || event.has(kFSEventStreamEventFlagUserDropped)
                || event.has(kFSEventStreamEventFlagKernelDropped) || event.has(kFSEventStreamEventFlagEventIdsWrapped) {
                change.needsFullRescan = true
            }
            guard let relative = relativePath(event.path, root: root) else { index += 1; continue }
            if isInsideGit(relative) {
                change.gitChanged = true
                index += 1
                continue
            }
            change.entriesChanged = true

            if event.isRename, index + 1 < events.count {
                let next = events[index + 1]
                if next.isRename, next.id == event.id + 1, next.isDirectory == event.isDirectory,
                   let nextRelative = relativePath(next.path, root: root), !isInsideGit(nextRelative),
                   !exists(event.path), exists(next.path),
                   let from = storePath(relative, isFolder: event.isDirectory),
                   let to = storePath(nextRelative, isFolder: next.isDirectory) {
                    change.renames.append(PathRename(from: from, to: to, isFolder: event.isDirectory))
                    index += 2
                    continue
                }
            }
            index += 1
        }
        return change
    }

    /// Path relative to the store root, or nil for the root itself or paths outside it.
    static func relativePath(_ path: String, root: String) -> String? {
        let root = root.hasSuffix("/") ? String(root.dropLast()) : root
        guard path.hasPrefix(root + "/") else { return nil }
        let relative = String(path.dropFirst(root.count + 1))
        return relative.isEmpty ? nil : relative
    }

    static func isInsideGit(_ relative: String) -> Bool {
        relative == ".git" || relative.hasPrefix(".git/")
    }

    /// The entry or folder path for a store-relative file path: `web/github.gpg` → `web/github`.
    /// Files that are not `.gpg` entries (temporary files, `.gpg-id`) have none.
    static func storePath(_ relative: String, isFolder: Bool) -> String? {
        if isFolder { return relative }
        guard relative.hasSuffix(".gpg"), relative.count > 4 else { return nil }
        return String(relative.dropLast(4))
    }
}

/// Watches a password store folder (recursively, with FSEvents) and reports each batch of
/// changes, so the tree stays current when `pass insert`, `pass mv`, Finder, `git pull` or a
/// sync tool change it. It also notices when the store folder itself is moved or deleted.
public final class StoreWatcher: @unchecked Sendable {
    /// The resolved path being watched.
    public let root: String
    private let latency: TimeInterval
    private let onChange: @Sendable (StoreChange) -> Void
    private let queue = DispatchQueue(label: "PassForMacOS.StoreWatcher")
    private var stream: FSEventStreamRef?

    public init(url: URL, latency: TimeInterval = 0.5, onChange: @escaping @Sendable (StoreChange) -> Void) {
        self.root = Self.realPath(url.path)
        self.latency = latency
        self.onChange = onChange
    }

    deinit { stop() }

    public func start() {
        guard stream == nil else { return }
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil, release: nil, copyDescription: nil)

        let callback: FSEventStreamCallback = { _, info, count, paths, flags, ids in
            guard let info else { return }
            let watcher = Unmanaged<StoreWatcher>.fromOpaque(info).takeUnretainedValue()
            let changed = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            let events = (0..<min(count, changed.count)).map {
                StoreChange.Event(path: changed[$0], flags: flags[$0], id: ids[$0])
            }
            watcher.handle(events)
        }

        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot)
        guard let stream = FSEventStreamCreate(
            nil, callback, &context, [root] as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency, flags)
        else { return }
        FSEventStreamSetDispatchQueue(stream, queue)
        FSEventStreamStart(stream)
        self.stream = stream
    }

    public func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    /// The path FSEvents reports: symlinks resolved, including `/var` → `/private/var`, which
    /// `URL.resolvingSymlinksInPath` leaves alone. Falls back to the path as given if it is missing.
    static func realPath(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    private func handle(_ events: [StoreChange.Event]) {
        let change = StoreChange.classify(events, root: root)
        if !change.isEmpty { onChange(change) }
    }
}
