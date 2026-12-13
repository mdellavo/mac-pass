import Foundation

/// Earlier versions of an entry, read from the store's git history. Read-only: it only runs
/// `git log` and `git show`. An old version is piped from `git show` straight into
/// `gpg --decrypt`, so neither the encrypted nor the decrypted bytes touch the disk.
public enum EntryHistory {
    public struct Version: Identifiable, Sendable, Equatable {
        /// Full commit hash.
        public let hash: String
        public let shortHash: String
        public let author: String
        public let date: Date
        public let subject: String
        /// The entry file's path at that commit, relative to the repository root. It differs
        /// from today's path if the entry was renamed or moved since.
        public let repositoryPath: String

        public var id: String { hash }

        /// The entry name at that commit, e.g. `web/github` for `web/github.gpg`.
        public var entryName: String {
            repositoryPath.hasSuffix(".gpg") ? String(repositoryPath.dropLast(4)) : repositoryPath
        }
    }

    /// Commits that changed the entry, newest first. Commits that deleted the file are left
    /// out, since there is nothing to decrypt. Empty without git history.
    ///
    /// Renames are followed two ways: `git log --follow` for `git mv`, and pass's own commit
    /// messages ("Rename a to b.", "Copy a to b."), because `pass mv` usually re-encrypts the
    /// file and git cannot match random ciphertext to the old name.
    public static func versions(forEntry entryPath: String, configuration: PassConfiguration,
                                limit: Int = 200) async -> [Version] {
        var versions: [Version] = []
        var entry = entryPath
        var revision: String?
        for _ in 0..<20 where versions.count < limit {
            guard let file = try? StorePaths.fileURL(forEntry: entry, in: configuration.storeURL) else { break }
            var arguments = ["-c", "core.quotePath=false", "log", "--follow", "-n", String(limit - versions.count),
                             "--name-status", "--format=%x1e%H%x00%h%x00%an%x00%cI%x00%s"]
            if let revision { arguments.append(revision) }
            arguments += ["--", file.path]
            guard let output = await GitInfo.git(arguments, configuration: configuration) else { break }
            let records = parseRecords(output)
            versions += records.filter { $0.status != "D" }.map(\.version)
            guard let oldest = records.last, oldest.status == "A",
                  let source = renameSource(subject: oldest.version.subject, target: entry) else { break }
            entry = source
            revision = oldest.version.hash + "^"
        }
        return versions
    }

    /// The old name in pass's "Rename old to new." or "Copy old to new." commit messages.
    static func renameSource(subject: String, target: String) -> String? {
        for verb in ["Rename ", "Copy "] where subject.hasPrefix(verb) && subject.hasSuffix(" to \(target).") {
            let source = subject.dropFirst(verb.count).dropLast(" to \(target).".count)
            return source.isEmpty ? nil : String(source)
        }
        return nil
    }

    static func parseLog(_ output: String) -> [Version] {
        parseRecords(output).filter { $0.status != "D" }.map(\.version)
    }

    /// Each commit with its change letter for the file (A, M, R, C or D).
    static func parseRecords(_ output: String) -> [(version: Version, status: Character)] {
        output.split(separator: "\u{1e}").compactMap { record -> (Version, Character)? in
            let lines = record.split(whereSeparator: \.isNewline)
            guard let header = lines.first else { return nil }
            let parts = header.split(separator: "\0", omittingEmptySubsequences: false)
            guard parts.count == 5, isCommitHash(String(parts[0])),
                  let date = GitInfo.parseDate(String(parts[3])) else { return nil }
            // e.g. "M\tweb/github.gpg" or "R087\told.gpg\tnew.gpg": the last column is the path then.
            guard let change = lines.dropFirst().first(where: { $0.contains("\t") }) else { return nil }
            let columns = change.split(separator: "\t", omittingEmptySubsequences: false)
            guard let status = columns.first?.first, let path = columns.last, !path.isEmpty else { return nil }
            return (Version(hash: String(parts[0]), shortHash: String(parts[1]), author: String(parts[2]),
                            date: date, subject: String(parts[4]), repositoryPath: String(path)), status)
        }
    }

    static func isCommitHash(_ text: String) -> Bool {
        (text.count == 40 || text.count == 64) && text.allSatisfy(\.isHexDigit)
    }

    /// Decrypts the entry as it was at `version`, using gpg (pass cannot read old versions).
    public static func decrypt(_ version: Version, configuration: PassConfiguration) async throws -> Data {
        guard isCommitHash(version.hash), !version.repositoryPath.hasPrefix("/"),
              !version.repositoryPath.split(separator: "/").contains("..") else {
            throw PassError.invalidEntryPath(version.repositoryPath)
        }
        guard let gpg = configuration.tools.gpg else { throw PassError.toolMissing("gpg") }
        let encrypted = try await GitInfo.gitData(["show", "\(version.hash):\(version.repositoryPath)"],
                                                  configuration: configuration)
        let result = try await ProcessRunner.run(
            gpg, arguments: ["--quiet", "--batch", "--yes", "--decrypt"],
            environment: configuration.processEnvironment(), input: encrypted)
        guard result.status == 0 else {
            throw PassError.classify(status: result.status, stderr: result.stderrText, entryPath: version.entryName)
        }
        return result.stdout
    }
}

/// What differs between two versions of an entry, by name only: values are never included,
/// so the summary can be shown without revealing anything.
public struct EntryChanges: Sendable, Equatable {
    public var passwordChanged = false
    /// Field labels (`Field.displayName`) present in the newer version only.
    public var added: [String] = []
    public var removed: [String] = []
    public var changed: [String] = []
    public var notesChanged = false

    public var isEmpty: Bool {
        !passwordChanged && added.isEmpty && removed.isEmpty && changed.isEmpty && !notesChanged
    }

    public init() {}

    public static func between(old: PassEntry, new: PassEntry) -> EntryChanges {
        func grouped(_ entry: PassEntry) -> [String: (label: String, values: [String])] {
            var groups: [String: (label: String, values: [String])] = [:]
            for field in entry.fields {
                groups[field.key.lowercased(), default: (field.displayName, [])].values.append(field.value)
            }
            return groups
        }
        let before = grouped(old), after = grouped(new)
        var changes = EntryChanges()
        changes.passwordChanged = old.password != new.password
        changes.notesChanged = old.notes != new.notes
        for key in after.keys.sorted() {
            guard let previous = before[key] else { changes.added.append(after[key]!.label); continue }
            if previous.values != after[key]!.values { changes.changed.append(after[key]!.label) }
        }
        changes.removed = before.keys.sorted().filter { after[$0] == nil }.map { before[$0]!.label }
        return changes
    }
}
