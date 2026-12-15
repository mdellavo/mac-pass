import Foundation
import Testing
@testable import PassCore

@Suite struct StoreEditTests {
    let entry = StoreNode(kind: .entry, name: "github", path: "web/github", children: nil, entryCount: 1)
    let folder = StoreNode(kind: .folder, name: "web", path: "web", children: [], entryCount: 0)

    @Test func validatesNames() throws {
        #expect(try StoreEdit.validateName("  GitHub  ") == "GitHub")
        #expect(throws: StoreEditError.emptyName) { try StoreEdit.validateName("  ") }
        for bad in ["a/b", ".hidden", "..", ".", "x.gpg", "a\nb"] {
            #expect(throws: StoreEditError.self) { try StoreEdit.validateName(bad) }
        }
    }

    @Test func computesDestinations() throws {
        #expect(try StoreEdit.renamedPath(entry, to: "gh") == "web/gh")
        #expect(try StoreEdit.renamedPath(folder, to: "sites") == "sites")
        #expect(try StoreEdit.movedPath(entry, into: "work") == "work/github")
        #expect(try StoreEdit.movedPath(entry, into: "") == "github")
        #expect(try StoreEdit.movedPath(folder, into: "archive") == "archive/web")
        #expect(throws: StoreEditError.intoItself("web")) { try StoreEdit.movedPath(folder, into: "web") }
        #expect(throws: StoreEditError.intoItself("web")) { try StoreEdit.movedPath(folder, into: "web/deep") }
        #expect(try StoreEdit.movedPath(folder, into: "webmail") == "webmail/web")
        #expect(StoreEdit.passArgument(folder) == "web/" && StoreEdit.passArgument(entry) == "web/github")
    }

    @Test func refusesTakenDestinations() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("pass-macos-edit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("web"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("work"), withIntermediateDirectories: true)
        try Data().write(to: root.appendingPathComponent("web/github.gpg"))
        try Data().write(to: root.appendingPathComponent("web/gitlab.gpg"))
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(throws: StoreEditError.alreadyExists("web/gitlab")) { try StoreEdit.checkDestination(entry, to: "web/gitlab", in: root) }
        #expect(throws: StoreEditError.alreadyExists("work")) { try StoreEdit.checkDestination(folder, to: "work", in: root) }
        #expect(throws: StoreEditError.unchanged) { try StoreEdit.checkDestination(entry, to: "web/github", in: root) }
        #expect(throws: PassError.self) { try StoreEdit.checkDestination(entry, to: "../out", in: root) }
        try StoreEdit.checkDestination(entry, to: "web/GitHub", in: root) // case-only rename
        try StoreEdit.checkDestination(entry, to: "work/github", in: root)
    }
}

@Suite struct StoreNodeTests {
    /// SwiftUI skips redrawing rows whose node is equal to the old one, so a folder whose
    /// children changed must not compare equal (that left the tree stale after moves).
    @Test func foldersWithDifferentChildrenAreNotEqual() {
        let entry = StoreNode(kind: .entry, name: "github", path: "web/github", children: nil, entryCount: 1)
        let before = StoreNode(kind: .folder, name: "web", path: "web", children: [entry], entryCount: 1)
        let after = StoreNode(kind: .folder, name: "web", path: "web", children: [], entryCount: 0)
        #expect(before != after)
        #expect(before.id == after.id && before.hashValue == after.hashValue)
        #expect(before == StoreNode(kind: .folder, name: "web", path: "web", children: [entry], entryCount: 1))
    }
}

@Suite struct GitTreeStatusTests {
    @Test func mapsFilesToEntriesAndFolders() {
        let porcelain = Data(" M web/github.gpg\0?? new/thing.gpg\0R  work/gh.gpg\0web/old.gpg\0UU shared/x.gpg\0 M .gpg-id\0 D gone/y.gpg\0".utf8)
        let unpushed = Data("web/gitlab.gpg\0web/github.gpg\0".utf8)
        let status = GitTreeStatus.parse(porcelain: porcelain, unpushedFiles: unpushed)
        #expect(status["web/github"] == .modified)
        #expect(status["web/gitlab"] == .unpushed)
        #expect(status["web/"] == .modified)        // the most important state inside
        #expect(status["new/thing"] == .added && status["new/"] == .added)
        #expect(status["work/gh"] == .modified)     // renamed, staged
        #expect(status["shared/x"] == .conflicted && status["shared/"] == .conflicted)
        #expect(status["gone/"] == .modified)       // a deleted entry marks its folder
        #expect(status["web/old"] == .modified)
    }

