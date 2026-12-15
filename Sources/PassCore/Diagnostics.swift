import Foundation

/// One line of the setup check.
public struct DiagnosticCheck: Identifiable, Sendable, Equatable {
    public enum Status: Int, Sendable, Comparable {
        case ok, warning, error
        public static func < (a: Status, b: Status) -> Bool { a.rawValue < b.rawValue }
    }

    public let id: String
    public let title: String
    public let status: Status
    public let detail: String
    /// A shell command the user can copy to fix the problem. Pass for macOS never runs it itself.
    public let fixCommand: String?

    public init(id: String, title: String, status: Status, detail: String, fixCommand: String? = nil) {
        self.id = id
        self.title = title
        self.status = status
        self.detail = detail
        self.fixCommand = fixCommand
    }
}

/// Checks that gpg, pass, pinentry and the store are usable from a GUI app.
public enum Diagnostics {
    public static func run(configuration: PassConfiguration) async -> [DiagnosticCheck] {
        let env = configuration.processEnvironment()
        var checks: [DiagnosticCheck] = []

        // gpg
        if let gpg = configuration.tools.gpg {
            let result = try? await ProcessRunner.run(gpg, arguments: ["--version"], environment: env)
            let version = result?.stdoutText.split(whereSeparator: \.isNewline).first.map(String.init) ?? "unknown version"
            checks.append(.init(id: "gpg", title: "GnuPG", status: .ok, detail: "\(version) at \(tilde(gpg))"))
        } else {
            checks.append(.init(id: "gpg", title: "GnuPG", status: .error,
                                detail: "gpg was not found in \(configuration.tools.searchDirectories.joined(separator: ", ")).",
                                fixCommand: "brew install gnupg"))
        }

        // pass
        if let pass = configuration.tools.pass {
            let result = try? await ProcessRunner.run(pass, arguments: ["version"], environment: env)
            let version = result.flatMap { parsePassVersion($0.stdoutText) } ?? "unknown version"
            checks.append(.init(id: "pass", title: "pass", status: .ok, detail: "pass \(version) at \(tilde(pass))"))
        } else {
            checks.append(.init(id: "pass", title: "pass", status: .warning,
                                detail: "pass was not found. Pass for macOS can still decrypt with gpg directly (Settings → Decrypt using).",
                                fixCommand: "brew install pass"))
        }

        // pinentry: without a graphical pinentry, gpg cannot ask for a passphrase from a GUI app.
        checks.append(pinentryCheck(gnupgHome: configuration.effectiveGnupgHome))

        // Secret keys
        if let gpg = configuration.tools.gpg {
            let result = try? await ProcessRunner.run(gpg, arguments: ["--list-secret-keys", "--with-colons"], environment: env)
            let count = result.map { countSecretKeys($0.stdoutText) } ?? 0
            checks.append(count > 0
                ? .init(id: "keys", title: "Secret keys", status: .ok, detail: "\(count) secret key\(count == 1 ? "" : "s") in your keyring.")
                : .init(id: "keys", title: "Secret keys", status: .error,
                        detail: "No secret keys found, so nothing can be decrypted. Import your key with gpg --import."))
        }

        // Keys the store encrypts for that expired or expire soon (no output without a store).
        if configuration.tools.gpg != nil, !KeyExpiryCheck.storeRecipients(storeRoot: configuration.storeURL).isEmpty {
            checks += KeyExpiryCheck.diagnostics(await KeyExpiryCheck.check(configuration: configuration))
        }

        // Store
        let store = configuration.storeURL
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: store.path, isDirectory: &isDirectory), isDirectory.boolValue {
            if let ids = StorePaths.recipients(forFolder: "", in: store) {
                checks.append(.init(id: "store", title: "Password store", status: .ok,
                                    detail: "\(tilde(store)), encrypted for \(ids.recipients.joined(separator: ", "))."))
            } else {
                checks.append(.init(id: "store", title: "Password store", status: .warning,
                                    detail: "\(tilde(store)) has no .gpg-id, so it was not set up with pass init.",
                                    fixCommand: "pass init <your-gpg-key-id>"))
            }
        } else {
            checks.append(.init(id: "store", title: "Password store", status: .error,
                                detail: "No folder at \(tilde(store)). Choose your store in Settings.",
                                fixCommand: "pass init <your-gpg-key-id>"))
        }

        return checks
    }

    static func pinentryCheck(gnupgHome: URL) -> DiagnosticCheck {
        let confURL = gnupgHome.appendingPathComponent("gpg-agent.conf")
        let fix = "echo \"pinentry-program $(brew --prefix)/bin/pinentry-mac\" >> \(confURL.path) && gpgconf --kill gpg-agent"
        let conf = (try? String(contentsOf: confURL, encoding: .utf8)) ?? ""

        guard let program = parsePinentryProgram(conf) else {
            return .init(id: "pinentry", title: "Passphrase prompt", status: .warning,
                         detail: "gpg-agent.conf does not set pinentry-program. The default pinentry may only work in a terminal, so passphrase prompts can fail from Pass for macOS. Install pinentry-mac (brew install pinentry-mac), then:",
                         fixCommand: fix)
        }
        guard FileManager.default.isExecutableFile(atPath: program) else {
            return .init(id: "pinentry", title: "Passphrase prompt", status: .error,
                         detail: "pinentry-program points to \(program), which does not exist.", fixCommand: fix)
        }
        if program.contains("pinentry-mac") {
            return .init(id: "pinentry", title: "Passphrase prompt", status: .ok, detail: "Using \(tilde(program)).")
        }
        return .init(id: "pinentry", title: "Passphrase prompt", status: .warning,
                     detail: "Using \(tilde(program)). If it is not graphical, passphrase prompts will fail. pinentry-mac is recommended.",
                     fixCommand: fix)
    }

    /// Paths under the home folder as `~/…`.
    static func tilde(_ url: URL) -> String { tilde(url.path) }
    static func tilde(_ path: String) -> String { (path as NSString).abbreviatingWithTildeInPath }

    /// The last `pinentry-program` line wins, as in gpg-agent.
    static func parsePinentryProgram(_ conf: String) -> String? {
        var program: String?
        for line in conf.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.hasPrefix("#"), trimmed.hasPrefix("pinentry-program") else { continue }
            let value = trimmed.dropFirst("pinentry-program".count).trimmingCharacters(in: .whitespaces)
            if !value.isEmpty { program = NSString(string: value).expandingTildeInPath }
        }
        return program
    }

    /// `pass version` prints an ASCII-art banner containing e.g. `v1.7.4`.
    static func parsePassVersion(_ output: String) -> String? {
        for token in output.split(whereSeparator: { $0.isWhitespace || $0 == "=" }) {
            if token.hasPrefix("v"), token.dropFirst().first?.isNumber == true { return String(token) }
        }
        return nil
    }

    static func countSecretKeys(_ colonOutput: String) -> Int {
        colonOutput.split(whereSeparator: \.isNewline).filter { $0.hasPrefix("sec:") }.count
    }
}
