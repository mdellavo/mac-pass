import Foundation
import Testing
@testable import PassCore

@Suite struct EntryParserTests {
    @Test func recognisesPhoneEmailAndAddressFields() {
        let entry = EntryParser.parse(text: """
            pw
            phone: +1 (555) 010-0199
            mobile: call reception
            email: alex@example.com
            email address: not an address
            street address: 1 Infinite Loop, Cupertino, CA
            address: example.com
            address: 10 Downing Street, London
            card number: 4111 1111 1111 1111
            pin: 1234
            account number: 12-34-56
            """)
        func field(_ key: String, _ index: Int = 0) -> PassEntry.Field {
            entry.fields.filter { $0.key == key }[index]
        }
        #expect(field("phone").kind == .phone)
        #expect(field("phone").phoneURL?.absoluteString == "tel:+15550100199")
        #expect(field("mobile").kind == .phone && field("mobile").phoneURL == nil) // words: no call button
        #expect(field("email").emailURL?.absoluteString == "mailto:alex@example.com")
        #expect(field("email address").kind == .email && field("email address").emailURL == nil)
        #expect(field("street address").kind == .address)
        #expect(field("street address").mapsURL?.absoluteString
                == "https://maps.apple.com/?q=1%20Infinite%20Loop,%20Cupertino,%20CA")
        #expect(field("address", 0).kind == .url) // a web address stays a URL
        #expect(field("address", 1).kind == .address)
        #expect(field("card number").digitsOnly == "4111111111111111")
        #expect(field("pin").digitsOnly == nil) // no groups: nothing to strip
        #expect(field("account number").digitsOnly == "123456")
        #expect(field("phone").digitsOnly == nil) // not secret
    }

    @Test func emailLinksCarryNoExtraParts() {
        for value in ["a@b.c?subject=x", "a@b.c&cc=d@e.f", "a b@c.d", "@b.c", "a@b", "a@b@c.d"] {
            let field = PassEntry.Field(id: 0, key: "email", value: value, kind: .email)
            #expect(field.emailURL == nil, "\(value)")
        }
    }

    @Test func passwordOnly() {
        let entry = EntryParser.parse(text: "hunter2\n")
        #expect(entry.password == "hunter2")
        #expect(entry.fields.isEmpty)
        #expect(entry.notes.isEmpty)
    }

    @Test func fieldsNotesAndOTP() {
        let text = """
        s3cret pass: with colon
        username: marc
        URL: https://example.com/login
        otpauth://totp/Example:marc?secret=JBSWY3DPEHPK3PXP&issuer=Example
        security answer: blue

        Remember: rotate yearly is a field
        https://example.com/help is a note
        free text note
        """
        let entry = EntryParser.parse(text: text)
        #expect(entry.password == "s3cret pass: with colon") // line 1 is never a field
        #expect(entry.username?.value == "marc")
        #expect(entry.url?.value == "https://example.com/login")
        #expect(entry.otp?.value.hasPrefix("otpauth://totp/") == true)
        #expect(entry.fields.first { $0.key == "security answer" }?.kind == .secret)
        #expect(entry.fields.first { $0.key == "security answer" }?.isSensitive == true)
        #expect(entry.fields.first { $0.key == "Remember" }?.kind == .text)
        #expect(entry.notes == "https://example.com/help is a note\nfree text note")
    }

    @Test func fieldDisplayNames() {
        let entry = EntryParser.parse(text: "pw\nurl: a\naccount id: 1\nsecurity answer: b\nSSID: c\nusername: d\notpauth://totp/x?secret=JBSW\n")
        #expect(entry.fields.map(\.displayName) == ["URL", "Account ID", "Security answer", "SSID", "Username", "One-time code"])
    }

    @Test func crlfLineEndings() {
        let entry = EntryParser.parse(text: "pw\r\nlogin: a\r\n")
        #expect(entry.password == "pw")
        #expect(entry.username?.value == "a")
    }

    @Test func binaryContent() {
        let zip = Data([0x50, 0x4b, 0x03, 0x04, 0x00, 0xff])
        #expect(EntryParser.parse(zip) == .binary(BinaryContent(data: zip)))
        #expect(BinaryContent(data: zip).format == .archive("ZIP"))
    }

    @Test func emptyEntry() {
        guard case .text(let entry) = EntryParser.parse(Data()) else { Issue.record("expected text"); return }
        #expect(entry.password.isEmpty)
    }
}

