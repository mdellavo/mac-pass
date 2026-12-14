import Foundation

/// Random passwords from character sets. Uses the system's cryptographically secure generator
/// (`SystemRandomNumberGenerator`) and unbiased `random(in:)`; nothing is stored or logged.
public enum PasswordGenerator {
    public struct Options: Codable, Sendable, Equatable {
        public var length: Int
        public var uppercase: Bool
        public var lowercase: Bool
        public var digits: Bool
        public var symbols: Bool
        /// Leaves out characters that are easy to confuse: I l 1 O 0 and similar.
        public var avoidAmbiguous: Bool

        public init(length: Int = 20, uppercase: Bool = true, lowercase: Bool = true, digits: Bool = true,
                    symbols: Bool = true, avoidAmbiguous: Bool = false) {
            self.length = length
            self.uppercase = uppercase
            self.lowercase = lowercase
            self.digits = digits
            self.symbols = symbols
            self.avoidAmbiguous = avoidAmbiguous
        }

        public static let lengthRange = 8...128
    }

    static let ambiguous = Set("Il1O0o|`'\"")
    static let symbolCharacters = "!#$%&*+-=?@^_~.,:;()[]{}<>/"

    /// The enabled character sets; lowercase if none are enabled.
    static func sets(_ options: Options) -> [[Character]] {
        var sets: [String] = []
        if options.uppercase { sets.append("ABCDEFGHIJKLMNOPQRSTUVWXYZ") }
        if options.lowercase { sets.append("abcdefghijklmnopqrstuvwxyz") }
        if options.digits { sets.append("0123456789") }
        if options.symbols { sets.append(symbolCharacters) }
        if sets.isEmpty { sets.append("abcdefghijklmnopqrstuvwxyz") }
        return sets.map { set in Array(set).filter { !options.avoidAmbiguous || !ambiguous.contains($0) } }
    }

    /// A password with at least one character from each enabled set, in random positions.
    public static func generate(_ options: Options) -> String {
        var rng = SystemRandomNumberGenerator()
        return generate(options, using: &rng)
    }

    public static func generate<R: RandomNumberGenerator>(_ options: Options, using rng: inout R) -> String {
        let sets = sets(options)
        let length = min(max(options.length, Options.lengthRange.lowerBound), Options.lengthRange.upperBound)
        let all = sets.flatMap { $0 }
        // Rejection sampling keeps every password equally likely among those that use every set.
        while true {
            let characters = (0..<length).map { _ in all[Int.random(in: 0..<all.count, using: &rng)] }
            if sets.allSatisfy({ set in characters.contains { set.contains($0) } }) { return String(characters) }
        }
    }

    /// Bits of entropy (an upper bound, ignoring the every-set rule, which removes very little).
    public static func entropy(_ options: Options) -> Double {
        let pool = Double(sets(options).reduce(0) { $0 + $1.count })
        let length = Double(min(max(options.length, Options.lengthRange.lowerBound), Options.lengthRange.upperBound))
        return length * log2(pool)
    }
}

/// Random passphrases from `Wordlist.words`.
public enum PassphraseGenerator {
    public struct Options: Codable, Sendable, Equatable {
        public var words: Int
        public var separator: String
        public var capitalize: Bool
        /// Adds one random digit to one random word.
        public var includeNumber: Bool

        public init(words: Int = 6, separator: String = "-", capitalize: Bool = false, includeNumber: Bool = false) {
            self.words = words
            self.separator = separator
            self.capitalize = capitalize
            self.includeNumber = includeNumber
        }

        public static let wordRange = 3...12
    }

    public static func generate(_ options: Options) -> String {
        var rng = SystemRandomNumberGenerator()
        return generate(options, using: &rng)
    }

    public static func generate<R: RandomNumberGenerator>(_ options: Options, using rng: inout R) -> String {
        let list = Wordlist.words
        let count = min(max(options.words, Options.wordRange.lowerBound), Options.wordRange.upperBound)
        var words = (0..<count).map { _ in list[Int.random(in: 0..<list.count, using: &rng)] }
        if options.capitalize { words = words.map { $0.prefix(1).uppercased() + $0.dropFirst() } }
        if options.includeNumber {
            let index = Int.random(in: 0..<words.count, using: &rng)
            words[index] += String(Int.random(in: 0...9, using: &rng))
        }
        return words.joined(separator: options.separator)
    }

    /// Bits of entropy: log2(list size) per word, plus the digit and its position.
    public static func entropy(_ options: Options) -> Double {
        let count = Double(min(max(options.words, Options.wordRange.lowerBound), Options.wordRange.upperBound))
        var bits = count * log2(Double(Wordlist.words.count))
        if options.includeNumber { bits += log2(10) + log2(count) }
        return bits
    }
}

/// A rough strength label for a password someone typed: the size of the character pool it
/// draws from, times its length. It can't know about dictionary words or reuse, so the UI
/// calls it an estimate.
public enum PasswordStrength: Int, Sendable, Comparable {
    case empty, weak, fair, good, strong

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    public static func estimate(_ password: String) -> (strength: PasswordStrength, bits: Double) {
        guard !password.isEmpty else { return (.empty, 0) }
        var pool = 0
        if password.contains(where: \.isLowercase) { pool += 26 }
        if password.contains(where: \.isUppercase) { pool += 26 }
        if password.contains(where: \.isNumber) { pool += 10 }
        if password.contains(where: { !$0.isLetter && !$0.isNumber }) { pool += 33 }
        let bits = Double(password.count) * log2(Double(max(pool, 2)))
        return (rating(bits: bits), bits)
    }

    public static func rating(bits: Double) -> PasswordStrength {
        switch bits {
        case ..<40: .weak
        case ..<60: .fair
        case ..<80: .good
        default: .strong
        }
    }
}

/// An entry as the editor sees it: the password line and everything after it, verbatim, so
/// saving keeps fields, `otpauth://` lines and notes exactly as they were.
public struct EntryDraft: Sendable, Equatable {
    public var password: String
    /// Every line after the password, as stored.
    public var details: String
    /// The line break the entry uses ("\n", or "\r\n" for entries written on Windows).
    public var lineBreak = "\n"

    public init(password: String = "", details: String = "") {
        self.password = password
        self.details = details
    }

    /// Splits stored text at the first line break.
    public init(text: String) {
        if let newline = text.firstIndex(where: \.isNewline) {
            password = String(text[..<newline])
            details = String(text[text.index(after: newline)...])
            lineBreak = String(text[newline])
        } else {
            password = text
            details = ""
        }
    }

    /// The text to store: the password line, then the details, ending with a line break.
    public var text: String {
        var text = password + lineBreak + details
        if !details.isEmpty, !details.hasSuffix("\n"), !details.hasSuffix("\r\n") { text += lineBreak }
        return text
    }

    public enum Problem: Error, Sendable, Equatable, LocalizedError {
        case multilinePassword
        public var errorDescription: String? {
            switch self {
            case .multilinePassword: "The password must be a single line."
            }
        }
    }

    public func validate() throws {
        if password.contains(where: \.isNewline) { throw Problem.multilinePassword }
    }
}
