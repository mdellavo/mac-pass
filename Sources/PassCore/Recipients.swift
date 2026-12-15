import Foundation

/// Who a folder's entries are encrypted for: the public keys in the keyring, matched against
/// `.gpg-id` lines, and how far a re-encryption has got. Changing recipients goes through
/// `StoreEditor.setRecipients` (`pass init -p`), which re-encrypts and commits.
public enum Recipients {
    public struct PublicKey: Identifiable, Sendable, Equatable, Hashable {
        public let fingerprint: String
        /// "Name <email>" lines, primary first.
        public let userIDs: [String]
        /// gpg's validity letter: `u` ultimate, `f` full, `m` marginal, `-`/`q`/`o` unknown,
        /// `e` expired, `r` revoked, `d` disabled, `i` invalid.
        public let validity: String
        public let canEncrypt: Bool
        /// Fingerprints and key ids of its subkeys too, for matching `.gpg-id` lines.
        public let subkeyFingerprints: [String]
        /// You hold the secret key: it's one of yours.
        public var isYours: Bool

        public var id: String { fingerprint }
        public var name: String { userIDs.first ?? fingerprint }
        public var shortID: String { String(fingerprint.suffix(16)) }
        /// gpg encrypts to it in batch mode only when it's trusted (signed by you, or ultimately).
        public var isTrusted: Bool { validity == "u" || validity == "f" }
        public var isUsable: Bool { canEncrypt && !["e", "r", "d", "i", "n"].contains(validity) }
    }

    /// Public keys in the keyring, with the ones you hold the secret key for marked.
    public static func publicKeys(configuration: PassConfiguration) async -> [PublicKey] {
        guard let gpg = configuration.tools.gpg else { return [] }
        let env = configuration.processEnvironment()
        guard let result = try? await ProcessRunner.run(gpg, arguments: ["--list-keys", "--with-colons"], environment: env),
              result.status == 0 else { return [] }
        let secrets = Set(await StoreSetup.secretKeys(configuration: configuration).map(\.fingerprint))
        return parsePublicKeys(result.stdoutText).map { key in
            var key = key
            key.isYours = secrets.contains(key.fingerprint)
            return key
        }
    }

    static func parsePublicKeys(_ output: String) -> [PublicKey] {
        var keys: [PublicKey] = []
        var current: (validity: String, capabilities: String, fingerprint: String?, uids: [String], subkeys: [String])?
        var lastRecord = ""
        func flush() {
            if let current, let fingerprint = current.fingerprint {
                keys.append(PublicKey(fingerprint: fingerprint, userIDs: current.uids, validity: current.validity,
                                      canEncrypt: current.capabilities.contains("E"),
                                      subkeyFingerprints: current.subkeys, isYours: false))
            }
            current = nil
        }
        for line in output.split(whereSeparator: \.isNewline) {
            let fields = line.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            guard let type = fields.first else { continue }
            switch type {
            case "pub":
                flush()
                current = (fields.count > 1 ? fields[1] : "", fields.count > 11 ? fields[11] : "", nil, [], [])
            case "fpr" where fields.count > 9:
                if lastRecord == "pub" { current?.fingerprint = fields[9] } else { current?.subkeys.append(fields[9]) }
            case "uid" where fields.count > 9:
                if !["r", "e"].contains(fields[1]) { current?.uids.append(StoreSetup.unescape(fields[9])) }
            default:
                break
            }
            if type != "fpr" { lastRecord = type }
        }
        flush()
        return keys
    }

    /// The key a `.gpg-id` line names: a fingerprint or key id (any length, `0x` allowed, of the
    /// key or a subkey), or an email address or name in a user id.
    public static func key(for recipient: String, in keys: [PublicKey]) -> PublicKey? {
        var token = recipient.trimmingCharacters(in: .whitespaces)
        if token.hasSuffix("!") { token.removeLast() } // "use exactly this subkey"
        let hex = token.lowercased().hasPrefix("0x") ? String(token.dropFirst(2)) : token
        if hex.count >= 8, hex.allSatisfy(\.isHexDigit) {
            let upper = hex.uppercased()
            return keys.first { ([$0.fingerprint] + $0.subkeyFingerprints).contains { $0.uppercased().hasSuffix(upper) } }
        }
        let email = token.trimmingCharacters(in: CharacterSet(charactersIn: "<>")).lowercased()
        if email.contains("@") {
            return keys.first { $0.userIDs.contains { $0.lowercased().contains("<\(email)>") || $0.lowercased() == email } }
        }
        return keys.first { $0.userIDs.contains { $0.lowercased().contains(token.lowercased()) } }
    }

    /// The entry files `pass init -p folder` re-encrypts: everything below the folder except
    /// subfolders with their own `.gpg-id`, which keep their recipients.
    public static func entryFiles(inFolder folder: String, storeRoot: URL) -> [URL] {
        let base = folder.isEmpty ? storeRoot : storeRoot.appendingPathComponent(folder, isDirectory: true)
        guard let enumerator = FileManager.default.enumerator(
            at: base, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsPackageDescendants]) else { return [] }
        var files: [URL] = []
        for case let url as URL in enumerator {
            let name = url.lastPathComponent
            let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
            if isDirectory {
                if name.hasPrefix(".") || FileManager.default.fileExists(atPath: url.appendingPathComponent(".gpg-id").path) {
                    enumerator.skipDescendants()
                }
            } else if name.hasSuffix(".gpg"), !name.hasPrefix(".") {
                files.append(url)
            }
        }
        return files
    }

    /// How many of `files` were rewritten since `start` (pass writes each one anew).
    public static func rewritten(_ files: [URL], since start: Date) -> Int {
        files.filter { url in
            ((try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast) >= start
        }.count
    }

    /// A `.gpg-id` line pass can be given as an argument: no options, spaces or line breaks.
    public static func isValidRecipient(_ text: String) -> Bool {
        !text.isEmpty && !text.hasPrefix("-") && !text.contains(where: { $0.isWhitespace || $0.isNewline })
    }
}