    @Test func stripsTheStorePrefixInsideALargerRepository() {
        let status = GitTreeStatus.parse(porcelain: Data(" M secrets/store/a.gpg\0 M other/b.gpg\0".utf8), prefix: "secrets/store/")
        #expect(status["a"] == .modified)
        #expect(status.states.count == 1)
    }

    @Test func classifiesGitErrors() {
        #expect(GitSyncError.classify("fatal: Not possible to fast-forward, aborting.") == .diverged)
        #expect(GitSyncError.classify(" ! [rejected]        main -> main (fetch first)") == .pushRejected)
        #expect(GitSyncError.classify("There is no tracking information for the current branch.") == .noUpstream)
        #expect(GitSyncError.classify("git@github.com: Permission denied (publickey).\nfatal: Could not read from remote repository.") == .authentication("fatal: Could not read from remote repository."))
        #expect(GitSyncError.classify("ssh: Could not resolve host: example.invalid") == .network("ssh: Could not resolve host: example.invalid"))
        #expect(GitSyncError.classify("On branch main\nnothing to commit, working tree clean") == .nothingToCommit)
    }
}

@Suite struct EntryTemplateTests {
    @Test func buildsPlainPassEntries() {
        let card = EntryTemplate.named("card")
        #expect(card.details == "cardholder: \ncard number: \nexpires: \ncvv: \npin: \n")
        // Secret keys are masked by the viewer; others aren't.
        let parsed = EntryParser.parse(text: "\n" + card.details.replacingOccurrences(of: ": \n", with: ": 1\n"))
        let secrets = Set(parsed.fields.filter(\.isSensitive).map(\.key))
        #expect(secrets == ["card number", "cvv", "pin"])
        #expect(Set(EntryTemplate.all.map(\.id)).count == EntryTemplate.all.count)
        #expect(EntryTemplate.named("nope") == .login)
        #expect(EntryTemplate.named("note").details == "")
        let bank = EntryParser.parse(text: "\naccount number: 1\niban: 2\nrouting number: 3\n")
        #expect(bank.fields.filter(\.isSensitive).map(\.key) == ["account number", "iban"])
    }

    @Test func dropsOnlyEmptyTemplateFields() {
        let login = EntryTemplate.login
        #expect(login.removingEmptyFields(from: "username: alex\nurl: \n") == "username: alex\n")
        #expect(login.removingEmptyFields(from: "username:\nurl:  \n") == "")
        #expect(EntryTemplate.removingEmptyFields(from: "username: a\ncard number: \ncvv:\nssid: home\n") == "username: a\nssid: home\n")
        // Other lines, including empty fields the template didn't add, stay as written.
        #expect(login.removingEmptyFields(from: "username: \nnote:\n\nSome notes.\nurl: x\n") == "note:\n\nSome notes.\nurl: x\n")
    }

    @Test func suggestsFreeDuplicateNames() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("dup-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("web/github copy", isDirectory: true), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["web/github.gpg", "web/github copy 2.gpg"] { try Data().write(to: root.appendingPathComponent(name)) }
        let node = StoreNode(kind: .entry, name: "github", path: "web/github", children: nil, entryCount: 1)
        #expect(StoreEdit.duplicateName(for: node, in: root) == "github copy 3")
        let top = StoreNode(kind: .entry, name: "solo", path: "solo", children: nil, entryCount: 1)
        #expect(StoreEdit.duplicateName(for: top, in: root) == "solo copy")
    }
}

@Suite struct DeletedEntriesTests {
    static let a = String(repeating: "a", count: 40), b = String(repeating: "b", count: 40)
    static let c = String(repeating: "c", count: 40), d = String(repeating: "d", count: 40)

