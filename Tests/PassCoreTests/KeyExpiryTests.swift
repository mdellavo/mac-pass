import Foundation
import Testing
@testable import PassCore

@Suite struct KeyExpiryTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func epoch(_ days: Double) -> String { String(Int(now.timeIntervalSince1970 + days * 86_400)) }

    /// Three keys: one expired long ago (in the store by email, its user id marked expired too),
    /// one whose only encryption subkey expires in 10 days, and one fine for years.
    var listing: String {
        """
        pub:e:255:22:77DD3488D3F6A5D0:1577836800:\(epoch(-400))::u:::sc:::::ed25519:::0:
        fpr:::::::::9B0DBD09323D52562655C3F777DD3488D3F6A5D0:
        uid:e::::1577836800::H::Old Key <old@example.com>::::::::::0:
        sub:e:255:18:14068DEADF30543B:1577836800:\(epoch(-400)):::::e:::::cv25519::
        fpr:::::::::153CE64C1F1CAF27007530EA14068DEADF30543B:
        pub:u:255:22:8006AA831D05D9D1:1797364860:::u:::cEC:::::ed25519:::0:
        fpr:::::::::E4174DB6BB1F0E69CD89213B8006AA831D05D9D1:
        uid:u::::1797364860::H::Soon <soon@example.com>::::::::::0:
        sub:u:255:18:8481F85B16256F18:1797364860:\(epoch(10)):::::e:::::cv25519::
        fpr:::::::::C3E05FD0586B4130BCB0EB798481F85B16256F18:
        pub:u:255:22:AAAA000000000001:1797364860:\(epoch(900))::u:::scESC:::::ed25519:::0:
        fpr:::::::::AAAA00000000000000000000AAAA000000000001:
        uid:u::::1797364860::H::Fine <fine@example.com>::::::::::0:
        sub:u:255:18:AAAA0000000000E1:1797364860:\(epoch(900)):::::e:::::cv25519::
        fpr:::::::::AAAA00000000000000000000AAAA0000000000E1:
        """
    }

    @Test func findsKeysThatStopEncrypting() {
        let records = KeyExpiryCheck.parse(listing)
        #expect(records.count == 3)
        #expect(records[0].userIDs == ["Old Key <old@example.com>"]) // expired user ids are kept
        let warnings = KeyExpiryCheck.warnings(
            records: records, secretFingerprints: ["E4174DB6BB1F0E69CD89213B8006AA831D05D9D1"],
            recipients: ["old@example.com", "8006AA831D05D9D1", "fine@example.com"], now: now)
        #expect(warnings.map(\.name) == ["Old Key <old@example.com>", "Soon <soon@example.com>"])
        #expect(warnings.map(\.part) == [.key, .encryptionSubkey])
        #expect(warnings.map { $0.isExpired(now: now) } == [true, false])
        #expect(warnings[0].summary(now: now) == "The key for Old Key <old@example.com> has expired")
        #expect(warnings[1].summary(now: now) == "Your key’s encryption subkey expires in 10 days")
        #expect(warnings[0].fixCommand == nil) // not yours: ask its owner
        #expect(warnings[1].fixCommand == "gpg --quick-set-expire E4174DB6BB1F0E69CD89213B8006AA831D05D9D1 2y '*'")
        #expect(warnings[0].detail(now: now).contains("Import a Key"))

        // Keys the store doesn't use aren't mentioned; nor are keys far from expiring.
        #expect(KeyExpiryCheck.warnings(records: records, secretFingerprints: [], recipients: ["fine@example.com"], now: now).isEmpty)
        #expect(KeyExpiryCheck.warnings(records: records, secretFingerprints: [], recipients: ["8006AA831D05D9D1"], now: now,
                                        within: 5).isEmpty)
    }

    @Test func picksTheDateThatMatters() {
        func record(primary: Date?, subkeys: [(Date?, String, String)], primaryCaps: String = "sc") -> KeyExpiryCheck.KeyRecord {
            KeyExpiryCheck.KeyRecord(primary: .init(fingerprint: "P", validity: "u", expires: primary, capabilities: primaryCaps),
                                     subkeys: subkeys.map { .init(fingerprint: "S", validity: $0.1, expires: $0.0, capabilities: $0.2) })
        }
        let soon = now.addingTimeInterval(86_400), later = now.addingTimeInterval(86_400 * 100)
        // The latest usable encryption subkey counts; a revoked one doesn't; one without expiry wins.
        #expect(KeyExpiryCheck.effectiveExpiry(record(primary: nil, subkeys: [(soon, "u", "e"), (later, "u", "e")]))?.0 == later)
        #expect(KeyExpiryCheck.effectiveExpiry(record(primary: nil, subkeys: [(soon, "u", "e"), (nil, "r", "e")]))?.0 == soon)
        #expect(KeyExpiryCheck.effectiveExpiry(record(primary: nil, subkeys: [(soon, "u", "e"), (nil, "u", "e")])) == nil)
        // The primary key's own date when it comes first.
        let both = KeyExpiryCheck.effectiveExpiry(record(primary: soon, subkeys: [(later, "u", "e")]))
        #expect(both?.0 == soon && both?.1 == .key)
        // An RSA-style primary that encrypts itself; a signing-only key never warns.
        #expect(KeyExpiryCheck.effectiveExpiry(record(primary: soon, subkeys: [], primaryCaps: "scesc"))?.1 == .key)
        #expect(KeyExpiryCheck.effectiveExpiry(record(primary: soon, subkeys: [(soon, "u", "s")])) == nil)
        #expect(KeyExpiryCheck.date("20261215T120000") == Date(timeIntervalSince1970: 1_797_336_000))
        #expect(KeyExpiryCheck.date("") == nil && KeyExpiryCheck.date("0") == nil)
    }

    @Test func setupCheckLines() {
        #expect(KeyExpiryCheck.diagnostics([], now: now).map(\.status) == [.ok])
        let warning = KeyExpiryWarning(fingerprint: "ABCD", name: "Me <me@example.com>", part: .key,
                                       expires: now.addingTimeInterval(-60), isYours: true)
        let lines = KeyExpiryCheck.diagnostics([warning], now: now)
        #expect(lines.map(\.id) == ["key-expiry:ABCD"] && lines.first?.status == .warning)
        #expect(lines.first?.title == "Your key has expired" && lines.first?.fixCommand == "gpg --quick-set-expire ABCD 2y")
    }

    @Test func recognizesKeysGPGWontEncryptFor() {
        let unusable = "gpg: 654E7341884B70C6722CE3A04F5399AB7A9670D3: skipped: Unusable public key\ngpg: [stdin]: encryption failed: Unusable public key\nPassword encryption aborted.\n"
        #expect(PassError.classify(status: 1, stderr: unusable, entryPath: "x")
                == .cannotEncrypt(recipient: "654E7341884B70C6722CE3A04F5399AB7A9670D3", reason: "Unusable public key"))
        let lookup = "gpg: old@example.com: skipped: No data\ngpg: [stdin]: encryption failed: No data\n"
        #expect(PassError.classify(status: 1, stderr: lookup, entryPath: "x") == .cannotEncrypt(recipient: "old@example.com", reason: "No data"))
        #expect(PassError.classify(status: 2, stderr: "gpg: decryption failed: No secret key\n", entryPath: "x") == .noSecretKey)
    }
}
