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

    private static func git(_ arguments: [String], configuration: PassConfiguration) async -> String? {
        guard let git = configuration.tools.git else { return nil }
        var env = configuration.processEnvironment()
        env["GIT_OPTIONAL_LOCKS"] = "0" // read-only: never take index.lock
        env["GIT_TERMINAL_PROMPT"] = "0"
        guard let result = try? await ProcessRunner.run(
            git, arguments: ["-C", configuration.storeURL.path] + arguments, environment: env),
            result.status == 0
        else { return nil }
        return result.stdoutText
    }
}
