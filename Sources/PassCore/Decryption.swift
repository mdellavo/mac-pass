import Foundation

public enum PassError: Error, Sendable, Equatable, LocalizedError {
    case toolMissing(String)
    case invalidEntryPath(String)
    case entryNotFound(String)
    case noSecretKey
    case cancelled
    case pinentryUnavailable(String)
    /// gpg refused to encrypt for a recipient: an expired, revoked or missing key.
    case cannotEncrypt(recipient: String, reason: String)
    case commandFailed(status: Int32, message: String)

    public var errorDescription: String? {
        switch self {
        case .toolMissing(let tool): "\(tool) could not be found."
        case .invalidEntryPath(let path): "“\(path)” is not a valid entry name."
        case .entryNotFound(let path): "“\(path)” is not in the password store."
        case .noSecretKey: "None of your secret keys can decrypt this entry."
        case .cancelled: "Decryption was cancelled."
        case .pinentryUnavailable: "GnuPG could not ask for your passphrase."
        case .cannotEncrypt(let recipient, let reason): "gpg couldn’t encrypt for \(recipient): \(reason)."
        case .commandFailed(let status, let message):
            message.isEmpty ? "Decryption failed (exit status \(status))." : message
        }
    }

    public var recoverySuggestion: String? {
        switch self {
        case .toolMissing(let tool): "Install it with Homebrew (brew install \(tool == "gpg" ? "gnupg" : tool)) or set its folder in Settings."
        case .noSecretKey: "The entry was encrypted for a key that is not in your keyring. Check the folder's .gpg-id."
        case .pinentryUnavailable: "Set pinentry-program to pinentry-mac in gpg-agent.conf. Open Check Setup for the exact command."
        case .cancelled: "Select the entry again to retry."
        case .cannotEncrypt: "Its key may have expired or been revoked, or isn’t in your keyring. Check Setup lists the store’s keys that have expired. Extend your own key with gpg --quick-set-expire; for a teammate’s, import their updated key."
        default: nil
        }
    }

    /// Turns a failed gpg/pass run into a specific error using its English stderr.
    public static func classify(status: Int32, stderr: String, entryPath: String) -> PassError {
        let text = stderr.lowercased()
        if text.contains("is not in the password store") { return .entryNotFound(entryPath) }
        if text.contains("no secret key") { return .noSecretKey }
        if text.contains("operation cancelled") || text.contains("operation canceled") { return .cancelled }
        if text.contains("inappropriate ioctl") || text.contains("no pinentry")
            || text.contains("pinentry") && text.contains("fail") {
            return .pinentryUnavailable(stderr.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if text.contains("encryption failed"), let skipped = skippedRecipient(stderr) { return skipped }
        let lastLine = stderr.split(whereSeparator: \.isNewline).last.map(String.init) ?? ""
        return .commandFailed(status: status, message: lastLine.trimmingCharacters(in: .whitespaces))
    }
}

extension PassError {
    /// gpg's "gpg: <recipient>: skipped: <reason>" line, written when it can't use a recipient's key.
    static func skippedRecipient(_ stderr: String) -> PassError? {
        for line in stderr.split(whereSeparator: \.isNewline) {
            guard line.hasPrefix("gpg: "), let range = line.range(of: ": skipped: ") else { continue }
            let recipient = line[line.index(line.startIndex, offsetBy: 5)..<range.lowerBound]
            let reason = line[range.upperBound...].trimmingCharacters(in: .whitespaces)
            guard !recipient.isEmpty else { continue }
            return .cannotEncrypt(recipient: String(recipient), reason: reason)
        }
        return nil
    }
}

/// Decrypts one entry. Implementations differ in which tool they wrap.
public protocol EntryDecryptor: Sendable {
    /// Returns the decrypted bytes of `entryPath` (e.g. `web/github`).
    func decrypt(entry entryPath: String) async throws -> Data
}

/// Decrypts with `pass show`. This is the default: it honours the user's pass setup
/// (PASSWORD_STORE_GPG_OPTS and so on).
public struct PassCLIDecryptor: EntryDecryptor {
    public let configuration: PassConfiguration

    public init(configuration: PassConfiguration) { self.configuration = configuration }

    public func decrypt(entry entryPath: String) async throws -> Data {
        guard let pass = configuration.tools.pass else { throw PassError.toolMissing("pass") }
        let file = try StorePaths.fileURL(forEntry: entryPath, in: configuration.storeURL)
        guard FileManager.default.fileExists(atPath: file.path) else { throw PassError.entryNotFound(entryPath) }

        let result = try await ProcessRunner.run(
            pass, arguments: ["show", "--", entryPath], environment: configuration.processEnvironment())
        guard result.status == 0 else {
            throw PassError.classify(status: result.status, stderr: result.stderrText, entryPath: entryPath)
        }
        return result.stdout
    }
}

/// Decrypts the `.gpg` file directly with gpg, for systems without `pass`.
public struct GPGDecryptor: EntryDecryptor {
    public let configuration: PassConfiguration

    public init(configuration: PassConfiguration) { self.configuration = configuration }

    public func decrypt(entry entryPath: String) async throws -> Data {
        guard let gpg = configuration.tools.gpg else { throw PassError.toolMissing("gpg") }
        let file = try StorePaths.fileURL(forEntry: entryPath, in: configuration.storeURL)
        guard FileManager.default.fileExists(atPath: file.path) else { throw PassError.entryNotFound(entryPath) }

        // The same options pass uses for gpg2: --batch still lets gpg-agent show pinentry.
        let result = try await ProcessRunner.run(
            gpg, arguments: ["--quiet", "--batch", "--yes", "--decrypt", "--", file.path],
            environment: configuration.processEnvironment())
        guard result.status == 0 else {
            throw PassError.classify(status: result.status, stderr: result.stderrText, entryPath: entryPath)
        }
        return result.stdout
    }
}
