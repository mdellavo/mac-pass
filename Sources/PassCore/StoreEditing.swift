import Foundation

/// Why a rename, move, new folder or delete was refused before anything ran.
public enum StoreEditError: Error, Sendable, Equatable, LocalizedError {
    case emptyName
    case invalidName(String)
    case alreadyExists(String)
    case intoItself(String)
    case unchanged
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .emptyName: "Enter a name."
        case .invalidName(let name): "“\(name)” can’t be used as a name."
        case .alreadyExists(let path): "“\(path)” already exists."
        case .intoItself(let path): "“\(path)” can’t be moved into itself."
        case .unchanged: "The name and folder are unchanged."
        case .failed(let message): message
        }
    }

    public var recoverySuggestion: String? {
        switch self {
        case .invalidName: "Names can’t contain “/”, start with “.”, or be “.” or “..”."
        case .alreadyExists: "Choose another name, or move or delete the existing item first."
        default: nil
        }
    }
}

/// The pure rules for editing the store tree: valid names and where things end up.
public enum StoreEdit {
    /// Checks one path component. Leading dots are refused because the tree hides dotfiles
    /// (and `.gpg-id`, `.git` and `.extensions` live there).
    public static func validateName(_ raw: String) throws -> String {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw StoreEditError.emptyName }
        guard !name.contains("/"), !name.hasPrefix("."), !name.contains("\0"),
              !name.contains(where: \.isNewline), !name.lowercased().hasSuffix(".gpg")
        else { throw StoreEditError.invalidName(name) }
        return name
    }

    /// `folder` + `name`, with `""` as the store root.
    public static func join(_ folder: String, _ name: String) -> String {
        folder.isEmpty ? name : folder + "/" + name
    }

    /// The path a node would have after renaming it to `newName` in place.
    public static func renamedPath(_ node: StoreNode, to newName: String) throws -> String {
        join(node.parentPath, try validateName(newName))
    }

    /// A free name for a copy of `node` in the same folder: "name copy", then "name copy 2", and so on.
    public static func duplicateName(for node: StoreNode, in storeRoot: URL, fileManager: FileManager = .default) -> String {
        let parent = node.parentPath.isEmpty ? storeRoot : storeRoot.appendingPathComponent(node.parentPath, isDirectory: true)
        let taken = Set(((try? fileManager.contentsOfDirectory(atPath: parent.path)) ?? []).map { name in
            (name.hasSuffix(".gpg") ? String(name.dropLast(4)) : name).lowercased()
        })
        var number = 1
        while true {
            let candidate = node.name + " copy" + (number == 1 ? "" : " \(number)")
            if !taken.contains(candidate.lowercased()) { return candidate }
            number += 1
        }
    }

    /// The path a node would have after moving it into `folder` (`""` for the root).
    public static func movedPath(_ node: StoreNode, into folder: String) throws -> String {
        if node.kind == .folder, folder == node.path || folder.hasPrefix(node.path + "/") {
            throw StoreEditError.intoItself(node.path)
        }
        return join(folder, node.name)
    }

    /// Refuses a destination that is unchanged or taken. An entry `a` (`a.gpg`) and a folder `a`
    /// may coexist in pass, but moving onto either name is refused to keep things unambiguous.
    public static func checkDestination(_ node: StoreNode, to newPath: String, in storeRoot: URL,
                                        fileManager: FileManager = .default) throws {
        guard newPath != node.path else { throw StoreEditError.unchanged }
        _ = try StorePaths.fileURL(forEntry: newPath, in: storeRoot) // rejects .., empty components
        let folder = storeRoot.appendingPathComponent(newPath, isDirectory: true)
        let file = storeRoot.appendingPathComponent(newPath + ".gpg", isDirectory: false)
        let taken: Bool
        if newPath.lowercased() == node.path.lowercased() {
            // A case-only rename ("github" to "GitHub"): on a case-insensitive disk the target
            // "exists" because it is the source, so compare exact names in the folder instead.
            let parent = folder.deletingLastPathComponent()
            let names = Set((try? fileManager.contentsOfDirectory(atPath: parent.path)) ?? [])
            let name = folder.lastPathComponent
            taken = names.contains(name) || names.contains(name + ".gpg")
        } else {
            taken = fileManager.fileExists(atPath: folder.path) || fileManager.fileExists(atPath: file.path)
        }
        if taken { throw StoreEditError.alreadyExists(newPath) }
    }

    /// The argument `pass` needs to address a node: folders get a trailing slash, which tells
    /// pass to pick the folder when an entry with the same name also exists.
    static func passArgument(_ node: StoreNode) -> String {
        node.kind == .folder ? node.path + "/" : node.path
    }
}

