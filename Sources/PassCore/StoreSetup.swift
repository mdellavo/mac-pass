import Foundation

/// Creating a new store (`pass init`, then `pass git init`) or cloning one (`git clone`), from the
/// app. Neither decrypts anything, and nothing secret goes into arguments: key fingerprints and
/// the remote's address are not secrets, and addresses holding a password are refused.
public enum StoreSetup {
    /// A secret key that can encrypt, from `gpg --list-secret-keys --with-colons`.
    public struct SecretKey: Identifiable, Sendable, Equatable, Hashable {
        public let fingerprint: String
        /// "Name <email>" lines; the first is the primary one.
        public let userIDs: [String]
        public var id: String { fingerprint }
        public var name: String { userIDs.first ?? fingerprint }
        /// The last 16 characters, as gpg shows long key ids.
        public var shortID: String { String(fingerprint.suffix(16)) }
    }

    public enum SetupError: Error, Sendable, Equatable, LocalizedError {
        case destinationNotEmpty(String)
        case destinationParentMissing(String)
        case noKeysChosen
        case invalidRemote(String)
        case passwordInRemote

        public var errorDescription: String? {
            switch self {
            case .destinationNotEmpty(let path): "\(path) already exists and isn’t empty."
            case .destinationParentMissing(let path): "The folder \(path) doesn’t exist."
            case .noKeysChosen: "Choose at least one key to encrypt the store for."
            case .invalidRemote(let reason): reason
            case .passwordInRemote: "The address holds a password."
            }
        }

        public var recoverySuggestion: String? {
            switch self {
            case .destinationNotEmpty: "Choose an empty or new folder. To use a store that already exists, choose it in Settings instead."
            case .passwordInRemote: "Remove it from the address and use an SSH key or a git credential helper: a password in the address would be visible to other programs while git runs, and saved in the store’s git config."
            default: nil
            }
        }
    }

    /// Secret keys that can encrypt (not expired, revoked or disabled), in keyring order.
    public static func secretKeys(configuration: PassConfiguration) async -> [SecretKey] {
        guard let gpg = configuration.tools.gpg,
              let result = try? await ProcessRunner.run(gpg, arguments: ["--list-secret-keys", "--with-colons"],
                                                        environment: configuration.processEnvironment()),
              result.status == 0 else { return [] }
        return parseSecretKeys(result.stdoutText)
    }

    static func parseSecretKeys(_ output: String) -> [SecretKey] {
        var keys: [SecretKey] = []
        var usable = false
        var fingerprint: String?
        var userIDs: [String] = []
        func flush() {
            if usable, let fingerprint { keys.append(SecretKey(fingerprint: fingerprint, userIDs: userIDs)) }
            usable = false; fingerprint = nil; userIDs = []
        }
        for line in output.split(whereSeparator: \.isNewline) {
            let fields = line.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            guard let type = fields.first else { continue }
            switch type {
            case "sec":
                flush()
                let validity = fields.count > 1 ? fields[1] : ""
                let capabilities = fields.count > 11 ? fields[11] : ""
                usable = !["e", "r", "d", "i", "n"].contains(validity) && capabilities.contains("E")
                fingerprint = nil
            case "fpr" where fingerprint == nil && fields.count > 9:
                fingerprint = fields[9]
            case "uid" where fields.count > 9:
                if !["r", "e"].contains(fields[1]) { userIDs.append(unescape(fields[9])) }
            default:
                break
            }
        }
        flush()
        return keys
    }

