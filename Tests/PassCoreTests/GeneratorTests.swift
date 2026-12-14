import Foundation
import Testing
@testable import PassCore

/// Deterministic generator for tests only (SplitMix64).
struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

@Suite struct PasswordGeneratorTests {
    @Test func usesEverySetAndTheLength() {
        var rng = SeededGenerator(state: 1)
        for length in [8, 20, 64] {
            let password = PasswordGenerator.generate(.init(length: length), using: &rng)
            #expect(password.count == length)
            #expect(password.contains { $0.isUppercase } && password.contains { $0.isLowercase })
            #expect(password.contains { $0.isNumber })
            #expect(password.contains { PasswordGenerator.symbolCharacters.contains($0) })
        }
    }

    @Test func respectsOptions() {
        var rng = SeededGenerator(state: 2)
        let digitsOnly = PasswordGenerator.generate(.init(length: 12, uppercase: false, lowercase: false, symbols: false), using: &rng)
        #expect(digitsOnly.allSatisfy { $0.isNumber })
        for _ in 0..<50 {
            let password = PasswordGenerator.generate(.init(length: 40, avoidAmbiguous: true), using: &rng)
            #expect(!password.contains { PasswordGenerator.ambiguous.contains($0) })
        }
        // Out-of-range lengths are clamped; no sets enabled falls back to lowercase.
        #expect(PasswordGenerator.generate(.init(length: 2), using: &rng).count == 8)
        let none = PasswordGenerator.generate(.init(length: 10, uppercase: false, lowercase: false, digits: false, symbols: false), using: &rng)
        #expect(none.allSatisfy { $0.isLowercase })
    }

    @Test func differsEachTime() {
        let passwords = Set((0..<20).map { _ in PasswordGenerator.generate(.init()) })
        #expect(passwords.count == 20)
    }

    @Test func reportsEntropy() {
        // 26 + 26 + 10 + 27 symbols = 89 characters.
        #expect(abs(PasswordGenerator.entropy(.init(length: 20)) - 20 * log2(89)) < 0.001)
        #expect(PasswordGenerator.entropy(.init(length: 20)) > 120)
    }
}

@Suite struct PassphraseGeneratorTests {
    @Test func wordlistIsCleanAndLargeEnough() {
        let words = Wordlist.words
        // The EFF Large Wordlist, complete and in order.
        #expect(words.count == 7776)
        #expect(Set(words).count == words.count)
        #expect(words.first == "abacus" && words.last == "zoom")
        #expect(words.allSatisfy { $0.count >= 3 && $0.count <= 9 && $0.allSatisfy { ("a"..."z").contains($0) || $0 == "-" } })
        #expect(words.filter { $0.contains("-") } == ["drop-down", "felt-tip", "t-shirt", "yo-yo"])
    }

    @Test func buildsPassphrases() {
        var rng = SeededGenerator(state: 3)
        let plain = PassphraseGenerator.generate(.init(), using: &rng)
        let parts = PassphraseGenerator.generate(.init(separator: " "), using: &rng).split(separator: " ")
        #expect(parts.count == 6 && parts.allSatisfy { Wordlist.words.contains(String($0)) })
        #expect(plain.split(separator: "-").count >= 6)

        let fancy = PassphraseGenerator.generate(.init(words: 4, separator: " ", capitalize: true, includeNumber: true), using: &rng)
        let words = fancy.split(separator: " ")
        #expect(words.count == 4 && words.allSatisfy { $0.first?.isUppercase == true })
        #expect(fancy.filter { $0.isNumber }.count == 1)
        #expect(abs(PassphraseGenerator.entropy(.init()) - 6 * log2(7776)) < 0.001) // ≈ 77.5 bits
    }
}

@Suite struct EntryDraftTests {
    @Test func roundTripsStoredText() {
        for text in ["pw\n", "pw\nuser: alex\nurl: x\n\nNotes here.\n", "pw\r\nuser: a\r\n", "only\n",
                     "pw\notpauth://totp/x?secret=ABC\n"] {
            #expect(EntryDraft(text: text).text == text)
        }
        #expect(EntryDraft(text: "pw").text == "pw\n")
        #expect(EntryDraft(text: "pw\nuser: a").text == "pw\nuser: a\n")
        let draft = EntryDraft(text: "old\nuser: alex\n")
        #expect(draft.password == "old" && draft.details == "user: alex\n")
    }

    @Test func refusesMultilinePasswords() {
        #expect(throws: EntryDraft.Problem.multilinePassword) { try EntryDraft(password: "a\nb").validate() }
        try? EntryDraft(password: "fine").validate()
    }

    @Test func estimatesStrength() {
        #expect(PasswordStrength.estimate("").strength == .empty)
        #expect(PasswordStrength.estimate("hunter2").strength == .weak)
        #expect(PasswordStrength.estimate("Tr0ub4dor&3xyz").strength >= .good)
        #expect(PasswordStrength.estimate(PasswordGenerator.generate(.init())).strength == .strong)
    }
}
