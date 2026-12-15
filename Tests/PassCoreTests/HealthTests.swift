import Foundation
import Testing
@testable import PassCore

@Suite struct SiteHostTests {
    @Test func readsHosts() {
        #expect(SiteHost.from(url: "https://www.GitHub.com/login") == "github.com")
        #expect(SiteHost.from(url: "github.com/login") == "github.com")
        #expect(SiteHost.from(url: "http://192.168.1.1:8080") == "192.168.1.1")
        #expect(SiteHost.from(url: "ftp://example.com") == nil)
        #expect(SiteHost.from(url: "not a url") == nil)
        #expect(SiteHost.guess(fromEntryName: "github.com") == "github.com")
        #expect(SiteHost.guess(fromEntryName: "www.example.org") == "example.org")
        #expect(SiteHost.guess(fromEntryName: "github") == nil)
        #expect(SiteHost.guess(fromEntryName: "notes.txt") == nil)
        #expect(SiteHost.guess(fromEntryName: "id_rsa.pub") == nil)
    }

    @Test func knowsLocalHostsAndHTTP() {
        for host in ["localhost", "router.local", "10.0.0.1", "192.168.1.1", "172.20.0.5", "nas"] { #expect(SiteHost.isLocal(host)) }
        for host in ["example.com", "8.8.8.8", "172.32.0.1", "100.128.0.1"] { #expect(!SiteHost.isLocal(host)) }
        for host in ["0.0.0.0", "100.64.0.1", "::1", "[fe80::1]", "239.1.1.1"] { #expect(SiteHost.isLocal(host)) }
        #expect(SiteHost.isInsecure(url: "http://example.com") && !SiteHost.isInsecure(url: "https://example.com"))
        #expect(TwoFactorSites.supportsOneTimeCodes("github.com") && TwoFactorSites.supportsOneTimeCodes("accounts.google.com"))
        #expect(!TwoFactorSites.supportsOneTimeCodes("notgithub.com") && !TwoFactorSites.supportsOneTimeCodes("example.com"))
        #expect(Set(TwoFactorSites.domains).count == TwoFactorSites.domains.count)
    }
}

@Suite struct BreachTests {
    @Test func hashesLikePwnedPasswords() {
        #expect(PasswordHash.sha1("password") == "5BAA61E4C9B93F3F0682250B6CF8331B7EE68FD8")
    }

    final class Requests: @unchecked Sendable {
        private let lock = NSLock()
        private var requests: [URLRequest] = []
        func add(_ request: URLRequest) { lock.withLock { requests.append(request) } }
        var all: [URLRequest] { lock.withLock { requests } }
    }

    @Test func sendsOnlyTheFiveCharacterPrefix() async throws {
        let breached = PasswordHash.sha1("password")
        let clean = PasswordHash.sha1("correct horse battery staple, but longer and unique 81723")
        let requests = Requests()
        let api = PwnedPasswordsAPI(concurrency: 2) { request in
            requests.add(request)
            let prefix = request.url!.lastPathComponent
            // A real match, a padding line (count 0), and noise.
            var body = "0018A45C4D1DEF81644B54AB7F969B88D65:10\r\n00000000000000000000000000000000000:0\r\n"
            if prefix == "5BAA6" { body += "1E4C9B93F3F0682250B6CF8331B7EE68FD8:9659365\r\n" }
            return (Data(body.utf8), 200)
        }
        let counts = try await api.counts(for: [breached, clean]) { _, _ in }
        #expect(counts == [breached: 9_659_365])
        #expect(requests.all.count == 2)
        for request in requests.all {
            #expect(request.url!.absoluteString.hasPrefix("https://api.pwnedpasswords.com/range/"))
            #expect(request.url!.lastPathComponent.count == 5)
            #expect(request.value(forHTTPHeaderField: "Add-Padding") == "true")
            #expect(request.httpBody == nil && request.httpMethod == "GET")
        }
        #expect(!requests.all.contains { $0.url!.absoluteString.contains(String(breached.dropFirst(5))) })
    }

    @Test func reportsHTTPErrors() async {
        let api = PwnedPasswordsAPI { _ in (Data(), 503) }
        await #expect(throws: BreachError.badResponse(503)) { try await api.counts(for: ["ABCDEF0123"]) { _, _ in } }
    }

    @Test func searchesTheOfflineFile() async throws {
        var rng = SeededGenerator(state: 9)
        var hashes = (0..<3000).map { _ in (0..<40).map { _ in "0123456789ABCDEF".randomElement(using: &rng)! }.map(String.init).joined() }
        hashes.append(PasswordHash.sha1("password"))
        hashes.sort()
        let lines = hashes.enumerated().map { "\($1):\($0 + 1)" }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pwned-\(UUID().uuidString).txt")
        try Data((lines.joined(separator: "\r\n") + "\r\n").utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let file = OfflinePwnedFile(url: url)
        try file.validate()
        let wanted: Set<String> = [hashes[0], hashes[1500], hashes.last!, PasswordHash.sha1("password"), String(repeating: "F", count: 40), String(repeating: "0", count: 40)]
        let counts = try await file.counts(for: wanted) { _, _ in }
        #expect(counts[hashes[0]] == 1 && counts[hashes[1500]] == 1501 && counts[hashes.last!] == hashes.count)
        #expect(counts[PasswordHash.sha1("password")] != nil)
        #expect(counts[String(repeating: "F", count: 40)] == nil || hashes.contains(String(repeating: "F", count: 40)))
        #expect(counts.count == Set(wanted.filter(hashes.contains)).count)

        let bad = FileManager.default.temporaryDirectory.appendingPathComponent("bad-\(UUID().uuidString).txt")
        try Data("hello world\n".utf8).write(to: bad)
        defer { try? FileManager.default.removeItem(at: bad) }
        #expect(throws: BreachError.notAHashFile) { try OfflinePwnedFile(url: bad).validate() }
    }
}

@Suite struct HealthAuditTests {
    struct FakeDecryptor: EntryDecryptor {
        let entries: [String: Data]
        func decrypt(entry path: String) async throws -> Data {
            guard let data = entries[path] else { throw PassError.noSecretKey }
            return data
        }
    }

    struct FakeBreaches: BreachLookup {
        let breached: [String: Int]
        func counts(for hashes: Set<String>, onProgress: @escaping @Sendable (Int, Int) -> Void) async throws -> [String: Int] {
            breached.filter { hashes.contains($0.key) }
        }
    }

    func node(_ path: String) -> StoreNode {
        StoreNode(kind: .entry, name: String(path.split(separator: "/").last!), path: path, children: nil, entryCount: 1)
    }

    @Test func findsEveryKindOfIssue() async throws {
        let strong = "Xk9#mQ2$vL7@pR4!wN8&"
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let texts: [String: String] = [
            "web/github": "\(strong)\nurl: https://github.com\n",               // missing 2FA
            "web/gitlab": "\(strong)\nurl: https://gitlab.com\notpauth://totp/x?secret=JBSWY3DPEHPK3PXP\n", // reused only
            "web/weak": "hunter2\n",                                             // weak + breached
            "web/old": "Qz8!rT5#yU2$iO9@pA6&\nexpires: 2020-01-01\n",           // old + expired
            "home/router": "Lm3$Nb7#Vc1!Xz5@Qw9%\nurl: http://192.168.1.1\n",   // local http: fine
            "home/shop": "Rt6!Yu3#Io8$Pa2@Sd5^\nurl: http://shop.example.com\n", // insecure
            "notes/plain": "\nJust a note.\n",                                    // empty password: skipped
        ]
        var data = texts.mapValues { Data($0.utf8) }
        data["docs/scan"] = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00])
        let nodes = (Array(texts.keys) + ["docs/scan", "web/broken"]).sorted().map(node)
        let lastChanged = ["web/old": now.addingTimeInterval(-800 * 86_400), "web/github": now.addingTimeInterval(-10 * 86_400)]
        let options = HealthAudit.Options(breaches: FakeBreaches(breached: [PasswordHash.sha1("hunter2"): 17_000]))

        let report = try await HealthAudit.run(entries: nodes, decryptor: FakeDecryptor(entries: data),
                                               lastChanged: lastChanged, options: options, now: now) { _ in }
        func issues(_ path: String) -> Set<HealthIssue> { Set(report.findings.first { $0.node.path == path }?.issues.keys ?? [:].keys) }

        #expect(issues("web/github") == [.reused, .missingTwoFactor])
        #expect(issues("web/gitlab") == [.reused])
        #expect(issues("web/weak") == [.weak, .breached])
        #expect(issues("web/old") == [.old, .expired])
        #expect(issues("home/router").isEmpty && issues("notes/plain").isEmpty)
        #expect(issues("home/shop") == [.insecureURL])
        #expect(report.findings.first { $0.node.path == "web/github" }?.reuseGroup == report.findings.first { $0.node.path == "web/gitlab" }?.reuseGroup)
        #expect(report.binary == 1 && report.failures == 1 && report.checked == texts.count)
        #expect(report.breachChecked && report.breachError == nil)
        #expect(report.findings(with: .breached).first?.issues[.breached] == "Seen 17,000 times in breaches")
        #expect(report.hosts["web/github"] == "github.com")

        // Nothing secret in the report: no password, no hash.
        let dump = String(describing: report)
        for secret in [strong, "hunter2", PasswordHash.sha1("hunter2"), PasswordHash.sha1(strong)] { #expect(!dump.contains(secret)) }
    }

    @Test func keepsTheReportWhenTheBreachCheckFails() async throws {
        struct Failing: BreachLookup {
            func counts(for hashes: Set<String>, onProgress: @escaping @Sendable (Int, Int) -> Void) async throws -> [String: Int] {
                throw BreachError.network("offline")
            }
        }
        let report = try await HealthAudit.run(entries: [node("a/b")], decryptor: FakeDecryptor(entries: ["a/b": Data("hunter2\n".utf8)]),
                                               lastChanged: [:], options: .init(breaches: Failing())) { _ in }
        #expect(report.findings.first?.issues[.weak] != nil)
        #expect(report.breachError != nil && !report.breachChecked)
    }

    @Test func readsLastChangesFromGitLog() {
        let log = "@1700000000\n\nstore/web/a.gpg\nstore/web/b.gpg\n@1600000000\n\nstore/web/a.gpg\nstore/.gpg-id\nother/x.gpg\n"
        let dates = GitInfo.parseLastChanges(log, prefix: "store/")
        #expect(dates == ["web/a": Date(timeIntervalSince1970: 1_700_000_000), "web/b": Date(timeIntervalSince1970: 1_700_000_000)])
    }

    /// Recipient mismatches join the report: on an entry that has other issues, or as a new one,
    /// and a second check replaces the first.
    @Test func addsEntriesEncryptedForOtherKeys() {
        var report = HealthReport(findings: [HealthFinding(node: node("weak"), issues: [.weak: "About 20 bits"])],
                                  checked: 3, failures: 0, binary: 0, breachError: nil, breachChecked: false,
                                  hosts: [:], date: .now)
        let nodes = ["weak": node("weak"), "team/x": node("team/x")]
        func mismatch(_ entry: String, _ folder: String) -> RecipientCheck.Mismatch {
            RecipientCheck.Mismatch(entry: entry, keyFolder: folder, missing: [], extra: ["Mate"], readableByYou: true)
        }
        report.setKeyMismatches([mismatch("weak", ""), mismatch("team/x", "team"), mismatch("gone", "")], nodes: nodes)
        #expect(report.findings(with: .wrongKeys).map(\.node.path) == ["team/x", "weak"])
        #expect(report.findings.first { $0.node.path == "weak" }?.issues.count == 2)
        #expect(report.keyFolders == ["weak": "", "team/x": "team", "gone": ""])
        #expect(report.findings(with: .wrongKeys).first?.issues[.wrongKeys] == "Also encrypted for Mate")

        report.setKeyMismatches([], nodes: nodes)
        #expect(report.findings.map(\.node.path) == ["weak"] && report.issueCounts[.wrongKeys] == nil)
    }
}

import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

@Suite struct SiteIconTests {
    static func png(width: Int = 16) -> Data {
        let context = CGContext(data: nil, width: width, height: width, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: width))
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        return data as Data
    }

    @Test func findsIconLinks() {
        let html = """
        <html><head><LINK rel="icon" href="/small.png" sizes="16x16">
        <link rel='shortcut icon' href=/plain.ico>
        <link rel="apple-touch-icon" sizes="180x180" href="https://cdn.example.com/touch.png">
        <link rel="icon" type="image/svg+xml" href="/logo.svg">
        <link rel="icon" href="http://example.com/insecure.png">
        <link rel="stylesheet" href="/style.css"><linkfoo rel="icon" href="/nope.png">
        """
        let urls = SiteIconLocator.candidates(inHTML: html, base: URL(string: "https://example.com/home/")!).map(\.absoluteString)
        #expect(urls == ["https://cdn.example.com/touch.png", "https://example.com/small.png",
                         "https://example.com/plain.ico", "https://example.com/favicon.ico"])
        #expect(SiteIconLocator.candidates(inHTML: "", base: URL(string: "https://a.com/")!).map(\.absoluteString) == ["https://a.com/favicon.ico"])
    }

