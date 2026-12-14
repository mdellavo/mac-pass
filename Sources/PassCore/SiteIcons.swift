import CryptoKit
import Foundation
import ImageIO

/// Finds icon links in a page's HTML (`<link rel="icon" href=…>` and the Apple touch icons).
public enum SiteIconLocator {
    /// Candidate icon URLs, best first: touch icons (larger), then sized icons by size, then plain
    /// icons, then `/favicon.ico`. Only https URLs are kept.
    public static func candidates(inHTML html: String, base: URL) -> [URL] {
        struct Candidate { let url: URL; let score: Int }
        var found: [Candidate] = []
        for tag in tags(named: "link", in: html) {
            let attributes = self.attributes(of: tag)
            guard let rel = attributes["rel"]?.lowercased(), let href = attributes["href"], !href.isEmpty,
                  let url = URL(string: href, relativeTo: base)?.absoluteURL, url.scheme == "https" else { continue }
            let rels = Set(rel.split(whereSeparator: \.isWhitespace).map(String.init))
            let type = attributes["type"]?.lowercased() ?? ""
            guard !type.contains("svg"), !url.path.lowercased().hasSuffix(".svg") else { continue } // ImageIO can't draw SVG
            let size = attributes["sizes"].flatMap { sizes in
                sizes.split(separator: " ").compactMap { Int($0.lowercased().split(separator: "x").first ?? "") }.max()
            } ?? 0
            if rels.contains("apple-touch-icon") || rels.contains("apple-touch-icon-precomposed") {
                found.append(Candidate(url: url, score: 1000 + min(size, 512)))
            } else if rels.contains("icon") {
                found.append(Candidate(url: url, score: size > 0 ? 500 + min(size, 256) : 100))
            }
        }
        var seen = Set<URL>()
        var urls = found.sorted { $0.score > $1.score }.map(\.url).filter { seen.insert($0).inserted }
        if let favicon = URL(string: "/favicon.ico", relativeTo: base)?.absoluteURL, seen.insert(favicon).inserted {
            urls.append(favicon)
        }
        return Array(urls.prefix(4))
    }

    static func tags(named name: String, in html: String) -> [Substring] {
        var tags: [Substring] = []
        var rest = html[...]
        let opener = "<" + name
        while let start = rest.range(of: opener, options: .caseInsensitive) {
            guard let end = rest[start.upperBound...].firstIndex(of: ">") else { break }
            let next = rest[start.upperBound...].first
            if next == nil || next!.isWhitespace || next == "/" { tags.append(rest[start.upperBound..<end]) }
            rest = rest[rest.index(after: end)...]
        }
        return tags
    }

    static func attributes(of tag: Substring) -> [String: String] {
        var result: [String: String] = [:]
        var index = tag.startIndex
        func skipSpaces() { while index < tag.endIndex, tag[index].isWhitespace || tag[index] == "/" { index = tag.index(after: index) } }
        while true {
            skipSpaces()
            guard index < tag.endIndex else { break }
            let nameStart = index
            while index < tag.endIndex, !tag[index].isWhitespace, tag[index] != "=" { index = tag.index(after: index) }
            let name = tag[nameStart..<index].lowercased()
            skipSpaces()
            var value = ""
            if index < tag.endIndex, tag[index] == "=" {
                index = tag.index(after: index)
                while index < tag.endIndex, tag[index].isWhitespace { index = tag.index(after: index) }
                if index < tag.endIndex, tag[index] == "\"" || tag[index] == "'" {
                    let quote = tag[index]
                    index = tag.index(after: index)
                    let valueStart = index
                    while index < tag.endIndex, tag[index] != quote { index = tag.index(after: index) }
                    value = String(tag[valueStart..<index])
                    if index < tag.endIndex { index = tag.index(after: index) }
                } else {
                    let valueStart = index
                    while index < tag.endIndex, !tag[index].isWhitespace { index = tag.index(after: index) }
                    value = String(tag[valueStart..<index])
                }
            }
            if !name.isEmpty, result[name] == nil {
                result[name] = value.replacingOccurrences(of: "&amp;", with: "&")
            }
        }
        return result
    }
}

