import Foundation

/// A decrypted entry, read using the usual `pass` conventions:
/// the first line is the password, `key: value` lines are fields,
/// an `otpauth://` line is a one-time-code secret, and everything else is notes.
public struct PassEntry: Sendable, Equatable {
    public struct Field: Identifiable, Sendable, Equatable {
        public enum Kind: Sendable, Equatable { case username, email, url, otp, secret, tags, expiry, phone, address, text }

        /// Position among the entry's fields (keys can repeat, so they cannot be the id).
        public let id: Int
        public let key: String
        public let value: String
        public let kind: Kind

        /// Masked until revealed.
        public var isSensitive: Bool { kind == .secret || kind == .otp }

        /// The key as a label: sentence case with common acronyms in capitals,
        /// e.g. `url` → "URL", `account id` → "Account ID", `otp` → "One-time code".
        public var displayName: String {
            if kind == .otp { return "One-time code" }
            let acronyms: Set<String> = ["url", "uri", "id", "pin", "ssid", "api", "aws", "vpn", "ip", "ssh", "otp", "totp", "cvv", "cvc", "sso", "2fa", "mfa"]
            let words = key.split(separator: " ", omittingEmptySubsequences: true).enumerated().map { index, word -> String in
                let lower = word.lowercased()
                if acronyms.contains(lower) { return lower.uppercased() }
                return index == 0 ? lower.prefix(1).uppercased() + lower.dropFirst() : String(word)
            }
            return words.joined(separator: " ")
        }
    }

    public let password: String
    public let fields: [Field]
    public let notes: String
    /// The decrypted text exactly as stored.
    public let raw: String
    /// `raw` line by line, with the password line and sensitive field values replaced by dots.
    public let maskedRaw: String

    /// Fixed-length mask, so it does not reveal the secret's length.
    public static let mask = String(repeating: "•", count: 10)

    public var username: Field? { fields.first { $0.kind == .username } ?? fields.first { $0.kind == .email } }
    public var url: Field? { fields.first { $0.kind == .url } }
    public var otp: Field? { fields.first { $0.kind == .otp } }
}

public enum DecryptedContent: Sendable, Equatable {
    case text(PassEntry)
    /// Not text (`pass` can store any file, e.g. with `pass insert -m < file`). The bytes are
    /// kept only for an in-memory preview and dropped with the rest of the detail.
    case binary(BinaryContent)
}

public enum EntryParser {
    public static func parse(_ data: Data) -> DecryptedContent {
        if let text = decodeText(data) { return .text(parse(text: text)) }
        return .binary(BinaryContent(data: data))
    }

    /// UTF-8 (a byte-order mark is dropped, so it does not end up in the password), or UTF-16
    /// with a byte-order mark. Anything with other NUL bytes is binary.
    static func decodeText(_ data: Data) -> String? {
        let bytes = [UInt8](data.prefix(3))
        if bytes.starts(with: [0xFF, 0xFE]) || bytes.starts(with: [0xFE, 0xFF]) {
            return String(data: data, encoding: .utf16)
        }
        guard !data.contains(0) else { return nil }
        let body = bytes == [0xEF, 0xBB, 0xBF] ? data.dropFirst(3) : data
        return String(data: body, encoding: .utf8)
    }

    public static func parse(text: String) -> PassEntry {
        // Swift treats "\r\n" as one Character, so split on any newline rather than "\n".
        var lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        let password = lines.isEmpty ? "" : lines.removeFirst()

        var fields: [PassEntry.Field] = []
        var noteLines: [String] = []
        var maskedLines: [String] = lines.isEmpty && password.isEmpty ? [] : [password.isEmpty ? "" : PassEntry.mask]

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.lowercased().hasPrefix("otpauth://") {
                fields.append(.init(id: fields.count, key: "otp", value: trimmed, kind: .otp))
                maskedLines.append("otpauth://" + PassEntry.mask)
            } else if let (key, value) = splitField(line) {
                let field = PassEntry.Field(id: fields.count, key: key, value: value, kind: kind(forKey: key, value: value))
                fields.append(field)
                if field.isSensitive, let colon = line.firstIndex(of: ":") {
                    maskedLines.append(line[...colon] + " " + PassEntry.mask)
                } else {
                    maskedLines.append(line)
                }
            } else {
                noteLines.append(line)
                maskedLines.append(line)
            }
        }

        while noteLines.first?.trimmingCharacters(in: .whitespaces).isEmpty == true { noteLines.removeFirst() }
        while noteLines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { noteLines.removeLast() }