    @Test func readsDeletionsFromGitLog() {
        let log = """
        \u{1e}\(Self.a)\0\(Self.b)\0Alex\02026-12-10T10:00:00+00:00\0Remove web/github from store.

        D\tstore/web/github.gpg
        \u{1e}\(Self.b)\0\(Self.c) \(Self.d)\0Alex\02026-12-09T10:00:00+00:00\0Rename old to new.

        D\tstore/old.gpg
        \u{1e}\(Self.c)\0\(Self.d)\0Alex\02026-12-08T10:00:00+00:00\0Remove things

        D\tstore/web/github.gpg
        D\tstore/back.gpg
        D\tstore/.gpg-id
        D\tstore/notes.txt
        D\tother/x.gpg
        """
        let entries = DeletedEntries.parse(log, prefix: "store/") { $0 == "back" }
        // Newest deletion per path; moves, files that exist again and non-entries are left out.
        #expect(entries.map(\.path) == ["web/github"])
        let github = entries[0]
        #expect(github.deletedIn == Self.a && github.lastVersion.hash == Self.b)
        #expect(github.lastVersion.repositoryPath == "store/web/github.gpg" && github.lastVersion.entryName == "store/web/github")
        #expect(github.name == "github" && github.folder == "web" && github.id.hasPrefix(DeletedEntry.idPrefix))
    }

    @Test func restoresUnderAFreeName() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("restore-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("web"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let version = EntryHistory.Version(hash: Self.b, shortHash: "bbbbbbb", author: "", date: .now, subject: "", repositoryPath: "web/github.gpg")
        let entry = DeletedEntry(path: "web/github", deletedIn: Self.a, date: .now, author: "", subject: "", lastVersion: version)
        #expect(DeletedEntries.restorePath(for: entry, in: root) == "web/github")
        try Data().write(to: root.appendingPathComponent("web/github.gpg"))
        try Data().write(to: root.appendingPathComponent("web/github restored.gpg"))
        #expect(DeletedEntries.restorePath(for: entry, in: root) == "web/github restored 2")
    }
}

@Suite struct StoreSetupTests {
    @Test func listsKeysThatCanEncrypt() {
        let listing = """
            sec:u:255:22:AAAA1111AAAA1111:1700000000:::u:::scESC:::+:::ed25519:::0:
            fpr:::::::::0123456789ABCDEF0123456789ABCDEFAAAA1111:
            grp:::::::::ABC:
            uid:u::::1700000000::HASH::Alex Devlin <alex@example.com>::::::::::0:
            uid:r::::1700000000::HASH::Old Name <old@example.com>::::::::::0:
            uid:u::::1700000000::HASH::Colon\\x3a Name::::::::::0:
            ssb:u:255:18:BBBB2222BBBB2222:1700000000::::::e:::+:::cv25519::
            fpr:::::::::FEDCBA9876543210FEDCBA98BBBB2222BBBB2222:
            sec:e:255:22:CCCC3333CCCC3333:1600000000:1650000000::u:::scESC:::+:::ed25519:::0:
            fpr:::::::::1111111111111111111111111111111111111111:
            uid:e::::1600000000::HASH::Expired <x@example.com>::::::::::0:
            sec:u:255:22:DDDD4444DDDD4444:1700000000:::u:::scSC:::+:::ed25519:::0:
            fpr:::::::::2222222222222222222222222222222222222222:
            uid:u::::1700000000::HASH::Signing Only <s@example.com>::::::::::0:
            """
        let keys = StoreSetup.parseSecretKeys(listing)
        #expect(keys.map(\.fingerprint) == ["0123456789ABCDEF0123456789ABCDEFAAAA1111"]) // not expired or sign-only
        #expect(keys.first?.userIDs == ["Alex Devlin <alex@example.com>", "Colon: Name"])
        #expect(keys.first?.shortID == "0123456789ABCDEF0123456789ABCDEFAAAA1111".suffix(16).description)
    }

