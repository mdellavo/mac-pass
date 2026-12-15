import CryptoKit
import Foundation

/// Something wrong with an entry, most serious first.
public enum HealthIssue: Int, CaseIterable, Sendable, Comparable, Identifiable {
    case breached, wrongKeys, reused, weak, expired, expiringSoon, old, insecureURL, missingTwoFactor

    public var id: Int { rawValue }
    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    public var title: String {
        switch self {
        case .breached: "Found in breaches"
        case .wrongKeys: "Encrypted for other keys"
        case .reused: "Reused passwords"
        case .weak: "Weak passwords"
        case .expired: "Expired"
        case .expiringSoon: "Expiring soon"
        case .old: "Not changed in a long time"
        case .insecureURL: "Plain http sites"
        case .missingTwoFactor: "One-time codes available"
        }
    }

    public var explanation: String {
        switch self {
        case .breached: "These passwords appear in known data breaches, so attackers try them first. Change them, starting with the most-seen."
        case .wrongKeys: "These entries aren't encrypted for exactly the keys in their folder's .gpg-id: someone removed from the folder may still be able to read them, or someone added can't yet. It happens when entries come from another Mac or are copied in by hand. Re-encrypt the folder to fix it. Checked without decrypting."
        case .reused: "The same password is used for more than one entry. If one site leaks it, the others are exposed too."
        case .weak: "Short or simple passwords that could be guessed. Generate new ones."
        case .expired: "The entry's expires: date has passed."
        case .expiringSoon: "The entry's expires: date is within 30 days."
        case .old: "Not changed in a long time, judging by git history (or the file date without git). Renaming counts as a change."
        case .insecureURL: "The url: uses http://, so the password is sent unencrypted. Check whether the site offers https://."
        case .missingTwoFactor: "These sites are known to support one-time codes from an authenticator app, but the entry has none. From a built-in list of popular sites."
        }
    }
}

/// One entry with at least one issue. Holds names, numbers and labels only: never a password
/// or a hash of one.
public struct HealthFinding: Identifiable, Sendable, Equatable {
    public let node: StoreNode
    public var issues: [HealthIssue: String]
    /// Entries with the same number share a password (numbers are per report).
    public var reuseGroup: Int?
    public var id: StoreNode.ID { node.id }

    public init(node: StoreNode, issues: [HealthIssue: String], reuseGroup: Int? = nil) {
        self.node = node
        self.issues = issues
        self.reuseGroup = reuseGroup
    }
}

public struct HealthReport: Sendable, Equatable {
    public var findings: [HealthFinding]
    public var checked: Int
    public var failures: Int
    public var binary: Int
    /// Set when the breach check was requested but failed; the rest of the report still stands.
    public var breachError: String?
    public var breachChecked: Bool
    /// Hosts from `url:` fields, for site icons (in memory only).
    public var hosts: [String: String]
    public var date: Date
    /// The store's keys that expired or expire soon (`KeyExpiryCheck`).
    public var keyWarnings: [KeyExpiryWarning] = []
    /// For entries with `.wrongKeys`: the folder whose `.gpg-id` applies, to re-encrypt.
    public var keyFolders: [String: String] = [:]

    public func findings(with issue: HealthIssue) -> [HealthFinding] {
        findings.filter { $0.issues[issue] != nil }
            .sorted { lhs, rhs in
                if issue == .reused, lhs.reuseGroup != rhs.reuseGroup { return (lhs.reuseGroup ?? 0) < (rhs.reuseGroup ?? 0) }
                return lhs.node.path.localizedStandardCompare(rhs.node.path) == .orderedAscending
            }
    }

    /// Adds what `RecipientCheck` found, replacing earlier `.wrongKeys` results. Entries not in
    /// `nodes` (gone from the tree) are left out.
    public mutating func setKeyMismatches(_ mismatches: [RecipientCheck.Mismatch], nodes: [String: StoreNode]) {
        for index in findings.indices { findings[index].issues[.wrongKeys] = nil }
        for mismatch in mismatches {
            if let index = findings.firstIndex(where: { $0.node.path == mismatch.entry }) {
                findings[index].issues[.wrongKeys] = mismatch.summary
            } else if let node = nodes[mismatch.entry] {
                findings.append(HealthFinding(node: node, issues: [.wrongKeys: mismatch.summary]))
            }
        }
        findings.removeAll { $0.issues.isEmpty }
        keyFolders = Dictionary(mismatches.map { ($0.entry, $0.keyFolder) }, uniquingKeysWith: { first, _ in first })
    }

