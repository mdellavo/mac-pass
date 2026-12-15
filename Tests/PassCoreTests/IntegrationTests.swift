import Foundation
import Testing
@testable import PassCore

/// End-to-end tests against real gpg and pass, using a throwaway GNUPGHOME and store.
/// They never touch ~/.gnupg or ~/.password-store. Skipped when the tools are missing.
@Suite(.serialized, .enabled(if: ToolLocator.locate().gpg != nil && ToolLocator.locate().pass != nil))
struct IntegrationTests {
    @Test func decryptWithPassAndGPG() async throws {
        let sandbox = try await TestSandbox.make()
        defer { sandbox.tearDown() }

        let content = "p@ss word\nusername: tester\nurl: example.com\nnote line ü\n"
        try await sandbox.insert("web/example", content)

        for decryptor in [PassCLIDecryptor(configuration: sandbox.config), GPGDecryptor(configuration: sandbox.config)] as [any EntryDecryptor] {
            let data = try await decryptor.decrypt(entry: "web/example")
            guard case .text(let entry) = EntryParser.parse(data) else { Issue.record("expected text"); continue }
            #expect(entry.password == "p@ss word")
            #expect(entry.username?.value == "tester")
            #expect(entry.notes == "note line ü")
        }

        let snapshot = try StoreScanner.scan(sandbox.config.storeURL)
        #expect(snapshot.entries.map(\.path) == ["web/example"])
    }

    /// Old versions come from git history and are decrypted through a pipe, following renames.
    @Test(.enabled(if: ToolLocator.locate().git != nil))
    func historyDecryptsOldVersions() async throws {
        let sandbox = try await TestSandbox.make()
        defer { sandbox.tearDown() }
        try await sandbox.pass(["git", "init"])
        try await sandbox.pass(["git", "config", "user.name", "Tester"])
        try await sandbox.pass(["git", "config", "user.email", "tester@pass-macos.invalid"])
        try await sandbox.pass(["git", "config", "commit.gpgsign", "false"])

        try await sandbox.insert("web/site", "first\nuser: a\n")
        try await sandbox.insert("web/site", "second\nuser: a\nurl: example.com\n")
        try await sandbox.pass(["mv", "web/site", "web/renamed"])

        let versions = await EntryHistory.versions(forEntry: "web/renamed", configuration: sandbox.config)
        #expect(versions.map(\.entryName) == ["web/renamed", "web/site", "web/site"])

        let oldest = try #require(versions.last)
        let data = try await EntryHistory.decrypt(oldest, configuration: sandbox.config)
        guard case .text(let old) = EntryParser.parse(data) else { Issue.record("expected text"); return }
        #expect(old.password == "first")

        let current = EntryParser.parse(text: "second\nuser: a\nurl: example.com\n")
        let changes = EntryChanges.between(old: old, new: current)
        #expect(changes.passwordChanged && changes.added == ["URL"] && changes.changed.isEmpty)
    }

    @Test func editsTheStoreAndSyncsWithGit() async throws {
        let sandbox = try await TestSandbox.make()
        defer { sandbox.tearDown() }
        try await sandbox.pass(["git", "init"])
        try await sandbox.pass(["git", "config", "user.name", "Tester"])
        try await sandbox.pass(["git", "config", "user.email", "tester@pass-macos.invalid"])
        try await sandbox.pass(["git", "config", "commit.gpgsign", "false"])
        try await sandbox.insert("web/github", "one\n")
        try await sandbox.insert("web/gitlab", "two\n")
        try await sandbox.insert("work/vpn", "three\n")

        let config = sandbox.config
        let editor = StoreEditor(configuration: config) { _ in Issue.record("tried to use the real Trash") }
        func node(_ id: String) throws -> StoreNode { try #require(try StoreScanner.scan(config.storeURL).index()[id]) }
        func subjects() async -> [String] {
            (await GitInfo.git(["log", "--format=%s"], configuration: config) ?? "").split(separator: "\n").map(String.init)
        }
        #expect(editor.deleteMethod == .gitCommit)

        // Rename and move entries, rename and move folders.
        try await editor.move(node("web/github"), to: "web/gh")
        try await editor.move(node("web/gh"), to: "work/gh")
        try await editor.move(node("web/"), to: "sites")
        try await editor.move(node("sites/"), to: "archive/sites")
        try await editor.move(node("work/gh"), to: "work/GH") // case only
        let index = try StoreScanner.scan(config.storeURL).index()
        #expect(index["work/GH"] != nil && index["archive/sites/gitlab"] != nil && index["web/"] == nil)
        await #expect(throws: StoreEditError.alreadyExists("work/vpn")) { try await editor.move(node("work/GH"), to: "work/vpn") }
        #expect(await subjects().contains("Rename web/github to web/gh."))

        // The moved entry still decrypts.
        let moved = try await PassCLIDecryptor(configuration: config).decrypt(entry: "work/GH")
        #expect(String(decoding: moved, as: UTF8.self) == "one\n")

        // New folder, delete an entry and a folder.
        #expect(try editor.createFolder(named: "Empty", in: "work") == "work/Empty")
        #expect(throws: StoreEditError.alreadyExists("work/Empty")) { try editor.createFolder(named: "Empty", in: "work") }
        try await editor.delete(node("work/vpn"))
        try await editor.delete(node("archive/"))
        let after = try StoreScanner.scan(config.storeURL).index()
        #expect(after["work/vpn"] == nil && after["archive/"] == nil && after["work/Empty/"] != nil)
        #expect(await subjects().first == "Remove archive/ from store.")

        // A change made outside pass shows in the tree, then gets committed.
        try Data("x".utf8).write(to: config.storeURL.appendingPathComponent("work/note.gpg"))
        var tree = try #require(await GitSync.treeStatus(configuration: config))
        #expect(tree["work/note"] == .added && tree["work/"] == .added)
        let sync = GitSync(configuration: config)
        #expect(try await sync.pendingChanges() == ["?? work/note.gpg"])
        try await sync.commitAll(message: "Add a note")
        #expect(await subjects().first == "Add a note")
        await #expect(throws: GitSyncError.nothingToCommit) { try await sync.commitAll(message: "again") }
        await #expect(throws: GitSyncError.noUpstream) { try await sync.pull() }

        // Push to a bare remote, change it from a second clone, then pull.
        let remote = sandbox.root.appendingPathComponent("remote.git").path
        let git = try #require(config.tools.git)
        func run(_ args: [String]) async throws {
            let result = try await ProcessRunner.run(git, arguments: args, environment: config.processEnvironment())
            if result.status != 0 { Issue.record("git \(args): \(result.stderrText)") }
        }
        try await run(["init", "--quiet", "--bare", remote])
        try await sandbox.pass(["git", "remote", "add", "origin", remote])
        try await sandbox.pass(["git", "push", "--quiet", "-u", "origin", "HEAD"])
        try Data("y".utf8).write(to: config.storeURL.appendingPathComponent("work/other.gpg"))
        try await sync.commitAll(message: "Add other")
        tree = try #require(await GitSync.treeStatus(configuration: config))
        #expect(tree["work/other"] == .unpushed)
        try await sync.push()
        #expect(await GitSync.treeStatus(configuration: config)?["work/other"] == nil)

        let clone = sandbox.root.appendingPathComponent("clone").path
        try await run(["clone", "--quiet", remote, clone])
        try await run(["-C", clone, "-c", "user.name=T", "-c", "user.email=t@pass-macos.invalid", "rm", "--quiet", "work/other.gpg"])
        try await run(["-C", clone, "-c", "user.name=T", "-c", "user.email=t@pass-macos.invalid", "commit", "--quiet", "-m", "Remote change"])
        try await run(["-C", clone, "push", "--quiet"])
        try await sync.pull()
        #expect(await subjects().first == "Remote change")
        #expect(!FileManager.default.fileExists(atPath: config.storeURL.appendingPathComponent("work/other.gpg").path))

        // Diverged: pull refuses instead of merging.
        try await run(["-C", clone, "pull", "--quiet"])
        try Data("z".utf8).write(to: URL(fileURLWithPath: clone).appendingPathComponent("work/z.gpg"))
        try await run(["-C", clone, "add", "."])
        try await run(["-C", clone, "-c", "user.name=T", "-c", "user.email=t@pass-macos.invalid", "commit", "--quiet", "-m", "Remote two"])
        try await run(["-C", clone, "push", "--quiet"])
        try Data("w".utf8).write(to: config.storeURL.appendingPathComponent("work/w.gpg"))
        try await sync.commitAll(message: "Local two")
        await #expect(throws: GitSyncError.pushRejected) { try await sync.push() }
        await #expect(throws: GitSyncError.diverged) { try await sync.pull() }
        #expect(await subjects().first == "Local two")
    }

    @Test func addsAndEditsEntries() async throws {
        let sandbox = try await TestSandbox.make()
        defer { sandbox.tearDown() }
        try await sandbox.pass(["git", "init"])
        try await sandbox.pass(["git", "config", "user.name", "Tester"])
        try await sandbox.pass(["git", "config", "user.email", "tester@pass-macos.invalid"])
        try await sandbox.pass(["git", "config", "commit.gpgsign", "false"])
        let editor = StoreEditor(configuration: sandbox.config)
        let decryptor = PassCLIDecryptor(configuration: sandbox.config)
        func read(_ path: String) async throws -> String {
            String(decoding: try await decryptor.decrypt(entry: path), as: UTF8.self)
        }

        // A new entry in a new folder, with a generated password and verbatim details.
        let password = PasswordGenerator.generate(.init(length: 24))
        let draft = EntryDraft(password: password, details: "user: alex\nurl: https://example.com\n\nA note.\n")
        try await editor.insert("web/example", text: draft.text, replacing: false)
        #expect(try await read("web/example") == draft.text)
        await #expect(throws: StoreEditError.alreadyExists("web/example")) {
            try await editor.insert("web/example", text: "x\n", replacing: false)
        }

        // Editing replaces it; an entry that doesn't exist can't be "edited".
        var edited = EntryDraft(text: try await read("web/example"))
        edited.password = PassphraseGenerator.generate(.init(words: 5))
        try await editor.insert("web/example", text: edited.text, replacing: true)
        #expect(try await read("web/example") == edited.text)
        #expect(EntryParser.parse(text: try await read("web/example")).username?.value == "alex")
        await #expect(throws: PassError.entryNotFound("web/missing")) {
            try await editor.insert("web/missing", text: "x\n", replacing: true)
        }

