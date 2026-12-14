import Foundation

/// Why a deleted entry can't be scrubbed from history right now.
public enum ScrubError: Error, Sendable, Equatable, LocalizedError {
    case uncommittedChanges
    case behindUpstream(Int)
    case operationInProgress
    case detachedHead
    case nothingToScrub
    /// Other branches, tags, remote branches or stashes contain the entry; only the current
    /// branch is rewritten, so it would survive there.
    case elsewhere([String])
    /// The store or its remote changed after the plan was made.
    case storeChanged
    /// Another entry used one of these names at another time: removing the name from every commit
    /// would erase that entry's history too.
    case nameReused([String])
    /// The remote couldn't be reached to check for new commits.
    case cantCheckRemote(String)
    /// History was rewritten, but a later step failed. The rewrite still needs pushing.
    case incomplete(String)
    case leaseRejected

    public var errorDescription: String? {
        switch self {
        case .uncommittedChanges: "The store has uncommitted changes."
        case .behindUpstream(let count): "The remote has \(count) commit\(count == 1 ? "" : "s") you haven’t pulled."
        case .operationInProgress: "A git merge, rebase or cherry-pick is in progress in the store."
        case .detachedHead: "The store isn’t on a branch (detached HEAD)."
        case .nothingToScrub: "This entry is no longer in the store’s history."
        case .elsewhere(let refs): "The entry is also in \(refs.joined(separator: ", ")). Pass for macOS only rewrites the current branch, so it would stay there."
        case .storeChanged: "The store or its remote changed while this was open."
        case .nameReused(let names): "Another entry also used the name \(names.joined(separator: ", ")) at some point, and its history would be erased too."
        case .cantCheckRemote(let message): "The remote couldn’t be reached to check for new commits. \(message)"
        case .incomplete(let message): "The history was rewritten, but cleaning up afterwards failed: \(message)"
        case .leaseRejected: "The remote branch changed since the history was rewritten."
        }
    }

    public var recoverySuggestion: String? {
        switch self {
        case .uncommittedChanges: "Commit or discard them first (Git ▸ Commit Changes…)."
        case .behindUpstream: "Pull first, so the rewritten history includes those commits."
        case .operationInProgress: "Finish or abort it in Terminal, then try again."
        case .detachedHead: "Check out a branch in Terminal, for example: pass git checkout main"
        case .elsewhere: "Delete those branches, tags or stashes first (or remove the entry from them in Terminal), then try again."
        case .storeChanged: "Nothing was changed. Try again to see the current plan."
        case .nameReused: "Nothing was changed. Pass for macOS only erases names that belonged to this entry alone; use git filter-repo in Terminal for this one."
        case .cantCheckRemote: "Nothing was changed. Try again when the remote can be reached."
        case .incomplete: "Use Git ▸ Force Push Rewritten History to update the remote, then run git gc in Terminal to remove the old objects."
        case .leaseRejected: "Someone pushed to it meanwhile. Nothing was overwritten. Fetch, then decide in Terminal how to combine the histories."
        default: nil
        }
    }
}

/// What permanently deleting an entry would do. Built by `GitSync.planScrub`.
public struct ScrubPlan: Sendable, Equatable {
    /// Repository-relative paths (`.gpg` files) to remove from every commit of the current branch:
    /// the deleted entry's path and earlier names it had through `pass mv`.
    public let paths: [String]
    /// Earlier names that a current entry uses now; they are left alone.
    public let skippedInUse: [String]
    /// Commits on the current branch that contain the entry and will be rewritten.
    public let commitsToRewrite: Int
    /// The only branch that is rewritten.
    public let branch: String
    /// The branch's commit when the plan was made; the rewrite refuses if it moved.
    public let head: String
    /// The remote branch, e.g. `origin/main`, if the branch has one.
    public let upstream: String?
    /// The remote branch's commit after fetching, when the plan was made.
    public let upstreamHead: String?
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

    /// The local remote-tracking ref, e.g. `refs/remotes/origin/main`.
    var trackingRef: String { "refs/remotes/" + upstreamName }
}

