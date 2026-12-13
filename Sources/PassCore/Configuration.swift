import Foundation

/// Locations of the command-line tools Pass for macOS wraps.
public struct ToolPaths: Sendable, Equatable {
    public var gpg: URL?
    public var pass: URL?
    public var gpgconf: URL?
    public var git: URL?
    /// Directories searched, in order. Also prepended to `PATH` for child processes,
    /// because apps launched from Finder do not inherit the user's shell `PATH`.
    public var searchDirectories: [String]

    public init(gpg: URL?, pass: URL?, gpgconf: URL?, git: URL? = nil, searchDirectories: [String]) {
        self.gpg = gpg
        self.pass = pass
        self.gpgconf = gpgconf
        self.git = git
        self.searchDirectories = searchDirectories
    }
}

public enum ToolLocator {
    /// Homebrew (Apple silicon, Intel), MacPorts, then the system.
    public static let standardDirectories = ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin", "/usr/bin", "/bin"]

    public static func locate(preferredDirectories: [String] = [], fileManager: FileManager = .default) -> ToolPaths {
        let directories = (preferredDirectories + standardDirectories)
            .map { NSString(string: $0).expandingTildeInPath }
            .filter { !$0.isEmpty }
            .uniqued()

        func find(_ names: [String]) -> URL? {
            for directory in directories {
                for name in names {
                    let path = (directory as NSString).appendingPathComponent(name)
                    if fileManager.isExecutableFile(atPath: path) { return URL(fileURLWithPath: path) }
                }
            }
            return nil
        }

        return ToolPaths(
            gpg: find(["gpg", "gpg2"]),
            pass: find(["pass"]),
            gpgconf: find(["gpgconf"]),
            git: find(["git"]).flatMap { url in
                // /usr/bin/git is a stub that pops up an "install developer tools" dialog when
                // the Command Line Tools are missing. Only use it when they are installed.
                guard url.path == "/usr/bin/git" else { return url }
                let installed = ["/Library/Developer/CommandLineTools/usr/bin/git",
                                 "/Applications/Xcode.app/Contents/Developer/usr/bin/git"]
                    .contains { fileManager.isExecutableFile(atPath: $0) }
                return installed ? url : nil
            },
            searchDirectories: directories
        )
    }
}

/// Everything needed to talk to one password store.
public struct PassConfiguration: Sendable, Equatable {
    public var storeURL: URL
    public var tools: ToolPaths
    /// Overrides `GNUPGHOME`. `nil` means inherit it, or use `~/.gnupg`.
    public var gnupgHome: URL?

    public init(storeURL: URL, tools: ToolPaths, gnupgHome: URL? = nil) {
        self.storeURL = storeURL
        self.tools = tools
        self.gnupgHome = gnupgHome
    }

    /// `$PASSWORD_STORE_DIR`, falling back to `~/.password-store`, as `pass` does.
    public static func defaultStoreURL(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let dir = environment["PASSWORD_STORE_DIR"], !dir.isEmpty {
            return URL(fileURLWithPath: NSString(string: dir).expandingTildeInPath, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".password-store", isDirectory: true)
    }

    public var effectiveGnupgHome: URL {
        if let gnupgHome { return gnupgHome }
        if let dir = ProcessInfo.processInfo.environment["GNUPGHOME"], !dir.isEmpty {
            return URL(fileURLWithPath: NSString(string: dir).expandingTildeInPath, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gnupg", isDirectory: true)
    }

    /// Environment for child processes.
    public func processEnvironment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let inherited = env["PATH"]?.split(separator: ":").map(String.init) ?? []
        env["PATH"] = (tools.searchDirectories + inherited).uniqued().joined(separator: ":")
        env["PASSWORD_STORE_DIR"] = storeURL.path
        if let gnupgHome { env["GNUPGHOME"] = gnupgHome.path }
        // English error messages, so stderr can be classified; data bytes are unaffected.
        env.removeValue(forKey: "LC_ALL")
        env["LC_MESSAGES"] = "C"
        return env
    }
}

extension Array where Element: Hashable {
    func uniqued() -> [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}