    final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var urls: [URL] = []
        func add(_ url: URL) { lock.withLock { urls.append(url) } }
        var all: [URL] { lock.withLock { urls } }
    }

    @Test func fetchesFromTheSiteAndCaches() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("icons-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let log = Log()
        let icon = Self.png()
        let cache = SiteIconCache(directory: directory) { url in
            log.add(url)
            switch url.absoluteString {
            case "https://github.com/": return (Data(#"<link rel="icon" href="/fav.png">"#.utf8), url, 200)
            case "https://github.com/fav.png": return (icon, url, 200)
            case "https://example.org/": return (Data("<html></html>".utf8), url, 200)
            case "https://example.org/favicon.ico": return (Data("not an image".utf8), url, 200)
            default: return (Data(), url, 404)
            }
        }
        #expect(await cache.icon(for: "github.com") == icon)
        #expect(await cache.icon(for: "github.com") == icon) // cached: no new requests
        #expect(log.all.map(\.absoluteString) == ["https://github.com/", "https://github.com/fav.png"])

        #expect(await cache.icon(for: "example.org") == nil)
        let before = log.all.count
        #expect(await cache.icon(for: "example.org") == nil) // remembered as missing
        #expect(log.all.count == before)

        // Never asks local or odd hosts.
        for host in ["localhost", "192.168.1.1", "router.local", "nas", "a b.com"] { #expect(await cache.icon(for: host) == nil) }
        #expect(log.all.count == before)
        #expect(log.all.allSatisfy { $0.scheme == "https" })

        // Cache files are named by a hash, so the folder doesn't list your sites.
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect(names.count == 2 && !names.contains { $0.contains("github") || $0.contains("example") })
        await cache.clear()
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    @Test func fetchesIconsOnlyFromTheSiteItself() async {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("icons-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let log = Log()
        let icon = Self.png()
        let links = ["https://10.0.0.1/admin/reboot", "https://localhost/x.png", "https://tracker.example/i.png",
                     "https://192.168.1.1/a.png", "https://cdn.evil.example/e.png"]
            .map { #"<link rel="icon" href="\#($0)">"# }.joined()
        let cache = SiteIconCache(directory: directory) { url in
            log.add(url)
            if url.absoluteString == "https://evil.example/" { return (Data(links.utf8), url, 200) }
            return (icon, url, 200)
        }
        #expect(await cache.icon(for: "evil.example") == icon) // from https://cdn.evil.example or /favicon.ico only
        #expect(log.all.allSatisfy { $0.host == "evil.example" || $0.host == "cdn.evil.example" })
        #expect(SiteIconCache.isOnSite(URL(string: "https://www.example.com/i.png")!, host: "example.com"))
        #expect(SiteIconCache.isOnSite(URL(string: "https://example.com/i.png")!, host: "www.example.com"))
        #expect(!SiteIconCache.isOnSite(URL(string: "https://com/i.png")!, host: "example.com"))
        #expect(!SiteIconCache.isOnSite(URL(string: "https://example.com.evil.net/i.png")!, host: "example.com"))
        #expect(!SiteIconCache.isOnSite(URL(string: "http://example.com/i.png")!, host: "example.com"))
    }

    @Test func refusesRedirectsToHTTP() async {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("icons-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let icon = Self.png()
        let cache = SiteIconCache(directory: directory) { url in
            (url.path == "/favicon.ico" ? icon : Data(), URL(string: "http://evil.example" + url.path)!, 200)
        }
        #expect(await cache.icon(for: "example.com") == nil)
        #expect(SiteIconCache.isImage(icon) && !SiteIconCache.isImage(Self.png(width: 4)) && !SiteIconCache.isImage(Data("x".utf8)))
    }
}
