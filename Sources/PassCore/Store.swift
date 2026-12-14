import CryptoKit
import Foundation

/// A folder or entry in the password store. Holds no secrets: only names derived from paths.
public struct StoreNode: Identifiable, Hashable, Sendable {
    public enum Kind: Sendable { case folder, entry }

    public let kind: Kind
    /// Display name: the file name without `.gpg`, or the folder name.
    public let name: String
    /// Path relative to the store root without `.gpg`, as `pass show` expects, e.g. `web/github`.
    public let path: String
    /// Child nodes for folders; `nil` for entries (what `List(children:)` expects).
    public var children: [StoreNode]?
    /// Number of entries below this folder (1 for an entry).
    public let entryCount: Int

    /// Unique across folders and entries: a folder `a` and an entry `a.gpg` may coexist.
    public var id: String { kind == .folder ? path + "/" : path }

    /// The containing folder's path, `""` at the root.
    public var parentPath: String {
        guard let slash = path.lastIndex(of: "/") else { return "" }
        return String(path[..<slash])
    }

    /// Compares everything, children included. SwiftUI skips redrawing a row whose node is
    /// equal to the old one, so comparing ids alone left folders showing stale children and
    /// counts after a rename or move. Hashing by id is still consistent with this.
    public static func == (lhs: StoreNode, rhs: StoreNode) -> Bool {
        lhs.kind == rhs.kind && lhs.path == rhs.path && lhs.name == rhs.name
            && lhs.entryCount == rhs.entryCount && lhs.children == rhs.children
    }
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// The scanned contents of a store.
public struct StoreSnapshot: Sendable {
    public let rootURL: URL
    /// Top-level nodes, folders first, each level sorted by name.
    public let nodes: [StoreNode]
    /// Every entry, flattened in tree order (used for search).
    public let entries: [StoreNode]

    /// Every node by `id`.
    public func index() -> [String: StoreNode] {
        var result: [String: StoreNode] = [:]
        func visit(_ nodes: [StoreNode]) {
            for node in nodes {
                result[node.id] = node
                if let children = node.children { visit(children) }
            }
        }
        visit(nodes)
        return result
    }
}

public enum StoreError: Error, LocalizedError, Equatable {
    case notFound(String)
    case notADirectory(String)

    public var errorDescription: String? {
        switch self {
        case .notFound(let path): "No password store found at \(path)."
        case .notADirectory(let path): "\(path) is not a folder."
        }
    }
}

/// Builds the tree by reading the store folder directly. That is faster than `pass ls`,
/// whose output is formatted for terminals, and it decrypts nothing.
public enum StoreScanner {
    static let maxDepth = 64

    public static func scan(_ root: URL, fileManager: FileManager = .default) throws -> StoreSnapshot {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: root.path, isDirectory: &isDirectory) else {
            throw StoreError.notFound(root.path)
        }
        guard isDirectory.boolValue else { throw StoreError.notADirectory(root.path) }

        var visited: Set<String> = [root.resolvingSymlinksInPath().path]
        let nodes = scanFolder(root, relativePath: "", depth: 0, visited: &visited, fileManager: fileManager)

        var entries: [StoreNode] = []
        func flatten(_ nodes: [StoreNode]) {
            for node in nodes {
                if node.kind == .entry { entries.append(node) }
                if let children = node.children { flatten(children) }
            }
        }
        flatten(nodes)
        return StoreSnapshot(rootURL: root, nodes: nodes, entries: entries)
    }

    private static func scanFolder(
        _ url: URL, relativePath: String, depth: Int, visited: inout Set<String>, fileManager: FileManager
    ) -> [StoreNode] {
        guard depth < maxDepth,
              let items = try? fileManager.contentsOfDirectory(
                  at: url, includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey],
                  options: [.skipsHiddenFiles]) // skips .git, .gpg-id, .extensions
        else { return [] }

        var folders: [StoreNode] = []
        var entries: [StoreNode] = []

