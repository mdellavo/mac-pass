import CoreServices
import Foundation

/// Watches a password store folder (recursively, with FSEvents) and calls `onChange`
/// after files change, so the tree stays current when `pass insert`, `pass rm` or
/// `git pull` run elsewhere. Changes inside `.git` alone are ignored.
public final class StoreWatcher: @unchecked Sendable {
    private let url: URL
    private let latency: TimeInterval
    private let onChange: @Sendable () -> Void
    private let queue = DispatchQueue(label: "PassForMacOS.StoreWatcher")
    private var stream: FSEventStreamRef?

    public init(url: URL, latency: TimeInterval = 0.5, onChange: @escaping @Sendable () -> Void) {
        self.url = url.resolvingSymlinksInPath()
        self.latency = latency
        self.onChange = onChange
    }

    deinit { stop() }

    public func start() {
        guard stream == nil else { return }
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil, release: nil, copyDescription: nil)

        let callback: FSEventStreamCallback = { _, info, count, paths, _, _ in
            guard let info else { return }
            let watcher = Unmanaged<StoreWatcher>.fromOpaque(info).takeUnretainedValue()
            let changed = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            watcher.handle(changed.prefix(count))
        }

        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents)
        guard let stream = FSEventStreamCreate(
            nil, callback, &context, [url.path] as CFArray,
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

    private func handle(_ paths: ArraySlice<String>) {
        if Self.isRelevant(paths) { onChange() }
    }

    /// True unless every changed path is inside `.git`.
    static func isRelevant<C: Collection<String>>(_ paths: C) -> Bool {
        paths.contains { !$0.contains("/.git/") && !$0.hasSuffix("/.git") }
    }
}