/// Changes the store tree. Renames, moves and deletes run through `pass`, so they re-encrypt
/// for the destination's `.gpg-id` and commit to git exactly as `pass mv` and `pass rm` do.
/// Nothing here reads or writes entry contents.
public struct StoreEditor: Sendable {
    public let configuration: PassConfiguration
    /// Moves a file or folder to the Trash. Replaceable so tests never touch the real Trash.
    let trash: @Sendable (URL) throws -> Void

    public init(configuration: PassConfiguration) {
        self.init(configuration: configuration) { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    }

    init(configuration: PassConfiguration, trash: @escaping @Sendable (URL) throws -> Void) {
        self.configuration = configuration
        self.trash = trash
    }

    /// Renames or moves an entry or folder to `newPath` (store-relative, without `.gpg`).
    /// Re-encryption may ask for a passphrase through pinentry.
    public func move(_ node: StoreNode, to newPath: String) async throws {
        try StoreEdit.checkDestination(node, to: newPath, in: configuration.storeURL)
        let caseOnly = newPath.lowercased() == node.path.lowercased()
        if caseOnly {
            // mv on a case-insensitive disk sees the target as the source: go through a temporary name.
            let temporary = StoreEdit.join(node.parentPath, ".pass-macos-rename-\(UUID().uuidString.prefix(8))")
            try await pass(["mv", "--", StoreEdit.passArgument(node), temporary])
            let moved = StoreNode(kind: node.kind, name: "", path: temporary, children: node.children, entryCount: node.entryCount)
            do {
                try await pass(["mv", "--", StoreEdit.passArgument(moved), newPath])
            } catch {
                // Don't leave it under the hidden temporary name, where the tree can't show it.
                try? await pass(["mv", "--", StoreEdit.passArgument(moved), node.path])
                throw error
            }
        } else {
            try await pass(["mv", "--", StoreEdit.passArgument(node), newPath])
        }
    }

    /// Copies an entry or folder with `pass cp`, which re-encrypts for the destination's `.gpg-id`
    /// when it differs and commits. The destination must be free (checked first: `pass cp` would
    /// otherwise copy into an existing folder, or ask about overwriting).
    public func copy(_ node: StoreNode, to newPath: String) async throws {
        try StoreEdit.checkDestination(node, to: newPath, in: configuration.storeURL)
        guard newPath.lowercased() != node.path.lowercased() else { throw StoreEditError.alreadyExists(newPath) }
        try await pass(["cp", "--", StoreEdit.passArgument(node), newPath])
    }

    /// Writes an entry through `pass insert --multiline`, which encrypts it for the folder's
    /// `.gpg-id` and commits it. The text goes through stdin, never arguments. A new entry
    /// (`replacing: false`) is refused if the name is taken; `--force` is always passed because
    /// pass would otherwise read its "overwrite?" answer from the same stdin as the secret.
    public func insert(_ path: String, text: String, replacing: Bool) async throws {
        try await insert(path, data: Data(text.utf8), replacing: replacing)
    }

    /// Restores a deleted entry: decrypts its last version from git history (piped, never on
    /// disk) and writes it to `path` with `pass insert`, which encrypts it for that folder's
    /// current keys and commits. Binary entries are restored byte for byte. `path` must be free.
    public func restore(_ entry: DeletedEntry, to path: String) async throws {
        let data = try await EntryHistory.decrypt(entry.lastVersion, configuration: configuration)
        try await insert(path, data: data, replacing: false)
    }

    /// Puts an earlier version of an existing entry back: decrypts it from git history (piped,
    /// never on disk) and writes it over `path` with `pass insert`, which encrypts it for the
    /// folder's current keys and commits. The version it replaces stays in history. Returns the
    /// restored bytes, so they can be shown without decrypting again.
    @discardableResult
    public func restore(_ version: EntryHistory.Version, over path: String) async throws -> Data {
        let data = try await EntryHistory.decrypt(version, configuration: configuration)
        try await insert(path, data: data, replacing: true)
        return data
    }

    /// `insert` for any bytes (binary entries included).
    public func insert(_ path: String, data: Data, replacing: Bool) async throws {
        let file = try StorePaths.fileURL(forEntry: path, in: configuration.storeURL)
        for component in path.split(separator: "/") { _ = try StoreEdit.validateName(String(component)) }
        let exists = FileManager.default.fileExists(atPath: file.path)
        if !replacing, exists || FileManager.default.fileExists(atPath: file.deletingPathExtension().path) {
            throw StoreEditError.alreadyExists(path)
        }
        if replacing, !exists { throw PassError.entryNotFound(path) }
        try await pass(["insert", "--multiline", "--force", "--", path], input: data)
    }

    /// Creates an empty folder. Git does not track empty folders, so nothing is committed until
    /// an entry is added to it.
    public func createFolder(named rawName: String, in parent: String) throws -> String {
        let path = StoreEdit.join(parent, try StoreEdit.validateName(rawName))
        let url = try folderURL(path)
        if FileManager.default.fileExists(atPath: url.path)
            || FileManager.default.fileExists(atPath: url.path + ".gpg") {
            throw StoreEditError.alreadyExists(path)
        }
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        } catch {
            throw StoreEditError.failed(error.localizedDescription)
        }
        return path
    }

