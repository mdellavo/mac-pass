import Foundation

/// An entry that was deleted in a commit and is not in the store today. Its last version is
/// still in git history, so it can be shown and restored.
public struct DeletedEntry: Identifiable, Sendable, Equatable, Hashable {
    /// The entry path relative to the store, e.g. `web/github`.
    public let path: String
    /// The commit that deleted it.
    public let deletedIn: String
    public let date: Date
    public let author: String
    public let subject: String
    /// The entry as it was just before the deletion (in the deleting commit's first parent).
    public let lastVersion: EntryHistory.Version

    /// Selection ids in the tree start with this, so they never collide with store paths
    /// (entry names can't contain ":" followed by a hash in practice, and never start with "trash:").
    public static let idPrefix = "trash:"
    /// The Trash row itself.
    public static let trashID = "trash:"

    public var id: String { Self.idPrefix + deletedIn + ":" + path }
    public var name: String { (path as NSString).lastPathComponent }
    public var folder: String {
        guard let slash = path.lastIndex(of: "/") else { return "" }
        return String(path[..<slash])
    }

    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// Recently deleted entries, from git history (read-only: `git log` through `GitInfo`).
public enum DeletedEntries {
    /// Deleted entries, newest deletion first, one per path, leaving out paths that exist again
    /// and files that `pass mv` moved (pass re-encrypts on a move, so git sees a delete and an
    /// add; its commit says "Rename a to b."). Empty without git.
    public static func list(configuration: PassConfiguration, limit: Int = 300) async -> [DeletedEntry] {
        let store = configuration.storeURL
        guard let output = await GitInfo.git(
            ["-c", "core.quotePath=false", "log", "--diff-filter=D", "--name-status", "-n", String(limit),
             "--format=%x1e%H%x00%P%x00%an%x00%cI%x00%s", "--", store.path],
            configuration: configuration) else { return [] }
        let prefix = (await GitInfo.git(["rev-parse", "--show-prefix"], configuration: configuration) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return parse(output, prefix: prefix) { path in
            guard let file = try? StorePaths.fileURL(forEntry: path, in: store) else { return true }
            return FileManager.default.fileExists(atPath: file.path)
        }
    }

    static func parse(_ output: String, prefix: String, exists: (String) -> Bool) -> [DeletedEntry] {
        var seen = Set<String>()
        var result: [DeletedEntry] = []
        for record in output.split(separator: "\u{1e}") {
            let lines = record.split(whereSeparator: \.isNewline)
            guard let header = lines.first else { continue }
            let parts = header.split(separator: "\0", omittingEmptySubsequences: false)
            guard parts.count == 5, EntryHistory.isCommitHash(String(parts[0])),
                  let parent = parts[1].split(separator: " ").first.map(String.init), EntryHistory.isCommitHash(parent),
                  let date = GitInfo.parseDate(String(parts[3])) else { continue }
            let subject = String(parts[4])
            if subject.hasPrefix("Rename ") { continue } // pass mv
            for line in lines.dropFirst() {
                let columns = line.split(separator: "\t", omittingEmptySubsequences: false)
                guard columns.count == 2, columns[0] == "D" else { continue }
                let repositoryPath = String(columns[1])
                guard repositoryPath.hasPrefix(prefix), repositoryPath.hasSuffix(".gpg") else { continue }
                let path = String(repositoryPath.dropFirst(prefix.count).dropLast(4))
                guard !path.isEmpty, !path.split(separator: "/").contains(where: { $0.hasPrefix(".") }),
                      seen.insert(path).inserted, !exists(path) else { continue }
                let version = EntryHistory.Version(hash: parent, shortHash: String(parent.prefix(7)), author: String(parts[2]),
                                                   date: date, subject: subject, repositoryPath: repositoryPath)
                result.append(DeletedEntry(path: path, deletedIn: String(parts[0]), date: date, author: String(parts[2]),
                                           subject: subject, lastVersion: version))
            }
        }
        return result
    }

    /// Where to restore `entry`: its old path if free, otherwise "name restored", "name restored 2", …
    public static func restorePath(for entry: DeletedEntry, in storeRoot: URL, fileManager: FileManager = .default) -> String {
        func taken(_ path: String) -> Bool {
            fileManager.fileExists(atPath: storeRoot.appendingPathComponent(path + ".gpg").path)
                || fileManager.fileExists(atPath: storeRoot.appendingPathComponent(path).path)
        }
        if !taken(entry.path) { return entry.path }
        var number = 1
        while true {
            let path = StoreEdit.join(entry.folder, entry.name + " restored" + (number == 1 ? "" : " \(number)"))
            if !taken(path) { return path }
            number += 1
        }
    }
}
