import Foundation

/// The git state of one entry or folder, as shown in the tree. Ordered by importance: a folder
/// shows the most important state of anything inside it.
public enum GitFileState: Int, Sendable, Comparable, CaseIterable {
    /// Committed locally but not pushed to the upstream branch.
    case unpushed = 1
    /// New and not committed (untracked or staged).
    case added
    /// Changed, renamed or deleted and not committed.
    case modified
    /// Unmerged after a merge or rebase stopped.
    case conflicted

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    public var label: String {
        switch self {
        case .unpushed: "Committed, not pushed"
        case .added: "New, not committed"
        case .modified: "Changed, not committed"
        case .conflicted: "Merge conflict"
        }
    }
}

/// Git states for the tree, keyed by sidebar id (entry path, or folder path ending in `/`).
public struct GitTreeStatus: Sendable, Equatable {
    public private(set) var states: [String: GitFileState] = [:]

    public init() {}

    public subscript(id: String) -> GitFileState? { states[id] }
    public var isEmpty: Bool { states.isEmpty }

    /// Records a store-relative file path (`web/github.gpg`, `web/.gpg-id`). An entry gets the
    /// state itself; every folder above it gets the state if it is more important.
    mutating func record(file: String, _ state: GitFileState) {
        var components = file.split(separator: "/").map(String.init)
        guard let last = components.popLast() else { return }
        if last.hasSuffix(".gpg"), last.count > 4 {
            let id = (components + [String(last.dropLast(4))]).joined(separator: "/")
            raise(id, state)
        }
        while !components.isEmpty {
            raise(components.joined(separator: "/") + "/", state)
            components.removeLast()
        }
    }

    private mutating func raise(_ id: String, _ state: GitFileState) {
        if let existing = states[id], existing >= state { return }
        states[id] = state
    }

    /// Builds the tree status from `git status --porcelain=v1 -z` output and the files touched by
    /// unpushed commits (`git log --name-only -z`). `prefix` is the store's path inside the
    /// repository (`git rev-parse --show-prefix`), usually empty.
    public static func parse(porcelain: Data, unpushedFiles: Data = Data(), prefix: String = "") -> GitTreeStatus {
        var status = GitTreeStatus()
        func storeRelative(_ path: Substring) -> String? {
            guard path.hasPrefix(prefix) else { return nil }
            let relative = String(path.dropFirst(prefix.count))
            return relative.isEmpty ? nil : relative
        }

        for file in String(decoding: unpushedFiles, as: UTF8.self).split(whereSeparator: { $0 == "\0" || $0 == "\n" }) {
            if let path = storeRelative(file) { status.record(file: path, .unpushed) }
        }

        let records = String(decoding: porcelain, as: UTF8.self).split(separator: "\0", omittingEmptySubsequences: false)
        var index = 0
        while index < records.count {
            let record = records[index]
            index += 1
            guard record.count > 3 else { continue }
            let x = record[record.startIndex]
            let y = record[record.index(after: record.startIndex)]
            let path = record.dropFirst(3)
            // Renames and copies are followed by the original path, which also changed.
            if x == "R" || x == "C" {
                if index < records.count, let original = storeRelative(records[index]) {
                    status.record(file: original, .modified)
                }
                index += 1
            }
            guard let relative = storeRelative(path) else { continue }
            let state: GitFileState
            if x == "U" || y == "U" || (x == "A" && y == "A") || (x == "D" && y == "D") {
                state = .conflicted
            } else if x == "?" || x == "A" {
                state = .added
            } else {
                state = .modified
            }
            status.record(file: relative, state)
        }
        return status
    }
}

