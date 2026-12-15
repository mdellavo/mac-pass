import Foundation

/// A key the store encrypts for that has expired or expires soon. Once a key (or its last
/// encryption subkey) expires, gpg refuses to encrypt for it, so pass can't save new or edited
/// entries in the folders that use it. Reading still works.
public struct KeyExpiryWarning: Identifiable, Sendable, Equatable {
    public enum Part: Sendable, Equatable {
        /// The key itself (its primary key).
        case key
        /// Its encryption subkey(s): the key is still valid, but can't encrypt.
        case encryptionSubkey
    }

    public let fingerprint: String
    public let name: String
    public let part: Part
    public let expires: Date
    /// You hold the secret key, so you can extend it yourself.
    public let isYours: Bool
    public var id: String { fingerprint }

    public func isExpired(now: Date = .now) -> Bool { expires <= now }

    public func daysLeft(now: Date = .now) -> Int {
        max(0, Calendar.current.dateComponents([.day], from: now, to: expires).day ?? 0)
    }

    /// One line, for the tree and the health report.
    public func summary(now: Date = .now) -> String {
        let whose = isYours ? "Your key" : "The key for \(name)"
        let subject = part == .key ? whose : whose + "’s encryption subkey"
        if isExpired(now: now) { return "\(subject) has expired" }
        let days = daysLeft(now: now)
        return days == 0 ? "\(subject) expires today" : "\(subject) expires in \(days) day\(days == 1 ? "" : "s")"
    }

    /// What happens and what to do, for the setup check.
    public func detail(now: Date = .now) -> String {
        let date = expires.formatted(date: .long, time: .omitted)
        let what = (part == .key ? "\(name) (\(String(fingerprint.suffix(16))))" : "The encryption subkey of \(name)")
        let when = isExpired(now: now) ? "expired on \(date)" : "expires on \(date)"
        let effect = isExpired(now: now)
            ? "Entries can still be read, but pass can’t save new or edited ones in folders encrypted for it."
            : "After that, pass can’t save new or edited entries in folders encrypted for it; reading still works."
        let fix = isYours
            ? "Extend it (you can do that even after it expired), then send the updated public key to anyone who shares a folder with you."
            : "Ask its owner to extend it and send you the updated public key, then import it with Import a Key…."
        return "\(what) \(when). \(effect) \(fix)"
    }

    /// A command to copy, for your own keys. `'*'` extends every subkey too.
    public var fixCommand: String? {
        guard isYours else { return nil }
        return part == .key ? "gpg --quick-set-expire \(fingerprint) 2y"
            : "gpg --quick-set-expire \(fingerprint) 2y '*'"
    }
}

/// Finds the keys a store's `.gpg-id` files name that have expired or will within `warningDays`.
/// Reads `gpg --list-keys` only: nothing is decrypted and no passphrase is asked for.
public enum KeyExpiryCheck {
    public static let warningDays = 30

    /// One primary key and its subkeys, from a colon listing.
    struct KeyRecord: Equatable {
        struct Part: Equatable {
            var fingerprint = ""
            var validity: String
            var expires: Date?
            var capabilities: String
        }
        var primary: Part
        var subkeys: [Part] = []
        var userIDs: [String] = []
    }

    public static func check(configuration: PassConfiguration, now: Date = .now) async -> [KeyExpiryWarning] {
        guard let gpg = configuration.tools.gpg else { return [] }
        let env = configuration.processEnvironment()
        let recipients = storeRecipients(storeRoot: configuration.storeURL)
        guard !recipients.isEmpty,
              let listing = try? await ProcessRunner.run(gpg, arguments: ["--list-keys", "--with-colons"], environment: env),
              listing.status == 0 else { return [] }
        let secrets = (try? await ProcessRunner.run(gpg, arguments: ["--list-secret-keys", "--with-colons"], environment: env))
            .map { primaryFingerprints($0.stdoutText) } ?? []
        return warnings(records: parse(listing.stdoutText), secretFingerprints: secrets, recipients: recipients, now: now)
    }

    /// Every line of every `.gpg-id` in the store, once.
    static func storeRecipients(storeRoot: URL) -> [String] {
        var lines: [String] = []
        for folder in KeyRotation.keyFolders(storeRoot: storeRoot) {
            for line in StorePaths.recipients(forFolder: folder, in: storeRoot)?.recipients ?? [] where !lines.contains(line) {
                lines.append(line)
            }
        }
        return lines
    }

