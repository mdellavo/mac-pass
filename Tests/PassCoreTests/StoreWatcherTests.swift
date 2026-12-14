import CoreServices
import Foundation
import Testing
@testable import PassCore

@Suite struct StoreChangeTests {
    let root = "/s"
    func event(_ path: String, _ flags: Int, _ id: UInt64) -> StoreChange.Event {
        .init(path: path, flags: FSEventStreamEventFlags(flags), id: id)
    }
    let renamedFile = kFSEventStreamEventFlagItemRenamed | kFSEventStreamEventFlagItemIsFile
    let renamedDir = kFSEventStreamEventFlagItemRenamed | kFSEventStreamEventFlagItemIsDir
    let modified = kFSEventStreamEventFlagItemModified | kFSEventStreamEventFlagItemIsFile

    @Test func pairsRenamesInsideTheStore() {
        let exists: (String) -> Bool = { ["/s/work/github.gpg", "/s/sites"].contains($0) }
        let change = StoreChange.classify([
            event("/s/web/github.gpg", renamedFile, 10), event("/s/work/github.gpg", renamedFile, 11),
            event("/s/web", renamedDir, 12), event("/s/sites", renamedDir, 13),
        ], root: root, exists: exists)
        #expect(change.renames == [PathRename(from: "web/github", to: "work/github", isFolder: false),
                                   PathRename(from: "web", to: "sites", isFolder: true)])
        #expect(change.entriesChanged && !change.gitChanged && !change.rootChanged)
    }

    @Test func otherRenamesAreJustChanges() {
        // Moved to the Trash: one event. A temporary file swapped in by pass or an editor: not an entry.
        let change = StoreChange.classify([
            event("/s/web/old.gpg", renamedFile, 1),
            event("/s/web/github.gpg.tmp.1.2.3.4.--", renamedFile, 5), event("/s/web/github.gpg", renamedFile, 6),
        ], root: root, exists: { $0 == "/s/web/github.gpg" })
        #expect(change.renames.isEmpty)
        #expect(change.entriesChanged)
    }

    @Test func separatesGitRootAndDroppedEvents() {
        let git = StoreChange.classify([event("/s/.git/refs/heads/main", modified, 1)], root: root)
        #expect(git.gitChanged && !git.entriesChanged && !git.isEmpty)

        let gone = StoreChange.classify([event("/s", kFSEventStreamEventFlagRootChanged, 2)], root: root)
        #expect(gone.rootChanged && !gone.entriesChanged)

        let dropped = StoreChange.classify([event("/s", kFSEventStreamEventFlagMustScanSubDirs, 3)], root: root)
        #expect(dropped.needsFullRescan)

        #expect(StoreChange.classify([event("/other/x.gpg", modified, 4)], root: root).isEmpty)
    }

    @Test func followsIdsThroughRenames() {
        let renames = [PathRename(from: "web", to: "sites", isFolder: true),
                       PathRename(from: "sites/github", to: "sites/gh", isFolder: false)]
        #expect(PathRename.apply(renames, to: "web/github") == "sites/gh")
        #expect(PathRename.apply(renames, to: "web/") == "sites/")
        #expect(PathRename.apply(renames, to: "web/deep/x") == "sites/deep/x")
        #expect(PathRename.apply(renames, to: "web/deep/") == "sites/deep/")
        #expect(PathRename.apply(renames, to: "webmail/x") == "webmail/x") // prefix, not folder
        #expect(PathRename.apply(renames, to: "other") == "other")
    }
}

/// Real FSEvents. Timing varies (CI machines can be slow), so each test waits for the change it
/// expects rather than for a fixed time.
@Suite(.serialized) struct StoreWatcherTests {
    final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var changes: [StoreChange] = []
        func record(_ change: StoreChange) { lock.withLock { changes.append(change) } }
        var all: [StoreChange] { lock.withLock { changes } }
    }

    func withWatchedStore(_ body: (URL, Recorder) async throws -> Void) async throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent("pass-macos-watch-\(UUID().uuidString)")
        let root = parent.appendingPathComponent("store")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("web"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: root.appendingPathComponent("web/github.gpg"))
        defer { try? FileManager.default.removeItem(at: parent) }

        let recorder = Recorder()
        let watcher = StoreWatcher(url: root, latency: 0.1) { recorder.record($0) }
        watcher.start()
        defer { watcher.stop() }
        try await Task.sleep(for: .milliseconds(300))
        try await body(root, recorder)
    }

    func waitFor(_ recorder: Recorder, _ condition: ([StoreChange]) -> Bool) async throws -> Bool {
        for _ in 0..<50 {
            if condition(recorder.all) { return true }
            try await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    @Test func reportsFileAndFolderRenames() async throws {
        try await withWatchedStore { root, recorder in
            let fm = FileManager.default
            try fm.moveItem(at: root.appendingPathComponent("web/github.gpg"), to: root.appendingPathComponent("web/gh.gpg"))
            #expect(try await waitFor(recorder) { $0.flatMap(\.renames).contains(PathRename(from: "web/github", to: "web/gh", isFolder: false)) })
            try fm.moveItem(at: root.appendingPathComponent("web"), to: root.appendingPathComponent("sites"))
            #expect(try await waitFor(recorder) { $0.flatMap(\.renames).contains(PathRename(from: "web", to: "sites", isFolder: true)) })
        }
    }

    @Test func reportsGitOnlyChanges() async throws {
        try await withWatchedStore { root, recorder in
            try FileManager.default.createDirectory(at: root.appendingPathComponent(".git"), withIntermediateDirectories: true)
            try await Task.sleep(for: .milliseconds(300))
            let before = recorder.all.count
            try Data("x".utf8).write(to: root.appendingPathComponent(".git/FETCH_HEAD"))
            #expect(try await waitFor(recorder) { $0.dropFirst(before).contains { $0.gitChanged } })
            #expect(!recorder.all.dropFirst(before).contains { $0.entriesChanged })
        }
    }

    @Test func reportsStoreFolderMovedAway() async throws {
        try await withWatchedStore { root, recorder in
            try FileManager.default.moveItem(at: root, to: root.deletingLastPathComponent().appendingPathComponent("moved"))
            #expect(try await waitFor(recorder) { $0.contains { $0.rootChanged } })
        }
    }
}
