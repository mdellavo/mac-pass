import Foundation
import Testing
@testable import PassCore

@Suite struct KeyManagementTests {
    static func key(_ name: String, _ fingerprint: String, subkeys: [String] = [], yours: Bool = false) -> Recipients.PublicKey {
        Recipients.PublicKey(fingerprint: fingerprint, userIDs: ["\(name) <\(name.lowercased())@example.com>"], validity: "u",
                             canEncrypt: true, subkeyFingerprints: subkeys, isYours: yours)
    }
    let me = key("Me", "AAAA000000000000000000000000000000000001", subkeys: ["AAAA0000000000000000000000000000000000E1"], yours: true)
    let mate = key("Mate", "BBBB000000000000000000000000000000000002", subkeys: ["BBBB0000000000000000000000000000000000E2"])
    let newMe = key("New", "CCCC000000000000000000000000000000000003", subkeys: ["CCCC0000000000000000000000000000000000E3"], yours: true)
    var keys: [Recipients.PublicKey] { [me, mate, newMe] }

    @Test func readsRecipientsPerFile() {
        let status = """
            [GNUPG:] FILE_START 3 /s/a.gpg
            [GNUPG:] ENC_TO 00000000000000E1 18 0
            [GNUPG:] ENC_TO 00000000000000e2 18 0
            [GNUPG:] BEGIN_DECRYPTION
            [GNUPG:] END_DECRYPTION
            [GNUPG:] FILE_DONE
            [GNUPG:] FILE_START 3 /s/bad.gpg
            [GNUPG:] NODATA 1
            [GNUPG:] FILE_DONE
            [GNUPG:] FILE_START 3 /s/c.gpg
            [GNUPG:] ENC_TO 00000000000000E1 18 0
            [GNUPG:] FILE_DONE
            [GNUPG:] FAILURE gpg-exit 33554433
            """
        let ids = RecipientCheck.parseKeyIDs(status, count: 3)
        #expect(ids.count == 3)
        #expect(ids[0] == ["00000000000000E1", "00000000000000E2"])
        #expect(ids[1] == nil)
        #expect(ids[2] == ["00000000000000E1"])
        // A different number of files than asked: nothing is trusted.
        #expect(RecipientCheck.parseKeyIDs(status, count: 4).allSatisfy { $0 == nil })
    }

    @Test func comparesWholeKeys() {
        let both = GPGIDFile(folderPath: "team", recipients: [me.fingerprint, "mate@example.com"])
        let mine = GPGIDFile(folderPath: "", recipients: ["0x" + me.shortID])
        let myID = "00000000000000E1", mateID = "00000000000000E2"
        // Any subkey stands for its key; email lines resolve.
        #expect(RecipientCheck.compare(entry: "team/a", keyIDs: [myID, mateID], gpgID: both, keys: keys) == nil)
        #expect(RecipientCheck.compare(entry: "a", keyIDs: [String(me.fingerprint.suffix(16))], gpgID: mine, keys: keys) == nil)

        let missing = RecipientCheck.compare(entry: "team/a", keyIDs: [myID], gpgID: both, keys: keys)
        #expect(missing?.missing == ["Mate <mate@example.com>"] && missing?.extra == [] && missing?.readableByYou == true)
        #expect(missing?.keyFolder == "team")

        let extra = RecipientCheck.compare(entry: "a", keyIDs: [myID, mateID, "1234567890ABCDEF"], gpgID: mine, keys: keys)
        #expect(extra?.extra == ["Mate <mate@example.com>", "key 1234567890ABCDEF"])
        #expect(extra?.summary == "Also encrypted for Mate <mate@example.com>, key 1234567890ABCDEF")

        let lost = RecipientCheck.compare(entry: "a", keyIDs: [mateID], gpgID: mine, keys: keys)
        #expect(lost?.readableByYou == false && lost?.summary.hasSuffix("none of your keys can open it") == true)

        // A folder you were never given isn't a problem.
        let theirs = GPGIDFile(folderPath: "theirs", recipients: [mate.fingerprint])
        #expect(RecipientCheck.compare(entry: "theirs/x", keyIDs: [mateID], gpgID: theirs, keys: keys) == nil)
        // Hidden recipients can't be compared; unknown ids may be the .gpg-id lines not in the keyring.
        #expect(RecipientCheck.compare(entry: "a", keyIDs: [RecipientCheck.hiddenKeyID], gpgID: mine, keys: keys) == nil)
        let unknownLine = GPGIDFile(folderPath: "", recipients: [me.fingerprint, "stranger@example.org"])
        #expect(RecipientCheck.compare(entry: "a", keyIDs: [myID, "1234567890ABCDEF"], gpgID: unknownLine, keys: keys) == nil)
    }