        // Bad names are refused before pass runs; every write was committed.
        await #expect(throws: StoreEditError.self) { try await editor.insert("web/.hidden", text: "x\n", replacing: false) }
        await #expect(throws: PassError.self) { try await editor.insert("../escape", text: "x\n", replacing: false) }
        let log = await GitInfo.git(["log", "--format=%s"], configuration: sandbox.config) ?? ""
        #expect(log.components(separatedBy: "web/example").count - 1 == 2)
        #expect(await GitSync.treeStatus(configuration: sandbox.config)?.isEmpty == true)

        // Duplicating with pass cp: an entry, then a folder; taken names are refused, not overwritten.
        let entry = StoreNode(kind: .entry, name: "example", path: "web/example", children: nil, entryCount: 1)
        try await editor.copy(entry, to: "web/example copy")
        #expect(try await read("web/example copy") == edited.text)
        #expect(try await read("web/example") == edited.text)
        await #expect(throws: StoreEditError.alreadyExists("web/example copy")) {
            try await editor.copy(entry, to: "web/example copy")
        }
        let folder = StoreNode(kind: .folder, name: "web", path: "web", children: nil, entryCount: 2)
        try await editor.copy(folder, to: "web2")
        #expect(try await read("web2/example copy") == edited.text)
        #expect(!FileManager.default.fileExists(atPath: sandbox.config.storeURL.appendingPathComponent("web2/web").path))
        let copies = await GitInfo.git(["log", "--format=%s"], configuration: sandbox.config) ?? ""
        #expect(copies.contains("Copy web/example to web/example copy"))
        #expect(await GitSync.treeStatus(configuration: sandbox.config)?.isEmpty == true)

        // Recently deleted: pass rm shows up, a move doesn't; restoring brings back the last version.
        let before = try await read("web2/example")
        try await editor.delete(StoreNode(kind: .entry, name: "example", path: "web2/example", children: nil, entryCount: 1))
        try await editor.move(StoreNode(kind: .entry, name: "example copy", path: "web2/example copy", children: nil, entryCount: 1),
                              to: "web2/moved")
        var deleted = await DeletedEntries.list(configuration: sandbox.config)
        #expect(deleted.map(\.path) == ["web2/example"])
        try await editor.restore(deleted[0], to: DeletedEntries.restorePath(for: deleted[0], in: sandbox.config.storeURL))
        #expect(try await read("web2/example") == before)
        deleted = await DeletedEntries.list(configuration: sandbox.config)
        #expect(deleted.isEmpty)
        #expect(await GitSync.treeStatus(configuration: sandbox.config)?.isEmpty == true)
    }

    @Test func permanentlyDeletesFromHistory() async throws {
        let sandbox = try await TestSandbox.make()
        defer { sandbox.tearDown() }
        let config = sandbox.config
        func git(_ args: [String], in dir: URL? = nil) async throws -> String {
            let result = try await ProcessRunner.run(config.tools.git!, arguments: ["-C", (dir ?? config.storeURL).path] + args,
                                                     environment: config.processEnvironment())
            return result.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        try await sandbox.pass(["git", "init"])
        for (key, value) in [("user.name", "Tester"), ("user.email", "tester@pass-macos.invalid"), ("commit.gpgsign", "false")] {
            try await sandbox.pass(["git", "config", key, value])
        }
        let remote = sandbox.root.appendingPathComponent("remote.git")
        _ = try await git(["init", "--quiet", "--bare", remote.path], in: sandbox.root)
        let editor = StoreEditor(configuration: config) { _ in Issue.record("tried to use the real Trash") }
        let decryptor = PassCLIDecryptor(configuration: config)
        func read(_ path: String) async throws -> String { String(decoding: try await decryptor.decrypt(entry: path), as: UTF8.self) }
        func node(_ path: String) -> StoreNode {
            StoreNode(kind: .entry, name: (path as NSString).lastPathComponent, path: path, children: nil, entryCount: 1)
        }

        // keep and source stay. victim is a copy of source, renamed a → b → victim, edited, then deleted;
        // a new entry takes the name "a" again.
        try await sandbox.insert("web/keep", "keep-1\n")
        try await sandbox.insert("web/source", "source-secret\n")
        try await editor.copy(node("web/source"), to: "web/a")
        try await editor.move(node("web/a"), to: "web/b")
        try await editor.move(node("web/b"), to: "web/victim")
        try await editor.insert("web/victim", text: "victim-secret-2\nuser: v\n", replacing: true)
        try await sandbox.insert("web/keep", "keep-2\n")
        try await sandbox.pass(["git", "remote", "add", "origin", remote.path])
        try await sandbox.pass(["git", "push", "--quiet", "-u", "origin", "HEAD"])
        try await editor.delete(node("web/victim"))
        try await sandbox.insert("web/a", "new-a\n")
        try await sandbox.pass(["git", "push", "--quiet"])
        let victimBlobs = try await git(["rev-list", "--objects", "--all"]).split(separator: "\n")
            .filter { $0.hasSuffix(" web/victim.gpg") || $0.hasSuffix(" web/b.gpg") }.map { String($0.prefix(40)) }
        #expect(victimBlobs.count >= 2)
        let headTree = try await git(["ls-tree", "-r", "HEAD"])

        let sync = GitSync(configuration: config)
        let victim = try #require(await DeletedEntries.list(configuration: config).first { $0.path == "web/victim" })

        // Refused while there are uncommitted changes, or while behind the remote.
        let keepFile = config.storeURL.appendingPathComponent("web/keep.gpg")
        let keepBytes = try Data(contentsOf: keepFile)
        try Data("changed".utf8).write(to: keepFile)
        await #expect(throws: ScrubError.uncommittedChanges) { try await sync.planScrub(victim) }
        try keepBytes.write(to: keepFile)
        _ = try await git(["reset", "--quiet", "--hard", "HEAD~1"])
        await #expect(throws: ScrubError.behindUpstream(1)) { try await sync.planScrub(victim) }
        _ = try await git(["merge", "--quiet", "--ff-only", "@{upstream}"])

        // The plan: the deleted name and its earlier name b; "a" is in use again, and the copy's
        // source is never included.
        let plan = try await sync.planScrub(victim)
        #expect(Set(plan.paths) == ["web/victim.gpg", "web/b.gpg"])
        #expect(plan.skippedInUse == ["web/a.gpg"])
        #expect(plan.commitsToRewrite > 0)
        let push = try #require(plan.forcePush)
        #expect(push.upstreamName == "origin/" + plan.branch)

        let result = try await sync.scrub(plan)
        #expect(result.removedCommits >= 3) // the move to victim, the edit and the delete
        #expect(try await git(["log", "--branches", "--tags", "--format=%H", "--", "web/victim.gpg", "web/b.gpg"]).isEmpty)
        #expect(try await git(["ls-tree", "-r", "HEAD"]) == headTree) // today's store is unchanged
        #expect(try await read("web/keep") == "keep-2\n")
        #expect(try await read("web/source") == "source-secret\n")
        #expect(try await read("web/a") == "new-a\n")
        #expect(await EntryHistory.versions(forEntry: "web/keep", configuration: config).count == 2)
        #expect(await DeletedEntries.list(configuration: config).contains { $0.path == "web/victim" } == false)
        #expect(try await git(["for-each-ref", "refs/original/"]).isEmpty)

        // The remote still has it until the force push; afterwards neither side does.
        #expect(!(try await git(["log", "--format=%H", "@{upstream}", "--", "web/victim.gpg"])).isEmpty)
        try await sync.forcePush(push)
        #expect(try await git(["log", "--all", "--format=%H", "--", "web/victim.gpg", "web/b.gpg"]).isEmpty)
        #expect(try await git(["log", "--all", "--format=%H", "--", "web/victim.gpg"], in: remote).isEmpty)
        for blob in victimBlobs {
            let exists = try await ProcessRunner.run(config.tools.git!, arguments: ["-C", config.storeURL.path, "cat-file", "-e", blob],
                                                     environment: config.processEnvironment())
            #expect(exists.status != 0, "object \(blob) is still in the local repository")
        }
        #expect(try await git(["status", "--porcelain", "--branch"]).contains("[") == false) // in sync with the remote

        // Someone else pushes; a force push pinned to the old remote commit is refused, and their
        // commit stays.
        try await sandbox.insert("web/keep", "keep-3\n")
        try await sandbox.pass(["git", "push", "--quiet"])
        let theirs = try await git(["rev-parse", "HEAD"])
        _ = try await git(["reset", "--quiet", "--hard", "HEAD~1"])
        try await sandbox.insert("web/keep", "keep-4\n")
        await #expect(throws: ScrubError.leaseRejected) { try await sync.forcePush(push) }
        let remoteHead = try await git(["rev-parse", plan.branch], in: remote)
        #expect(remoteHead == theirs)
    }

    @Test func permanentDeletionSafeguards() async throws {
        let sandbox = try await TestSandbox.make()
        defer { sandbox.tearDown() }
        let config = sandbox.config
        @discardableResult
        func git(_ args: [String], in dir: URL? = nil) async throws -> String {
            let result = try await ProcessRunner.run(config.tools.git!, arguments: ["-C", (dir ?? config.storeURL).path] + args,
                                                     environment: config.processEnvironment())
            return result.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        try await sandbox.pass(["git", "init"])
        for (key, value) in [("user.name", "Tester"), ("user.email", "tester@pass-macos.invalid"), ("commit.gpgsign", "false")] {
            try await sandbox.pass(["git", "config", key, value])
        }
        let remote = sandbox.root.appendingPathComponent("remote.git")
        let other = sandbox.root.appendingPathComponent("other")
        try await git(["init", "--quiet", "--bare", remote.path], in: sandbox.root)
        let editor = StoreEditor(configuration: config) { _ in Issue.record("tried to use the real Trash") }
        let sync = GitSync(configuration: config)
        func node(_ path: String) -> StoreNode {
            StoreNode(kind: .entry, name: (path as NSString).lastPathComponent, path: path, children: nil, entryCount: 1)
        }
        func deleted(_ path: String) async throws -> DeletedEntry {
            try #require(await DeletedEntries.list(configuration: config).first { $0.path == path })
        }

        // A tag and a branch from before any of this, which must keep their commit IDs.
        try await sandbox.insert("base", "base\n")
        try await git(["tag", "v0"])
        try await git(["branch", "untouched"])
        let branch = try await git(["symbolic-ref", "--short", "HEAD"])
        try await sandbox.pass(["git", "remote", "add", "origin", remote.path])
        try await sandbox.pass(["git", "push", "--quiet", "-u", "origin", branch, "v0"])
        try await git(["symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/\(branch)"])
        let v0 = try await git(["rev-parse", "v0"]), untouched = try await git(["rev-parse", "untouched"])

        // 1. pass cp a b (same key: an exact copy, which git log --follow follows), then delete both.
        try await sandbox.insert("a", "a-secret\n")
        try await editor.copy(node("a"), to: "b")
        try await editor.delete(node("a"))
        try await editor.delete(node("b"))
        try await git(["push", "--quiet"])
        let planB = try await sync.planScrub(try await deleted("b"))
        #expect(planB.paths == ["b.gpg"], "a copy's source must never be erased")

        // 2. A stash keeps old commits reachable: refuse, and leave it alone.
        try await sandbox.insert("base", "base-2\n")
        try Data("dirty".utf8).write(to: config.storeURL.appendingPathComponent("base.gpg"))
        try await git(["stash", "--quiet"])
        await #expect(throws: ScrubError.elsewhere(["a stash"])) { try await sync.planScrub(try await deleted("b")) }
        let stashes = try await git(["stash", "list"])
        #expect(!stashes.isEmpty)
        try await git(["stash", "drop", "--quiet"])
        try await git(["push", "--quiet"])

        // 6. Another branch, tag or remote branch holding the entry: refuse, naming it.
        try await git(["branch", "backup"])
        await #expect(throws: ScrubError.elsewhere(["branch backup"])) { try await sync.planScrub(try await deleted("b")) }
        try await git(["branch", "-D", "backup"])
        try await git(["tag", "v1"])
        await #expect(throws: ScrubError.elsewhere(["tag v1"])) { try await sync.planScrub(try await deleted("b")) }
        try await git(["tag", "-d", "v1"])
        try await git(["push", "--quiet", "origin", "HEAD:refs/heads/old"])
        try await git(["fetch", "--quiet"])
        await #expect(throws: ScrubError.elsewhere(["remote branch origin/old"])) { try await sync.planScrub(try await deleted("b")) }
        try await git(["push", "--quiet", "origin", ":refs/heads/old"])
        try await git(["fetch", "--quiet", "--prune"])

        // 3. Someone pushed since the last fetch: the plan fetches and sees it.
        try await git(["clone", "--quiet", remote.path, other.path], in: sandbox.root)
        func pushElsewhere(_ name: String) async throws {
            try await git(["pull", "--quiet", "--ff-only"], in: other)
            try Data(name.utf8).write(to: other.appendingPathComponent(name + ".gpg"))
            try await git(["add", "."], in: other)
            try await git(["-c", "user.name=O", "-c", "user.email=o@pass-macos.invalid", "-c", "commit.gpgsign=false",
                           "commit", "--quiet", "-m", name], in: other)
            try await git(["push", "--quiet"], in: other)
        }
        try await pushElsewhere("theirs-1")
        await #expect(throws: ScrubError.behindUpstream(1)) { try await sync.planScrub(try await deleted("b")) }
        try await git(["merge", "--quiet", "--ff-only", "@{upstream}"])
        // ...and between the plan and the rewrite: nothing is rewritten.
        let plan = try await sync.planScrub(try await deleted("b"))
        try await pushElsewhere("theirs-2")
        let headBefore = try await git(["rev-parse", "HEAD"])
        await #expect(throws: ScrubError.storeChanged) { try await sync.scrub(plan) }
        #expect(try await git(["rev-parse", "HEAD"]) == headBefore)
        try await git(["merge", "--quiet", "--ff-only", "@{upstream}"])

        // 7, 8. A successful scrub rewrites only the current branch: the old branch and tag keep their
        // IDs, origin/HEAD doesn't count as another place, and fetching still works afterwards.
        let fresh = try await sync.planScrub(try await deleted("b"))
        let result = try await sync.scrub(fresh)
        try await sync.forcePush(try #require(result.forcePush))
        let v0After = try await git(["rev-parse", "v0"]), untouchedAfter = try await git(["rev-parse", "untouched"])
        #expect(v0After == v0)
        #expect(untouchedAfter == untouched)
        let bHistory = try await git(["log", "--all", "--format=%H", "--", "b.gpg"])
        let aHistory = try await git(["log", "--all", "--format=%H", "--", "a.gpg"])
        #expect(bHistory.isEmpty)
        #expect(!aHistory.isEmpty, "a's history is a different entry's")
        try await sync.fetch()
        let status = try await git(["status", "--porcelain", "--branch"])
        #expect(!status.contains("["), "in step with the remote after fetching")
    }

    @Test func namesStartingWithADashWork() async throws {
        let sandbox = try await TestSandbox.make()
        defer { sandbox.tearDown() }
        let config = sandbox.config
        try await sandbox.pass(["git", "init"])
        for (key, value) in [("user.name", "Tester"), ("user.email", "tester@pass-macos.invalid"), ("commit.gpgsign", "false")] {
            try await sandbox.pass(["git", "config", key, value])
        }
        let editor = StoreEditor(configuration: config) { _ in Issue.record("tried to use the real Trash") }
        func exists(_ path: String) -> Bool {
            FileManager.default.fileExists(atPath: config.storeURL.appendingPathComponent(path).path)
        }
        func node(_ path: String, folder: Bool = false) -> StoreNode {
            StoreNode(kind: folder ? .folder : .entry, name: (path as NSString).lastPathComponent, path: path, children: folder ? [] : nil, entryCount: 1)
        }
        try await editor.insert("-archive/-f", text: "secret\n", replacing: false)
        #expect(exists("-archive/-f.gpg"))
        try await editor.insert("-archive/-f", text: "secret-2\n", replacing: true)
        try await editor.move(node("-archive/-f"), to: "-archive/-old")
        try await editor.copy(node("-archive/-old"), to: "-archive/-r")
        try await editor.move(node("-archive", folder: true), to: "-Archive") // case only, through a temporary name
        #expect(exists("-Archive/-old.gpg") && exists("-Archive/-r.gpg") && !exists("-archive/-f.gpg"))
        try await editor.delete(node("-Archive/-r"))
        try await editor.delete(node("-Archive", folder: true))
        #expect(!exists("-Archive"))
    }

    @Test func permanentDeletionRefusesReusedNames() async throws {
        let sandbox = try await TestSandbox.make()
        defer { sandbox.tearDown() }
        let config = sandbox.config
        try await sandbox.pass(["git", "init"])
        for (key, value) in [("user.name", "Tester"), ("user.email", "tester@pass-macos.invalid"), ("commit.gpgsign", "false")] {
            try await sandbox.pass(["git", "config", key, value])
        }
        let editor = StoreEditor(configuration: config) { _ in Issue.record("tried to use the real Trash") }
        func node(_ path: String) -> StoreNode {
            StoreNode(kind: .entry, name: (path as NSString).lastPathComponent, path: path, children: nil, entryCount: 1)
        }
        // pass mv old new, then an unrelated entry named old comes and goes.
        try await sandbox.insert("old", "mine\n")
        try await editor.move(node("old"), to: "new")
        try await sandbox.insert("old", "someone else's\n")
        try await editor.delete(node("old"))
        try await editor.delete(node("new"))
        let sync = GitSync(configuration: config)
        let new = try #require(await DeletedEntries.list(configuration: config).first { $0.path == "new" })
        await #expect(throws: ScrubError.nameReused(["old"])) { try await sync.planScrub(new) }
        #expect(await DeletedEntries.list(configuration: config).contains { $0.path == "old" })
    }

    @Test func permanentDeletionInsideALargerRepository() async throws {
        let sandbox = try await TestSandbox.make()
        defer { sandbox.tearDown() }
        let config = sandbox.config
        let git = config.tools.git!
        @discardableResult
        func run(_ args: [String]) async throws -> String {
            let result = try await ProcessRunner.run(git, arguments: ["-C", sandbox.root.path] + args, environment: config.processEnvironment())
            return result.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // The repository is the sandbox folder; the store is its subfolder "s".
        try await run(["init", "--quiet"])
        for (key, value) in [("user.name", "Tester"), ("user.email", "tester@pass-macos.invalid"), ("commit.gpgsign", "false")] {
            try await run(["config", key, value])
        }
        try "g/\n".write(to: sandbox.root.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)
        try await run(["add", ".gitignore"])
        try await run(["commit", "--quiet", "-m", "Ignore the keyring"])
        // pass doesn't commit in this layout (the store has no .git of its own), so commit by hand.
        // Never the real Trash: this editor only writes.
        let editor = StoreEditor(configuration: config) { _ in Issue.record("tried to use the Trash") }
        try await editor.insert("web/keep", text: "keep\n", replacing: false)
        try await editor.insert("web/gone", text: "gone\n", replacing: false)
        try await run(["add", "s"])
        try await run(["commit", "--quiet", "-m", "Add entries"])
        try await run(["rm", "--quiet", "s/web/gone.gpg"])
        try await run(["commit", "--quiet", "-m", "Remove gone"])
        let gone = try #require(await DeletedEntries.list(configuration: config).first { $0.path == "web/gone" })

        let sync = GitSync(configuration: config)
        let plan = try await sync.planScrub(gone)
        #expect(plan.paths == ["s/web/gone.gpg"])
        #expect(plan.commitsToRewrite == 2)
        _ = try await sync.scrub(plan)
        #expect(try await run(["log", "--all", "--format=%H", "--", "s/web/gone.gpg"]).isEmpty)
        #expect(!(try await run(["log", "--format=%H", "--", "s/web/keep.gpg"])).isEmpty)
    }

    @Test func syncsPullThenPush() async throws {
        let sandbox = try await TestSandbox.make()
        defer { sandbox.tearDown() }
        let config = sandbox.config
        func git(_ args: [String], in dir: URL) async throws -> String {
            let result = try await ProcessRunner.run(config.tools.git!, arguments: ["-C", dir.path] + args,
                                                     environment: config.processEnvironment())
            return result.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        try await sandbox.pass(["git", "init"])
        for (key, value) in [("user.name", "Tester"), ("user.email", "tester@pass-macos.invalid"), ("commit.gpgsign", "false")] {
            try await sandbox.pass(["git", "config", key, value])
        }
        let remote = sandbox.root.appendingPathComponent("remote.git")
        let other = sandbox.root.appendingPathComponent("other")
        _ = try await git(["init", "--quiet", "--bare", remote.path], in: sandbox.root)
        try await sandbox.insert("one", "1\n")
        try await sandbox.pass(["git", "remote", "add", "origin", remote.path])
        try await sandbox.pass(["git", "push", "--quiet", "-u", "origin", "HEAD"])
        _ = try await git(["clone", "--quiet", remote.path, other.path], in: sandbox.root)
        func commitElsewhere(_ name: String) async throws {
            _ = try await git(["pull", "--quiet", "--ff-only"], in: other)
            try Data(name.utf8).write(to: other.appendingPathComponent(name + ".gpg"))
            _ = try await git(["add", "."], in: other)
            _ = try await git(["-c", "user.name=Other", "-c", "user.email=o@pass-macos.invalid", "-c", "commit.gpgsign=false",
                               "commit", "--quiet", "-m", name], in: other)
            _ = try await git(["push", "--quiet"], in: other)
        }
        let sync = GitSync(configuration: config)

        #expect(try await sync.sync() == .init(pulled: 0, pushed: 0)) // nothing to do
        let none = try #require(await GitInfo.pendingChanges(configuration: config))
        #expect(none.upstream == "origin/main" || none.upstream == "origin/master")
        #expect(none.incoming.isEmpty && none.outgoing.isEmpty && none.incomingCount == 0)
        try await commitElsewhere("two")
        #expect(try await sync.sync() == .init(pulled: 1, pushed: 0))
        #expect(FileManager.default.fileExists(atPath: config.storeURL.appendingPathComponent("two.gpg").path))
        try await sandbox.insert("three", "3\n")
        #expect(try await sync.sync() == .init(pulled: 0, pushed: 1))
        #expect(try await git(["rev-parse", "HEAD"], in: config.storeURL) == (try await git(["rev-parse", "HEAD"], in: remote)))

        // Both sides changed: stops before pushing anything, and never merges.
        try await commitElsewhere("four")
        try await sandbox.insert("five", "5\n")
        let remoteBefore = try await git(["rev-parse", "HEAD"], in: remote)
        #expect(try await git(["rev-parse", "HEAD"], in: other) == remoteBefore) // the other push went through
        // Incoming and outgoing list both sides, by entry name (as of that fetch).
        _ = try await git(["fetch", "--quiet"], in: config.storeURL)
        let both = try #require(await GitInfo.pendingChanges(configuration: config))
        #expect(both.incomingCount == 1 && both.outgoingCount == 1)
        #expect(both.incoming.first?.subject == "four" && both.incoming.first?.author == "Other")
        #expect(both.incoming.first?.files == [.init(kind: .added, path: "four", oldPath: nil, isEntry: true)])
        #expect(both.outgoing.first?.files.map(\.path) == ["five"])
        await #expect(throws: GitSyncError.diverged) { try await sync.sync() }
        #expect(try await git(["rev-parse", "HEAD"], in: remote) == remoteBefore)
        #expect(!FileManager.default.fileExists(atPath: config.storeURL.appendingPathComponent("four.gpg").path))
    }

    /// An earlier version is written back with pass insert and committed; the replaced one stays in history.
    @Test func restoresAnEarlierVersion() async throws {
        let sandbox = try await TestSandbox.make()
        defer { sandbox.tearDown() }
        try await sandbox.pass(["git", "init"])
        for (key, value) in [("user.name", "Tester"), ("user.email", "tester@pass-macos.invalid"), ("commit.gpgsign", "false")] {
            try await sandbox.pass(["git", "config", key, value])
        }
        try await sandbox.insert("web/site", "first\r\nuser: a\r\n")
        try await sandbox.insert("web/site", "second\nuser: b\n")
        let config = sandbox.config
        let versions = await EntryHistory.versions(forEntry: "web/site", configuration: config)
        let oldest = try #require(versions.last)
        let editor = StoreEditor(configuration: config, trash: { _ in Issue.record("tried to use the real Trash") })

        let data = try await editor.restore(oldest, over: "web/site")
        #expect(String(decoding: data, as: UTF8.self) == "first\r\nuser: a\r\n")
        let now = try await GPGDecryptor(configuration: config).decrypt(entry: "web/site")
        #expect(now == data) // byte for byte, \r\n included
        let after = await EntryHistory.versions(forEntry: "web/site", configuration: config)
        #expect(after.count == versions.count + 1) // committed; "second" is still in history
        #expect((await GitInfo.status(configuration: config))?.changes == 0)

        // Only over an entry that exists.
        await #expect(throws: PassError.self) { try await editor.restore(oldest, over: "web/missing") }
    }

    /// A new store from the app: pass init for a key from the keyring, then pass git init.
    @Test func createsAStore() async throws {
        let sandbox = try await TestSandbox.make()
        defer { sandbox.tearDown() }
        let keys = await StoreSetup.secretKeys(configuration: sandbox.config)
        #expect(keys.map(\.name) == ["Pass for macOS Test <test@pass-macos.invalid>"])
        let key = try #require(keys.first)

        let url = sandbox.root.appendingPathComponent("new", isDirectory: true)
        let outcome = try await StoreSetup.create(at: url, keys: [key.fingerprint], git: true, configuration: sandbox.config)
        let gpgID = try String(contentsOf: url.appendingPathComponent(".gpg-id"), encoding: .utf8)
        #expect(gpgID.trimmingCharacters(in: .whitespacesAndNewlines) == key.fingerprint)
        #expect(FileManager.default.fileExists(atPath: url.appendingPathComponent(".git").path))
        var config = sandbox.config
        config.storeURL = url
        if outcome.warnings.isEmpty { // git knows who you are: the first commit was made
            let status = await GitInfo.status(configuration: config)
            #expect(status?.lastCommitDate != nil && status?.changes == 0)
        }

        // The store works: write and read an entry.
        let editor = StoreEditor(configuration: config, trash: { _ in Issue.record("tried to use the real Trash") })
        try await editor.insert("web/site", text: "pw\n", replacing: false)
        let data = try await GPGDecryptor(configuration: config).decrypt(entry: "web/site")
        #expect(String(decoding: data, as: UTF8.self) == "pw\n")

        // Never over something that's there.
        await #expect(throws: StoreSetup.SetupError.self) {
            try await StoreSetup.create(at: url, keys: [key.fingerprint], git: false, configuration: sandbox.config)
        }
        await #expect(throws: StoreSetup.SetupError.noKeysChosen) {
            try await StoreSetup.create(at: sandbox.root.appendingPathComponent("other"), keys: ["--help"], git: false,
                                        configuration: sandbox.config)
        }
    }

    /// Cloning: the entries arrive and decrypt; a failed clone leaves nothing behind.
    @Test func clonesAStore() async throws {
        let sandbox = try await TestSandbox.make()
        defer { sandbox.tearDown() }
        try await sandbox.pass(["git", "init"])
        for (key, value) in [("user.name", "Tester"), ("user.email", "tester@pass-macos.invalid"), ("commit.gpgsign", "false")] {
            try await sandbox.pass(["git", "config", key, value])
        }
        try await sandbox.insert("web/site", "cloned\n")

        let url = sandbox.root.appendingPathComponent("clone", isDirectory: true)
        let outcome = try await StoreSetup.clone(sandbox.config.storeURL.path, to: url, configuration: sandbox.config)
        #expect(outcome.warnings.isEmpty)
        var config = sandbox.config
        config.storeURL = url
        let data = try await GPGDecryptor(configuration: config).decrypt(entry: "web/site")
        #expect(String(decoding: data, as: UTF8.self) == "cloned\n")
        #expect((await GitInfo.status(configuration: config))?.ahead == 0) // tracks the remote

        await #expect(throws: StoreSetup.SetupError.self) {
            try await StoreSetup.clone(sandbox.config.storeURL.path, to: url, configuration: sandbox.config)
        }
        let missing = sandbox.root.appendingPathComponent("missing", isDirectory: true)
        await #expect(throws: (any Error).self) {
            try await StoreSetup.clone(sandbox.root.appendingPathComponent("no-such-repo").path, to: missing,
                                       configuration: sandbox.config)
        }
        #expect(!FileManager.default.fileExists(atPath: missing.path))
    }

    /// A key made from the app: gpg asks pinentry for the passphrase (a stand-in here), never the app.
    /// The key can then encrypt a new store. Cancelling the prompt and duplicate user IDs are refused.
    @Test func createsAKeyThroughPinentry() async throws {
        let sandbox = try await TestSandbox.make()
        defer { sandbox.tearDown() }
        let config = sandbox.config
        try await sandbox.usePinentry(answering: true)
        let key = try await StoreSetup.generateKey(name: "New Person", email: "new@pass-macos.invalid", expiry: .oneYear,
                                                   configuration: config)
        #expect(key.userID == "New Person <new@pass-macos.invalid>")
        #expect(key.revocationCertificate?.lastPathComponent == key.fingerprint + ".rev")
        let keys = await StoreSetup.secretKeys(configuration: config)
        #expect(keys.contains { $0.fingerprint == key.fingerprint && $0.name == key.userID })

        // It's protected by the passphrase pinentry gave, and it expires.
        let listing = try await sandbox.gpg(["--list-secret-keys", "--with-colons", key.fingerprint]).stdoutText
        let sec = try #require(listing.split(separator: "\n").first { $0.hasPrefix("sec:") }?.split(separator: ":", omittingEmptySubsequences: false))
        #expect(!sec[6].isEmpty) // expiry date
        let unprotected = try await ProcessRunner.run(config.tools.gpg!, arguments: ["--batch", "--pinentry-mode", "loopback",
            "--passphrase", "", "--armor", "--export-secret-keys", key.fingerprint], environment: config.processEnvironment())
        #expect(unprotected.status != 0 || unprotected.stdout.isEmpty)

        let url = sandbox.root.appendingPathComponent("new", isDirectory: true)
        _ = try await StoreSetup.create(at: url, keys: [key.fingerprint], git: false, configuration: config)
        #expect(try String(contentsOf: url.appendingPathComponent(".gpg-id"), encoding: .utf8).contains(key.fingerprint))

        await #expect(throws: StoreSetup.SetupError.keyExists(key.userID)) {
            try await StoreSetup.generateKey(name: "New Person", email: "new@pass-macos.invalid", expiry: .never, configuration: config)
        }
        try await sandbox.usePinentry(answering: false)
        await #expect(throws: StoreSetup.SetupError.keyCreationCancelled) {
            try await StoreSetup.generateKey(name: "Other", email: "other@pass-macos.invalid", expiry: .never, configuration: config)
        }
    }

    /// A teammate's key from another keyring: previewed without importing, then imported (not
    /// trusted). Secret keys are refused; a Web Key Directory answer is checked for the address.
    @Test func importsAPublicKey() async throws {
        let sandbox = try await TestSandbox.make()
        defer { sandbox.tearDown() }
        let other = try await TestSandbox.make()
        defer { other.tearDown() }
        try await other.gpg(["--batch", "--pinentry-mode", "loopback", "--passphrase", "",
                             "--quick-gen-key", "Teammate <mate@pass-macos.invalid>", "default", "default", "never"])
        let exported = try await other.gpg(["--armor", "--export", "mate@pass-macos.invalid"]).stdout
        let config = sandbox.config

        let preview = try await KeyImport.preview(exported, configuration: config)
        #expect(preview.keys.map(\.name) == ["Teammate <mate@pass-macos.invalid>"])
        let fingerprint = try #require(preview.keys.first?.fingerprint)
        #expect(!(await Recipients.publicKeys(configuration: config)).contains { $0.fingerprint == fingerprint }) // not yet

        #expect(try await KeyImport.importKeys(preview, configuration: config) == [fingerprint])
        let imported = try #require(await Recipients.publicKeys(configuration: config).first { $0.fingerprint == fingerprint })
        #expect(!imported.isYours && !imported.isTrusted && imported.isUsable)

        let secret = try await other.gpg(["--batch", "--pinentry-mode", "loopback", "--passphrase", "", "--armor",
                                          "--export-secret-keys", "mate@pass-macos.invalid"]).stdout
        await #expect(throws: KeyImport.ImportError.secretKey) { try await KeyImport.preview(secret, configuration: config) }
        await #expect(throws: KeyImport.ImportError.noKeys) { try await KeyImport.preview(Data("<html>hi</html>".utf8), configuration: config) }

        // The advanced host doesn't exist; the direct one serves the key.
        let urls = try KeyImport.wkdURLs(for: "mate@pass-macos.invalid")
        let found = try await KeyImport.lookup(email: "mate@pass-macos.invalid", configuration: config) { url in
            guard url == urls[1] else { throw URLError(.cannotFindHost) }
            return (exported, 200)
        }
        #expect(found.keys.map(\.fingerprint) == [fingerprint])
        // A key served for someone else is not taken; a web page answering every path is skipped.
        await #expect(throws: KeyImport.ImportError.notFound("other@pass-macos.invalid")) {
            try await KeyImport.lookup(email: "other@pass-macos.invalid", configuration: config) { url in
                url.host == "openpgpkey.pass-macos.invalid" ? (Data("<html></html>".utf8), 200) : (exported, 200)
            }
        }
        await #expect(throws: KeyImport.ImportError.self) {
            try await KeyImport.lookup(email: "mate@pass-macos.invalid", configuration: config) { _ in throw URLError(.notConnectedToInternet) }
        }
    }

    /// Entries whose recipients differ from their .gpg-id are found without decrypting, and
    /// re-encrypting the folder for its own .gpg-id fixes them.
    @Test func findsEntriesEncryptedForOtherKeys() async throws {
        let sandbox = try await TestSandbox.make()
        defer { sandbox.tearDown() }
        try await sandbox.gpg(["--batch", "--pinentry-mode", "loopback", "--passphrase", "",
                               "--quick-gen-key", "Teammate <mate@pass-macos.invalid>", "default", "default", "never"])
        let config = sandbox.config
        let keys = await Recipients.publicKeys(configuration: config)
        let me = try #require(keys.first { $0.name.contains("Test") })
        let mate = try #require(keys.first { $0.name.contains("Teammate") })
        let editor = StoreEditor(configuration: config, trash: { _ in Issue.record("tried to use the real Trash") })
        try await sandbox.insert("a", "one\n")
        try await sandbox.insert("team/x", "two\n")
        try await editor.setRecipients([me.fingerprint, mate.fingerprint], forFolder: "team")
        let all = { try StoreScanner.scan(config.storeURL).entries.map(\.path) }
        #expect(try await RecipientCheck.run(entries: all(), configuration: config) == [])

        // Copied in by hand, encrypted for both; and the team folder's .gpg-id edited by hand.
        let copied = try await ProcessRunner.run(config.tools.gpg!, arguments: [
            "--batch", "--trust-model", "always", "--encrypt", "-r", me.fingerprint, "-r", mate.fingerprint,
            "-o", config.storeURL.appendingPathComponent("copied.gpg").path], environment: config.processEnvironment(), input: Data("c\n".utf8))
        #expect(copied.status == 0)
        try (me.fingerprint + "\n").write(to: config.storeURL.appendingPathComponent("team/.gpg-id"), atomically: true, encoding: .utf8)

        let found = try await RecipientCheck.run(entries: all(), configuration: config).sorted { $0.entry < $1.entry }
        #expect(found.map(\.entry) == ["copied", "team/x"])
        #expect(found.map(\.keyFolder) == ["", "team"])
        #expect(found.allSatisfy { $0.extra == [mate.name] && $0.missing.isEmpty && $0.readableByYou })

        try await editor.setRecipients([me.fingerprint], forFolder: "team")
        #expect(try await RecipientCheck.run(entries: all(), configuration: config).map(\.entry) == ["copied"])
    }

    /// Replacing your key with a new one: every .gpg-id naming it changes, and each folder's
    /// entries end up encrypted for the new key only.
    @Test func replacesAKeyAcrossTheStore() async throws {
        let sandbox = try await TestSandbox.make()
        defer { sandbox.tearDown() }
        try await sandbox.gpg(["--batch", "--pinentry-mode", "loopback", "--passphrase", "",
                               "--quick-gen-key", "New Me <new@pass-macos.invalid>", "default", "default", "never"])
        let config = sandbox.config
        let editor = StoreEditor(configuration: config, trash: { _ in Issue.record("tried to use the real Trash") })
        var keys = await Recipients.publicKeys(configuration: config)
        let old = try #require(keys.first { $0.name.contains("Test") })
        let new = try #require(keys.first { $0.name.contains("New Me") })
        try await sandbox.insert("a", "one\n")
        try await sandbox.insert("work/b", "two\n")
        try await editor.setRecipients(["test@pass-macos.invalid"], forFolder: "work") // by email

        keys = await Recipients.publicKeys(configuration: config)
        #expect(KeyRotation.keysInUse(storeRoot: config.storeURL, keys: keys) == [old])
        let plan = KeyRotation.plan(replacing: old, with: new, keys: keys, storeRoot: config.storeURL)
        #expect(plan.map(\.folder) == ["work", ""])
        for change in plan { try await editor.setRecipients(change.recipients, forFolder: change.folder) }

        for folder in ["", "work"] {
            #expect(StorePaths.recipients(forFolder: folder, in: config.storeURL)?.recipients == [new.fingerprint])
        }
        let files = ["a", "work/b"].map { config.storeURL.appendingPathComponent($0 + ".gpg") }
        let ids = try await RecipientCheck.keyIDs(of: files, configuration: config)
        let newIDs = Set(([new.fingerprint] + new.subkeyFingerprints).map { String($0.suffix(16)) })
        #expect(ids.allSatisfy { ($0 ?? []).allSatisfy(newIDs.contains) && !($0 ?? []).isEmpty })
        #expect(try await RecipientCheck.run(entries: ["a", "work/b"], configuration: config) == [])
        #expect(KeyRotation.plan(replacing: old, with: new, keys: keys, storeRoot: config.storeURL).isEmpty)
    }

    /// A key that expired years ago (made with gpg's faked clock) and one whose encryption subkey
    /// expires in 10 days: both are reported, and saving for the expired one fails with a clear error.
    @Test func warnsAboutExpiringKeys() async throws {
        let sandbox = try await TestSandbox.make()
        defer { sandbox.tearDown() }
        let config = sandbox.config
        #expect(await KeyExpiryCheck.check(configuration: config).isEmpty) // the sandbox key never expires

        try await sandbox.gpg(["--batch", "--pinentry-mode", "loopback", "--passphrase", "", "--faked-system-time", "20200101T000000",
                               "--quick-gen-key", "Old Key <old@pass-macos.invalid>", "default", "default", "1y"])
        try await sandbox.gpg(["--batch", "--pinentry-mode", "loopback", "--passphrase", "",
                               "--quick-gen-key", "Soon <soon@pass-macos.invalid>", "ed25519", "cert", "never"])
        let soon = try #require(await Recipients.publicKeys(configuration: config).first { $0.name.hasPrefix("Soon") })
        try await sandbox.gpg(["--batch", "--pinentry-mode", "loopback", "--passphrase", "",
                               "--quick-add-key", soon.fingerprint, "cv25519", "encr", "10d"])
        #expect(await KeyExpiryCheck.check(configuration: config).isEmpty) // not used by the store yet

        // By fingerprint: with an email line, gpg itself would look an expired key up on the network.
        // (Recipients.publicKeys drops an expired key's user ids, so ask gpg for it by address.)
        let oldListing = try await sandbox.gpg(["--with-colons", "--list-keys", "old@pass-macos.invalid"]).stdoutText
        let old = try #require(KeyExpiryCheck.parse(oldListing).first?.primary)
        for folder in ["old", "soon"] {
            try FileManager.default.createDirectory(at: config.storeURL.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        try (old.fingerprint + "\n").write(to: config.storeURL.appendingPathComponent("old/.gpg-id"), atomically: true, encoding: .utf8)
        try (soon.fingerprint + "\n").write(to: config.storeURL.appendingPathComponent("soon/.gpg-id"), atomically: true, encoding: .utf8)

        let warnings = await KeyExpiryCheck.check(configuration: config)
        #expect(warnings.map(\.name) == ["Old Key <old@pass-macos.invalid>", "Soon <soon@pass-macos.invalid>"])
        #expect(warnings.map(\.part) == [.key, .encryptionSubkey])
        #expect(warnings.map(\.isYours) == [true, true])
        #expect(warnings.first?.isExpired() == true)
        #expect((9...10).contains(warnings.last?.daysLeft() ?? -1))
        let checks = await Diagnostics.run(configuration: config).filter { $0.id.hasPrefix("key-expiry") }
        #expect(checks.count == 2 && checks.allSatisfy { $0.status == .warning && $0.fixCommand != nil })

        let editor = StoreEditor(configuration: config, trash: { _ in Issue.record("tried to use the real Trash") })
        do {
            try await editor.insert("old/site", text: "pw\n", replacing: false)
            Issue.record("saved for an expired key")
        } catch let error as PassError {
            guard case .cannotEncrypt(let recipient, _) = error else { Issue.record("unexpected \(error)"); return }
            #expect(recipient == old.fingerprint)
        }
    }

    /// pass init -p: a folder gets its own keys, every entry in it is re-encrypted for them and
    /// committed; an empty list hands the folder back to its parent's keys.
    @Test func changesWhoCanReadAFolder() async throws {
        let sandbox = try await TestSandbox.make()
        defer { sandbox.tearDown() }
        try await sandbox.pass(["git", "init"])
        for (key, value) in [("user.name", "Tester"), ("user.email", "tester@pass-macos.invalid"), ("commit.gpgsign", "false")] {
            try await sandbox.pass(["git", "config", key, value])
        }
        try await sandbox.gpg(["--batch", "--pinentry-mode", "loopback", "--passphrase", "",
                               "--quick-gen-key", "Teammate <mate@pass-macos.invalid>", "default", "default", "never"])
        try await sandbox.insert("team/vpn", "shared\n")
        try await sandbox.insert("team/sub/own", "own\n")
        try await sandbox.insert("mine", "solo\n")
        let config = sandbox.config
        let keys = await Recipients.publicKeys(configuration: config)
        #expect(keys.count == 2 && keys.allSatisfy { $0.isYours && $0.isTrusted && $0.isUsable })
        let me = try #require(keys.first { $0.name.contains("Test") })
        let mate = try #require(keys.first { $0.name.contains("Teammate") })
        #expect(Recipients.key(for: "mate@pass-macos.invalid", in: keys) == mate)
        #expect(Recipients.key(for: "0x" + me.shortID.lowercased(), in: keys) == me)

        func packets(_ entry: String) async throws -> Int {
            let file = try StorePaths.fileURL(forEntry: entry, in: config.storeURL)
            let result = try await sandbox.gpg(["--batch", "--list-packets", file.path])
            return result.stdoutText.components(separatedBy: ":pubkey enc packet:").count - 1
        }
        // team/sub keeps its own keys, so it isn't touched.
        let editor = StoreEditor(configuration: config, trash: { _ in Issue.record("tried to use the real Trash") })
        try await editor.setRecipients([me.fingerprint], forFolder: "team/sub")
        #expect(Recipients.entryFiles(inFolder: "team", storeRoot: config.storeURL).map(\.lastPathComponent) == ["vpn.gpg"])

        try await editor.setRecipients([me.fingerprint, mate.fingerprint], forFolder: "team")
        #expect(StorePaths.recipients(forFolder: "team", in: config.storeURL)?.recipients == [me.fingerprint, mate.fingerprint])
        #expect(try await packets("team/vpn") == 2)
        #expect(try await packets("team/sub/own") == 1)
        #expect(try await packets("mine") == 1)
        let data = try await GPGDecryptor(configuration: config).decrypt(entry: "team/vpn")
        #expect(String(decoding: data, as: UTF8.self) == "shared\n")
        #expect((await GitInfo.status(configuration: config))?.changes == 0) // committed

        try await editor.setRecipients([], forFolder: "team")
        #expect(StorePaths.recipients(forFolder: "team", in: config.storeURL)?.folderPath == "")
        #expect(try await packets("team/vpn") == 1)

        await #expect(throws: StoreEditError.self) { try await editor.setRecipients([], forFolder: "") }
        await #expect(throws: StoreEditError.self) { try await editor.setRecipients(["--yes"], forFolder: "team") }
        await #expect(throws: (any Error).self) { try await editor.setRecipients([me.fingerprint], forFolder: "../x") }
    }

    @Test func deletesToTrashWithoutGit() async throws {
        let sandbox = try await TestSandbox.make()
        defer { sandbox.tearDown() }
        // A stand-in Trash inside the sandbox: the real one is never touched.
        let bin = sandbox.root.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let editor = StoreEditor(configuration: sandbox.config) {
            try FileManager.default.moveItem(at: $0, to: bin.appendingPathComponent($0.lastPathComponent))
        }
        #expect(editor.deleteMethod == .trash)
        _ = try editor.createFolder(named: "Scratch", in: "")
        let scratch = try #require(try StoreScanner.scan(sandbox.config.storeURL).index()["Scratch/"])
        try await editor.delete(scratch)
        #expect(!FileManager.default.fileExists(atPath: sandbox.config.storeURL.appendingPathComponent("Scratch").path))
        #expect(FileManager.default.fileExists(atPath: bin.appendingPathComponent("Scratch").path))
    }

    @Test func missingEntry() async throws {
        let sandbox = try await TestSandbox.make()
        defer { sandbox.tearDown() }
        await #expect(throws: PassError.entryNotFound("nope")) {
            try await PassCLIDecryptor(configuration: sandbox.config).decrypt(entry: "nope")
        }
    }

    @Test func diagnosticsSeeTestKeyAndStore() async throws {
        let sandbox = try await TestSandbox.make()
        defer { sandbox.tearDown() }
        let checks = await Diagnostics.run(configuration: sandbox.config)
        #expect(checks.first { $0.id == "keys" }?.status == .ok)
        #expect(checks.first { $0.id == "store" }?.status == .ok)
        #expect(checks.first { $0.id == "gpg" }?.status == .ok)
        #expect(checks.first { $0.id == "pass" }?.status == .ok)
    }
}

