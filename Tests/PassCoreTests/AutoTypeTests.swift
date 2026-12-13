import Foundation
import Testing
@testable import PassCore

@Suite struct AutoTypeTests {
    let entry = EntryParser.parse(text: """
        pa{ss}
        user: alex
        url: example.com
        account: 42
        otpauth://totp/x?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ
        """)

    @Test func defaultSequenceTypesLogin() throws {
        #expect(try AutoType.actions(for: entry) == [.type("alex"), .key(.tab), .type("pa{ss}"), .key(.enter)])
    }

    @Test func parsesPlaceholdersCountsAndLiterals() throws {
        let tokens = try AutoType.parse("{user}{TAB 2}x{{}y{}}{DELAY=250}{S:Account}{return}{totp}")
        #expect(tokens == [.username, .key(.tab, count: 2), .text("x{y}"), .delay(milliseconds: 250),
                           .field("Account"), .key(.enter, count: 1), .oneTimeCode])
        let actions = try AutoType.resolve(tokens, entry: entry, now: Date(timeIntervalSince1970: 59))
        #expect(actions == [.type("alex"), .key(.tab), .key(.tab), .type("x{y}"), .delay(milliseconds: 250),
                            .type("42"), .key(.enter), .type("287082")]) // RFC 6238 vector at T=59, 6 digits
    }

    @Test func entryCanOverrideSequence() throws {
        let custom = EntryParser.parse(text: "pw\nuser: a\nautotype: {USERNAME}{ENTER}{DELAY 500}{PASSWORD}{ENTER}")
        #expect(try AutoType.actions(for: custom) == [.type("a"), .key(.enter), .delay(milliseconds: 500),
                                                       .type("pw"), .key(.enter)])
        #expect(!custom.fields.contains { $0.isSensitive })
    }

    @Test func rejectsBadSequencesAndMissingValues() {
        #expect(throws: AutoType.Failure.unclosedBrace) { try AutoType.parse("{USERNAME") }
        #expect(throws: AutoType.Failure.unknownPlaceholder("FOO")) { try AutoType.parse("{FOO}") }
        #expect(throws: AutoType.Failure.unknownPlaceholder("PASSWORD 2")) { try AutoType.parse("{PASSWORD 2}") }
        #expect(throws: AutoType.Failure.invalidNumber("TAB 500")) { try AutoType.parse("{TAB 500}") }
        #expect(throws: AutoType.Failure.invalidNumber("DELAY")) { try AutoType.parse("{DELAY}") }
        let bare = EntryParser.parse(text: "pw")
        #expect(throws: AutoType.Failure.missingUsername) { try AutoType.actions(for: bare) }
        #expect(throws: AutoType.Failure.missingField("pin")) { try AutoType.actions(for: bare, default: "{S:pin}") }
        #expect(throws: AutoType.Failure.missingOneTimeCode) { try AutoType.actions(for: bare, default: "{TOTP}") }
    }
}