    public var issueCounts: [HealthIssue: Int] {
        var counts: [HealthIssue: Int] = [:]
        for finding in findings { for issue in finding.issues.keys { counts[issue, default: 0] += 1 } }
        return counts
    }
}

/// Checks every entry (like pass-audit): decrypts each one, a few at a time, and keeps only what
/// the report needs. Password hashes exist only inside `run`, for reuse and the breach lookup.
public enum HealthAudit {
    public struct Options: Sendable {
        /// Passwords below this estimate are weak.
        public var weakBelowBits: Double = 60
        /// Entries not changed for this long are old.
        public var oldAfterDays: Int = 365
        public var breaches: (any BreachLookup)?

        public init(weakBelowBits: Double = 60, oldAfterDays: Int = 365, breaches: (any BreachLookup)? = nil) {
            self.weakBelowBits = weakBelowBits
            self.oldAfterDays = oldAfterDays
            self.breaches = breaches
        }
    }

    public enum Progress: Sendable {
        case decrypting(done: Int, total: Int)
        case checkingBreaches(done: Int, total: Int)
        case checkingKeys
    }

    /// What one entry contributes. Internal: it holds hashes.
    struct Audited: Sendable {
        let node: StoreNode
        var issues: [HealthIssue: String] = [:]
        var reuseKey: Data?
        var sha1: String?
        var host: String?
    }