public struct ScrubResult: Sendable, Equatable {
    /// How many commits disappeared (they only added, changed or deleted the entry).
    public let removedCommits: Int
    public let forcePush: ForcePush?
}

/// Permanently deleting a deleted entry: the only place the app rewrites git history. Only the
/// current branch is rewritten; anything else holding the entry makes it refuse instead.
extension GitSync {
    /// Checks the store can be rewritten safely and works out what would change. Fetches first
    /// (when there is a remote branch), so the check sees the remote as it is now; otherwise read-only.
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

        // The entry's names over time: follow pass mv renames back, never a copy. `--follow` also
        // follows copies (C), and a copy's source is a different entry.
        var names: [String] = [entry.lastVersion.repositoryPath]
        var entryPath = entry.path
        var revision = entry.lastVersion.hash
        // The commits that added each name for this entry (created, renamed or copied to it).
        var ownAdds: [String: Set<String>] = [:]
        chain: for _ in 0..<20 {
            guard let file = try? StorePaths.fileURL(forEntry: entryPath, in: configuration.storeURL) else { break }
            let log = try await text(["-c", "core.quotePath=false", "log", "--follow", "--name-status",
                                      "--format=%x1e%H%x00%h%x00%an%x00%cI%x00%s", revision, "--", file.path])
            let records = EntryHistory.parseRecords(log)
            for record in records {
                if !names.contains(record.version.repositoryPath) { names.append(record.version.repositoryPath) }
                if "ACR".contains(record.status) { ownAdds[record.version.repositoryPath, default: []].insert(record.version.hash) }
                // A copy: its path belongs to this entry, everything before it to the source.
                if record.status == "C" || record.version.subject.hasPrefix("Copy ") { break chain }
            }
            guard let oldest = records.last, oldest.status == "A", oldest.version.subject.hasPrefix("Rename "),
                  let source = EntryHistory.renameSource(subject: oldest.version.subject, target: entryPath) else { break }
            entryPath = source
            revision = oldest.version.hash + "^"
        }
        names = names.filter { $0.hasSuffix(".gpg") && !$0.hasPrefix("/") && !$0.split(separator: "/").contains("..") }

        // Never touch a name a current entry uses: removing it from every commit would delete it.
        let inUse = Set(try await text(["-c", "core.quotePath=false", "ls-tree", "--full-tree", "-r", "--name-only", "HEAD", "--"] + names)
            .split(whereSeparator: \.isNewline).map(String.init))
        let paths = names.filter { !inUse.contains($0) }
        guard !paths.isEmpty else { throw ScrubError.nothingToScrub }

        // Each name is removed from every commit, so it must have belonged to this entry alone: no
        // other commit (renames not followed, so a pass mv counts as adding) ever added it.
        var reused: [String] = []
        for path in paths {
            let adds = try await text(["log", "--no-renames", "--diff-filter=A", "--format=%H", "refs/heads/" + branch,
                                       "--", Self.topLiteral(path)])
                .split(whereSeparator: \.isNewline).map(String.init)
            if !Set(adds).isSubset(of: ownAdds[path] ?? []) { reused.append(String(path.dropLast(4))) }
        }
        if !reused.isEmpty { throw ScrubError.nameReused(reused) }

        // The remote as it is now, not as of the last fetch.
        var upstream: String?
        if let name = try? await text(["rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{upstream}"]), !name.isEmpty {
            upstream = name
            do { try await fetch() } catch {
                throw ScrubError.cantCheckRemote(error.localizedDescription)
            }
            let behind = Int(try await text(["rev-list", "--count", "HEAD..@{upstream}"])) ?? 0
            if behind > 0 { throw ScrubError.behindUpstream(behind) }
        }

        let localRef = "refs/heads/" + branch
        let upstreamRef = upstream.map { "refs/remotes/" + $0 }
        let elsewhere = try await refsContaining(paths, except: [localRef, upstreamRef].compactMap { $0 })
        if !elsewhere.isEmpty { throw ScrubError.elsewhere(elsewhere) }