/// Site icons, fetched from the site itself over https (never from a third-party icon service)
/// and cached on disk by a hash of the host, outside the store. The store is never written.
public actor SiteIconCache {
    public typealias Fetch = @Sendable (URL) async throws -> (data: Data, finalURL: URL, status: Int)

    public let directory: URL
    let fetch: Fetch
    let now: @Sendable () -> Date
    private var inFlight: [String: Task<Data?, Never>] = [:]

    /// Icons are refreshed after this long; sites without one are tried again after `retryAfter`.
    static let refreshAfter: TimeInterval = 30 * 86_400
    static let retryAfter: TimeInterval = 7 * 86_400
    static let maxIconBytes = 512 * 1024
    static let maxPageBytes = 512 * 1024

    public init(directory: URL, fetch: Fetch? = nil, now: @escaping @Sendable () -> Date = { .now }) {
        self.directory = directory
        self.fetch = fetch ?? Self.urlSessionFetch()
        self.now = now
    }

    /// `~/Library/Caches/<bundle id>/SiteIcons`.
    public static var defaultDirectory: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return caches.appendingPathComponent(Bundle.main.bundleIdentifier ?? "pass-macos")
            .appendingPathComponent("SiteIcons", isDirectory: true)
    }

    /// Whether the app may ask `host` for an icon: a public host name, not your own network.
    public static func canFetch(_ host: String) -> Bool {
        SiteHost.isPlausibleHost(host) && !SiteHost.isLocal(host)
    }

    /// The cached icon, without fetching.
    public func cached(_ host: String) -> Data? {
        guard let data = try? Data(contentsOf: file(for: host)), !data.isEmpty else { return nil }
        return data
    }

    /// The icon for `host`: from the cache, or fetched once (concurrent callers share the fetch).
    public func icon(for host: String) async -> Data? {
        guard Self.canFetch(host) else { return nil }
        let file = file(for: host)
        if let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
           let modified = attributes[.modificationDate] as? Date {
            let size = (attributes[.size] as? Int) ?? 0
            let age = now().timeIntervalSince(modified)
            if size > 0, age < Self.refreshAfter { return cached(host) }
            if size == 0, age < Self.retryAfter { return nil }
        }
        if let task = inFlight[host] { return await task.value }
        let fetch = fetch
        let task = Task<Data?, Never> { await Self.download(host: host, fetch: fetch) }
        inFlight[host] = task
        let data = await task.value
        inFlight[host] = nil
        if Task.isCancelled { return data }
        store(data, for: host)
        return data ?? cached(host) // keep an old icon if the refresh failed
    }

    /// Deletes every cached icon.
    public func clear() {
        try? FileManager.default.removeItem(at: directory)
    }

    func file(for host: String) -> URL {
        let digest = SHA256.hash(data: Data(host.lowercased().utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(digest)
    }

    private func store(_ data: Data?, for host: String) {
        let file = file(for: host)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let data {
            try? data.write(to: file, options: .atomic)
        } else if (try? Data(contentsOf: file))?.isEmpty ?? true {
            // Remember that there's no icon, so the site isn't asked again for a while.
            try? Data().write(to: file, options: .atomic)
        } else {
            // A refresh failed: keep the old icon, try again later.
            try? FileManager.default.setAttributes([.modificationDate: now().addingTimeInterval(Self.retryAfter - Self.refreshAfter)],
                                                   ofItemAtPath: file.path)
        }
    }

    /// Whether `url` belongs to the site `host`: https, the same host, a subdomain of it or the
    /// domain it is a subdomain of (www.example.com and example.com), and never a local address.
    /// Icon links and redirects pointing anywhere else are ignored.
    static func isOnSite(_ url: URL, host: String) -> Bool {
        guard url.scheme == "https", let other = url.host?.lowercased(), canFetch(other) else { return false }
        let host = host.lowercased()
        return SiteHost.host(other, isIn: host) || (SiteHost.host(host, isIn: other) && other.contains("."))
    }

    static func download(host: String, fetch: Fetch) async -> Data? {
        guard let page = URL(string: "https://\(host)/") else { return nil }
        var candidates: [URL]
        if let response = try? await fetch(page), response.status == 200, isOnSite(response.finalURL, host: host),
           response.data.count <= maxPageBytes {
            candidates = SiteIconLocator.candidates(inHTML: String(decoding: response.data, as: UTF8.self), base: response.finalURL)
                .filter { isOnSite($0, host: host) }
        } else {
            candidates = [URL(string: "https://\(host)/favicon.ico")!]
        }
        if candidates.isEmpty { candidates = [URL(string: "https://\(host)/favicon.ico")!] }
        for url in candidates {
            if Task.isCancelled { return nil }
            guard let response = try? await fetch(url), response.status == 200, isOnSite(response.finalURL, host: host),
                  response.data.count <= maxIconBytes, isImage(response.data) else { continue }
            return response.data
        }
        return nil
    }

    /// A bitmap ImageIO can decode (PNG, ICO, JPEG, GIF, WebP…), at least 8 pixels wide.
    static func isImage(_ data: Data) -> Bool {
        guard !data.isEmpty, let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int else { return false }
        return width >= 8
    }

    /// An ephemeral session: no cookies, no cache, no referrer, https only (redirects to http are
    /// refused), short timeouts.
    static func urlSessionFetch() -> Fetch {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 20
        configuration.httpAdditionalHeaders = ["Accept": "text/html,image/*;q=0.9,*/*;q=0.5"]
        let session = URLSession(configuration: configuration, delegate: HTTPSOnlyRedirects(), delegateQueue: nil)
        return { url in
            guard url.scheme == "https" else { throw URLError(.unsupportedURL) }
            let (data, response) = try await session.data(from: url)
            return (data, response.url ?? url, (response as? HTTPURLResponse)?.statusCode ?? 0)
        }
    }
}

final class HTTPSOnlyRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        // Only to the same site as the request that started it: https, and never a local address.
        guard let url = request.url, let host = task.originalRequest?.url?.host,
              SiteIconCache.isOnSite(url, host: host) else { return nil }
        return request
    }
}