/// Why a git command failed, in words someone can act on.
public enum GitSyncError: Error, Sendable, Equatable, LocalizedError {
    case notARepository
    case nothingToCommit
    case noUpstream
    case diverged
    case pushRejected
    case authentication(String)
    case network(String)
    case timedOut
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .notARepository: "The password store is not a git repository."
        case .nothingToCommit: "There are no changes to commit."
        case .noUpstream: "This branch has no remote branch to push to or pull from."
        case .diverged: "The store and its remote have both changed."
        case .pushRejected: "The remote has changes you don’t have yet."
        case .authentication(let message): message.isEmpty ? "The remote refused your credentials." : message
        case .network(let message): message.isEmpty ? "The remote could not be reached." : message
        case .timedOut: "Git took too long and was stopped."
        case .failed(let message): message
        }
    }

    public var recoverySuggestion: String? {
        switch self {
        case .notARepository: "Run pass git init in Terminal to start tracking the store with git."
        case .noUpstream: "Set one in Terminal, for example: pass git push -u origin main"
        case .diverged: "Pull and merge in Terminal with pass git pull, then refresh. Pass for macOS only pulls when it can fast-forward."
        case .pushRejected: "Pull first, then push again."
        case .authentication: "Pass for macOS can’t ask for a password. Use an SSH key loaded in ssh-agent or the macOS keychain, or a git credential helper."
        case .network: "Check your connection and the remote’s address (pass git remote -v)."
        case .timedOut: "Check your connection. If the remote asks for a password or a host key confirmation, run the command once in Terminal."
        default: nil
        }
    }

    /// Classifies git's English stderr.
    static func classify(_ stderr: String) -> GitSyncError {
        let text = stderr.lowercased()
        let lastLine = stderr.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .last { !$0.isEmpty && !$0.hasPrefix("hint:") } ?? ""
        if text.contains("not a git repository") { return .notARepository }
        if text.contains("nothing to commit") || text.contains("no changes added to commit") { return .nothingToCommit }
        if text.contains("no upstream") || text.contains("has no upstream branch")
            || text.contains("there is no tracking information") { return .noUpstream }
        if text.contains("not possible to fast-forward") || text.contains("diverging branches")
            || text.contains("divergent branches") { return .diverged }
        if text.contains("[rejected]") || text.contains("non-fast-forward") || text.contains("fetch first") { return .pushRejected }
        if text.contains("permission denied") || text.contains("authentication failed")
            || text.contains("could not read username") || text.contains("host key verification failed") {
            return .authentication(lastLine)
        }
        if text.contains("could not resolve host") || text.contains("connection refused")
            || text.contains("operation timed out") || text.contains("network is unreachable")
            || text.contains("could not read from remote repository") {
            return .network(lastLine)
        }
        return .failed(lastLine.isEmpty ? "Git failed." : lastLine)
    }
}

/// Commits, fetches, pulls and pushes the store's git repository. These are the only git
/// commands that write; everything else goes through the read-only `GitInfo`.
///
/// Git can't prompt here (no terminal): `GIT_TERMINAL_PROMPT=0`, SSH in batch mode unless the
/// user set `GIT_SSH_COMMAND`, and no editor. Pulls only fast-forward, so the store is never left
/// mid-merge; network commands are stopped after `networkTimeout`.
public struct GitSync: Sendable {
    public let configuration: PassConfiguration
    public var networkTimeout: Duration = .seconds(90)

    public init(configuration: PassConfiguration) {
        self.configuration = configuration
    }

    /// Per-file states for the tree. Read-only: takes no locks.
    public static func treeStatus(configuration: PassConfiguration) async -> GitTreeStatus? {
        guard let porcelain = try? await GitInfo.gitData(
            ["-c", "core.quotepath=off", "status", "--porcelain=v1", "-z", "--untracked-files=all"],
            configuration: configuration) else { return nil }
        let prefix = (await GitInfo.git(["rev-parse", "--show-prefix"], configuration: configuration) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // Fails without an upstream (or without commits): then nothing counts as unpushed.
        let unpushed = (try? await GitInfo.gitData(
            ["-c", "core.quotepath=off", "log", "--name-only", "--format=", "-z", "@{upstream}..HEAD"],
            configuration: configuration)) ?? Data()
        return GitTreeStatus.parse(porcelain: porcelain, unpushedFiles: unpushed, prefix: prefix)
    }

    /// The uncommitted changes, as `git status --short` lines, for the commit sheet.
    public func pendingChanges() async throws -> [String] {
        let data = try await run(["-c", "core.quotepath=off", "status", "--short", "--untracked-files=all"], network: false)
        return String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).map(String.init)
    }

