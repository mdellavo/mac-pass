import Foundation

/// Why a deleted entry can't be scrubbed from history right now.
public enum ScrubError: Error, Sendable, Equatable, LocalizedError {
    case uncommittedChanges
    case behindUpstream(Int)
    case operationInProgress
    case detachedHead
    case nothingToScrub
    case stillInHistory
    case leaseRejected

    public var errorDescription: String? {
        switch self {
        case .uncommittedChanges: "The store has uncommitted changes."
        case .behindUpstream(let count): "The remote has \(count) commit\(count == 1 ? "" : "s") you haven’t pulled."
        case .operationInProgress: "A git merge, rebase or cherry-pick is in progress in the store."
        case .detachedHead: "The store isn’t on a branch (detached HEAD)."
        case .nothingToScrub: "This entry is no longer in the store’s history."
        case .stillInHistory: "Git finished, but the entry is still in the history. Nothing was pushed."
        case .leaseRejected: "The remote branch changed since the history was rewritten."
        }
    }

    public var recoverySuggestion: String? {
        switch self {
        case .uncommittedChanges: "Commit or discard them first (Git ▸ Commit Changes…)."
        case .behindUpstream: "Pull first, so the rewritten history includes those commits."
        case .operationInProgress: "Finish or abort it in Terminal, then try again."
        case .detachedHead: "Check out a branch in Terminal, for example: pass git checkout main"
        case .leaseRejected: "Someone pushed to it meanwhile. Nothing was overwritten. Fetch, then decide in Terminal how to combine the histories."
        default: nil
        }
    }
}

/// What permanently deleting an entry would do. Built by `GitSync.planScrub`.
public struct ScrubPlan: Sendable, Equatable {
    /// Repository-relative paths (`.gpg` files) to remove from every commit: the deleted entry's
    /// path and earlier names it had through `pass mv`.
    public let paths: [String]
    /// Earlier names that a current entry uses now; they are left alone.
    public let skippedInUse: [String]
    /// Local commits (branches and tags) that contain the entry and will be rewritten.
    public let commitsToRewrite: Int
    public let branch: String
    /// The remote branch, e.g. `origin/main`, if the branch has one.
    public let upstream: String?
    /// The pending force push, when the remote branch also has the entry.
    public let forcePush: ForcePush?
}

/// A force push of rewritten history, pinned to the remote commit seen before the rewrite
/// (`--force-with-lease`), so it fails instead of overwriting anything pushed since.
public struct ForcePush: Codable, Sendable, Equatable {
    public let remote: String
    /// The remote's ref, e.g. `refs/heads/main`.
    public let remoteRef: String
    public let localBranch: String
    /// The remote branch's commit when the history was rewritten.
    public let expected: String
    /// Repository paths that were scrubbed, to check the remote afterwards.
    public let paths: [String]

    public var upstreamName: String {
        remote + "/" + (remoteRef.hasPrefix("refs/heads/") ? String(remoteRef.dropFirst("refs/heads/".count)) : remoteRef)
    }
}

public struct ScrubResult: Sendable, Equatable {
    /// How many commits disappeared (they only added, changed or deleted the entry).
    public let removedCommits: Int
    public let forcePush: ForcePush?
}

/// Permanently deleting a deleted entry: the only place the app rewrites git history.
extension GitSync {
    /// Checks the store can be rewritten safely and works out what would change. Read-only.
    public func planScrub(_ entry: DeletedEntry) async throws -> ScrubPlan {
        let gitDir = URL(fileURLWithPath: try await text(["rev-parse", "--absolute-git-dir"]))
        for marker in ["MERGE_HEAD", "rebase-merge", "rebase-apply", "CHERRY_PICK_HEAD", "REVERT_HEAD"]
        where FileManager.default.fileExists(atPath: gitDir.appendingPathComponent(marker).path) {
            throw ScrubError.operationInProgress
        }
        guard let branch = try? await text(["symbolic-ref", "--short", "-q", "HEAD"]), !branch.isEmpty else {
            throw ScrubError.detachedHead
        }
        if !(try await text(["status", "--porcelain", "--untracked-files=no"])).isEmpty { throw ScrubError.uncommittedChanges }

        // The entry's names over time: follow pass mv ("Rename a to b.") back, but never a copy's source.
        var names: [String] = [entry.lastVersion.repositoryPath]
        var entryPath = entry.path
        var revision = entry.lastVersion.hash
        for _ in 0..<20 {
            guard let file = try? StorePaths.fileURL(forEntry: entryPath, in: configuration.storeURL) else { break }
            let log = try await text(["-c", "core.quotePath=false", "log", "--follow", "--name-status",
                                "--format=%x1e%H%x00%h%x00%an%x00%cI%x00%s", revision, "--", file.path])
            let records = EntryHistory.parseRecords(log)
            for record in records where !names.contains(record.version.repositoryPath) {
                names.append(record.version.repositoryPath)
            }
            guard let oldest = records.last, oldest.status == "A", oldest.version.subject.hasPrefix("Rename "),
                  let source = EntryHistory.renameSource(subject: oldest.version.subject, target: entryPath) else { break }
            entryPath = source
            revision = oldest.version.hash + "^"
        }
        names = names.filter { $0.hasSuffix(".gpg") && !$0.hasPrefix("/") && !$0.split(separator: "/").contains("..") }

        // Never touch a name a current entry uses: removing it from every commit would delete it.
        let inUse = Set(try await text(["-c", "core.quotePath=false", "ls-tree", "-r", "--name-only", "HEAD", "--"] + names)
            .split(whereSeparator: \.isNewline).map(String.init))
        let paths = names.filter { !inUse.contains($0) }
        guard !paths.isEmpty else { throw ScrubError.nothingToScrub }
        let literal = ["GIT_LITERAL_PATHSPECS": "1"]
        let commits = Int(try await text(["rev-list", "--count", "--branches", "--tags", "--"] + paths, environment: literal)) ?? 0

        var upstream: String?
        var forcePush: ForcePush?
        if let name = try? await text(["rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{upstream}"]), !name.isEmpty {
            upstream = name
            let behind = Int(try await text(["rev-list", "--count", "HEAD..@{upstream}"])) ?? 0
            if behind > 0 { throw ScrubError.behindUpstream(behind) }
            let remoteHas = (Int(try await text(["rev-list", "--count", "@{upstream}", "--"] + paths, environment: literal)) ?? 0) > 0
            if remoteHas,
               let remote = try? await text(["config", "branch.\(branch).remote"]),
               let remoteRef = try? await text(["config", "branch.\(branch).merge"]) {
                forcePush = ForcePush(remote: remote, remoteRef: remoteRef, localBranch: branch,
                                      expected: try await text(["rev-parse", "@{upstream}"]), paths: paths)
            }
        }
        if commits == 0 && forcePush == nil { throw ScrubError.nothingToScrub }
        return ScrubPlan(paths: paths, skippedInUse: names.filter(inUse.contains), commitsToRewrite: commits,
                         branch: branch, upstream: upstream, forcePush: forcePush)
    }

