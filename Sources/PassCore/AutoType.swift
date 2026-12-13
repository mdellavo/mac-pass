import Foundation

/// Auto-Type sequences, a subset of KeePassXC's syntax:
///
///     {USERNAME}{TAB}{PASSWORD}{ENTER}     the default
///     {USERNAME}{ENTER}{DELAY 1500}{PASSWORD}{ENTER}
///     {S:account}{TAB 2}{TOTP}
///
/// Placeholders: USERNAME, PASSWORD, TOTP, URL, `S:<field>` for any other field, and the keys
/// TAB, ENTER (RETURN), SPACE, ESC, BACKSPACE, UP, DOWN, LEFT, RIGHT, each with an optional
/// repeat count. `{DELAY n}` waits n milliseconds. `{{}` and `{}}` type literal braces; other
/// text is typed as is. An entry can set its own sequence in an `autotype:` field.
public enum AutoType {
    public static let defaultSequence = "{USERNAME}{TAB}{PASSWORD}{ENTER}"
    static let sequenceKeys: Set<String> = ["autotype", "auto-type", "auto type", "autotype sequence"]

    public enum Key: String, Sendable, Equatable, CaseIterable {
        case tab, enter, space, escape, backspace, up, down, left, right
    }

    enum Token: Equatable {
        case text(String)
        case key(Key, count: Int)
        case delay(milliseconds: Int)
        case username, password, oneTimeCode, url
        case field(String)
    }

    /// What to send, with every placeholder resolved.
    public enum Action: Sendable, Equatable {
        case type(String)
        case key(Key)
        case delay(milliseconds: Int)
    }

    public enum Failure: LocalizedError, Equatable {
        case unclosedBrace
        case unknownPlaceholder(String)
        case invalidNumber(String)
        case missingUsername
        case missingURL
        case missingOneTimeCode
        case missingField(String)

        public var errorDescription: String? {
            switch self {
            case .unclosedBrace: "The Auto-Type sequence has a “{” without a matching “}”."
            case .unknownPlaceholder(let name): "The Auto-Type sequence uses an unknown placeholder, {\(name)}."
            case .invalidNumber(let text): "“\(text)” in the Auto-Type sequence needs a number from 1 to 100 (or up to 10000 for DELAY)."
            case .missingUsername: "This entry has no username to type."
            case .missingURL: "This entry has no URL to type."
            case .missingOneTimeCode: "This entry has no usable one-time password."
            case .missingField(let name): "This entry has no “\(name)” field to type."
            }
        }
    }

    /// The entry's own sequence if it has an `autotype:` field, otherwise `defaultSequence`.
    public static func sequence(for entry: PassEntry, default fallback: String = defaultSequence) -> String {
        entry.fields.first { sequenceKeys.contains($0.key.lowercased()) }?.value ?? fallback
    }

    /// Resolves the entry's sequence into actions. Fails rather than typing a partial login.
    public static func actions(for entry: PassEntry, default fallback: String = defaultSequence,
                               now: Date = .now) throws -> [Action] {
        try resolve(parse(sequence(for: entry, default: fallback)), entry: entry, now: now)
    }

    static func parse(_ sequence: String) throws -> [Token] {
        var tokens: [Token] = []
        var text = ""
        var index = sequence.startIndex
        func flush() { if !text.isEmpty { tokens.append(.text(text)); text = "" } }

        while index < sequence.endIndex {
            let character = sequence[index]
            guard character == "{" else {
                text.append(character)
                index = sequence.index(after: index)
                continue
            }
            // {{} and {}} are literal braces.
            let rest = sequence[index...]
            if rest.hasPrefix("{{}") || rest.hasPrefix("{}}") {
                text.append(rest.dropFirst().first!)
                index = sequence.index(index, offsetBy: 3)
                continue
            }
            guard let close = rest.firstIndex(of: "}") else { throw Failure.unclosedBrace }
            flush()
            tokens.append(try placeholder(String(sequence[sequence.index(after: index)..<close])))
            index = sequence.index(after: close)
        }
        flush()
        return tokens
    }

    private static func placeholder(_ body: String) throws -> Token {
        if body.count > 2, body.prefix(2).uppercased() == "S:" { return .field(String(body.dropFirst(2))) }
        let parts = body.split(whereSeparator: { $0 == " " || $0 == "=" }).map(String.init)
        guard let name = parts.first?.uppercased(), parts.count <= 2 else { throw Failure.unknownPlaceholder(body) }
        func number(max: Int) throws -> Int? {
            guard parts.count == 2 else { return nil }
            guard let value = Int(parts[1]), (1...max).contains(value) else { throw Failure.invalidNumber(body) }
            return value
        }
        /// Value placeholders take no argument.
        func bare(_ token: Token) throws -> Token {
            guard parts.count == 1 else { throw Failure.unknownPlaceholder(body) }
            return token
        }
        switch name {
        case "USERNAME", "USER": return try bare(.username)
        case "PASSWORD": return try bare(.password)
        case "TOTP": return try bare(.oneTimeCode)
        case "URL": return try bare(.url)
        case "DELAY":
            guard let ms = try number(max: 10_000) else { throw Failure.invalidNumber(body) }
            return .delay(milliseconds: ms)
        default:
            let aliases: [String: Key] = ["TAB": .tab, "ENTER": .enter, "RETURN": .enter, "SPACE": .space,
                                          "ESC": .escape, "ESCAPE": .escape, "BACKSPACE": .backspace, "BS": .backspace,
                                          "UP": .up, "DOWN": .down, "LEFT": .left, "RIGHT": .right]
            guard let key = aliases[name] else { throw Failure.unknownPlaceholder(body) }
            return .key(key, count: try number(max: 100) ?? 1)
        }
    }

    static func resolve(_ tokens: [Token], entry: PassEntry, now: Date) throws -> [Action] {
        var actions: [Action] = []
        func type(_ text: String) { if !text.isEmpty { actions.append(.type(text)) } }
        for token in tokens {
            switch token {
            case .text(let text): type(text)
            case .key(let key, let count): actions += Array(repeating: .key(key), count: count)
            case .delay(let ms): actions.append(.delay(milliseconds: ms))
            case .password: type(entry.password)
            case .username:
                guard let username = entry.username else { throw Failure.missingUsername }
                type(username.value)
            case .url:
                guard let url = entry.url else { throw Failure.missingURL }
                type(url.value)
            case .oneTimeCode:
                guard let field = entry.otp, let totp = try? TOTP(field.value) else { throw Failure.missingOneTimeCode }
                type(totp.code(at: now))
            case .field(let name):
                guard let field = entry.fields.first(where: { $0.key.lowercased() == name.lowercased() }) else {
                    throw Failure.missingField(name)
                }
                type(field.value)
            }
        }
        return actions
    }
}
