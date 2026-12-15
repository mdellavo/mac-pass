import CryptoKit
import Foundation

// MARK: - Entries encrypted for other keys than their folder's

/// Compares the keys each entry is encrypted for with its folder's `.gpg-id`, without decrypting:
/// `gpg --list-only` reads only the packets naming the recipients (key ids), so nothing asks for a
/// passphrase. Catches entries added on another Mac after a recipient change, files copied in by
/// hand, and entries none of your keys can open.
public enum RecipientCheck {
    /// One entry whose recipients differ from its `.gpg-id`. Names and key ids only.
    public struct Mismatch: Sendable, Equatable {
        public let entry: String
        /// The folder whose `.gpg-id` applies (`""` for the store's top level).
        public let keyFolder: String
        /// Keys the `.gpg-id` names that the entry isn't encrypted for.
        public let missing: [String]
        /// Keys the entry is encrypted for that the `.gpg-id` doesn't name (names, or key ids
        /// of keys not in the keyring).
        public let extra: [String]
        /// One of your secret keys can open it.
        public let readableByYou: Bool

        public var summary: String {
            var parts: [String] = []
            if !extra.isEmpty { parts.append("Also encrypted for " + extra.joined(separator: ", ")) }
            if !missing.isEmpty { parts.append("Not for " + missing.joined(separator: ", ")) }
            if !readableByYou { parts.append("none of your keys can open it") }
            return parts.joined(separator: "; ")
        }
    }

    /// gpg names hidden recipients (`--throw-keyids`) with this key id: they can't be compared.
    static let hiddenKeyID = "0000000000000000"
    /// Files per gpg run, to keep the argument list short.
    static let batchSize = 200

    /// Checks every entry. Entries whose recipients can't be read (damaged files) or are hidden
    /// are left out.
    public static func run(entries: [String], configuration: PassConfiguration) async throws -> [Mismatch] {
        guard configuration.tools.gpg != nil, !entries.isEmpty else { return [] }
        let keys = await Recipients.publicKeys(configuration: configuration)
        let root = configuration.storeURL
        var files: [(entry: String, url: URL)] = []
        for entry in entries {
            if let url = try? StorePaths.fileURL(forEntry: entry, in: root) { files.append((entry, url)) }
        }
        var mismatches: [Mismatch] = []
        var gpgIDs: [String: GPGIDFile?] = [:]
        var start = 0
        while start < files.count {
            try Task.checkCancellation()
            let batch = Array(files[start..<min(start + batchSize, files.count)])
            let ids = try await keyIDs(of: batch.map(\.url), configuration: configuration)
            for (index, item) in batch.enumerated() {
                guard let found = ids[index] else { continue }
                let folder = (item.entry as NSString).deletingLastPathComponent
                if gpgIDs[folder] == nil { gpgIDs[folder] = .some(StorePaths.recipients(forFolder: folder, in: root)) }
                guard let file = gpgIDs[folder] ?? nil else { continue }
                if let mismatch = compare(entry: item.entry, keyIDs: found, gpgID: file, keys: keys) {
                    mismatches.append(mismatch)
                }
            }
            start += batch.count
        }
        return mismatches
    }

    /// The key ids each file is encrypted for (`ENC_TO` status lines), in order; `nil` for a file
    /// gpg couldn't read. `--list-only` stops before decrypting and writes no output files.
    static func keyIDs(of files: [URL], configuration: PassConfiguration) async throws -> [[String]?] {
        guard let gpg = configuration.tools.gpg, !files.isEmpty else { return files.map { _ in nil } }
        let result = try await ProcessRunner.run(
            gpg, arguments: ["--batch", "--pinentry-mode", "cancel", "--status-fd", "1", "--list-only", "--decrypt-files", "--"]
                + files.map(\.path),
            environment: configuration.processEnvironment())
        // A damaged file makes gpg exit non-zero, but the others are still listed.
        return parseKeyIDs(result.stdoutText, count: files.count)
    }

    static func parseKeyIDs(_ status: String, count: Int) -> [[String]?] {
        var results: [[String]?] = []
        var current: [String]?
        var started = false
        func finish() {
            if started { results.append(current.flatMap { $0.isEmpty ? nil : $0 }) }
            started = false
            current = nil
        }
        for line in status.split(whereSeparator: \.isNewline) {
            let fields = line.split(separator: " ")
            guard fields.count >= 2, fields[0] == "[GNUPG:]" else { continue }
            switch fields[1] {
            case "FILE_START":
                finish()
                started = true
                current = []
            case "ENC_TO" where fields.count >= 3 && fields[2].allSatisfy(\.isHexDigit):
                current?.append(fields[2].uppercased())
            case "FILE_DONE":
                finish()
            default:
                break
            }
        }
        finish()
        // Never misattribute: if gpg listed a different number of files, trust none of it.
        return results.count == count ? results : Array(repeating: nil, count: count)
    }