    @Test func checksRemoteAddresses() throws {
        for good in ["git@github.com:me/pass.git", "https://github.com/me/pass.git", "ssh://git@host:22/pass.git",
                     "/Users/me/pass.git", "file:///Users/me/pass.git", "https://token@github.com/me/pass.git"] {
            #expect(try StoreSetup.validateRemote(" \(good) ") == good)
        }
        #expect(throws: StoreSetup.SetupError.passwordInRemote) {
            try StoreSetup.validateRemote("https://me:hunter2@github.com/me/pass.git")
        }
        for bad in ["", "--upload-pack=touch /tmp/x", "ext::sh -c touch% /tmp/x", "fd::17", "a b", "ftp://host/pass.git",
                    "https://host/x\nother"] {
            #expect(throws: StoreSetup.SetupError.self, "\(bad)") { try StoreSetup.validateRemote(bad) }
        }
    }

    @Test func checksNewKeyUserIDs() throws {
        #expect(try StoreSetup.userID(name: " Alex Devlin ", email: " alex@example.com\n") == "Alex Devlin <alex@example.com>")
        #expect(try StoreSetup.userID(name: "Zoë O'Brien-Ng", email: "z.o+pass@mail.example.co.uk") == "Zoë O'Brien-Ng <z.o+pass@mail.example.co.uk>")
        for (name, email) in [("", "a@example.com"), ("Alex", ""), ("Alex <x@y.z>", "a@example.com"), ("Two\nLines", "a@example.com"),
                              ("Alex", "alex"), ("Alex", "a@b"), ("Alex", "a b@example.com"), ("Alex", "a@b@example.com"),
                              ("Alex", "<a@example.com>"), ("Alex", "@example.com"), ("Alex", "a@example.com."),
                              (String(repeating: "x", count: 101), "a@example.com")] {
            #expect(throws: StoreSetup.SetupError.self, "\(name) \(email)") { try StoreSetup.userID(name: name, email: email) }
        }
    }

    /// No passphrase option, so gpg-agent asks through pinentry; `--` before the user ID.
    @Test func generatesKeysWithoutPassphraseArguments() {
        let args = StoreSetup.keyGenerationArguments(userID: "-x <a@b.c>", expiry: .twoYears)
        #expect(args == ["--batch", "--status-fd", "1", "--quick-generate-key", "--", "-x <a@b.c>", "default", "default", "2y"])
        #expect(!args.contains { $0.contains("passphrase") || $0.contains("pinentry") })
    }

    @Test func readsKeyCreationResults() {
        let status = """
            [GNUPG:] PINENTRY_LAUNCHED 3
            [GNUPG:] KEY_CONSIDERED 8140FA2348B861F7C2BA14D46E19ADE2CBCECD78 0
            [GNUPG:] KEY_CREATED B 8140FA2348B861F7C2BA14D46E19ADE2CBCECD78
            """
        #expect(StoreSetup.createdFingerprint(status) == "8140FA2348B861F7C2BA14D46E19ADE2CBCECD78")
        #expect(StoreSetup.createdFingerprint("[GNUPG:] KEY_CREATED B --help") == nil)
        #expect(StoreSetup.keyGenerationError("gpg: A key for \"A <a@b.c>\" already exists\n", userID: "A <a@b.c>") == .keyExists("A <a@b.c>"))
        #expect(StoreSetup.keyGenerationError("gpg: key generation failed: Operation cancelled\n", userID: "x") == .keyCreationCancelled)
        #expect(StoreSetup.keyGenerationError("gpg: agent_genkey failed: No pinentry\ngpg: key generation failed: No pinentry\n", userID: "x")
                == .keyCreationFailed("key generation failed: No pinentry"))
    }
}

@Suite struct StoreListTests {
    let defaultStore = URL(fileURLWithPath: "/Users/me/.password-store", isDirectory: true)

    @Test func addsEachFolderOnce() {
        var list = StoreList()
        let personal = list.add(path: "", defaultStore: defaultStore)
        #expect(personal == .init(name: "password-store", path: ""))
        // The default store written out in full is still the default store.
        #expect(list.add(path: "/Users/me/.password-store/", defaultStore: defaultStore).path == "")
        let work = list.add(path: "/Users/me/work/../stores/work-pass/", name: " Work ", defaultStore: defaultStore)
        #expect(work == .init(name: "Work", path: "/Users/me/stores/work-pass"))
        #expect(list.add(path: "/Users/me/stores/work-pass", defaultStore: defaultStore).name == "Work")
        #expect(list.stores.count == 2)
    }

