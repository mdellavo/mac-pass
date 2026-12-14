import Foundation

/// Read-only git information about the store. Never fetches, pulls or pushes.
public enum GitInfo {
    public struct Commit: Sendable, Equatable {
        public let hash: String
        public let author: String
        public let date: Date
        public let subject: String
    }

    public struct Status: Sendable, Equatable {
        /// `nil` on a detached HEAD.
        public let branch: String?
        /// Commits not yet pushed / not yet pulled, as of the last fetch. `nil` without an upstream.
        public let ahead: Int?
        public let behind: Int?
        /// Uncommitted changes (modified or untracked files).
        public let changes: Int
        public let lastCommitDate: Date?
    }

    /// The store's git status, or `nil` if it is not a git repository (or git is missing).
    public static func status(configuration: PassConfiguration) async -> Status? {
        guard let output = await git(["status", "--porcelain=v2", "--branch"], configuration: configuration) else {
            return nil
        }
        var status = parseStatus(output)
        if let dateText = await git(["log", "-1", "--format=%cI"], configuration: configuration) {
            status = Status(branch: status.branch, ahead: status.ahead, behind: status.behind, changes: status.changes,
                            lastCommitDate: parseDate(dateText.trimmingCharacters(in: .whitespacesAndNewlines)))
        }
        return status
    }

    /// The last commit that touched an entry's file.
    public static func lastCommit(forEntry entryPath: String, configuration: PassConfiguration) async -> Commit? {
        guard let file = try? StorePaths.fileURL(forEntry: entryPath, in: configuration.storeURL),
              let output = await git(["log", "-1", "--format=%h%x00%an%x00%cI%x00%s", "--", file.path],
                                     configuration: configuration)
        else { return nil }
        return parseCommit(output)
    }

    /// One commit waiting to be pulled or pushed, with the entries it touches (names only).
    public struct PendingCommit: Identifiable, Sendable, Equatable {
        public let hash: String
        public let shortHash: String
        public let author: String
        public let date: Date
        public let subject: String
        public let files: [FileChange]
        public var id: String { hash }
    }

    /// A file a commit changed, relative to the store. Entries drop their `.gpg` extension.
    public struct FileChange: Sendable, Equatable, Hashable {
        public enum Kind: Sendable, Equatable { case added, modified, deleted, renamed }
        public let kind: Kind
        /// Store-relative: `web/github` for an entry, `web/.gpg-id` for any other file.
        public let path: String
        /// The old path of a rename.
        public let oldPath: String?
        public let isEntry: Bool
    }

    /// Commits on the remote branch not in the store (`incoming`), and the other way round
    /// (`outgoing`), as of the last fetch. Only `git log`: nothing is decrypted.
    public struct PendingChanges: Sendable, Equatable {
        /// e.g. `origin/main`.
        public let upstream: String
        public let incoming: [PendingCommit]
        public let outgoing: [PendingCommit]
        /// Totals, which can be more than the lists hold (`limit`).
        public let incomingCount: Int
        public let outgoingCount: Int
    }

