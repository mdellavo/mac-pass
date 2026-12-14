import Foundation
import Testing
@testable import PassCore

@Suite struct TOTPTests {
    // RFC 6238 appendix B test vectors (8 digits).
    static let sha1Secret = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ" // "12345678901234567890"

    @Test(arguments: [(59, "94287082"), (1111111109, "07081804"), (1234567890, "89005924"), (2000000000, "69279037")])
    func rfc6238SHA1(time: Int, expected: String) throws {
        let totp = try TOTP("otpauth://totp/Test:me?secret=\(Self.sha1Secret)&digits=8")
        #expect(totp.code(at: Date(timeIntervalSince1970: TimeInterval(time))) == expected)
    }

    @Test func rfc6238SHA256AndSHA512() {
        let at = Date(timeIntervalSince1970: 59)
        let sha256 = TOTP(secret: Data("12345678901234567890123456789012".utf8), algorithm: .sha256, digits: 8)
        let sha512 = TOTP(secret: Data("1234567890123456789012345678901234567890123456789012345678901234".utf8),
                          algorithm: .sha512, digits: 8)
        #expect(sha256.code(at: at) == "46119246")
        #expect(sha512.code(at: at) == "90693936")
    }

    @Test func parsesURIDetails() throws {
        let totp = try TOTP("otpauth://totp/ACME%20Co:john@example.com?secret=JBSWY3DPEHPK3PXP&issuer=ACME%20Co&algorithm=SHA256&digits=7&period=60")
        #expect(totp.issuer == "ACME Co")
        #expect(totp.account == "john@example.com")
        #expect(totp.algorithm == .sha256)
        #expect(totp.digits == 7)
        #expect(totp.period == 60)
        #expect(totp.code().count == 7)
    }

    @Test func bareSecretAndDefaults() throws {
        let totp = try TOTP("jbsw y3dp ehpk 3pxp")
        #expect(totp.digits == 6 && totp.period == 30 && totp.algorithm == .sha1)
        #expect(totp.secondsRemaining(at: Date(timeIntervalSince1970: 61)) == 29)
    }

    @Test func steam() throws {
        let totp = try TOTP("otpauth://totp/Steam:me?secret=JBSWY3DPEHPK3PXP&issuer=Steam")
        let code = totp.code()
        #expect(totp.isSteam && code.count == 5)
        #expect(code.allSatisfy { "23456789BCDFGHJKMNPQRTVWXY".contains($0) })
    }

    @Test func rejectsBadInput() {
        #expect(throws: TOTP.ParseError.unsupported("Counter-based (HOTP)")) { try TOTP("otpauth://hotp/x?secret=JBSWY3DP&counter=1") }
        #expect(throws: TOTP.ParseError.missingSecret) { try TOTP("otpauth://totp/x?issuer=a") }
        #expect(throws: TOTP.ParseError.invalidSecret) { try TOTP("not base32!") }
    }

    @Test func grouping() {
        #expect(TOTP.grouped("123456") == "123 456")
        #expect(TOTP.grouped("12345678") == "1234 5678")
        #expect(TOTP.grouped("B2C4D") == "B2C4D")
    }
}

@Suite struct GitInfoTests {
    @Test func parsesCommitsToPullAndPush() {
        let log = "\u{1e}" + String(repeating: "a", count: 40) + "\0aaaaaaa\0Ann\02026-12-01T10:00:00+00:00\0Rename web/a to web/b.\n\n"
            + "R100\tweb/a.gpg\tweb/b.gpg\n"
            + "\u{1e}" + String(repeating: "b", count: 40) + "\0bbbbbbb\0Bo\02026-12-02T10:00:00+00:00\0Various\n\n"
            + "A\tnew.gpg\nM\tweb/.gpg-id\nD\told.gpg\nM\tmail/x.gpg\n"
        let commits = GitInfo.parsePendingCommits(log)
        #expect(commits.map(\.subject) == ["Rename web/a to web/b.", "Various"])
        #expect(commits[0].files == [.init(kind: .renamed, path: "web/b", oldPath: "web/a", isEntry: true)])
        #expect(commits[1].files.map(\.kind) == [.added, .modified, .deleted, .modified])
        #expect(commits[1].files.map(\.path) == ["new", "web/.gpg-id", "old", "mail/x"])
        #expect(commits[1].files.map(\.isEntry) == [true, false, true, true])
        #expect(commits[1].author == "Bo" && commits[1].shortHash == "bbbbbbb")
    }