    /// How `delete` will remove things, so the confirmation can say whether it can be undone.
    public enum DeleteMethod: Sendable, Equatable {
        /// `pass rm`, committed to git: recoverable from the store's history.
        case gitCommit
        /// No git repository: moved to the Trash.
        case trash
    }

    public var deleteMethod: DeleteMethod {
        let git = configuration.storeURL.appendingPathComponent(".git")
        return FileManager.default.fileExists(atPath: git.path) && configuration.tools.git != nil ? .gitCommit : .trash
    }

    /// Deletes an entry, or a folder and everything in it.
    public func delete(_ node: StoreNode) async throws {
        switch deleteMethod {
        case .gitCommit:
            try await pass(["rm", "--force"] + (node.kind == .folder ? ["--recursive"] : []) + ["--", StoreEdit.passArgument(node)])
        case .trash:
            let url = node.kind == .folder ? try folderURL(node.path)
                                           : try StorePaths.fileURL(forEntry: node.path, in: configuration.storeURL)
            do {
                try trash(url)
            } catch {
                throw StoreEditError.failed(error.localizedDescription)
            }
        }
    }

    private func folderURL(_ path: String) throws -> URL {
        // Same checks as entry paths: no "..", no empty components, not absolute.
        _ = try StorePaths.fileURL(forEntry: path, in: configuration.storeURL)
        return configuration.storeURL.appendingPathComponent(path, isDirectory: true)
    }

    /// Sets who a folder's entries are encrypted for with `pass init -p folder`, which writes its
    /// `.gpg-id`, re-encrypts every entry below it (except subfolders with their own `.gpg-id`)
    /// and commits. `""` is the store's top level. An empty list removes a subfolder's own
    /// `.gpg-id`, so it uses its parent's keys again. gpg decrypts and encrypts inside pass:
    /// nothing decrypted reaches the app.
    public func setRecipients(_ recipients: [String], forFolder folder: String) async throws {
        guard recipients.allSatisfy(Recipients.isValidRecipient) else {
            throw StoreEditError.failed("A key can’t start with “-” or contain spaces.")
        }
        if !folder.isEmpty {
            _ = try folderURL(folder) // rejects "..", absolute and empty components
        } else if recipients.isEmpty {
            throw StoreEditError.failed("The top of the store needs at least one key.")
        }
        let path = folder.isEmpty ? [] : ["--path=" + folder]
        try await pass(["init"] + path + ["--"] + (recipients.isEmpty ? [""] : recipients))
    }

    /// `pass` with these arguments, for `StoreSetup` (init, git init).
    func runPass(_ arguments: [String]) async throws { try await pass(arguments) }

    private func pass(_ arguments: [String], input: Data? = nil) async throws {
        guard let pass = configuration.tools.pass else { throw PassError.toolMissing("pass") }
        var env = configuration.processEnvironment()
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["GIT_EDITOR"] = "true"
        // stdin is /dev/null: pass's `mv -i` and yes/no prompts read EOF and never overwrite.
        let result = try await ProcessRunner.run(pass, arguments: arguments, environment: env, input: input)
        guard result.status == 0 else {
            let error = PassError.classify(status: result.status, stderr: result.stderrText, entryPath: arguments.last ?? "")
            if case .commandFailed(_, let message) = error {
                throw StoreEditError.failed(message.isEmpty ? "pass \(arguments.first ?? "") failed (exit status \(result.status))." : message)
            }
            throw error
        }
    }
}
