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