    @Test func parsesPorcelainStatus() {
        let output = """
        # branch.oid 1234
        # branch.head main
        # branch.upstream origin/main
        # branch.ab +2 -1
        1 .M N... 100644 100644 100644 abc abc web/github.gpg
        ? new.gpg
        """
        let status = GitInfo.parseStatus(output)
        #expect(status.branch == "main")
        #expect(status.ahead == 2 && status.behind == 1)
        #expect(status.changes == 2)
        #expect(GitInfo.parseStatus("# branch.head (detached)\n").branch == nil)
        #expect(GitInfo.parseStatus("# branch.head main\n").ahead == nil)
    }

    @Test(.enabled(if: ToolLocator.locate().git != nil))
    func readsRealRepository() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("pass-macos-git-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("web"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let config = PassConfiguration(storeURL: root, tools: ToolLocator.locate())
        let git = try #require(config.tools.git)

        func run(_ args: [String]) async throws {
            var env = config.processEnvironment()
            env["GIT_AUTHOR_NAME"] = "Tester"; env["GIT_AUTHOR_EMAIL"] = "t@example.invalid"
            env["GIT_COMMITTER_NAME"] = "Tester"; env["GIT_COMMITTER_EMAIL"] = "t@example.invalid"
            let result = try await ProcessRunner.run(git, arguments: ["-C", root.path] + args, environment: env)
            #expect(result.status == 0, "\(result.stderrText)")
        }

        #expect(await GitInfo.status(configuration: config) == nil) // not a repo yet
        try await run(["init", "-q", "-b", "main"])
        try Data("x".utf8).write(to: root.appendingPathComponent("web/github.gpg"))
        try await run(["add", "."])
        try await run(["commit", "-q", "-m", "Add given password for web/github to store."])
        try Data("y".utf8).write(to: root.appendingPathComponent("untracked.gpg"))

        let status = try #require(await GitInfo.status(configuration: config))
        #expect(status.branch == "main")
        #expect(status.changes == 1)
        #expect(status.lastCommitDate != nil)

        let commit = try #require(await GitInfo.lastCommit(forEntry: "web/github", configuration: config))
        #expect(commit.author == "Tester")
        #expect(commit.subject == "Add given password for web/github to store.")
        #expect(await GitInfo.lastCommit(forEntry: "untracked", configuration: config) == nil)
    }
}

@Suite struct EntryHistoryTests {
    @Test func parsesLogFollowingRenamesAndSkippingDeletes() {
        let h1 = String(repeating: "a", count: 40), h2 = String(repeating: "b", count: 40), h3 = String(repeating: "c", count: 40)
        let log = "\u{1e}\(h1)\0aaaaaaa\0Ann\02026-12-01T10:00:00+00:00\0Rename web/a to web/b.\n\nR100\tweb/a.gpg\tweb/b.gpg\n"
            + "\u{1e}\(h2)\0bbbbbbb\0Bob\02026-11-01T10:00:00+00:00\0Remove web/a\n\nD\tweb/a.gpg\n"
            + "\u{1e}\(h3)\0ccccccc\0Ann\02026-10-01T10:00:00+00:00\0Add given password for web/a to store.\n\nA\tweb/a.gpg\n"
            + "\u{1e}nothex\0x\0x\02026-10-01T10:00:00+00:00\0bad\n\nA\tweb/a.gpg\n"
        let versions = EntryHistory.parseLog(log)
        #expect(versions.map(\.shortHash) == ["aaaaaaa", "ccccccc"])
        #expect(versions.map(\.entryName) == ["web/b", "web/a"])
        #expect(versions.first?.author == "Ann")
    }

    @Test func readsPassRenameMessages() {
        #expect(EntryHistory.renameSource(subject: "Rename web/a to web/b.", target: "web/b") == "web/a")
        #expect(EntryHistory.renameSource(subject: "Copy a b to c to d.", target: "d") == "a b to c")
        #expect(EntryHistory.renameSource(subject: "Rename web/a to web/b.", target: "web/c") == nil)
        #expect(EntryHistory.renameSource(subject: "Edit password for web/b using vim.", target: "web/b") == nil)
    }

    @Test func changesNameFieldsWithoutValues() {
        let old = EntryParser.parse(text: "pw1\nuser: a\npin: 1\nnote")
        let new = EntryParser.parse(text: "pw1\nuser: b\nurl: x.com\nnote")
        let changes = EntryChanges.between(old: old, new: new)
        #expect(!changes.passwordChanged && !changes.notesChanged)
        #expect(changes.added == ["URL"] && changes.removed == ["PIN"] && changes.changed == ["User"])
        #expect(EntryChanges.between(old: old, new: old).isEmpty)
    }
}