@Suite struct StoreTests {
    func makeStore() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("pass-macos-scan-\(UUID().uuidString)")
        let fm = FileManager.default
        for dir in ["web", "web/social", "empty", ".git/objects", "banks"] {
            try fm.createDirectory(at: root.appendingPathComponent(dir), withIntermediateDirectories: true)
        }
        for file in ["web/github.gpg", "web/Gitlab.gpg", "web/social/mastodon.gpg", "banks/acme.gpg",
                     "top.gpg", "readme.txt", ".gpg-id", "web/.gpg-id", ".git/objects/x.gpg"] {
            try Data("x".utf8).write(to: root.appendingPathComponent(file))
        }
        try "ABCDEF\n# comment\n\nuser@example.com\n".write(to: root.appendingPathComponent("web/.gpg-id"), atomically: true, encoding: .utf8)
        try "ROOTKEY\n".write(to: root.appendingPathComponent(".gpg-id"), atomically: true, encoding: .utf8)
        // A symlink loop must not recurse forever.
        try fm.createSymbolicLink(at: root.appendingPathComponent("web/loop"), withDestinationURL: root.appendingPathComponent("web"))
        return root
    }

    @Test func scanBuildsSortedTree() throws {
        let root = try makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let snapshot = try StoreScanner.scan(root)

        #expect(snapshot.nodes.map(\.name) == ["banks", "empty", "web", "top"]) // folders first, hidden skipped
        let web = try #require(snapshot.nodes.first { $0.name == "web" })
        #expect(web.children?.map(\.name) == ["social", "github", "Gitlab"]) // loop skipped, case-insensitive
        #expect(web.entryCount == 3)
        #expect(snapshot.entries.map(\.path) == ["banks/acme", "web/social/mastodon", "web/github", "web/Gitlab", "top"])
        #expect(snapshot.index()["web/"]?.kind == .folder)
        #expect(snapshot.index()["web/github"]?.parentPath == "web")
    }

    @Test func missingStore() {
        #expect(throws: StoreError.self) { try StoreScanner.scan(URL(fileURLWithPath: "/nonexistent/store")) }
    }

    @Test func recipientsWalkUp() throws {
        let root = try makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(StorePaths.recipients(forFolder: "web/social", in: root) == GPGIDFile(folderPath: "web", recipients: ["ABCDEF", "user@example.com"]))
        #expect(StorePaths.recipients(forFolder: "banks", in: root)?.recipients == ["ROOTKEY"])
    }

    @Test func entryPathsStayInsideStore() throws {
        let root = URL(fileURLWithPath: "/store")
        #expect(try StorePaths.fileURL(forEntry: "web/github", in: root).path == "/store/web/github.gpg")
        for bad in ["", "/etc/passwd", "../outside", "web/../../x", "web//x", "./x"] {
            #expect(throws: PassError.self) { try StorePaths.fileURL(forEntry: bad, in: root) }
        }
    }
}

@Suite struct DiagnosticsParsingTests {
    @Test func pinentryProgram() {
        let conf = """
        # pinentry-program /old
        default-cache-ttl 600
        pinentry-program /usr/local/bin/pinentry-curses
        pinentry-program /opt/homebrew/bin/pinentry-mac
        """
        #expect(Diagnostics.parsePinentryProgram(conf) == "/opt/homebrew/bin/pinentry-mac")
        #expect(Diagnostics.parsePinentryProgram("# nothing\n") == nil)
    }

    @Test func passVersion() {
        #expect(Diagnostics.parsePassVersion("=  pass: the standard unix  =\n=                  v1.7.4                  =") == "v1.7.4")
    }

    @Test func errorClassification() {
        #expect(PassError.classify(status: 2, stderr: "gpg: decryption failed: No secret key\n", entryPath: "a") == .noSecretKey)
        #expect(PassError.classify(status: 2, stderr: "gpg: public key decryption failed: Operation cancelled\n", entryPath: "a") == .cancelled)
        #expect(PassError.classify(status: 1, stderr: "Error: a is not in the password store.\n", entryPath: "a") == .entryNotFound("a"))
        if case .pinentryUnavailable = PassError.classify(status: 2, stderr: "gpg: public key decryption failed: Inappropriate ioctl for device", entryPath: "a") {} else {
            Issue.record("expected pinentryUnavailable")
        }
    }
}

@Suite struct RawContentTests {
    @Test func rawIsExactAndMaskedHidesSecrets() {
        let text = "hunter2\r\nusername: marc\napi key: abc123\notpauth://totp/x?secret=JBSW\nnote\n"
        let entry = EntryParser.parse(text: text)
        #expect(entry.raw == text)
        let m = PassEntry.mask
        #expect(entry.maskedRaw == "\(m)\nusername: marc\napi key: \(m)\notpauth://\(m)\nnote\n")
        #expect(!entry.maskedRaw.contains("hunter2"))
        #expect(!entry.maskedRaw.contains("abc123"))
        #expect(!entry.maskedRaw.contains("JBSW"))
    }

    @Test func emptyPasswordLineIsNotMasked() {
        #expect(EntryParser.parse(text: "\nlogin: a").maskedRaw == "\nlogin: a")
        #expect(EntryParser.parse(text: "").maskedRaw == "")
    }
}

@Suite struct BinaryContentTests {
    @Test func recognisesFormats() {
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13])
        #expect(BinaryContent(data: png).format == .image("PNG"))
        #expect(BinaryContent(data: Data([0xFF, 0xD8, 0xFF, 0xE0, 0])).format == .image("JPEG"))
        #expect(BinaryContent(data: Data("%PDF-1.7\n".utf8) + Data([0])).format == .pdf)
        let heic = Data([0, 0, 0, 0x18]) + Data("ftypheic".utf8) + Data([0, 0, 0, 0])
        #expect(BinaryContent(data: heic).format == .image("HEIC"))
        #expect(BinaryContent(data: Data([1, 2, 0, 4])).format == .unknown)
        #expect(BinaryContent(data: Data()).format == .unknown)
    }

    @Test func decodesByteOrderMarks() {
        var utf16 = Data([0xFF, 0xFE])
        utf16.append("pw\nuser: a".data(using: .utf16LittleEndian)!)
        guard case .text(let entry) = EntryParser.parse(utf16) else { Issue.record("expected text"); return }
        #expect(entry.password == "pw" && entry.username?.value == "a")

        guard case .text(let bom) = EntryParser.parse(Data([0xEF, 0xBB, 0xBF]) + Data("secret\n".utf8)) else {
            Issue.record("expected text"); return
        }
        #expect(bom.password == "secret")
    }
}