        for item in items {
            let resolved = item.resolvingSymlinksInPath()
            let values = try? resolved.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
            let name = item.lastPathComponent
            let childPath = relativePath.isEmpty ? name : relativePath + "/" + name

            if values?.isDirectory == true {
                // Guard against symlink cycles.
                guard visited.insert(resolved.path).inserted else { continue }
                let children = scanFolder(item, relativePath: childPath, depth: depth + 1,
                                          visited: &visited, fileManager: fileManager)
                folders.append(StoreNode(kind: .folder, name: name, path: childPath, children: children,
                                         entryCount: children.reduce(0) { $0 + $1.entryCount }))
            } else if values?.isRegularFile == true, item.pathExtension == "gpg" {
                let entryName = item.deletingPathExtension().lastPathComponent
                let entryPath = relativePath.isEmpty ? entryName : relativePath + "/" + entryName
                entries.append(StoreNode(kind: .entry, name: entryName, path: entryPath, children: nil, entryCount: 1))
            }
        }

        let byName: (StoreNode, StoreNode) -> Bool = { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return folders.sorted(by: byName) + entries.sorted(by: byName)
    }
}

/// Path helpers that keep every lookup inside the store.
public enum StorePaths {
    /// The `.gpg` file for an entry path. Rejects absolute paths and `..`.
    public static func fileURL(forEntry entryPath: String, in storeRoot: URL) throws -> URL {
        let components = entryPath.split(separator: "/", omittingEmptySubsequences: false)
        guard !entryPath.isEmpty, !entryPath.hasPrefix("/"),
              !components.contains(where: { $0 == ".." || $0 == "." || $0.isEmpty })
        else { throw PassError.invalidEntryPath(entryPath) }
        return storeRoot.appendingPathComponent(entryPath + ".gpg", isDirectory: false)
    }

    /// The `.gpg-id` that applies to a folder: the nearest one at or above it, as `pass` resolves it.
    public static func recipients(forFolder folderPath: String, in storeRoot: URL) -> GPGIDFile? {
        var components = folderPath.split(separator: "/").map(String.init)
        while true {
            let relative = components.joined(separator: "/")
            let file = relative.isEmpty
                ? storeRoot.appendingPathComponent(".gpg-id")
                : storeRoot.appendingPathComponent(relative).appendingPathComponent(".gpg-id")
            if let text = try? String(contentsOf: file, encoding: .utf8) {
                let ids = text.split(whereSeparator: \.isNewline)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty && !$0.hasPrefix("#") }
                return GPGIDFile(folderPath: relative, recipients: ids)
            }
            if components.isEmpty { return nil }
            components.removeLast()
        }
    }
}

/// The recipients a folder's entries are encrypted to.
public struct GPGIDFile: Sendable, Equatable {
    /// Folder that holds the `.gpg-id`, `""` for the store root.
    public let folderPath: String
    public let recipients: [String]
}

/// A fingerprint of an entry's encrypted file, to tell whether it changed on disk since it was
/// decrypted. Size and modification time are compared first; the SHA-256 of the (encrypted)
/// bytes settles it when they differ, so a rewrite with the same contents is not a change.
public struct FileStamp: Sendable, Equatable {
    public let size: Int
    public let modified: Date
    public let digest: Data

    public static func read(_ url: URL) -> FileStamp? {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
              let data = try? Data(contentsOf: url) else { return nil }
        return FileStamp(size: values.fileSize ?? data.count, modified: values.contentModificationDate ?? .distantPast,
                         digest: Data(SHA256.hash(data: data)))
    }

    /// Whether the file now differs from this stamp. Returns the new stamp when only the
    /// timestamp moved (same bytes), so the caller can keep it.
    public func compare(with url: URL) -> (changed: Bool, updated: FileStamp?) {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]) else {
            return (true, nil)
        }
        if values.fileSize == size, values.contentModificationDate == modified { return (false, nil) }
        guard let now = FileStamp.read(url) else { return (true, nil) }
        return now.digest == digest ? (false, now) : (true, now)
    }
}
