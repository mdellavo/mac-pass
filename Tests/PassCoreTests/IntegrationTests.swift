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
        let editor = StoreEditor(configuration: config)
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