    /// Stages everything in the store and commits it.
    public func commitAll(message: String) async throws {
        let message = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { throw GitSyncError.failed("Enter a commit message.") }
        _ = try await run(["add", "--all", "--", "."], network: false)
        // The message is not secret, but goes through stdin anyway, so it never shows up in ps.
        _ = try await run(["commit", "--quiet", "--file=-"], network: false, input: Data(message.utf8))
    }

    public func fetch() async throws {
        _ = try await run(["fetch", "--quiet"], network: true)
    }

    /// Fetches and fast-forwards. Throws `diverged` rather than merging.
    public func pull() async throws {
        _ = try await run(["pull", "--ff-only", "--quiet"], network: true)
    }

    public func push() async throws {
        _ = try await run(["push", "--quiet"], network: true)
    }

    /// What `sync` did.
    public struct SyncResult: Sendable, Equatable {
        public let pulled: Int
        public let pushed: Int
    }

    /// Pull, then push, as one step: fetches, fast-forwards over the remote's new commits (never
    /// merges: diverged histories stop here, before anything is pushed), then pushes local commits.
    public func sync() async throws -> SyncResult {
        guard (try? await text(["rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{upstream}"])) != nil else {
            throw GitSyncError.noUpstream
        }
        try await fetch()
        let behind = Int(try await text(["rev-list", "--count", "HEAD..@{upstream}"])) ?? 0
        let ahead = Int(try await text(["rev-list", "--count", "@{upstream}..HEAD"])) ?? 0
        if behind > 0 && ahead > 0 { throw GitSyncError.diverged }
        if behind > 0 { try await pull() }
        if ahead > 0 { try await push() }
        return SyncResult(pulled: behind, pushed: ahead)
    }

    /// Clones `remote` into the configuration's store folder (see `StoreSetup.clone`). Remote
    /// helpers such as `ext::` are refused here too.
    func clone(_ remote: String) async throws {
        let destination = configuration.storeURL
        _ = try await run(["-c", "protocol.ext.allow=never", "clone", "--quiet", "--", remote, destination.path],
                          network: true, directory: destination.deletingLastPathComponent())
    }

    func run(_ arguments: [String], network: Bool, input: Data? = nil,
             environment extra: [String: String] = [:], directory: URL? = nil) async throws -> Data {
        guard let git = configuration.tools.git else { throw PassError.toolMissing("git") }
        var env = configuration.processEnvironment().merging(extra) { _, new in new }
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["GIT_EDITOR"] = "true"
        env["GIT_MERGE_AUTOEDIT"] = "no"
        env.removeValue(forKey: "GIT_ASKPASS")
        env.removeValue(forKey: "SSH_ASKPASS")
        if env["GIT_SSH_COMMAND"] == nil { env["GIT_SSH_COMMAND"] = "ssh -o BatchMode=yes" }
        let arguments = ["-C", (directory ?? configuration.storeURL).path] + arguments
        let environment = env

        let result: ProcessResult
        if network {
            let timeout = networkTimeout
            result = try await withThrowingTaskGroup(of: ProcessResult?.self) { group in
                group.addTask { try await ProcessRunner.run(git, arguments: arguments, environment: environment, input: input) }
                group.addTask { try await Task.sleep(for: timeout); return nil }
                defer { group.cancelAll() }
                guard let first = try await group.next(), let result = first else { throw GitSyncError.timedOut }
                return result
            }
        } else {
            result = try await ProcessRunner.run(git, arguments: arguments, environment: environment, input: input)
        }
        guard result.status == 0 else {
            // `git commit` with nothing staged reports on stdout.
            throw GitSyncError.classify(result.stderrText + "\n" + result.stdoutText)
        }
        return result.stdout
    }
}