    /// Removes `plan.paths` from every commit on local branches and tags (`git filter-branch`,
    /// dropping commits left empty), then deletes the backup refs, expires the reflogs and prunes,
    /// so the old objects are gone from this repository. Doesn't push.
    public func scrub(_ plan: ScrubPlan) async throws -> ScrubResult {
        // Checked again: the store may have changed while the confirmation was open.
        if !(try await text(["status", "--porcelain", "--untracked-files=no"])).isEmpty { throw ScrubError.uncommittedChanges }
        let before = Int(try await text(["rev-list", "--count", "--branches", "--tags"])) ?? 0
        var environment = ["FILTER_BRANCH_SQUELCH_WARNING": "1", "GIT_LITERAL_PATHSPECS": "1"]
        // Paths reach the filter's shell as variables, never as code.
        var quoted: [String] = []
        for (index, path) in plan.paths.enumerated() {
            environment["PASS_MACOS_SCRUB_\(index)"] = path
            quoted.append("\"$PASS_MACOS_SCRUB_\(index)\"")
        }
        if plan.commitsToRewrite > 0 {
            _ = try await run(["filter-branch", "--force",
                               "--index-filter", "git rm --cached --ignore-unmatch --quiet -- " + quoted.joined(separator: " "),
                               "--prune-empty", "--tag-name-filter", "cat", "--", "--branches", "--tags"],
                              network: false, environment: environment)
        }
        try await removeBackupsAndPrune()
        let remaining = Int(try await text(["rev-list", "--count", "--branches", "--tags", "--"] + plan.paths,
                                     environment: ["GIT_LITERAL_PATHSPECS": "1"])) ?? 0
        guard remaining == 0 else { throw ScrubError.stillInHistory }
        let after = Int(try await text(["rev-list", "--count", "--branches", "--tags"])) ?? 0
        return ScrubResult(removedCommits: max(0, before - after), forcePush: plan.forcePush)
    }

    /// Replaces the remote branch with the rewritten one, only if it is still where it was before
    /// the rewrite. Then prunes again, since the old remote-tracking commits are now unreachable.
    public func forcePush(_ push: ForcePush) async throws {
        do {
            _ = try await run(["push", "--quiet", "--force-with-lease=\(push.remoteRef):\(push.expected)",
                               push.remote, "refs/heads/\(push.localBranch):\(push.remoteRef)"], network: true)
        } catch GitSyncError.pushRejected {
            throw ScrubError.leaseRejected
        } catch GitSyncError.failed(let message) where message.contains("stale info") {
            throw ScrubError.leaseRejected
        }
        try await removeBackupsAndPrune()
    }

    private func removeBackupsAndPrune() async throws {
        for ref in try await text(["for-each-ref", "--format=%(refname)", "refs/original/"]).split(whereSeparator: \.isNewline) {
            _ = try await run(["update-ref", "-d", String(ref)], network: false)
        }
        _ = try await run(["reflog", "expire", "--expire=now", "--expire-unreachable=now", "--all"], network: false)
        _ = try await run(["gc", "--prune=now", "--quiet"], network: false)
    }

    /// Runs a local git command and returns its trimmed output.
    func text(_ arguments: [String], environment: [String: String] = [:]) async throws -> String {
        String(decoding: try await run(arguments, network: false, environment: environment), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
