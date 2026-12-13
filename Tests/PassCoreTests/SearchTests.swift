import Foundation
import Testing
@testable import PassCore

private func entry(_ path: String) -> StoreNode {
    StoreNode(kind: .entry, name: String(path.split(separator: "/").last!), path: path, children: nil, entryCount: 1)
}

@Suite struct FuzzySearchTests {
    let entries = ["web/github", "work/git-server", "web/gitlab", "banks/acme", "email/gmail-personal",
                   "social/mastodon", "Services/GoogleCloud"].map(entry)

    @Test func subsequenceRequired() {
        #expect(FuzzyMatcher.match("ghb", in: "web/github") != nil)
        #expect(FuzzyMatcher.match("bhg", in: "web/github") == nil)
        #expect(FuzzyMatcher.match("", in: "x")?.offsets == [])
        #expect(FuzzyMatcher.match("toolong", in: "x") == nil)
    }

    @Test func offsetsPointAtMatchedCharacters() throws {
        let hit = try #require(FuzzyMatcher.match("gh", in: "web/github"))
        #expect(hit.offsets == [4, 7]) // g at word start, then h
    }

    @Test func prefersWordStartsAndRuns() {
        let results = StoreSearch.search(entries, query: "git")
        #expect(results.map(\.node.path).prefix(3).sorted() == ["web/github", "web/gitlab", "work/git-server"])
        #expect(!results.contains { $0.node.path == "banks/acme" })
    }

    @Test func acronymMatchesCamelCaseAndSeparators() {
        #expect(StoreSearch.search(entries, query: "gc").first?.node.path == "Services/GoogleCloud")
        #expect(StoreSearch.search(entries, query: "gmp").first?.node.path == "email/gmail-personal")
    }

    @Test func everyTermMustMatch() {
        #expect(StoreSearch.search(entries, query: "web lab").map(\.node.path) == ["web/gitlab"])
        #expect(StoreSearch.search(entries, query: "web zzz").isEmpty)
        #expect(StoreSearch.search(entries, query: "   ").isEmpty)
    }

    @Test func nameBeatsFolder() {
        let nodes = ["mastodon/other", "social/mastodon"].map(entry)
        #expect(StoreSearch.search(nodes, query: "mastodon").first?.node.path == "social/mastodon")
    }
}

@Suite struct ContentSearchTests {
    let parsed = EntryParser.parse(text: "hunter2\nusername: marc\napi key: s3cr3tvalue\nurl: https://example.com\nRecovery codes are in the safe\n")

    @Test func searchesPlainFieldsAndNotes() throws {
        let hits = try #require(ContentSearch.matches(in: parsed, path: "web/example", terms: ["marc"]))
        #expect(hits.map(\.fieldKey) == ["username"])
        #expect(hits.first?.snippet == "marc")
        #expect(ContentSearch.matches(in: parsed, path: "web/example", terms: ["safe"])?.first?.fieldKey == "notes")
    }

    @Test func neverSearchesSecrets() {
        #expect(ContentSearch.matches(in: parsed, path: "web/example", terms: ["hunter2"]) == nil)
        #expect(ContentSearch.matches(in: parsed, path: "web/example", terms: ["s3cr3t"]) == nil)
    }

    @Test func termsCanSplitBetweenPathAndContent() {
        #expect(ContentSearch.matches(in: parsed, path: "web/example", terms: ["web", "marc"])?.count == 1)
        // A path-only hit is left to name search.
        #expect(ContentSearch.matches(in: parsed, path: "web/example", terms: ["web"]) == nil)
    }

    @Test func runReportsMatchesFailuresAndProgress() async throws {
        struct FakeDecryptor: EntryDecryptor {
            func decrypt(entry: String) async throws -> Data {
                switch entry {
                case "a": Data("pw\nlogin: alice\n".utf8)
                case "b": Data("pw\nlogin: bob\n".utf8)
                default: throw PassError.noSecretKey
                }
            }
        }
        let counter = Counter()
        let outcome = try await ContentSearch.run(entries: ["a", "b", "c"].map(entry), query: "alice",
                                                  decryptor: FakeDecryptor()) { _ in counter.increment() }
        #expect(outcome.results.map(\.node.path) == ["a"])
        #expect(outcome.failures == 1)
        #expect(counter.value == 3)
    }

    @Test func cancelledPassphrasePromptStopsSearch() async {
        struct Cancelling: EntryDecryptor {
            func decrypt(entry: String) async throws -> Data { throw PassError.cancelled }
        }
        await #expect(throws: CancellationError.self) {
            try await ContentSearch.run(entries: ["a", "b"].map(entry), query: "x", decryptor: Cancelling()) { _ in }
        }
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}

@Suite struct StoreWatcherTests {
    @Test func ignoresGitOnlyChanges() {
        #expect(!StoreWatcher.isRelevant(["/s/.git/index", "/s/.git/objects/ab/cd", "/s/.git"]))
        #expect(StoreWatcher.isRelevant(["/s/.git/index", "/s/web/github.gpg"]))
        #expect(StoreWatcher.isRelevant(["/s/web"]))
        #expect(!StoreWatcher.isRelevant([String]()))
    }

    /// FSEvents timing varies (CI machines can deliver late events), so this only checks
    /// that a real change is reported.
    @Test func reportsChanges() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("pass-macos-watch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let counter = Counter()
        let watcher = StoreWatcher(url: root, latency: 0.1) { counter.increment() }
        watcher.start()
        defer { watcher.stop() }
        try await Task.sleep(for: .milliseconds(300))

        try Data("x".utf8).write(to: root.appendingPathComponent("new.gpg"))
        for _ in 0..<30 where counter.value == 0 { try await Task.sleep(for: .milliseconds(100)) }
        #expect(counter.value > 0)
    }
}