    public static func run(
        entries: [StoreNode],
        decryptor: any EntryDecryptor,
        lastChanged: [String: Date],
        options: Options = Options(),
        now: Date = .now,
        concurrency: Int = 4,
        onProgress: @escaping @Sendable (Progress) -> Void
    ) async throws -> HealthReport {
        var audited: [Int: Audited] = [:]
        var failures = 0, binary = 0, done = 0
        let total = entries.count

        enum Outcome: Sendable { case text(Audited), binary, failed }
        @Sendable func check(_ node: StoreNode) async throws -> Outcome {
            do {
                let data = try await decryptor.decrypt(entry: node.path)
                guard case .text(let entry) = EntryParser.parse(data) else { return .binary }
                return .text(audit(entry, node: node, lastChanged: lastChanged[node.path], options: options, now: now))
            } catch is CancellationError {
                throw CancellationError()
            } catch PassError.cancelled {
                throw CancellationError() // the passphrase prompt was dismissed: stop
            } catch {
                return .failed
            }
        }
        func record(_ index: Int, _ outcome: Outcome) {
            done += 1
            switch outcome {
            case .text(let result): audited[index] = result
            case .binary: binary += 1
            case .failed: failures += 1
            }
            onProgress(.decrypting(done: done, total: total))
        }

        if !entries.isEmpty {
            // The first one alone, so a passphrase prompt appears once.
            record(0, try await check(entries[0]))
            try await withThrowingTaskGroup(of: (Int, Outcome).self) { group in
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
        }

        var results = audited.keys.sorted().compactMap { audited[$0] }

        // Reused: group by password hash, numbered in tree order.
        var groups: [Data: [Int]] = [:]
        for (index, result) in results.enumerated() { if let key = result.reuseKey { groups[key, default: []].append(index) } }
        var reuseGroups: [Int: Int] = [:]
        var groupNumber = 0
        for indices in groups.values.filter({ $0.count > 1 }).sorted(by: { $0[0] < $1[0] }) {
            groupNumber += 1
            for index in indices {
                reuseGroups[index] = groupNumber
                let others = indices.count - 1
                results[index].issues[.reused] = "Same password as \(others) other entr\(others == 1 ? "y" : "ies")"
            }
        }

        // Breaches: only hashes leave this function, and only through the lookup.
        var breachError: String?
        if let lookup = options.breaches {
            let hashes = Set(results.compactMap(\.sha1))
            do {
                let counts = try await lookup.counts(for: hashes) { done, total in
                    onProgress(.checkingBreaches(done: done, total: total))
                }
                for index in results.indices {
                    if let hash = results[index].sha1, let count = counts[hash] {
                        results[index].issues[.breached] = "Seen \(count.formatted()) time\(count == 1 ? "" : "s") in breaches"
                    }
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                breachError = error.localizedDescription
            }
        }

        let findings = results.enumerated().compactMap { index, result -> HealthFinding? in
            result.issues.isEmpty ? nil : HealthFinding(node: result.node, issues: result.issues, reuseGroup: reuseGroups[index])
        }
        var hosts: [String: String] = [:]
        for result in results { if let host = result.host { hosts[result.node.path] = host } }
        return HealthReport(findings: findings, checked: results.count, failures: failures, binary: binary,
                            breachError: breachError, breachChecked: options.breaches != nil && breachError == nil,
                            hosts: hosts, date: now)
    }

    /// The checks that need only this entry.
    static func audit(_ entry: PassEntry, node: StoreNode, lastChanged: Date?, options: Options, now: Date) -> Audited {
        var result = Audited(node: node)
        let password = entry.password
        if !password.isEmpty {
            let (_, bits) = PasswordStrength.estimate(password)
            if bits < options.weakBelowBits { result.issues[.weak] = "About \(Int(bits)) bits (estimate)" }
            result.reuseKey = Data(SHA256.hash(data: Data(password.utf8)))
            if options.breaches != nil { result.sha1 = PasswordHash.sha1(password) }
        }

        switch entry.expiryStatus(now: now) {
        case .expired(let days): result.issues[.expired] = days == 0 ? "Expired" : "Expired \(days) day\(days == 1 ? "" : "s") ago"
        case .expiresToday: result.issues[.expiringSoon] = "Expires today"
        case .expiringSoon(let days): result.issues[.expiringSoon] = "Expires in \(days) day\(days == 1 ? "" : "s")"
        default: break
        }

        if !password.isEmpty, let lastChanged {
            let days = Calendar.current.dateComponents([.day], from: lastChanged, to: now).day ?? 0
            if days >= options.oldAfterDays {
                result.issues[.old] = "Last changed \(lastChanged.formatted(.relative(presentation: .named)))"
            }
        }

        let url = entry.url?.value
        let host = url.flatMap(SiteHost.from(url:)) ?? SiteHost.guess(fromEntryName: node.name)
        result.host = url.flatMap(SiteHost.from(url:))
        if let url, SiteHost.isInsecure(url: url), let host, !SiteHost.isLocal(host) {
            result.issues[.insecureURL] = "Uses http://\(host)"
        }
        if entry.otp == nil, let host, TwoFactorSites.supportsOneTimeCodes(host) {
            result.issues[.missingTwoFactor] = "\(host) supports one-time codes"
        }
        return result
    }
}

extension GitInfo {
    /// When each file in the store last changed, from one pass over `git log` (newest first).
    /// Keys are entry paths (no `.gpg`). Empty without git.
    public static func lastChangeDates(configuration: PassConfiguration) async -> [String: Date] {
        guard let output = await git(["-c", "core.quotepath=off", "log", "--format=@%ct", "--name-only", "--", "."],
                                     configuration: configuration) else { return [:] }
        let prefix = (await git(["rev-parse", "--show-prefix"], configuration: configuration) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return parseLastChanges(output, prefix: prefix)
    }

    static func parseLastChanges(_ output: String, prefix: String) -> [String: Date] {
        var dates: [String: Date] = [:]
        var current: Date?
        for line in output.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("@"), let seconds = TimeInterval(line.dropFirst()) {
                current = Date(timeIntervalSince1970: seconds)
            } else if let current, line.hasPrefix(prefix), line.hasSuffix(".gpg") {
                let path = String(line.dropFirst(prefix.count).dropLast(4))
                if dates[path] == nil { dates[path] = current }
            }
        }
        return dates
    }
}
