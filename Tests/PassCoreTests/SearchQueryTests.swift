import Foundation
import Testing
@testable import PassCore

@Suite struct SearchQueryTests {
    @Test func parsesWordsAndFilters() {
        let query = SearchQuery.parse(#"Git user:Alex -tag:old account:"main card" https://x.com"#)
        #expect(query.terms == ["git", "https://x.com"])
        #expect(query.clauses == [
            .init(filter: .username("alex"), negated: false),
            .init(filter: .tag("old"), negated: true),
            .init(filter: .field(key: "account", value: "main card"), negated: false),
        ])
        #expect(query.needsContent)
        #expect(!SearchQuery.parse("git folder:work").needsContent)
        #expect(SearchQuery.parse("is:expired is:expiring is:otp is:tagged").clauses.map(\.filter)
                == [.expired, .expiringSoon, .hasOneTimeCode, .tagged])
    }

    @Test func refusesSecretFieldsAndUnknownStates() {
        let query = SearchQuery.parse("password:hunter2 pin:1234 otp:abc api-token:x is:weird")
        #expect(query.clauses.isEmpty)
        #expect(query.refused == ["password:hunter2", "pin:1234", "otp:abc", "api-token:x", "is:weird"])
        #expect(query.isEmpty)
    }

    @Test func folderFilterWorksOnNames() {
        let entries = ["Work/github", "Work/gitlab", "Personal/github"].map {
            StoreNode(kind: .entry, name: String($0.split(separator: "/").last!), path: $0, children: nil, entryCount: 1)
        }
        #expect(StoreSearch.search(entries, query: "git folder:work").map(\.node.path) == ["Work/github", "Work/gitlab"])
        #expect(StoreSearch.search(entries, query: "folder:personal").map(\.node.path) == ["Personal/github"])
        #expect(StoreSearch.search(entries, query: "hub -in:work").map(\.node.path) == ["Personal/github"])
        // Content filters are left to the search inside entries.
        #expect(StoreSearch.search(entries, query: "git user:alex").isEmpty)
    }

    let entry = EntryParser.parse(text: """
        s3cr3t
        user: alex@example.com
        url: https://github.com/login
        tags: work, code
        expires: 2020-01-31
        account: Main card
        pin: 4321
        otpauth://totp/x?secret=JBSWY3DPEHPK3PXP
        """)

    func match(_ text: String) -> [ContentMatch]? {
        ContentSearch.matches(in: entry, path: "Work/github", query: SearchQuery.parse(text))
    }

    @Test func filtersMatchDecryptedFields() {
        #expect(match("user:alex")?.map(\.fieldKey) == ["user"])
        #expect(match("url:github tag:code")?.map(\.fieldKey) == ["url", "tags"])
        #expect(match("tag:cod") == nil) // tags match exactly
        #expect(match("account:main")?.first?.snippet == "Main card")
        #expect(match("is:expired")?.map(\.fieldKey) == ["expires"])
        #expect(match("is:expiring") == nil)
        #expect(match("is:otp") == [])
        #expect(match("-tag:old") == [])
        #expect(match("-tag:work") == nil)
        #expect(match("github is:tagged") != nil) // word found in the path, filter in content
        #expect(match("user:bob") == nil)
    }

    @Test func secretValuesStayUnsearchable() {
        #expect(match("pin:4321") == nil)
        #expect(match("password:s3cr3t") == nil)
        #expect(match("4321") == nil)
        #expect(match("JBSWY3DP") == nil)
    }
}