    /// gpg escapes `:` and other bytes in colon listings as `\x3a`.
    static func unescape(_ text: String) -> String {
        guard text.contains("\\x") else { return text }
        var bytes: [UInt8] = []
        var index = text.startIndex
        while index < text.endIndex {
            if text[index] == "\\", text.distance(from: index, to: text.endIndex) >= 4,
               text[text.index(after: index)] == "x",
               let byte = UInt8(text[text.index(index, offsetBy: 2)..<text.index(index, offsetBy: 4)], radix: 16) {
                bytes.append(byte)
                index = text.index(index, offsetBy: 4)
            } else {
                bytes.append(contentsOf: Array(String(text[index]).utf8))
                index = text.index(after: index)
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// A new store must go in a folder that doesn't exist yet (its parent must) or is empty.
    public static func checkDestination(_ url: URL) throws {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        if fm.fileExists(atPath: url.path, isDirectory: &isDirectory) {
            let contents = (try? fm.contentsOfDirectory(atPath: url.path)) ?? ["?"]
            guard isDirectory.boolValue, contents.allSatisfy({ $0 == ".DS_Store" }) else {
                throw SetupError.destinationNotEmpty(tilde(url))
            }
        } else if !fm.fileExists(atPath: url.deletingLastPathComponent().path) {
            throw SetupError.destinationParentMissing(tilde(url.deletingLastPathComponent()))
        }
    }

    /// Checks a remote's address before `git clone` gets it: no options, no remote helpers (`ext::`
    /// runs commands), no whitespace, and no password in the address.
    public static func validateRemote(_ text: String) throws -> String {
        let remote = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !remote.isEmpty else { throw SetupError.invalidRemote("Enter the address of the store’s git repository.") }
        guard !remote.hasPrefix("-") else { throw SetupError.invalidRemote("An address can’t start with “-”.") }
        guard !remote.contains(where: { $0.isWhitespace || $0.isNewline }) else {
            throw SetupError.invalidRemote("An address can’t contain spaces.")
        }
        guard !remote.contains("::") else {
            throw SetupError.invalidRemote("Remote helper addresses (transport::address) aren’t supported.")
        }
        if let url = URL(string: remote), let scheme = url.scheme?.lowercased(), scheme != "file" {
            guard ["https", "http", "ssh", "git", "git+ssh", "ssh+git"].contains(scheme) else {
                throw SetupError.invalidRemote("Use an https, ssh or git address, or a folder on this Mac.")
            }
            if url.password != nil { throw SetupError.passwordInRemote }
        }
        return remote
    }

    /// What creating or cloning found, besides the store itself.
    public struct Outcome: Sendable, Equatable {
        /// Things to fix later (for example, git doesn't know your name yet).
        public var warnings: [String] = []
    }

    /// Creates a store at `url` with `pass init` for the chosen keys, and with `git` a repository
    /// with `pass git init` (which commits `.gpg-id`).
    public static func create(at url: URL, keys: [String], git: Bool,
                              configuration base: PassConfiguration) async throws -> Outcome {
        guard !keys.isEmpty else { throw SetupError.noKeysChosen }
        try checkDestination(url)
        var configuration = base
        configuration.storeURL = url
        let editor = StoreEditor(configuration: configuration)
        // Fingerprints are hex: nothing that could be read as an option.
        let ids = keys.filter { !$0.isEmpty && $0.allSatisfy(\.isHexDigit) }
        guard ids.count == keys.count else { throw SetupError.noKeysChosen }
        try await editor.runPass(["init", "--"] + ids)
        var outcome = Outcome()
        if git {
            try await editor.runPass(["git", "init"])
            if (try? await GitInfo.gitData(["rev-parse", "--verify", "--quiet", "HEAD"], configuration: configuration)) == nil {
                outcome.warnings.append("Git doesn’t know your name and email yet, so the store’s first commit wasn’t made. Set them in Terminal with git config --global user.name and user.email, then commit from the Git menu.")
            }
        }
        return outcome
    }

    /// Clones a store with `git clone` into `url`, which must be new or empty. A clone that
    /// fails or times out leaves nothing behind.
    public static func clone(_ remote: String, to url: URL, configuration base: PassConfiguration) async throws -> Outcome {
        let remote = try validateRemote(remote)
        try checkDestination(url)
        let existed = FileManager.default.fileExists(atPath: url.path)
        var configuration = base
        configuration.storeURL = url
        var git = GitSync(configuration: configuration)
        git.networkTimeout = .seconds(300)
        do {
            try await git.clone(remote)
        } catch {
            if !existed { try? FileManager.default.removeItem(at: url) }
            else if let items = try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil) {
                for item in items where item.lastPathComponent != ".DS_Store" { try? FileManager.default.removeItem(at: item) }
            }
            throw error
        }
        var outcome = Outcome()
        if StorePaths.recipients(forFolder: "", in: url) == nil {
            outcome.warnings.append("The repository has no .gpg-id at its top level. It may not be a pass store, or the store may be in a subfolder: choose that folder in Settings.")
        }
        return outcome
    }

    static func tilde(_ url: URL) -> String { (url.path as NSString).abbreviatingWithTildeInPath }
}