    @Test func namesAreUniqueAndEditable() {
        var list = StoreList()
        list.add(path: "/a/team", defaultStore: defaultStore)
        let second = list.add(path: "/b/team", defaultStore: defaultStore)
        #expect(second.name == "team 2")
        list.rename(path: "/b/team", to: "  Family ")
        list.rename(path: "/a/team", to: "   ") // ignored
        #expect(list.stores.map(\.name) == ["team", "Family"])
        list.move(fromOffsets: IndexSet(integer: 1), toOffset: 0)
        #expect(list.stores.map(\.name) == ["Family", "team"])
        list.remove(path: "/a/team")
        #expect(list.stores.map(\.path) == ["/b/team"])
    }

    @Test func perStoreKeysLeaveTheDefaultStoreAlone() {
        #expect(StoreList.scopedKey("favorites", storePath: "") == "favorites")
        #expect(StoreList.scopedKey("favorites", storePath: "/x/team") == "favorites@/x/team")
        #expect(StoreList.normalize("~/.password-store", defaultStore: URL(fileURLWithPath: NSHomeDirectory() + "/.password-store")) == "")
    }

    @Test func roundTripsAsJSON() throws {
        var list = StoreList()
        list.add(path: "", defaultStore: defaultStore)
        list.add(path: "/x/team", name: "Team", defaultStore: defaultStore)
        let decoded = try JSONDecoder().decode(StoreList.self, from: JSONEncoder().encode(list))
        #expect(decoded == list)
    }
}

@Suite struct RecipientsTests {
    @Test func parsesPublicKeys() {
        let listing = """
            tru::1:1700000000:0:3:1:5
            pub:u:255:22:AAAA1111AAAA1111:1700000000:::u:::scESC::::::23::0:
            fpr:::::::::0123456789ABCDEF0123456789ABCDEFAAAA1111:
            uid:u::::1700000000::HASH::Alex <alex@example.com>::::::::::0:
            sub:u:255:18:BBBB2222BBBB2222:1700000000::::::e::::::23:
            fpr:::::::::FEDCBA9876543210FEDCBA98BBBB2222BBBB2222:
            pub:-:255:22:CCCC3333CCCC3333:1700000000:::-:::scESC::::::23::0:
            fpr:::::::::1111111111111111111111111111111111111111:
            uid:-::::1700000000::HASH::Sam <sam@example.com>::::::::::0:
            pub:e:255:22:DDDD4444DDDD4444:1600000000:1650000000::-:::sc::::::23::0:
            fpr:::::::::2222222222222222222222222222222222222222:
            uid:e::::1600000000::HASH::Old <old@example.com>::::::::::0:
            """
        let keys = Recipients.parsePublicKeys(listing)
        #expect(keys.map(\.name) == ["Alex <alex@example.com>", "Sam <sam@example.com>", "2222222222222222222222222222222222222222"])
        #expect(keys[0].subkeyFingerprints == ["FEDCBA9876543210FEDCBA98BBBB2222BBBB2222"])
        #expect(keys[0].isTrusted && keys[0].isUsable)
        #expect(!keys[1].isTrusted && keys[1].isUsable)
        #expect(!keys[2].isUsable)
        // .gpg-id lines: fingerprints, key ids (also of subkeys), 0x, emails and names.
        #expect(Recipients.key(for: "0123456789ABCDEF0123456789ABCDEFAAAA1111", in: keys) == keys[0])
        #expect(Recipients.key(for: "0xbbbb2222bbbb2222", in: keys) == keys[0])
        #expect(Recipients.key(for: "<sam@example.com>", in: keys) == keys[1])
        #expect(Recipients.key(for: "Sam", in: keys) == keys[1])
        #expect(Recipients.key(for: "nobody@example.com", in: keys) == nil)
        #expect(Recipients.key(for: "ABCD", in: keys) == nil) // too short to be an id, and no such name
    }

    @Test func recipientsMustBePlainArguments() {
        #expect(Recipients.isValidRecipient("alex@example.com") && Recipients.isValidRecipient("0xAAAA1111"))
        for bad in ["", "-r", "--yes", "a b", "a\nb"] { #expect(!Recipients.isValidRecipient(bad), "\(bad)") }
    }
}