    /// Compares one entry's key ids with its `.gpg-id`, at the level of whole keys (any of a key's
    /// subkeys counts as that key). `nil` when they agree, or when it can't be told.
    static func compare(entry: String, keyIDs: [String], gpgID: GPGIDFile, keys: [Recipients.PublicKey]) -> Mismatch? {
        guard !keyIDs.contains(hiddenKeyID) else { return nil }
        func owner(of keyID: String) -> Recipients.PublicKey? {
            keys.first { ([$0.fingerprint] + $0.subkeyFingerprints).contains { $0.uppercased().hasSuffix(keyID) } }
        }
        var expected: [Recipients.PublicKey] = []
        var unresolvedLines = 0
        for line in gpgID.recipients {
            if let key = Recipients.key(for: line, in: keys) {
                if !expected.contains(key) { expected.append(key) }
            } else {
                unresolvedLines += 1
            }
        }
        var actual: [Recipients.PublicKey] = []
        var unknownIDs: [String] = []
        for id in keyIDs {
            if let key = owner(of: id) { if !actual.contains(key) { actual.append(key) } }
            else if !unknownIDs.contains(id) { unknownIDs.append(id) }
        }
        let missing = expected.filter { !actual.contains($0) }.map(\.name)
        var extra = actual.filter { !expected.contains($0) }.map(\.name)
        // Key ids not in the keyring may be the `.gpg-id` lines not in the keyring: can't tell.
        if unresolvedLines == 0 { extra += unknownIDs.map { "key \($0)" } }
        // A folder you were never given (not in its .gpg-id) isn't a problem; only a difference is.
        guard !missing.isEmpty || !extra.isEmpty else { return nil }
        let readable = actual.contains(where: \.isYours)
        return Mismatch(entry: entry, keyFolder: gpgID.folderPath, missing: missing, extra: extra, readableByYou: readable)
    }
}

// MARK: - Importing public keys

/// Imports other people's public keys, so a folder can be shared with them: from a file, pasted
/// text, or the owner's mail domain (Web Key Directory). Every import is previewed first with
/// `--import-options show-only`, which changes nothing, and then the same bytes are imported.
/// Secret keys are refused. The app never signs or trusts the key: that's the user's decision.
public enum KeyImport {
    public struct Preview: Sendable, Equatable {
        public let keys: [Recipients.PublicKey]
        /// The bytes the preview was made from, which `importKeys` imports.
        let data: Data
    }

    public enum ImportError: Error, Sendable, Equatable, LocalizedError {
        case empty
        case tooLarge
        case noKeys
        case secretKey
        case invalidEmail
        case notFound(String)
        case lookupFailed(String)
        case failed(String)

        public var errorDescription: String? {
            switch self {
            case .empty: "There’s nothing to import."
            case .tooLarge: "That’s too large to be a public key."
            case .noKeys: "No public key was found in it."
            case .secretKey: "This holds a secret key. Pass for macOS imports only public keys."
            case .invalidEmail: "Enter an email address such as alex@example.com."
            case .notFound(let email): "No key for \(email) was found on its mail domain."
            case .lookupFailed(let reason): "The lookup failed: \(reason)"
            case .failed(let message): "gpg couldn’t import the key. \(message)"
            }
        }

        public var recoverySuggestion: String? {
            switch self {
            case .secretKey: "If it’s your own key, import it in Terminal with gpg --import."
            case .notFound: "Many mail providers don’t publish keys. Ask its owner to send you the key as a file instead."
            default: nil
            }
        }
    }

    /// Public keys are a few kilobytes; a key with many signatures can reach a few hundred.
    public static let maxBytes = 2_000_000

