import Foundation

// MARK: - Fuzzy name search

/// A name-search hit: the entry, its score, and which characters of `path` matched (for highlighting).
public struct SearchResult: Identifiable, Sendable, Equatable {
    public let node: StoreNode
    public let score: Int
    /// Character offsets into `node.path`.
    public let matchedOffsets: Set<Int>

    public var id: StoreNode.ID { node.id }
}

/// fzf-style subsequence matching. Characters must appear in order; matches at word starts,
/// in a run, and in the entry's own name (rather than its folder) score higher, and gaps cost.
public enum FuzzyMatcher {
    static let boundaryBonus = 8
    static let consecutiveBonus = 6
    static let nameBonus = 2
    static let firstCharBonus = 4

    /// Scores `query` (no whitespace) against `candidate`, case-insensitively.
    /// Returns nil when the query is not a subsequence of the candidate.
    public static func match(_ query: String, in candidate: String, nameStart: Int = 0) -> (score: Int, offsets: [Int])? {
        let q = Array(query.lowercased())
        let original = Array(candidate)
        let c = original.map { Character($0.lowercased()) }
        let m = q.count, n = c.count
        guard m > 0, m <= n else { return m == 0 ? (0, []) : nil }

        func charScore(_ j: Int) -> Int {
            var s = 1
            if j == 0 { s += firstCharBonus + boundaryBonus }
            else {
                let prev = original[j - 1], cur = original[j]
                if "/-_. ".contains(prev) { s += boundaryBonus }
                else if prev.isLowercase && cur.isUppercase { s += boundaryBonus } // camelCase
                else if !prev.isNumber && cur.isNumber { s += boundaryBonus / 2 }
            }
            if j >= nameStart { s += nameBonus }
            return s
        }

        let minScore = Int.min / 4
        // best[i][j]: best score with q[i] matched at c[j]; prev[i][j]: where q[i-1] was matched.
        var best = Array(repeating: Array(repeating: minScore, count: n), count: m)
        var prev = Array(repeating: Array(repeating: -1, count: n), count: m)

        for j in 0..<n where c[j] == q[0] {
            best[0][j] = charScore(j) - j / 4 // small penalty for starting late
        }
        if m > 1 {
            for i in 1..<m {
                // Running max of best[i-1][k] + k over k < j-1, for linear gap penalty.
                var runMax = minScore, runArg = -1
                for j in 1..<n {
                    if j >= 2, best[i - 1][j - 2] > minScore, best[i - 1][j - 2] + (j - 2) > runMax {
                        runMax = best[i - 1][j - 2] + (j - 2)
                        runArg = j - 2
                    }
                    guard c[j] == q[i] else { continue }
                    var candidateScore = minScore, from = -1
                    if best[i - 1][j - 1] > minScore {
                        candidateScore = best[i - 1][j - 1] + consecutiveBonus
                        from = j - 1
                    }
                    if runArg >= 0 {
                        let gapScore = runMax - (j - 1) // = best[k] - (j - k - 1)
                        if gapScore > candidateScore { candidateScore = gapScore; from = runArg }
                    }
                    if from >= 0 {
                        best[i][j] = candidateScore + charScore(j)
                        prev[i][j] = from
                    }
                }
            }
        }

        var end = -1, top = minScore
        for j in 0..<n where best[m - 1][j] > top { top = best[m - 1][j]; end = j }
        guard end >= 0 else { return nil }

        var offsets: [Int] = []
        var j = end
        for i in stride(from: m - 1, through: 0, by: -1) {
            offsets.append(j)
            j = prev[i][j]
        }
        return (top, offsets.reversed())
    }
}

/// Name search across the store. Every plain word must fuzzy-match the entry path, and
/// `folder:` filters must hold. Queries with filters that need decrypted text (`user:`,
/// `tag:` and so on) return nothing here: they belong to `ContentSearch`.
public enum StoreSearch {
    public static func search(_ entries: [StoreNode], query: String) -> [SearchResult] {
        search(entries, query: SearchQuery.parse(query))
    }

    public static func search(_ entries: [StoreNode], query: SearchQuery) -> [SearchResult] {
        guard !query.isEmpty, !query.needsContent else { return [] }
        let terms = query.terms

        var results: [SearchResult] = []
        for entry in entries where query.matchesNameClauses(path: entry.path) {
            let nameStart = entry.path.count - entry.name.count
            var total = 0
            var offsets = Set<Int>()
            var matchedAll = true
            for term in terms {
                guard let hit = FuzzyMatcher.match(term, in: entry.path, nameStart: nameStart) else {
                    matchedAll = false
                    break
                }
                total += hit.score
                offsets.formUnion(hit.offsets)
            }
            if matchedAll { results.append(SearchResult(node: entry, score: total, matchedOffsets: offsets)) }
        }
        return results.sorted {
            $0.score != $1.score ? $0.score > $1.score
                : $0.node.path.localizedStandardCompare($1.node.path) == .orderedAscending
        }
    }

    public static func terms(of query: String) -> [String] {
        query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
    }
}

// MARK: - Content search

/// Where a content-search term was found. Never a password or other sensitive field.
public struct ContentMatch: Sendable, Equatable, Identifiable {
    public let id: Int
    /// Field key, or "notes".
    public let fieldKey: String
    /// The matching value or note line, shortened.
    public let snippet: String
}