        let commits = try await count([localRef], paths)
        var forcePush: ForcePush?
        var upstreamHead: String?
        if let upstreamRef {
            upstreamHead = try await text(["rev-parse", upstreamRef])
            if try await count([upstreamRef], paths) > 0,
               let remote = try? await text(["config", "branch.\(branch).remote"]),
               let remoteRef = try? await text(["config", "branch.\(branch).merge"]),
               "refs/remotes/" + remote + "/" + remoteRef.replacingOccurrences(of: "refs/heads/", with: "") == upstreamRef {
                forcePush = ForcePush(remote: remote, remoteRef: remoteRef, localBranch: branch,
                                      expected: upstreamHead!, paths: paths)
            } else if try await count([upstreamRef], paths) > 0 {
                throw ScrubError.elsewhere([upstream!]) // an upstream we can't push to safely
            }
        }
        if commits == 0 && forcePush == nil { throw ScrubError.nothingToScrub }
        return ScrubPlan(paths: paths, skippedInUse: names.filter(inUse.contains), commitsToRewrite: commits,
                         branch: branch, head: try await text(["rev-parse", localRef]), upstream: upstream,
                         upstreamHead: upstreamHead, forcePush: forcePush)
    }

    /// Removes `plan.paths` from every commit of the current branch (`git filter-branch`, dropping
    /// commits left empty), then deletes the backup refs, expires that branch's and HEAD's reflogs
    /// (stashes and other reflogs are left alone) and prunes. Doesn't push. Refuses if the branch,
    /// the remote or anything else changed since the plan.
    public func scrub(_ plan: ScrubPlan) async throws -> ScrubResult {
        let localRef = "refs/heads/" + plan.branch
        // Checked again: the store and the remote may have changed while the confirmation was open.
        if !(try await text(["status", "--porcelain", "--untracked-files=no"])).isEmpty { throw ScrubError.uncommittedChanges }
        guard (try? await text(["symbolic-ref", "--short", "-q", "HEAD"])) == plan.branch,
              try await text(["rev-parse", localRef]) == plan.head else { throw ScrubError.storeChanged }
        if let upstream = plan.upstream {
            do { try await fetch() } catch { throw ScrubError.cantCheckRemote(error.localizedDescription) }
            guard try await text(["rev-parse", "refs/remotes/" + upstream]) == plan.upstreamHead else { throw ScrubError.storeChanged }
        }
        let elsewhere = try await refsContaining(plan.paths, except: [localRef] + (plan.upstream.map { ["refs/remotes/" + $0] } ?? []))
        if !elsewhere.isEmpty { throw ScrubError.elsewhere(elsewhere) }

        let before = Int(try await text(["rev-list", "--count", localRef])) ?? 0
        var environment = ["FILTER_BRANCH_SQUELCH_WARNING": "1", "GIT_LITERAL_PATHSPECS": "1"]
        // Paths reach the filter's shell as variables, never as code.
        var quoted: [String] = []
        for (index, path) in plan.paths.enumerated() {
            environment["PASS_MACOS_SCRUB_\(index)"] = path
            quoted.append("\"$PASS_MACOS_SCRUB_\(index)\"")
        }
        if plan.commitsToRewrite > 0 {
            // filter-branch only runs from the top of the repository (the store may be a folder in it);
            // the paths are repository paths, so they hold from there.
            let top = try await text(["rev-parse", "--show-toplevel"])
            _ = try await run(["-C", top, "filter-branch", "--force",
                               "--index-filter", "git rm --cached --ignore-unmatch --quiet -- " + quoted.joined(separator: " "),
                               "--prune-empty", "--", localRef],
                              network: false, environment: environment)
        }
        // From here on the history is rewritten: failures say so, so the push isn't forgotten.
        do {
            try await removeBackupsAndPrune(reflogs: [localRef, "HEAD"])
            guard try await count([localRef], plan.paths) == 0 else { throw ScrubError.incomplete("the entry is still in \(plan.branch).") }
            let after = Int(try await text(["rev-list", "--count", localRef])) ?? 0
            return ScrubResult(removedCommits: max(0, before - after), forcePush: plan.forcePush)
        } catch let error as ScrubError {
            throw error
        } catch {
            throw ScrubError.incomplete(error.localizedDescription)
        }
    }

    /// Replaces the remote branch with the rewritten one, only if it is still where it was before
    /// the rewrite. Then expires the remote-tracking reflog and prunes, since the old commits are
    /// now unreachable.
    public func forcePush(_ push: ForcePush) async throws {
        do {
            _ = try await run(["push", "--quiet", "--force-with-lease=\(push.remoteRef):\(push.expected)",
                               push.remote, "refs/heads/\(push.localBranch):\(push.remoteRef)"], network: true)
        } catch GitSyncError.pushRejected {
            throw ScrubError.leaseRejected
        } catch GitSyncError.failed(let message) where message.contains("stale info") {
            throw ScrubError.leaseRejected
        }
        try await removeBackupsAndPrune(reflogs: [push.trackingRef])
    }

    private func removeBackupsAndPrune(reflogs: [String]) async throws {
        for ref in try await text(["for-each-ref", "--format=%(refname)", "refs/original/"]).split(whereSeparator: \.isNewline) {
            _ = try await run(["update-ref", "-d", String(ref)], network: false)
        }
        // Only these reflogs, and those of symbolic refs pointing at them (origin/HEAD logs origin/main's
        // moves too). Never `--all`: that would also expire refs/stash, which is where stashes live.
        var expire = reflogs
        for line in try await text(["for-each-ref", "--format=%(refname)|%(symref)"]).split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            if parts.count == 2, reflogs.contains(parts[1]), parts[0] != "refs/stash" { expire.append(parts[0]) }
        }
        _ = try await run(["reflog", "expire", "--expire=now", "--expire-unreachable=now"] + expire, network: false)
        _ = try await run(["gc", "--prune=now", "--quiet"], network: false)
    }

    /// Refs other than `except` whose history contains any of `paths`: branches, tags, remote
    /// branches and every stash (not just the newest). `refs/original` (filter-branch backups) is
    /// left out; it is deleted afterwards.
    func refsContaining(_ paths: [String], except: [String]) async throws -> [String] {
        var found: [String] = []
        // Symbolic refs (origin/HEAD) point at another ref, which is checked on its own.
        let refs = try await text(["for-each-ref", "--format=%(symref)|%(refname)"]).split(whereSeparator: \.isNewline)
            .filter { $0.hasPrefix("|") } // not a symbolic ref
            .map { String($0.dropFirst()) }
        for ref in refs where !except.contains(ref) && !ref.hasPrefix("refs/original/") && ref != "refs/stash" {
            if try await count([ref], paths) > 0 {
                found.append(ref.replacingOccurrences(of: "refs/heads/", with: "branch ")
                    .replacingOccurrences(of: "refs/tags/", with: "tag ")
                    .replacingOccurrences(of: "refs/remotes/", with: "remote branch "))
            }
        }
        let stashes = try await text(["log", "--walk-reflogs", "--format=%H", "refs/stash"], allowFailure: true)
            .split(whereSeparator: \.isNewline).map(String.init)
        if !stashes.isEmpty, try await count(stashes, paths) > 0 { found.append("a stash") }
        return found
    }

    /// Commits reachable from `revisions` that touch `paths` (literal paths).
    /// Paths are repository paths, which differ from store paths when the store is a folder inside a
    /// larger repository: git reads pathspecs relative to the store, so they are marked top-level.
    private func count(_ revisions: [String], _ paths: [String]) async throws -> Int {
        Int(try await text(["rev-list", "--count"] + revisions + ["--"] + paths.map(Self.topLiteral))) ?? 0
    }

    /// A pathspec for a repository path, taken literally (no wildcards) from the top of the repository.
    static func topLiteral(_ path: String) -> String { ":(top,literal)" + path }

    /// Runs a local git command and returns its trimmed output.
    func text(_ arguments: [String], environment: [String: String] = [:], allowFailure: Bool = false) async throws -> String {
        do {
            return String(decoding: try await run(arguments, network: false, environment: environment), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        } catch where allowFailure {
            return ""
        }
    }
}