    @Test func buildsWebKeyDirectoryAddresses() throws {
        // The example from draft-koch-openpgp-webkey-service.
        let urls = try KeyImport.wkdURLs(for: " Joe.Doe@Example.ORG ")
        #expect(urls.map(\.absoluteString) == [
            "https://openpgpkey.example.org/.well-known/openpgpkey/example.org/hu/iy9q119eutrkn8s1mk4r39qejnbu3n5q?l=Joe.Doe",
            "https://example.org/.well-known/openpgpkey/hu/iy9q119eutrkn8s1mk4r39qejnbu3n5q?l=Joe.Doe",
        ])
        for bad in ["", "alex", "@example.com", "alex@", "alex@localhost", "alex@printer.local", "alex@192.168.1.4",
                    "alex@[::1]", "a b@example.com", "alex@exa_mple.com", "alex@example.com/../x", "alex@example.com?x"] {
            #expect(throws: KeyImport.ImportError.invalidEmail, "\(bad)") { try KeyImport.wkdURLs(for: bad) }
        }
        #expect(KeyImport.zbase32(Data()) == "")
        #expect(KeyImport.grouped("0123456789ABCDEF01") == "0123 4567 89AB CDEF 01")
    }

    @Test func refusesSecretKeysInImports() {
        #expect(throws: KeyImport.ImportError.secretKey) {
            try KeyImport.parsePreview("sec:u:255:22:67D090F67A09DB19:1797360861\nfpr:::::::::ABCD:\n", data: Data("x".utf8))
        }
        #expect(throws: KeyImport.ImportError.noKeys) { try KeyImport.parsePreview("", data: Data("x".utf8)) }
    }

    @Test func plansAKeyReplacement() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("rotation-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        func write(_ folder: String, _ lines: [String], entries: [String] = []) throws {
            let dir = folder.isEmpty ? root : root.appendingPathComponent(folder)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try (lines.joined(separator: "\n") + "\n").write(to: dir.appendingPathComponent(".gpg-id"), atomically: true, encoding: .utf8)
            for entry in entries { try Data("x".utf8).write(to: dir.appendingPathComponent(entry + ".gpg")) }
        }
        try write("", ["# the store", "me@example.com"], entries: ["a", "b"])
        try write("team", [mate.fingerprint, me.fingerprint], entries: ["vpn"])
        try write("team/deep", [me.fingerprint, newMe.fingerprint], entries: ["x"])
        try write("theirs", [mate.fingerprint], entries: ["y"])
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".git/sub"), withIntermediateDirectories: true)
        try Data().write(to: root.appendingPathComponent(".git/sub/.gpg-id"))

        #expect(KeyRotation.keyFolders(storeRoot: root) == ["", "team", "team/deep", "theirs"])
        #expect(KeyRotation.keysInUse(storeRoot: root, keys: keys) == [me, mate, newMe])

        let plan = KeyRotation.plan(replacing: me, with: newMe, keys: keys, storeRoot: root)
        // Deepest first; the replacement keeps its place, and is never listed twice.
        #expect(plan.map(\.folder) == ["team/deep", "team", ""])
        #expect(plan.map(\.recipients) == [[newMe.fingerprint], [mate.fingerprint, newMe.fingerprint], [newMe.fingerprint]])
        #expect(plan.map(\.entries) == [1, 1, 2])
        #expect(KeyRotation.plan(replacing: me, with: me, keys: keys, storeRoot: root).isEmpty)
        #expect(KeyRotation.plan(replacing: newMe, with: mate, keys: keys, storeRoot: root).map(\.recipients) == [[me.fingerprint, mate.fingerprint]])
    }
}