public struct ContentSearchResult: Identifiable, Sendable, Equatable {
    public let node: StoreNode
    public let matches: [ContentMatch]
    public var id: StoreNode.ID { node.id }

    public init(node: StoreNode, matches: [ContentMatch]) {
        self.node = node
        self.matches = matches
    }
}

/// Searches inside decrypted entries. Only non-sensitive text is searched (usernames,
/// URLs, other plain fields and notes), never the password line, secret fields or OTP
/// secrets, so a search cannot reveal which entries share a password.
public enum ContentSearch {
    static let snippetLength = 80

    /// Plain-word search: see `matches(in:path:query:now:)`.
    public static func matches(in entry: PassEntry, path: String, terms: [String]) -> [ContentMatch]? {
        matches(in: entry, path: path, query: SearchQuery(terms: terms))
    }

    /// Matches when every word appears in the entry's path or searchable text and every
    /// filter holds. Without filters, at least one word must be in the text (path-only hits
    /// belong to name search). Returns the matching snippets, possibly none (for example for
    /// `-tag:old` alone), or nil for no match.
    public static func matches(in entry: PassEntry, path: String, query: SearchQuery, now: Date = .now) -> [ContentMatch]? {
        guard !query.isEmpty else { return nil }
        let terms = query.terms

        var texts: [(key: String, text: String)] = entry.fields
            .filter { !$0.isSensitive }
            .map { ($0.key, $0.value) }
        texts += entry.notes.split(whereSeparator: \.isNewline)
            .map { ("notes", String($0).trimmingCharacters(in: .whitespaces)) }
            .filter { !$0.1.isEmpty }

        let lowered = texts.map { $0.text.lowercased() }
        let lowerPath = path.lowercased()
        let allFound = terms.allSatisfy { term in lowerPath.contains(term) || lowered.contains { $0.contains(term) } }
        guard allFound else { return nil }

        var filterHits: [(key: String, text: String)] = []
        for clause in query.clauses {
            let (holds, fields) = query.evaluate(clause, entry: entry, path: path, now: now)
            guard holds else { return nil }
            filterHits += fields.map { ($0.key, $0.value) }
        }

        var result: [ContentMatch] = []
        func add(_ key: String, _ text: String) {
            guard !result.contains(where: { $0.fieldKey == key && $0.snippet.hasPrefix(String(text.prefix(snippetLength))) }) else { return }
            let snippet = text.count > snippetLength ? String(text.prefix(snippetLength)) + "…" : text
            result.append(ContentMatch(id: result.count, fieldKey: key, snippet: snippet))
        }
        filterHits.forEach { add($0.key, $0.text) }
        for (index, item) in texts.enumerated() where terms.contains(where: { lowered[index].contains($0) }) {
            add(item.key, item.text)
        }
        if query.clauses.isEmpty && result.isEmpty { return nil }
        return result
    }

    public struct Progress: Sendable {
        public let done: Int
        public let total: Int
    }

    public struct Outcome: Sendable {
        public let results: [ContentSearchResult]
        /// Entries that could not be decrypted (wrong key, binary content is not a failure).
        public let failures: Int
    }

    /// Decrypts every entry and returns the matches. The first entry is decrypted alone so a
    /// passphrase prompt appears once; the rest run a few at a time. Decrypted text is
    /// dropped as soon as each entry has been checked. Cancellation stops the search.
    public static func run(
        entries: [StoreNode],
        query: String,
        decryptor: any EntryDecryptor,
        concurrency: Int = 4,
        onProgress: @escaping @Sendable (Progress) -> Void
    ) async throws -> Outcome {
        let parsed = SearchQuery.parse(query)
        // folder: filters are checked by name first, so those entries are never decrypted.
        let entries = entries.filter { parsed.matchesNameClauses(path: $0.path) }
        guard !parsed.isEmpty, !entries.isEmpty else { return Outcome(results: [], failures: 0) }

        @Sendable func check(_ node: StoreNode) async throws -> ContentSearchResult?? {
            do {
                let data = try await decryptor.decrypt(entry: node.path)
                guard case .text(let entry) = EntryParser.parse(data),
                      let matches = matches(in: entry, path: node.path, query: parsed) else { return .some(nil) }
                return .some(ContentSearchResult(node: node, matches: matches))
            } catch is CancellationError {
                throw CancellationError()
            } catch PassError.cancelled {
                // The user dismissed the passphrase prompt: stop rather than ask again per entry.
                throw CancellationError()
            } catch {
                return .none // failure
            }
        }

        var found: [Int: ContentSearchResult] = [:]
        var failures = 0
        var done = 0

        func record(_ index: Int, _ outcome: ContentSearchResult??) {
            done += 1
            switch outcome {
            case .none: failures += 1
            case .some(.some(let result)): found[index] = result
            case .some(.none): break
            }
            onProgress(Progress(done: done, total: entries.count))
        }

        record(0, try await check(entries[0]))

        try await withThrowingTaskGroup(of: (Int, ContentSearchResult??).self) { group in
            var next = 1
            func addNext() {
                guard next < entries.count else { return }
                let index = next, node = entries[index]
                group.addTask { (index, try await check(node)) }
                next += 1
            }
            for _ in 0..<max(1, concurrency) { addNext() }
            while let (index, outcome) = try await group.next() {
                try Task.checkCancellation()
                record(index, outcome)
                addNext()
            }
        }

        let ordered = found.keys.sorted().compactMap { found[$0] }
        return Outcome(results: ordered, failures: failures)
    }
}