    /// What `data` holds, without importing it.
    public static func preview(_ data: Data, configuration: PassConfiguration) async throws -> Preview {
        guard !data.isEmpty, !String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw ImportError.empty }
        guard data.count <= maxBytes else { throw ImportError.tooLarge }
        guard let gpg = configuration.tools.gpg else { throw ImportError.failed("gpg wasn’t found.") }
        let result = try await ProcessRunner.run(
            gpg, arguments: ["--batch", "--with-colons", "--import-options", "show-only", "--import"],
            environment: configuration.processEnvironment(), input: data)
        return try parsePreview(result.stdoutText, data: data)
    }

    static func parsePreview(_ listing: String, data: Data) throws -> Preview {
        let records = listing.split(whereSeparator: \.isNewline)
        if records.contains(where: { $0.hasPrefix("sec:") || $0.hasPrefix("ssb:") }) { throw ImportError.secretKey }
        let keys = Recipients.parsePublicKeys(listing)
        guard !keys.isEmpty else { throw ImportError.noKeys }
        return Preview(keys: keys, data: data)
    }

    /// Imports what was previewed. Returns the fingerprints now in the keyring.
    @discardableResult
    public static func importKeys(_ preview: Preview, configuration: PassConfiguration) async throws -> [String] {
        guard let gpg = configuration.tools.gpg else { throw ImportError.failed("gpg wasn’t found.") }
        let result = try await ProcessRunner.run(gpg, arguments: ["--batch", "--status-fd", "1", "--import"],
                                                 environment: configuration.processEnvironment(), input: preview.data)
        let imported = result.stdoutText.split(whereSeparator: \.isNewline).compactMap { line -> String? in
            let fields = line.split(separator: " ")
            guard fields.count >= 4, fields[0] == "[GNUPG:]", fields[1] == "IMPORT_OK" else { return nil }
            return String(fields[3])
        }
        guard result.status == 0 || !imported.isEmpty else {
            let last = result.stderrText.split(whereSeparator: \.isNewline).last.map(String.init) ?? ""
            throw ImportError.failed(last.hasPrefix("gpg: ") ? String(last.dropFirst(5)) : last)
        }
        return imported
    }

    // MARK: Web Key Directory

    /// The two places a Web Key Directory serves a key (draft-koch-openpgp-webkey-service): the
    /// advanced method on `openpgpkey.<domain>` first, then the direct method on the domain.
    public static func wkdURLs(for email: String) throws -> [URL] {
        let email = email.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = email.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !email.contains(where: { $0.isWhitespace }) else { throw ImportError.invalidEmail }
        let local = String(parts[0])
        let domain = parts[1].lowercased()
        guard SiteHost.isPlausibleHost(domain), domain.contains("."), !SiteHost.isLocal(domain),
              domain.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" }) else { throw ImportError.invalidEmail }
        // Lowercased in ASCII only, as the spec says.
        let lowered = String(local.unicodeScalars.map { $0.isASCII ? Character($0.properties.lowercaseMapping) : Character($0) })
        let hash = zbase32(Data(Insecure.SHA1.hash(data: Data(lowered.utf8))))
        var query = URLComponents()
        query.queryItems = [URLQueryItem(name: "l", value: local)]
        let suffix = query.percentEncodedQuery.map { "?" + $0 } ?? ""
        return [
            URL(string: "https://openpgpkey.\(domain)/.well-known/openpgpkey/\(domain)/hu/\(hash)\(suffix)")!,
            URL(string: "https://\(domain)/.well-known/openpgpkey/hu/\(hash)\(suffix)")!,
        ]
    }

    static func zbase32(_ data: Data) -> String {
        let alphabet = Array("ybndrfg8ejkmcpqxot1uwisza345h769")
        var output = ""
        var buffer = 0, bits = 0
        for byte in data {
            buffer = (buffer << 8) | Int(byte)
            bits += 8
            while bits >= 5 {
                output.append(alphabet[(buffer >> (bits - 5)) & 31])
                bits -= 5
            }
        }
        if bits > 0 { output.append(alphabet[(buffer << (5 - bits)) & 31]) }
        return output
    }

    public typealias Fetch = @Sendable (URL) async throws -> (data: Data, status: Int)

    /// Looks the address up in its domain's Web Key Directory and previews what it serves, keeping
    /// only keys with a user id for that address. This tells the mail domain that someone looked
    /// the address up; nothing else is sent.
    public static func lookup(email: String, configuration: PassConfiguration,
                              fetch: Fetch = urlSessionFetch()) async throws -> Preview {
        let address = "<\(email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())>"
        var networkError: String?
        for url in try wkdURLs(for: email) {
            let data: Data
            do {
                let response = try await fetch(url)
                networkError = nil
                guard response.status == 200, !response.data.isEmpty else { continue }
                data = response.data
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                networkError = error.localizedDescription // the advanced host often doesn't exist: try the next
                continue
            }
            guard data.count <= maxBytes else { throw ImportError.tooLarge }
            let preview: Preview
            do {
                preview = try await self.preview(data, configuration: configuration)
            } catch ImportError.noKeys, ImportError.empty {
                continue // some domains answer every path with a web page
            }
            let matching = preview.keys.filter { $0.userIDs.contains { $0.lowercased().contains(address) } }
            guard !matching.isEmpty else { continue }
            guard matching.count == preview.keys.count else {
                throw ImportError.lookupFailed("the directory served keys for other addresses too.")
            }
            return preview
        }
        if let networkError { throw ImportError.lookupFailed(networkError) }
        throw ImportError.notFound(email.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// An ephemeral https session (no cookies or cache), redirects only within the same site.
    public static func urlSessionFetch() -> Fetch {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 20
        let session = URLSession(configuration: configuration, delegate: HTTPSOnlyRedirects(), delegateQueue: nil)
        return { url in
            guard url.scheme == "https" else { throw URLError(.unsupportedURL) }
            let (data, response) = try await session.data(from: url)
            return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
        }
    }

    /// A fingerprint in groups of four, for reading aloud and comparing.
    public static func grouped(_ fingerprint: String) -> String {
        stride(from: 0, to: fingerprint.count, by: 4).map { start in
            let from = fingerprint.index(fingerprint.startIndex, offsetBy: start)
            return String(fingerprint[from..<(fingerprint.index(from, offsetBy: 4, limitedBy: fingerprint.endIndex) ?? fingerprint.endIndex)])
        }.joined(separator: " ")
    }
}

// MARK: - Replacing a key across the store

/// Replacing one key with another in every `.gpg-id` that names it (a new key, or a teammate's
/// new key), then re-encrypting each of those folders with `pass init -p`.
public enum KeyRotation {
    /// One `.gpg-id` to rewrite.
    public struct Change: Identifiable, Sendable, Equatable {
        /// The folder holding the `.gpg-id`, `""` for the store's top level.
        public let folder: String
        public let recipients: [String]
        /// Entry files `pass init -p` re-encrypts for this folder.
        public let entries: Int
        public var id: String { folder }
    }

    /// Folders with their own `.gpg-id`, top level first.
    public static func keyFolders(storeRoot: URL) -> [String] {
        var folders: [String] = []
        if FileManager.default.fileExists(atPath: storeRoot.appendingPathComponent(".gpg-id").path) { folders.append("") }
        guard let enumerator = FileManager.default.enumerator(at: storeRoot, includingPropertiesForKeys: [.isDirectoryKey],
                                                              options: [.skipsPackageDescendants]) else { return folders }
        let base = storeRoot.standardizedFileURL.path
        for case let url as URL in enumerator {
            guard (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { continue }
            if url.lastPathComponent.hasPrefix(".") { enumerator.skipDescendants(); continue }
            if FileManager.default.fileExists(atPath: url.appendingPathComponent(".gpg-id").path) {
                let path = url.standardizedFileURL.path
                if path.hasPrefix(base + "/") { folders.append(String(path.dropFirst(base.count + 1))) }
            }
        }
        return folders.sorted { ($0.isEmpty ? 0 : 1, $0) < ($1.isEmpty ? 0 : 1, $1) }
    }

    /// Keys named in any `.gpg-id`, in keyring order.
    public static func keysInUse(storeRoot: URL, keys: [Recipients.PublicKey]) -> [Recipients.PublicKey] {
        var used = Set<String>()
        for folder in keyFolders(storeRoot: storeRoot) {
            for line in StorePaths.recipients(forFolder: folder, in: storeRoot)?.recipients ?? [] {
                if let key = Recipients.key(for: line, in: keys) { used.insert(key.fingerprint) }
            }
        }
        return keys.filter { used.contains($0.fingerprint) }
    }

    /// Every `.gpg-id` naming `old`, with `old` replaced by `new`'s fingerprint (in the same
    /// place, once). Deepest folders first, so re-encrypting the top level finds them done.
    public static func plan(replacing old: Recipients.PublicKey, with new: Recipients.PublicKey,
                            keys: [Recipients.PublicKey], storeRoot: URL) -> [Change] {
        guard old.fingerprint != new.fingerprint else { return [] }
        var changes: [Change] = []
        for folder in keyFolders(storeRoot: storeRoot) {
            guard let file = StorePaths.recipients(forFolder: folder, in: storeRoot), file.folderPath == folder else { continue }
            var lines: [String] = []
            var replaced = false
            for line in file.recipients {
                let key = Recipients.key(for: line, in: keys)
                let token = key == old ? new.fingerprint : line
                if key == old { replaced = true }
                let isNew = Recipients.key(for: token, in: keys) == new
                if isNew, lines.contains(where: { Recipients.key(for: $0, in: keys) == new }) { continue }
                if !lines.contains(token) { lines.append(token) }
            }
            if replaced {
                changes.append(Change(folder: folder, recipients: lines,
                                      entries: Recipients.entryFiles(inFolder: folder, storeRoot: storeRoot).count))
            }
        }
        func depth(_ folder: String) -> Int { folder.split(separator: "/").count }
        return changes.sorted { (depth($0.folder), $1.folder) > (depth($1.folder), $0.folder) }
    }
}
