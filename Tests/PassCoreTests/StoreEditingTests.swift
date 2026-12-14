import Foundation
import Testing
@testable import PassCore

@Suite struct StoreEditTests {
    let entry = StoreNode(kind: .entry, name: "github", path: "web/github", children: nil, entryCount: 1)
    let folder = StoreNode(kind: .folder, name: "web", path: "web", children: [], entryCount: 0)

    @Test func validatesNames() throws {
        #expect(try StoreEdit.validateName("  GitHub  ") == "GitHub")
        #expect(throws: StoreEditError.emptyName) { try StoreEdit.validateName("  ") }
        for bad in ["a/b", ".hidden", "..", ".", "x.gpg", "a\nb"] {
            #expect(throws: StoreEditError.self) { try StoreEdit.validateName(bad) }
        }
    }

    @Test func computesDestinations() throws {
        #expect(try StoreEdit.renamedPath(entry, to: "gh") == "web/gh")
        #expect(try StoreEdit.renamedPath(folder, to: "sites") == "sites")
        #expect(try StoreEdit.movedPath(entry, into: "work") == "work/github")
        #expect(try StoreEdit.movedPath(entry, into: "") == "github")
        #expect(try StoreEdit.movedPath(folder, into: "archive") == "archive/web")
        #expect(throws: StoreEditError.intoItself("web")) { try StoreEdit.movedPath(folder, into: "web") }
        #expect(throws: StoreEditError.intoItself("web")) { try StoreEdit.movedPath(folder, into: "web/deep") }
        #expect(try StoreEdit.movedPath(folder, into: "webmail") == "webmail/web")
        #expect(StoreEdit.passArgument(folder) == "web/" && StoreEdit.passArgument(entry) == "web/github")
    }

    @Test func refusesTakenDestinations() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("pass-macos-edit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("web"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("work"), withIntermediateDirectories: true)
        try Data().write(to: root.appendingPathComponent("web/github.gpg"))
        try Data().write(to: root.appendingPathComponent("web/gitlab.gpg"))
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(throws: StoreEditError.alreadyExists("web/gitlab")) { try StoreEdit.checkDestination(entry, to: "web/gitlab", in: root) }
        #expect(throws: StoreEditError.alreadyExists("work")) { try StoreEdit.checkDestination(folder, to: "work", in: root) }
        #expect(throws: StoreEditError.unchanged) { try StoreEdit.checkDestination(entry, to: "web/github", in: root) }
        #expect(throws: PassError.self) { try StoreEdit.checkDestination(entry, to: "../out", in: root) }
        try StoreEdit.checkDestination(entry, to: "web/GitHub", in: root) // case-only rename
        try StoreEdit.checkDestination(entry, to: "work/github", in: root)
    }
}

@Suite struct StoreNodeTests {
    /// SwiftUI skips redrawing rows whose node is equal to the old one, so a folder whose
    /// children changed must not compare equal (that left the tree stale after moves).
    @Test func foldersWithDifferentChildrenAreNotEqual() {
        let entry = StoreNode(kind: .entry, name: "github", path: "web/github", children: nil, entryCount: 1)
        let before = StoreNode(kind: .folder, name: "web", path: "web", children: [entry], entryCount: 1)
        let after = StoreNode(kind: .folder, name: "web", path: "web", children: [], entryCount: 0)
        #expect(before != after)
        #expect(before.id == after.id && before.hashValue == after.hashValue)
        #expect(before == StoreNode(kind: .folder, name: "web", path: "web", children: [entry], entryCount: 1))
    }
}

@Suite struct GitTreeStatusTests {
    @Test func mapsFilesToEntriesAndFolders() {
        let porcelain = Data(" M web/github.gpg\0?? new/thing.gpg\0R  work/gh.gpg\0web/old.gpg\0UU shared/x.gpg\0 M .gpg-id\0 D gone/y.gpg\0".utf8)
        let unpushed = Data("web/gitlab.gpg\0web/github.gpg\0".utf8)
        let status = GitTreeStatus.parse(porcelain: porcelain, unpushedFiles: unpushed)
        #expect(status["web/github"] == .modified)
        #expect(status["web/gitlab"] == .unpushed)
        #expect(status["web/"] == .modified)        // the most important state inside
        #expect(status["new/thing"] == .added && status["new/"] == .added)
        #expect(status["work/gh"] == .modified)     // renamed, staged
        #expect(status["shared/x"] == .conflicted && status["shared/"] == .conflicted)
        #expect(status["gone/"] == .modified)       // a deleted entry marks its folder
        #expect(status["web/old"] == .modified)
    }

    @Test func stripsTheStorePrefixInsideALargerRepository() {
        let status = GitTreeStatus.parse(porcelain: Data(" M secrets/store/a.gpg\0 M other/b.gpg\0".utf8), prefix: "secrets/store/")
        #expect(status["a"] == .modified)
        #expect(status.states.count == 1)
    }

    @Test func classifiesGitErrors() {
        #expect(GitSyncError.classify("fatal: Not possible to fast-forward, aborting.") == .diverged)
        #expect(GitSyncError.classify(" ! [rejected]        main -> main (fetch first)") == .pushRejected)
        #expect(GitSyncError.classify("There is no tracking information for the current branch.") == .noUpstream)
        #expect(GitSyncError.classify("git@github.com: Permission denied (publickey).\nfatal: Could not read from remote repository.") == .authentication("fatal: Could not read from remote repository."))
        #expect(GitSyncError.classify("ssh: Could not resolve host: example.invalid") == .network("ssh: Could not resolve host: example.invalid"))
        #expect(GitSyncError.classify("On branch main\nnothing to commit, working tree clean") == .nothingToCommit)
    }
}