struct TestSandbox {
    let root: URL
    let config: PassConfiguration

    /// Creates a GNUPGHOME with an unprotected test key and a store initialised for it.
    static func make() async throws -> TestSandbox {
        // gpg-agent's socket path must stay short (~104 bytes), so use /tmp rather than $TMPDIR.
        var template = Array("/tmp/mpt.XXXXXX".utf8CString)
        guard let dir = mkdtemp(&template) else { throw CocoaError(.fileWriteUnknown) }
        let root = URL(fileURLWithPath: String(cString: dir), isDirectory: true)
        let home = root.appendingPathComponent("g", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        let config = PassConfiguration(storeURL: root.appendingPathComponent("s", isDirectory: true),
                                       tools: ToolLocator.locate(), gnupgHome: home)
        let sandbox = TestSandbox(root: root, config: config)

        try await sandbox.gpg(["--batch", "--pinentry-mode", "loopback", "--passphrase", "",
                               "--quick-gen-key", "Pass for macOS Test <test@pass-macos.invalid>", "default", "default", "never"])
        let listing = try await sandbox.gpg(["--list-secret-keys", "--with-colons"])
        let fingerprint = try #require(listing.stdoutText.split(separator: "\n")
            .first { $0.hasPrefix("fpr:") }?.split(separator: ":", omittingEmptySubsequences: false)[9])
        try await sandbox.pass(["init", String(fingerprint)])
        return sandbox
    }

