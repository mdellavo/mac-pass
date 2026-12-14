import CryptoKit
import Foundation

/// Looks up how often passwords appear in known breaches, by SHA-1 hash (uppercase hex).
/// Never sees a password: callers hash first and drop the hashes afterwards.
public protocol BreachLookup: Sendable {
    /// Breach counts for the hashes that were found; hashes not in the result were not found.
    func counts(for hashes: Set<String>, onProgress: @escaping @Sendable (Int, Int) -> Void) async throws -> [String: Int]
}

public enum BreachError: Error, Sendable, Equatable, LocalizedError {
    case badResponse(Int)
    case network(String)
    case notAHashFile
    case unreadable(String)

    public var errorDescription: String? {
        switch self {
        case .badResponse(let status): "Have I Been Pwned answered with an error (HTTP \(status))."
        case .network(let message): "Have I Been Pwned could not be reached: \(message)"
        case .notAHashFile: "That file is not a Pwned Passwords SHA-1 file (lines like “HASH:COUNT”, sorted by hash)."
        case .unreadable(let message): "The breach file could not be read: \(message)"
        }
    }
}

public enum PasswordHash {
    /// Uppercase hex SHA-1, the format Pwned Passwords uses.
    public static func sha1(_ password: String) -> String {
        Insecure.SHA1.hash(data: Data(password.utf8)).map { String(format: "%02X", $0) }.joined()
    }
}

/// The Have I Been Pwned Pwned Passwords range API (k-anonymity): only the first five hex
/// characters of each hash are sent, responses are padded (`Add-Padding: true`) so their size
/// says nothing, and the session keeps no cache or cookies. Nothing else is sent.
public struct PwnedPasswordsAPI: BreachLookup {
    public typealias Fetch = @Sendable (URLRequest) async throws -> (Data, Int)
    let fetch: Fetch
    let concurrency: Int

    public static let baseURL = URL(string: "https://api.pwnedpasswords.com/range/")!

    public init(concurrency: Int = 4) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.timeoutIntervalForRequest = 20
        let session = URLSession(configuration: configuration)
        self.init(concurrency: concurrency) { request in
            let (data, response) = try await session.data(for: request)
            return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
        }
    }

    init(concurrency: Int = 4, fetch: @escaping Fetch) {
        self.fetch = fetch
        self.concurrency = concurrency
    }

    static func request(prefix: String) -> URLRequest {
        var request = URLRequest(url: baseURL.appendingPathComponent(prefix))
        request.setValue("true", forHTTPHeaderField: "Add-Padding")
        request.setValue("pass-macos", forHTTPHeaderField: "User-Agent")
        return request
    }

    public func counts(for hashes: Set<String>, onProgress: @escaping @Sendable (Int, Int) -> Void) async throws -> [String: Int] {
        let byPrefix = Dictionary(grouping: hashes.map { $0.uppercased() }) { String($0.prefix(5)) }
        let prefixes = Array(byPrefix.keys).sorted()
        var found: [String: Int] = [:]
        var done = 0
        try await withThrowingTaskGroup(of: (String, [String: Int]).self) { group in
            var next = 0
            func addNext() {
                guard next < prefixes.count else { return }
                let prefix = prefixes[next]
                next += 1
                group.addTask {
                    let (data, status) = try await fetchRange(prefix)
                    guard status == 200 else { throw BreachError.badResponse(status) }
                    return (prefix, Self.parse(data, prefix: prefix))
                }
            }
            for _ in 0..<max(1, concurrency) { addNext() }
            while let (prefix, suffixes) = try await group.next() {
                for hash in byPrefix[prefix] ?? [] {
                    if let count = suffixes[String(hash.dropFirst(5))] { found[hash] = count }
                }
                done += 1
                onProgress(done, prefixes.count)
                addNext()
            }
        }
        return found
    }

    private func fetchRange(_ prefix: String) async throws -> (Data, Int) {
        do { return try await fetch(Self.request(prefix: prefix)) } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw BreachError.network(error.localizedDescription)
        }
    }

    /// "SUFFIX:COUNT" lines; padding lines have a count of 0 and are dropped.
    static func parse(_ data: Data, prefix: String) -> [String: Int] {
        var result: [String: Int] = [:]
        for line in String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: ":")
            guard parts.count == 2, let count = Int(parts[1].trimmingCharacters(in: .whitespaces)), count > 0 else { continue }
            result[parts[0].uppercased()] = count
        }
        return result
    }
}