    static func warnings(records: [KeyRecord], secretFingerprints: Set<String>, recipients: [String],
                         now: Date, within days: Int = warningDays) -> [KeyExpiryWarning] {
        // Matched like any .gpg-id line, with expired user ids kept: an expired key's are marked
        // expired too, and an email line must still find it.
        let keys = records.map { record in
            Recipients.PublicKey(fingerprint: record.primary.fingerprint, userIDs: record.userIDs,
                                 validity: record.primary.validity, canEncrypt: true,
                                 subkeyFingerprints: record.subkeys.map(\.fingerprint), isYours: false)
        }
        var used = Set<String>()
        for line in recipients { if let key = Recipients.key(for: line, in: keys) { used.insert(key.fingerprint) } }
        let limit = now.addingTimeInterval(TimeInterval(days) * 86_400)
        var result: [KeyExpiryWarning] = []
        for record in records where used.contains(record.primary.fingerprint) {
            guard record.primary.validity != "r", let (date, part) = effectiveExpiry(record), date <= limit else { continue }
            result.append(KeyExpiryWarning(fingerprint: record.primary.fingerprint, name: record.userIDs.first ?? record.primary.fingerprint,
                                           part: part, expires: date, isYours: secretFingerprints.contains(record.primary.fingerprint)))
        }
        return result.sorted { $0.expires < $1.expires }
    }

    /// When the key stops being able to encrypt: the earlier of the primary key's expiry and the
    /// latest of its usable encryption keys'. `nil` if it never does, or can't encrypt at all.
    static func effectiveExpiry(_ record: KeyRecord) -> (Date, KeyExpiryWarning.Part)? {
        let candidates = ([record.primary].filter { $0.capabilities.contains("e") }
            + record.subkeys.filter { $0.capabilities.contains("e") })
            .filter { $0.validity != "r" }
        guard !candidates.isEmpty else { return nil } // signing-only: not used for encryption
        let encryption: Date? = candidates.contains { $0.expires == nil } ? nil : candidates.compactMap(\.expires).max()
        switch (record.primary.expires, encryption) {
        case (nil, nil): return nil
        case (let primary?, nil): return (primary, .key)
        case (nil, let subkey?): return (subkey, .encryptionSubkey)
        case (let primary?, let subkey?): return primary <= subkey ? (primary, .key) : (subkey, .encryptionSubkey)
        }
    }

    /// Keys from `gpg --list-keys --with-colons` (or the secret listing: `sec`/`ssb`).
    static func parse(_ listing: String) -> [KeyRecord] {
        var records: [KeyRecord] = []
        var current: KeyRecord?
        var lastWasSubkey = false
        for line in listing.split(whereSeparator: \.isNewline) {
            let fields = line.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            guard let type = fields.first else { continue }
            func part() -> KeyRecord.Part {
                KeyRecord.Part(validity: fields.count > 1 ? fields[1] : "",
                               expires: fields.count > 6 ? date(fields[6]) : nil,
                               capabilities: fields.count > 11 ? fields[11] : "")
            }
            switch type {
            case "pub", "sec":
                if let current { records.append(current) }
                current = KeyRecord(primary: part())
                lastWasSubkey = false
            case "sub", "ssb":
                current?.subkeys.append(part())
                lastWasSubkey = true
            case "fpr" where fields.count > 9:
                if lastWasSubkey {
                    if let index = current?.subkeys.indices.last, current?.subkeys[index].fingerprint.isEmpty == true {
                        current?.subkeys[index].fingerprint = fields[9]
                    }
                } else if current?.primary.fingerprint.isEmpty == true {
                    current?.primary.fingerprint = fields[9]
                }
            case "uid" where fields.count > 9 && fields[1] != "r":
                current?.userIDs.append(StoreSetup.unescape(fields[9]))
            default:
                break
            }
        }
        if let current { records.append(current) }
        return records.filter { !$0.primary.fingerprint.isEmpty }
    }

    /// gpg writes dates as seconds since 1970, or as ISO 8601 (`20261215T120000`) with some options.
    static func date(_ field: String) -> Date? {
        guard !field.isEmpty else { return nil }
        if let seconds = TimeInterval(field) { return seconds > 0 ? Date(timeIntervalSince1970: seconds) : nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd'T'HHmmss"
        return formatter.date(from: field)
    }

    static func primaryFingerprints(_ secretListing: String) -> Set<String> {
        Set(parse(secretListing).map(\.primary.fingerprint))
    }

    /// Setup check lines: one per warning, or one saying all is well.
    public static func diagnostics(_ warnings: [KeyExpiryWarning], now: Date = .now) -> [DiagnosticCheck] {
        guard !warnings.isEmpty else {
            return [DiagnosticCheck(id: "key-expiry", title: "Key expiry", status: .ok,
                                    detail: "None of the store’s keys expires within \(warningDays) days.")]
        }
        return warnings.map { warning in
            DiagnosticCheck(id: "key-expiry:" + warning.fingerprint, title: warning.summary(now: now), status: .warning,
                            detail: warning.detail(now: now), fixCommand: warning.fixCommand)
        }
    }
}