    /// `nil` without a remote branch.
    public static func pendingChanges(configuration: PassConfiguration, limit: Int = 100) async -> PendingChanges? {
        guard let upstream = await git(["rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{upstream}"],
                                       configuration: configuration)?
            .trimmingCharacters(in: .whitespacesAndNewlines), !upstream.isEmpty else { return nil }
        func commits(_ range: String) async -> (list: [PendingCommit], count: Int)? {
            // --relative: paths relative to the store (which may be a folder inside the repository),
            // and only changes inside it.
            guard let log = await git(["-c", "core.quotePath=false", "log", "-n", String(limit), "--relative",
                                       "--name-status", "--no-color", "--format=%x1e%H%x00%h%x00%an%x00%cI%x00%s", range],
                                      configuration: configuration),
                  let count = await git(["rev-list", "--count", range], configuration: configuration)
            else { return nil }
            return (parsePendingCommits(log), Int(count.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0)
        }
        guard let incoming = await commits("HEAD..@{upstream}"),
              let outgoing = await commits("@{upstream}..HEAD") else { return nil }
        return PendingChanges(upstream: upstream, incoming: incoming.list, outgoing: outgoing.list,
                              incomingCount: incoming.count, outgoingCount: outgoing.count)
    }

    static func parsePendingCommits(_ output: String) -> [PendingCommit] {
        output.split(separator: "\u{1e}").compactMap { record in
            let lines = record.split(whereSeparator: \.isNewline)
            guard let header = lines.first else { return nil }
            let parts = header.split(separator: "\0", omittingEmptySubsequences: false)
            guard parts.count == 5, let date = parseDate(String(parts[3])) else { return nil }
            let files = lines.dropFirst().compactMap { line -> FileChange? in
                let columns = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
                guard columns.count >= 2, let letter = columns[0].first else { return nil }
                let kind: FileChange.Kind
                switch letter {
                case "A", "C": kind = .added
                case "D": kind = .deleted
                case "R": kind = .renamed
                default: kind = .modified
                }
                let path = columns[columns.count - 1]
                let isEntry = path.hasSuffix(".gpg") && !(path as NSString).lastPathComponent.hasPrefix(".")
                func name(_ file: String) -> String {
                    file.hasSuffix(".gpg") && !(file as NSString).lastPathComponent.hasPrefix(".") ? String(file.dropLast(4)) : file
                }
                return FileChange(kind: kind, path: name(path),
                                  oldPath: kind == .renamed && columns.count >= 3 ? name(columns[1]) : nil,
                                  isEntry: isEntry)
            }
            return PendingCommit(hash: String(parts[0]), shortHash: String(parts[1]), author: String(parts[2]),
                                 date: date, subject: String(parts[4]), files: files)
        }
    }

    static func parseStatus(_ output: String) -> Status {
        var branch: String?
        var ahead: Int?
        var behind: Int?
        var changes = 0
        for line in output.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("# branch.head ") {
                let head = String(line.dropFirst("# branch.head ".count))
                branch = head == "(detached)" ? nil : head
            } else if line.hasPrefix("# branch.ab ") {
                let parts = line.dropFirst("# branch.ab ".count).split(separator: " ")
                if parts.count == 2 {
                    ahead = Int(parts[0].dropFirst())
                    behind = Int(parts[1].dropFirst())
                }
            } else if !line.hasPrefix("#") {
                changes += 1
            }
        }
        return Status(branch: branch, ahead: ahead, behind: behind, changes: changes, lastCommitDate: nil)
    }

    static func parseCommit(_ output: String) -> Commit? {
        let parts = output.trimmingCharacters(in: .newlines).split(separator: "\0", omittingEmptySubsequences: false)
        guard parts.count == 4, let date = parseDate(String(parts[2])) else { return nil }
        return Commit(hash: String(parts[0]), author: String(parts[1]), date: date, subject: String(parts[3]))
    }

    static func parseDate(_ text: String) -> Date? {
        try? Date(text, strategy: .iso8601)
    }

    static func git(_ arguments: [String], configuration: PassConfiguration) async -> String? {
        (try? await gitData(arguments, configuration: configuration)).map { String(decoding: $0, as: UTF8.self) }
    }

    /// Runs a read-only git command in the store and returns its output.
    static func gitData(_ arguments: [String], configuration: PassConfiguration) async throws -> Data {
        guard let git = configuration.tools.git else { throw PassError.toolMissing("git") }
        var env = configuration.processEnvironment()
        env["GIT_OPTIONAL_LOCKS"] = "0" // read-only: never take index.lock
        env["GIT_TERMINAL_PROMPT"] = "0"
        let result = try await ProcessRunner.run(
            git, arguments: ["-C", configuration.storeURL.path] + arguments, environment: env)
        guard result.status == 0 else {
            throw PassError.commandFailed(status: result.status, message: result.stderrText
                .split(whereSeparator: \.isNewline).last.map(String.init) ?? "")
        }
        return result.stdout
    }
}