/// The downloadable Pwned Passwords file ("HASH:COUNT" lines, SHA-1, sorted by hash), searched in
/// place with a binary search over byte offsets: no network, and no need to load it.
public struct OfflinePwnedFile: BreachLookup {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    /// Checks that the file starts with a SHA-1 "HASH:COUNT" line.
    public func validate() throws {
        let handle = try open()
        defer { try? handle.close() }
        guard let line = try Self.line(in: handle, atOrAfter: 0, size: try size(handle)),
              line.hash.count == 40, line.hash.allSatisfy(\.isHexDigit) else { throw BreachError.notAHashFile }
    }

    public func counts(for hashes: Set<String>, onProgress: @escaping @Sendable (Int, Int) -> Void) async throws -> [String: Int] {
        try validate()
        let handle = try open()
        defer { try? handle.close() }
        let size = try size(handle)
        var found: [String: Int] = [:]
        for (index, hash) in hashes.map({ $0.uppercased() }).sorted().enumerated() {
            try Task.checkCancellation()
            if let count = try Self.lookup(hash, in: handle, size: size) { found[hash] = count }
            onProgress(index + 1, hashes.count)
        }
        return found
    }

    private func open() throws -> FileHandle {
        do { return try FileHandle(forReadingFrom: url) } catch { throw BreachError.unreadable(error.localizedDescription) }
    }

    private func size(_ handle: FileHandle) throws -> UInt64 {
        do { return try handle.seekToEnd() } catch { throw BreachError.unreadable(error.localizedDescription) }
    }

    struct Line { let start: UInt64; let end: UInt64; let hash: String; let count: Int }

    /// The first line that starts at or after `offset` (a line starts at 0 or after a newline).
    static func line(in handle: FileHandle, atOrAfter offset: UInt64, size: UInt64) throws -> Line? {
        var position = offset
        if offset > 0 {
            // Find the newline at or after offset - 1.
            try handle.seek(toOffset: offset - 1)
            var skipped: UInt64 = 0
            while true {
                guard let chunk = try handle.read(upToCount: 256), !chunk.isEmpty else { return nil }
                if let newline = chunk.firstIndex(of: 0x0A) {
                    position = offset - 1 + skipped + UInt64(newline - chunk.startIndex) + 1
                    break
                }
                skipped += UInt64(chunk.count)
            }
        }
        guard position < size else { return nil }
        try handle.seek(toOffset: position)
        guard let chunk = try handle.read(upToCount: 128), !chunk.isEmpty else { return nil }
        let lineBytes = chunk.firstIndex(of: 0x0A).map { chunk[chunk.startIndex..<$0] } ?? chunk[...]
        let text = String(decoding: lineBytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = text.split(separator: ":")
        guard parts.count == 2, let count = Int(parts[1]) else { throw BreachError.notAHashFile }
        let end = position + UInt64(lineBytes.count) + (chunk.count > lineBytes.count ? 1 : 0)
        return Line(start: position, end: end, hash: parts[0].uppercased(), count: count)
    }

    /// Binary search for `hash`. Lines starting before `low` are known to sort before it.
    static func lookup(_ hash: String, in handle: FileHandle, size: UInt64) throws -> Int? {
        var low: UInt64 = 0, high = size
        while low < high {
            let middle = low + (high - low) / 2
            guard let line = try line(in: handle, atOrAfter: middle, size: size) else { high = middle; continue }
            if line.hash < hash { low = line.end } else { high = middle }
        }
        guard let line = try line(in: handle, atOrAfter: low, size: size), line.hash == hash else { return nil }
        return line.count
    }
}