        return PassEntry(password: password, fields: fields, notes: noteLines.joined(separator: "\n"),
                         raw: text, maskedRaw: maskedLines.joined(separator: "\n"))
    }

    /// `key: value`, where the key starts with a letter and has at most 40 letters, digits,
    /// spaces, `_`, `-` or `.`. A bare URL such as `https://x` is not a field.
    static func splitField(_ line: String) -> (String, String)? {
        guard let colon = line.firstIndex(of: ":") else { return nil }
        let key = line[..<colon].trimmingCharacters(in: .whitespaces)
        let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        guard let first = key.first, first.isLetter, key.count <= 40,
              key.allSatisfy({ $0.isLetter || $0.isNumber || " _-.".contains($0) }),
              !value.hasPrefix("//")
        else { return nil }
        return (key, value)
    }

    static func kind(forKey key: String, value: String) -> PassEntry.Field.Kind {
        let k = key.lowercased()
        if ["user", "username", "user name", "login", "account", "userid", "user id"].contains(k) { return .username }
        if ["email", "e-mail", "mail", "email address", "e-mail address"].contains(k) { return .email }
        if ["url", "website", "site", "web", "link", "uri"].contains(k) { return .url }
        // "address" alone was a URL key before it was a postal one: keep web addresses as URLs.
        if k == "address" { return looksLikeWebAddress(value) ? .url : .address }
        if addressKeys.contains(k) { return .address }
        if phoneKeys.contains(k) { return .phone }
        if ["otp", "totp", "otpauth"].contains(k) { return .otp }
        if PassEntry.tagKeys.contains(k) { return .tags }
        if PassEntry.expiryKeys.contains(k) { return .expiry }
        let secretHints = ["pass", "pin", "secret", "token", "key", "cvv", "cvc", "answer", "recovery", "seed", "phrase"]
        if secretHints.contains(where: { k.contains($0) }) { return .secret }
        if secretKeys.contains(k) { return .secret }
        return .text
    }

    static let phoneKeys: Set<String> = [
        "phone", "phone number", "telephone", "tel", "mobile", "mobile number", "mobile phone", "cell", "cell phone",
        "home phone", "work phone", "office phone",
    ]
    static let addressKeys: Set<String> = [
        "street address", "street", "home address", "work address", "postal address", "mailing address",
        "billing address", "shipping address",
    ]

    static func looksLikeWebAddress(_ value: String) -> Bool {
        value.contains("://") || (!value.contains(" ") && value.contains(".") && !value.contains("@"))
    }

    /// Field names that are secret but contain none of the hints above. `SearchQuery` refuses
    /// filters on these too.
    static let secretKeys: Set<String> = [
        "pwd", "pw", "passwd", "pword", "card number", "account number", "iban", "ssn", "social security number", "tax id",
    ]
}

/// Actions the viewer offers for some field types. Every one of them works on a field already
/// shown; none decrypts anything.
extension PassEntry.Field {
    /// `tel:` for phone fields whose value is only a number (digits, spaces, `+`, `(`, `)`, `-`, `.`).
    public var phoneURL: URL? {
        guard kind == .phone else { return nil }
        let value = value.trimmingCharacters(in: .whitespaces)
        guard value.allSatisfy({ $0.isASCII && ($0.isNumber || " +()-./".contains($0)) }),
              value.filter(\.isNumber).count >= 3, !value.dropFirst().contains("+") else { return nil }
        let dialable = value.filter { $0.isNumber || $0 == "+" }
        return URL(string: "tel:" + dialable)
    }

    /// `mailto:` for email fields holding one plain address (no query parts that could add a
    /// subject, body or other recipients).
    public var emailURL: URL? {
        guard kind == .email else { return nil }
        let value = value.trimmingCharacters(in: .whitespaces)
        let parts = value.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, parts[1].contains("."), !parts[1].hasSuffix("."),
              value.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "._+-@".contains($0)) })
        else { return nil }
        return URL(string: "mailto:" + value)
    }

    /// Opens the address in Maps (Apple Maps links open the Maps app; it sends the address to
    /// Apple to look it up).
    public var mapsURL: URL? {
        guard kind == .address, !value.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        var components = URLComponents()
        components.scheme = "https"
        components.host = "maps.apple.com"
        components.path = "/"
        components.queryItems = [URLQueryItem(name: "q", value: value.trimmingCharacters(in: .whitespaces))]
        return components.url
    }

    /// For a secret written in groups, such as a card number (`4111 1111 1111 1111`) or an account
    /// number (`1234-5678`): the digits alone, for forms that refuse spaces. `nil` otherwise.
    public var digitsOnly: String? {
        guard isSensitive, kind != .otp else { return nil }
        let value = value.trimmingCharacters(in: .whitespaces)
        guard value.contains(where: { $0 == " " || $0 == "-" }),
              value.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == " " || $0 == "-") }) else { return nil }
        let digits = value.filter(\.isNumber)
        return digits.count >= 6 ? digits : nil
    }
}
