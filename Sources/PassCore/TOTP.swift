import CryptoKit
import Foundation

/// A time-based one-time password generator (RFC 6238), read from an `otpauth://totp/...`
/// URI (the pass-otp format) or from a bare base32 secret.
public struct TOTP: Sendable, Equatable {
    public enum Algorithm: String, Sendable { case sha1 = "SHA1", sha256 = "SHA256", sha512 = "SHA512" }

    public let secret: Data
    public let algorithm: Algorithm
    public let digits: Int
    public let period: Int
    public let issuer: String?
    public let account: String?
    /// Steam Guard: 5 characters from Steam's alphabet instead of decimal digits.
    public let isSteam: Bool

    public enum ParseError: Error, Equatable, LocalizedError {
        case notTOTP, missingSecret, invalidSecret, unsupported(String)

        public var errorDescription: String? {
            switch self {
            case .notTOTP: "Not a one-time password URI."
            case .missingSecret: "The one-time password has no secret."
            case .invalidSecret: "The one-time password secret is not valid base32."
            case .unsupported(let what): "\(what) one-time passwords are not supported."
            }
        }
    }

    public init(secret: Data, algorithm: Algorithm = .sha1, digits: Int = 6, period: Int = 30,
                issuer: String? = nil, account: String? = nil, isSteam: Bool = false) {
        self.secret = secret
        self.algorithm = algorithm
        self.digits = digits
        self.period = max(period, 1)
        self.issuer = issuer
        self.account = account
        self.isSteam = isSteam
    }

    /// Parses an `otpauth://` URI, or a bare base32 secret with default settings.
    public init(_ value: String) throws {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        guard trimmed.lowercased().hasPrefix("otpauth://") else {
            guard let secret = Base32.decode(trimmed) else { throw ParseError.invalidSecret }
            self.init(secret: secret)
            return
        }
        guard let components = URLComponents(string: trimmed) else { throw ParseError.notTOTP }
        switch components.host?.lowercased() {
        case "totp": break
        case "hotp": throw ParseError.unsupported("Counter-based (HOTP)") // would need to write the counter back
        default: throw ParseError.notTOTP
        }

        var query: [String: String] = [:]
        for item in components.queryItems ?? [] { query[item.name.lowercased()] = item.value }
        guard let secretText = query["secret"], !secretText.isEmpty else { throw ParseError.missingSecret }
        guard let secret = Base32.decode(secretText) else { throw ParseError.invalidSecret }

        let label = components.path.hasPrefix("/") ? String(components.path.dropFirst()) : components.path
        let labelParts = label.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        let issuer = query["issuer"] ?? (labelParts.count == 2 ? labelParts[0] : nil)
        let account = labelParts.last.flatMap { $0.isEmpty ? nil : $0 }
        let isSteam = query["encoder"]?.lowercased() == "steam" || issuer?.lowercased() == "steam"

        self.init(secret: secret,
                  algorithm: Algorithm(rawValue: (query["algorithm"] ?? "SHA1").uppercased()) ?? .sha1,
                  digits: isSteam ? 5 : min(max(Int(query["digits"] ?? "") ?? 6, 6), 10),
                  period: Int(query["period"] ?? "") ?? 30,
                  issuer: issuer, account: account, isSteam: isSteam)
    }

    /// The code for `date`.
    public func code(at date: Date = .now) -> String {
        let counter = UInt64(max(0, date.timeIntervalSince1970) / Double(period))
        var bigEndian = counter.bigEndian
        let message = Data(bytes: &bigEndian, count: 8)
        let key = SymmetricKey(data: secret)
        let mac: [UInt8] = switch algorithm {
        case .sha1: Array(HMAC<Insecure.SHA1>.authenticationCode(for: message, using: key))
        case .sha256: Array(HMAC<SHA256>.authenticationCode(for: message, using: key))
        case .sha512: Array(HMAC<SHA512>.authenticationCode(for: message, using: key))
        }
        let offset = Int(mac[mac.count - 1] & 0x0f)
        let binary = (UInt32(mac[offset] & 0x7f) << 24) | (UInt32(mac[offset + 1]) << 16)
            | (UInt32(mac[offset + 2]) << 8) | UInt32(mac[offset + 3])

        if isSteam {
            let alphabet = Array("23456789BCDFGHJKMNPQRTVWXY")
            var value = Int(binary)
            return String((0..<5).map { _ in
                defer { value /= alphabet.count }
                return alphabet[value % alphabet.count]
            })
        }
        var power: UInt64 = 1
        for _ in 0..<digits { power *= 10 }
        let code = UInt64(binary) % power
        let text = String(code)
        return String(repeating: "0", count: max(0, digits - text.count)) + text
    }

    /// Seconds until the code changes.
    public func secondsRemaining(at date: Date = .now) -> Int {
        period - Int(date.timeIntervalSince1970) % period
    }

    /// "123 456" style grouping for display (copying uses `code(at:)`).
    public static func grouped(_ code: String) -> String {
        guard code.count >= 6, code.allSatisfy(\.isNumber) else { return code }
        let middle = code.index(code.startIndex, offsetBy: code.count / 2)
        return code[..<middle] + " " + code[middle...]
    }
}

/// RFC 4648 base32, as used by otpauth secrets. Case-insensitive; ignores spaces, dashes and padding.
public enum Base32 {
    public static func decode(_ string: String) -> Data? {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
        var lookup: [Character: UInt8] = [:]
        for (index, character) in alphabet.enumerated() { lookup[character] = UInt8(index) }

        let cleaned = string.uppercased().filter { !" -=".contains($0) }
        guard !cleaned.isEmpty else { return nil }
        var bytes: [UInt8] = []
        var buffer: UInt32 = 0
        var bits = 0
        for character in cleaned {
            guard let value = lookup[character] else { return nil }
            buffer = (buffer << 5) | UInt32(value)
            bits += 5
            if bits >= 8 {
                bytes.append(UInt8((buffer >> UInt32(bits - 8)) & 0xff))
                bits -= 8
            }
        }
        return Data(bytes)
    }
}