    /// Points the sandbox's gpg-agent at a stand-in pinentry that gives a passphrase, or cancels.
    func usePinentry(answering: Bool) async throws {
        let script = root.appendingPathComponent(answering ? "pinentry-ok" : "pinentry-cancel")
        let reply = answering ? "echo 'D sandbox-passphrase'; echo OK" : "echo 'ERR 83886179 Operation cancelled'"
        try """
            #!/bin/sh
            echo "OK ready"
            while read -r line; do
              case "$line" in
                GETPIN*|CONFIRM*) \(reply);;
                BYE*) echo OK; exit 0;;
                *) echo OK;;
              esac
            done
            """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        try "pinentry-program \(script.path)\n".write(to: config.effectiveGnupgHome.appendingPathComponent("gpg-agent.conf"),
                                                     atomically: true, encoding: .utf8)
        let reload = try await ProcessRunner.run(config.tools.gpgconf!, arguments: ["--reload", "gpg-agent"],
                                                 environment: config.processEnvironment())
        if reload.status != 0 { Issue.record("gpgconf --reload: \(reload.stderrText)") }
    }

    func insert(_ path: String, _ content: String) async throws {
        try await pass(["insert", "--multiline", "--force", path], input: Data(content.utf8))
    }

    @discardableResult
    func gpg(_ args: [String]) async throws -> ProcessResult {
        try await check(ProcessRunner.run(config.tools.gpg!, arguments: args, environment: config.processEnvironment()))
    }

    @discardableResult
    func pass(_ args: [String], input: Data? = nil) async throws -> ProcessResult {
        try await check(ProcessRunner.run(config.tools.pass!, arguments: args, environment: config.processEnvironment(), input: input))
    }

    private func check(_ result: ProcessResult) throws -> ProcessResult {
        if result.status != 0 { Issue.record("command failed: \(result.stderrText)") }
        return result
    }

    func tearDown() {
        if let gpgconf = config.tools.gpgconf {
            let kill = Process()
            kill.executableURL = gpgconf
            kill.arguments = ["--kill", "gpg-agent"]
            kill.environment = config.processEnvironment()
            try? kill.run()
            kill.waitUntilExit()
        }
        try? FileManager.default.removeItem(at: root)
    }
}
