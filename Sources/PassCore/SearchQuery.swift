import Foundation

/// A parsed search: plain words plus `key:value` filters.
///
///     github                  entry names (fuzzy)
///     folder:work             entries under a folder whose path contains "work"
///     user:alex url:github    username/email and URL fields
///     tag:finance             an exact tag (see `PassEntry.tags`)
///     is:expired  is:expiring  is:otp  is:tagged
///     account:"main card"     any other non-secret field; quotes allow spaces
///     -tag:old                a leading minus excludes matches
///
/// Filters other than `folder:` need decrypted entries, so they only apply to the search inside
/// entries. Passwords, secret fields and one-time secrets can never be searched: a filter on
/// them (`password:`, `pin:`, `otp:`) is refused, not run.
public struct SearchQuery: Sendable, Equatable {
    public enum Filter: Sendable, Equatable {
        case folder(String)
        case username(String)
        case url(String)
        case tag(String)
        case field(key: String, value: String)
        case expired
        case expiringSoon
        case hasOneTimeCode
        case tagged

        /// Whether the filter can be checked from the entry name alone.
        public var isNameOnly: Bool { if case .folder = self { true } else { false } }
    }

    public struct Clause: Sendable, Equatable {
        public let filter: Filter
        public let negated: Bool
    }

    /// Lowercased plain words. Each must match.
    public var terms: [String]
    public var clauses: [Clause]
    /// Filters that were not understood or not allowed, as typed (e.g. `password:x`, `is:foo`).
    public var refused: [String]

    public init(terms: [String] = [], clauses: [Clause] = [], refused: [String] = []) {
        self.terms = terms
        self.clauses = clauses
        self.refused = refused
    }

    public var isEmpty: Bool { terms.isEmpty && clauses.isEmpty }
    /// True when some filter can only be checked by decrypting entries.
    public var needsContent: Bool { clauses.contains { !$0.filter.isNameOnly } }

    static let sensitiveKeys: Set<String> = EntryParser.secretKeys.union(["password", "pass", "secret", "otp", "totp", "otpauth"])

    public static func parse(_ text: String) -> SearchQuery {
        var query = SearchQuery()
        for token in tokenize(text) {
            guard let (negated, key, value) = splitFilter(token) else {
                query.terms.append(token.lowercased())
                continue
            }
            if let filter = filter(key: key, value: value) {
                query.clauses.append(Clause(filter: filter, negated: negated))
            } else {
                query.refused.append(token)
            }
        }
        return query
    }

    private static func filter(key: String, value: String) -> Filter? {
        let v = value.lowercased()
        switch key {
        case "folder", "in", "dir", "path": return .folder(v)
        case "user", "username", "login", "email": return .username(v)
        case "url", "site", "website": return .url(v)
        case "tag", "tags": return .tag(v)
        case "is", "has":
            switch v {
            case "expired": return .expired
            case "expiring", "expiring-soon", "expiringsoon": return .expiringSoon
            case "otp", "totp", "2fa": return .hasOneTimeCode
            case "tagged", "tags": return .tagged
            default: return nil
            }
        default:
            if sensitiveKeys.contains(key) { return nil }
            let kind = EntryParser.kind(forKey: key, value: value)
            guard kind != .secret, kind != .otp else { return nil }
            return .field(key: key, value: v)
        }
    }

    /// `key:value` or `-key:value`, where the key is letters (plus `-` and `_`). Anything else,
    /// such as `https://x`, is a plain word.
    private static func splitFilter(_ token: String) -> (Bool, String, String)? {
        var body = Substring(token)
        let negated = body.hasPrefix("-")
        if negated { body = body.dropFirst() }
        guard let colon = body.firstIndex(of: ":") else { return nil }
        let key = body[..<colon].lowercased()
        let value = String(body[body.index(after: colon)...])
        guard let first = key.first, first.isLetter,
              key.allSatisfy({ $0.isLetter || $0 == "-" || $0 == "_" }),
              !value.isEmpty, !value.hasPrefix("//") else { return nil }
        return (negated, key, value)
    }

    /// Splits on whitespace, keeping double-quoted runs together (quotes removed).
    static func tokenize(_ text: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var quoted = false
        var hasToken = false
        for character in text {
            if character == "\"" {
                quoted.toggle()
                hasToken = true
            } else if character.isWhitespace && !quoted {
                if hasToken { tokens.append(current) }
                current = ""
                hasToken = false
            } else {
                current.append(character)
                hasToken = true
            }
        }
        if hasToken { tokens.append(current) }
        return tokens.filter { !$0.isEmpty }
    }

    // MARK: Matching

    /// Whether the name-only clauses accept this entry path.
    public func matchesNameClauses(path: String) -> Bool {
        let folder = Self.folderPath(of: path)
        return clauses.allSatisfy { clause in
            guard case .folder(let value) = clause.filter else { return true }
            return folder.contains(value) != clause.negated
        }
    }

    static func folderPath(of path: String) -> String {
        path.split(separator: "/").dropLast().joined(separator: "/").lowercased()
    }

    /// Checks one clause against a decrypted entry. Returns whether it holds and, for a
    /// positive match, the non-secret fields that matched.
    func evaluate(_ clause: Clause, entry: PassEntry, path: String, now: Date) -> (Bool, [PassEntry.Field]) {
        let plain = entry.fields.filter { !$0.isSensitive }
        func fields(_ predicate: (PassEntry.Field) -> Bool) -> [PassEntry.Field] { plain.filter(predicate) }

        let hits: [PassEntry.Field]
        var holds: Bool? = nil
        switch clause.filter {
        case .folder(let value):
            holds = Self.folderPath(of: path).contains(value)
            hits = []
        case .username(let value):
            hits = fields { ($0.kind == .username || $0.kind == .email) && $0.value.lowercased().contains(value) }
        case .url(let value):
            hits = fields { $0.kind == .url && $0.value.lowercased().contains(value) }
        case .tag(let value):
            hits = entry.tags.contains { $0.lowercased() == value } ? fields { $0.kind == .tags } : []
        case .field(let key, let value):
            hits = fields { $0.key.lowercased() == key && $0.value.lowercased().contains(value) }
        case .expired:
            hits = entry.expiryStatus(now: now)?.isExpired == true ? fields { $0.kind == .expiry } : []
        case .expiringSoon:
            hits = entry.expiryStatus(now: now)?.isExpiringSoon == true ? fields { $0.kind == .expiry } : []
        case .hasOneTimeCode:
            holds = entry.otp != nil
            hits = []
        case .tagged:
            hits = entry.tags.isEmpty ? [] : fields { $0.kind == .tags }
        }
        let matched = holds ?? !hits.isEmpty
        if clause.negated { return (!matched, []) }
        return (matched, hits)
    }
}
