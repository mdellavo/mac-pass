#if DEBUG
import AppKit
import Vision
import ImageIO
import PassCore
import UniformTypeIdentifiers

/// Debug builds only: drives the UI through a scripted tour and saves window images and
/// animated GIFs for the README and website. Run it with `scripts/capture-screenshots.sh`,
/// which points Pass for macOS at a demo store made by `scripts/make-demo-store.sh`.
///
/// Windows are drawn with `cacheDisplay`, so no Screen Recording permission is needed.
/// It never writes to the clipboard.
@MainActor
final class DemoDirector {
    private let model: AppModel
    private let output: URL
    private weak var window: NSWindow?

    init?(model: AppModel) {
        guard let path = ProcessInfo.processInfo.environment["PASS_MACOS_DEMO_OUTPUT"], !path.isEmpty else { return nil }
        self.model = model
        output = URL(fileURLWithPath: path, isDirectory: true)
    }

    func run() async {
        // Nobody is at the keyboard during a run: the idle lock would fire in the middle of it.
        // (The demo uses its own bundle id, so this never changes the real app's setting.)
        UserDefaults.standard.set(0, forKey: SettingsKey.idleLockMinutes)
        if ProcessInfo.processInfo.environment["PASS_MACOS_DEMO_SCENARIO"] == "lock-check" {
            return await lockCheck()
        }
        // The other runs don't exercise Touch ID: start unlocked.
        model.demoUnlock()
        if ProcessInfo.processInfo.environment["PASS_MACOS_DEMO_SCENARIO"] == "watch-check" {
            return await watchCheck()
        }
        if ProcessInfo.processInfo.environment["PASS_MACOS_DEMO_SCENARIO"] == "edit-check" {
            return await editCheck()
        }
        if ProcessInfo.processInfo.environment["PASS_MACOS_DEMO_SCENARIO"] == "health-check" {
            return await healthCheck()
        }
        try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        await waitUntil { self.model.snapshot != nil && self.mainWindow != nil }
        guard let window = mainWindow else { return finish("no main window") }
        window.setContentSize(NSSize(width: 1080, height: 720))
        window.center()
        self.window = window
        bringForward()

        for path in ["Work/github", "Email/fastmail", "Finance/acme-bank"] where !model.isFavorite(path) {
            model.toggleFavorite(path)
        }
        for folder in ["Work/", "Email/"] { model.setExpanded(folder, true) }
        await pause(0.8)

        // Entry with fields, one-time code and details.
        await open("Work/github")
        save(window, "main")
        model.reveal(RevealKey.password)
        await pause(0.4)
        save(window, "revealed")
        model.concealAll()
        model.showRawContents = true
        await pause(0.5)
        save(window, "raw")
        model.showRawContents = false
        model.demoShowCopyNotice("Password")
        await pause(0.6)
        save(window, "copied")
        model.demoHideCopyNotice()

        // Entry editor and password generator.
        model.editCurrentEntry()
        await waitUntil { window.attachedSheet != nil }
        await pause(0.8)
        if let sheet = window.attachedSheet { save(sheet, "editor") }
        model.closeEditor()
        await waitUntil { window.attachedSheet == nil }
        model.newEntry(in: "Finance")
        await waitUntil { window.attachedSheet != nil }
        model.applyTemplate(.named("card"))
        await pause(0.8)
        if let sheet = window.attachedSheet { save(sheet, "new-entry") }
        model.closeEditor()
        await waitUntil { window.attachedSheet == nil }
        UserDefaults.standard.set("passphrase", forKey: GeneratorSettings.mode)
        model.showGenerator = true
        await waitUntil { window.attachedSheet != nil }
        await pause(0.8)
        if let sheet = window.attachedSheet { save(sheet, "generator") }
        model.showGenerator = false
        UserDefaults.standard.removeObject(forKey: GeneratorSettings.mode)
        await waitUntil { window.attachedSheet == nil }

        // History: the oldest version, from before the entry was renamed.
        await waitUntil { self.model.entryHistory.count > 1 }
        model.showHistory = true
        await pause(0.6)
        if let oldest = model.entryHistory.last { model.selectHistoryVersion(oldest) }
        await waitUntil { if case .loaded = self.model.historyVersion { true } else { false } }
        await pause(0.5)
        if let sheet = window.attachedSheet { save(sheet, "history") }
        model.showHistory = false
        await pause(0.6)

        // Large Type and QR code.
        model.present("gH7!qLm2-vXr9#Tz", label: "Password", mode: .largeType)
        await pause(0.8)
        if let sheet = window.attachedSheet { save(sheet, "large-type") }
        model.presentedSecret?.mode = .qrCode
        await pause(0.5)
        if let sheet = window.attachedSheet { save(sheet, "qr-code") }
        model.presentedSecret = nil
        await pause(0.6)

        // Fuzzy search, typed one character at a time.
        var frames: [Frame] = []
        frames.append(Frame(image: capture(window), delay: 1.0))
        for text in ["g", "gi", "git"] {
            model.searchText = text
            await pause(0.35)
            frames.append(Frame(image: capture(window), delay: 0.45))
        }
        frames[frames.count - 1].delay = 1.2
        model.selection = "Work/gitlab"
        await waitForEntry()
        frames.append(Frame(image: capture(window), delay: 2.0))
        save(window, "search")
        writeGIF(frames, "search")
        model.searchText = ""

        // Filters that look inside entries.
        UserDefaults.standard.set(true, forKey: SettingsKey.skipContentSearchConfirmation)
        model.searchText = "tag:cloud"
        await pause(0.3)
        model.startContentSearch()
        await waitUntil { if case .finished = self.model.contentSearch { true } else { false } }
        model.selection = "Work/aws-console"
        await waitForEntry()
        await pause(0.6)
        save(window, "search-filters")
        model.searchText = ""
        UserDefaults.standard.removeObject(forKey: SettingsKey.skipContentSearchConfirmation)

        // An expired password, and a binary entry's preview.
        await open("Finance/brokerage")
        save(window, "expired")
        await open("Documents/backup-codes-qr")
        model.reveal(RevealKey.attachment)
        await pause(0.5)
        save(window, "attachment")
        model.concealAll()

        // Folder view and git status.
        model.selection = "Work/"
        await pause(0.5)
        save(window, "folder")

        // Setup check.
        model.showDiagnostics = true
        await pause(1.2)
        if let sheet = window.attachedSheet { save(sheet, "setup-check") }
        model.showDiagnostics = false
        await pause(0.6)

        // Field types: card number, phone and address actions.
        await open("Finance/acme-bank")
        await pause(0.6)
        save(window, "field-types")

        // Lock.
        model.lock(.manual)
        await pause(0.5)
        save(window, "locked")
        model.demoUnlock()
        model.selection = nil

        // Quick Access panel.
        model.showQuickAccess()
        await pause(0.8)
        if let panel = NSApp.windows.first(where: { $0 is NSPanel && $0.isVisible && $0.className.contains("Keyable") }) {
            writeGIF(await typeFrames(in: panel, query: "aws"), "quick-access")
            save(panel, "quick-access")
            panel.orderOut(nil)
        }
        model.demoQuickQuery = nil

        // Menu bar panel: press the status item and capture the window it opens.
        var menuBarPanel: NSWindow?
        for _ in 0..<3 where menuBarPanel == nil {
            let before = Set(NSApp.windows.filter(\.isVisible).map(ObjectIdentifier.init))
            statusItemButton()?.performClick(nil)
            await pause(1.2)
            menuBarPanel = NSApp.windows.first {
                $0.isVisible && !before.contains(ObjectIdentifier($0)) && $0.frame.width > 200
            }
        }
        if let panel = menuBarPanel {
            save(panel, "menu-bar")
            writeGIF(await typeFrames(in: panel, query: "bank"), "menu-bar")
            panel.orderOut(nil)
        } else {
            print("menu bar panel not found; windows:", NSApp.windows.map { "\($0.className) \($0.isVisible) \($0.frame)" })
        }

        // Settings.
        UserDefaults.standard.set("security", forKey: "settingsTab")
        // The window that appears, not another one left open (the health report's).
        let beforeSettings = Set(NSApp.windows.filter(\.isVisible).map(ObjectIdentifier.init))
        model.openSettingsWindow?()
        await pause(1.2)
        if let settings = NSApp.windows.first(where: {
            $0.isVisible && !beforeSettings.contains(ObjectIdentifier($0)) && !($0 is NSPanel)
                && $0.styleMask.contains(.titled) && $0.frame.width > 300
        }) {
            save(settings, "settings")
            // PASS_MACOS_DEMO_ALL_SETTINGS=1 also saves every tab, to review the layout.
            if ProcessInfo.processInfo.environment["PASS_MACOS_DEMO_ALL_SETTINGS"] == "1" {
                for tab in ["general", "stores", "security", "privacy", "autoType", "advanced"] {
                    UserDefaults.standard.set(tab, forKey: "settingsTab")
                    await pause(1.0)
                    save(settings, "settings-\(tab)")
                }
            }
            settings.close()
        }

        // Recently deleted, with the other folders folded so the Trash is in view.
        for folder in model.expandedFolders { model.setExpanded(folder, false) }
        model.setExpanded(DeletedEntry.trashID, true)
        if let deleted = model.deletedEntries.first {
            model.selection = deleted.id
            model.showLastVersion(of: deleted)
            await waitUntil { if case .loaded = self.model.historyVersion { true } else { false } }
            await pause(0.8)
            save(window, "trash")
            // The demo keeps an uncommitted change (for the git marks), which would block this.
            try? await model.commit(message: "Demo changes")
            model.scrubRequest = deleted
            await waitUntil { window.attachedSheet != nil }
            await pause(1.5)
            if let sheet = window.attachedSheet { save(sheet, "delete-permanently") }
            model.scrubRequest = nil
            await waitUntil { window.attachedSheet == nil }
            model.selection = nil
        }

        // Health report (no breach check, no site icons: nothing goes online).
        UserDefaults.standard.set(BreachCheck.off.rawValue, forKey: SettingsKey.breachCheck)
        model.showHealthReport()
        await waitUntil { NSApp.windows.contains { $0.title == "Health Report" && $0.isVisible } }
        if let health = NSApp.windows.first(where: { $0.title == "Health Report" && $0.isVisible }) {
            health.setContentSize(NSSize(width: 640, height: 600))
            model.startHealthReport()
            await waitUntil(timeout: 60) { if case .finished = self.model.health { true } else { false } }
            await pause(0.8)
            save(health, "health")
            health.close()
        }

        finish("done")
    }

    // MARK: Watch check

    /// Changes the demo store on disk the way other tools would, and checks the app follows.
    private func watchCheck() async {
        var failures = 0
        func check(_ name: String, _ ok: Bool) {
            print("\(ok ? "PASS" : "FAIL")  \(name)")
            if !ok { failures += 1 }
        }
        func waitFor(_ condition: @escaping @MainActor () -> Bool) async -> Bool {
            await waitUntil(timeout: 8, condition)
            return condition()
        }
        let fm = FileManager.default
        let store = model.configuration.storeURL
        await waitUntil { self.model.snapshot != nil }
        if !model.isFavorite("Work/github") { model.toggleFavorite("Work/github") }
        model.setExpanded("Work/", true)
        await open("Work/github")
        let loaded: Bool = { if case .loaded = self.model.detail { true } else { false } }()
        check("opens Work/github", loaded)

        // A folder renamed in Finder or with `mv`.
        try? fm.moveItem(at: store.appendingPathComponent("Work"), to: store.appendingPathComponent("Job"))
        check("selection follows a folder rename", await waitFor { self.model.selection == "Job/github" })
        check("tree shows the new folder", await waitFor { self.model.snapshot?.entries.contains { $0.path == "Job/github" } == true })
        check("open entry stays decrypted", { if case .loaded(let node, _) = self.model.detail { node.path == "Job/github" } else { false } }())
        check("favorite follows", model.isFavorite("Job/github") && !model.isFavorite("Work/github"))
        check("expanded folder follows", model.expandedFolders.contains("Job/"))
        check("no change banner after a plain rename", !model.entryChangedOnDisk)

        // An entry renamed within its folder.
        try? fm.moveItem(at: store.appendingPathComponent("Job/github.gpg"), to: store.appendingPathComponent("Job/gh.gpg"))
        check("selection follows an entry rename", await waitFor { self.model.selection == "Job/gh" })

        // The same bytes rewritten (a checkout): not a change.
        let file = store.appendingPathComponent("Job/gh.gpg")
        if let bytes = try? Data(contentsOf: file) {
            try? await Task.sleep(for: .seconds(1.1)) // a new modification time
            try? bytes.write(to: file)
        }
        await pause(2)
        check("rewriting identical bytes is not a change", !model.entryChangedOnDisk)

        // Different ciphertext (edited, or re-encrypted by pass mv).
        try? fm.removeItem(at: file)
        try? fm.copyItem(at: store.appendingPathComponent("Job/gitlab.gpg"), to: file)
        check("banner when the file changes", await waitFor { self.model.entryChangedOnDisk })
        model.retry()
        await waitForEntry()
        check("reload clears the banner", !model.entryChangedOnDisk)

        // Deleted.
        try? fm.removeItem(at: file)
        check("deleted entry shows Removed", await waitFor { if case .removed = self.model.detail { true } else { false } })

        // Refresh after a change it could not see as a rename (copy then delete).
        try? fm.copyItem(at: store.appendingPathComponent("Job/vpn.gpg"), to: store.appendingPathComponent("Job/vpn2.gpg"))
        await model.refresh()
        check("refresh rescans", model.snapshot?.entries.contains { $0.path == "Job/vpn2" } == true)

        // The store folder itself moved away, then back.
        let aside = store.deletingLastPathComponent().appendingPathComponent("store-aside")
        try? fm.moveItem(at: store, to: aside)
        check("missing store is reported", await waitFor { self.model.storeError?.contains("moved, renamed or deleted") == true })
        try? fm.moveItem(at: aside, to: store)
        await model.refresh()
        check("refresh recovers the store", model.storeError == nil && model.snapshot != nil)

        print("watch check: \(failures == 0 ? "all passed" : "\(failures) failed")")
        exit(failures == 0 ? 0 : 1)
    }

    // MARK: Rendered sidebar

    /// The sidebar rows as drawn: each row view is rendered to an image and read with on-device
    /// OCR (Vision), one string per row (for example "Email 3" for a folder and its count). This
    /// checks what the user sees, including rows SwiftUI failed to redraw, not just the model.
    func sidebarRows() -> [String] {
        guard let content = (window ?? mainWindow)?.contentView,
              let outline = firstOutline(in: content) else { return [] }
        outline.layoutSubtreeIfNeeded()
        return (0..<outline.numberOfRows).compactMap { row in
            guard let view = outline.rowView(atRow: row, makeIfNecessary: true) else { return nil }
            view.layoutSubtreeIfNeeded()
            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
            view.cacheDisplay(in: view.bounds, to: rep)
            guard let image = rep.cgImage else { return nil }
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = false
            try? VNImageRequestHandler(cgImage: image).perform([request])
            let pieces = (request.results ?? [])
                .sorted { $0.boundingBox.minX < $1.boundingBox.minX }
                .compactMap { $0.topCandidates(1).first?.string }
            return pieces.joined(separator: " ")
        }
    }

    private func firstOutline(in view: NSView) -> NSOutlineView? {
        if let outline = view as? NSOutlineView { return outline }
        for subview in view.subviews { if let found = firstOutline(in: subview) { return found } }
        return nil
    }

    /// Names in the drawn store tree (below the "Store" header), in order. OCR also picks up bits
    /// of icons, so each row is reduced to its last word that is not a number: the name.
    func treeNames() -> [String] {
        let rows = sidebarRows()
        // The header is "Store" followed by the switcher's icon, which the text reader may pick up.
        guard let header = rows.firstIndex(where: { $0 == "Store" || $0.hasPrefix("Store ") }) else { return [] }
        // Folder rows end with their entry count ("Email 3"): skip trailing numbers.
        return rows[(header + 1)...].compactMap { row in
            row.split(separator: " ").last { !$0.allSatisfy(\.isNumber) }.map(String.init)
        }
    }

    /// Waits for the drawn tree to satisfy a condition (SwiftUI redraws asynchronously).
    private func treeShows(_ condition: @escaping ([String]) -> Bool) async -> Bool {
        for _ in 0..<40 {
            if condition(treeNames()) { return true }
            await pause(0.1)
        }
        print("      tree: \(treeNames())")
        return false
    }

    // MARK: Lock check

    /// Checks that nothing decrypts while locked, on every path, and that unlocking needs
    /// Touch ID: the prompt is answered by `demoAuthenticator` (granted or cancelled). Never
    /// copies for real; it only reads the clipboard's change count.
    private func lockCheck() async {
        var failures = 0
        func check(_ name: String, _ ok: Bool) {
            print("\(ok ? "PASS" : "FAIL")  \(name)")
            if !ok { failures += 1 }
        }
        func waitFor(_ condition: @escaping @MainActor () -> Bool) async -> Bool {
            await waitUntil(timeout: 10, condition)
            return condition()
        }
        var grant = false
        var prompts: [String] = []
        model.demoAuthenticator = { reason in prompts.append(reason); return grant }
        func isLocked(_ reason: LockReason) -> Bool {
            if case .locked(_, let shown) = self.model.detail { return shown == reason }
            return false
        }
        func isLoaded(_ path: String) -> Bool {
            if case .loaded(let node, _) = self.model.detail { return node.path == path }
            return false
        }

        await waitUntil { self.model.snapshot != nil && self.mainWindow != nil }
        window = mainWindow
        window?.setContentSize(NSSize(width: 1080, height: 720))
        bringForward()
        check("starts locked", model.isLocked && model.lockReason == .launch)

        // Selecting an entry shows the lock, and decrypts nothing.
        model.reveal(inTree: "Work/github")
        model.selection = "Work/github"
        await pause(1)
        check("selecting an entry while locked doesn't decrypt", isLocked(.launch) && !model.hasDecryptedContent)
        if let window { save(window, "lock-check") }

        // Cancelled Touch ID keeps it locked; granted unlocks and decrypts.
        check("cancelled Touch ID stays locked", await model.unlock() == false && model.isLocked && isLocked(.launch))
        check("prompted once", prompts.count == 1)
        grant = true
        check("Touch ID unlocks", await model.unlock() && !model.isLocked)
        check("unlocking decrypts the selected entry", await waitFor { isLoaded("Work/github") })
        check("no prompt when already unlocked", await model.unlock() && prompts.count == 2)

        // Lock: everything locks again, and the grace period is gone.
        check("Lock is available while unlocked", model.canLock)
        model.lock(.manual)
        check("lock locks", model.isLocked && isLocked(.manual) && !model.hasDecryptedContent)
        model.selection = "Email/fastmail"
        await pause(0.8)
        check("other entries stay locked", isLocked(.manual))

        // Quick Access and right-click copy: cancelled Touch ID copies nothing.
        grant = false
        let pasteboard = NSPasteboard.general.changeCount
        var copyCancelled = false
        do { _ = try await model.quickCopy(model.nodeIndex["Work/github"]!, .username) } catch is CancellationError { copyCancelled = true } catch {}
        check("Quick Access copy asks to unlock", prompts.count == 3)
        check("cancelled unlock copies nothing", copyCancelled && NSPasteboard.general.changeCount == pasteboard && model.isLocked)

        // Search inside entries: asks first, runs once unlocked.
        model.searchText = "user:alex"
        await pause(0.3)
        model.startContentSearch()
        await pause(0.8)
        check("search inside entries waits for unlock", model.contentSearch == .idle && prompts.count == 4)
        grant = true
        model.startContentSearch()
        check("search runs after unlocking", await waitFor {
            if case .finished = self.model.contentSearch { return true } else { return false }
        } && !model.isLocked)
        model.searchText = ""

        // Settings: weakening needs Touch ID while locked, not while unlocked.
        model.lock(.idle)
        grant = false
        check("weakening settings while locked needs Touch ID", await model.allowWeakeningSecurity() == false && prompts.count == 6)
        grant = true
        check("…and is allowed after it", await model.allowWeakeningSecurity() && !model.isLocked)
        let before = prompts.count
        check("weakening while unlocked doesn't prompt", await model.allowWeakeningSecurity() && prompts.count == before)

        // With the setting off, Lock only clears contents, as before.
        UserDefaults.standard.set(false, forKey: SettingsKey.unlockWithTouchID)
        model.lock(.manual)
        check("setting off: lock doesn't need Touch ID", !model.isLocked)
        model.selection = "Work/github"
        check("setting off: entries decrypt", await waitFor { isLoaded("Work/github") } && prompts.count == before)

        // A lock while Touch ID is asking wins: the editor doesn't open once the prompt is answered.
        UserDefaults.standard.set(AuthenticationRequirement.reveal.rawValue, forKey: SettingsKey.requireAuthentication)
        model.demoAuthenticator = { [model] reason in prompts.append(reason); model.lock(.idle); return true }
        model.editCurrentEntry()
        await pause(0.5)
        check("a lock during the Touch ID prompt cancels what it was for", model.entryEditor == nil && model.editorDraft.password.isEmpty)
        model.demoAuthenticator = { reason in prompts.append(reason); return grant }
        grant = true
        check("…and starts no grace period", await model.authorize(.reveal, reason: "check") && prompts.count == before + 2)
        UserDefaults.standard.removeObject(forKey: SettingsKey.requireAuthentication)

        // Screen lock and idle lock count every secret on screen, not only the open entry.
        model.selection = nil
        await pause(0.3)
        model.generatedValue = "correct-horse"
        check("a generated value is something to lock", model.canLock)
        model.lock(.screenLocked)
        check("locking clears it", model.generatedValue.isEmpty && !model.canLock)
        UserDefaults.standard.removeObject(forKey: SettingsKey.unlockWithTouchID)

        print("lock check: \(failures == 0 ? "all passed" : "\(failures) failed")")
        exit(failures == 0 ? 0 : 1)
    }

    // MARK: Edit check

    /// Renames, moves, drops, creates and deletes through the model (the same calls the menus,
    /// sheets and drop handler make), commits, pushes and pulls against the demo store's local
    /// remote, and checks the files, git log and tree marks. Saves edit-tree.png for review.
    private func editCheck() async {
        var failures = 0
        func check(_ name: String, _ ok: Bool) {
            print("\(ok ? "PASS" : "FAIL")  \(name)")
            if !ok { failures += 1 }
        }
        func waitFor(_ condition: @escaping @MainActor () -> Bool) async -> Bool {
            await waitUntil(timeout: 10, condition)
            return condition()
        }
        func attempt(_ name: String, _ body: () async throws -> Void) async {
            do { try await body(); check(name, true) } catch { print("      \(error.localizedDescription)"); check(name, false) }
        }
        let store = model.configuration.storeURL
        let git = model.configuration.tools.git!
        func gitOutput(_ args: [String], in dir: URL? = nil) async -> String {
            let result = try? await ProcessRunner.run(git, arguments: ["-C", (dir ?? store).path] + args,
                                                      environment: model.configuration.processEnvironment())
            return result?.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
        func lastSubject() async -> String { await gitOutput(["log", "-1", "--format=%s"]) }
        func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: store.appendingPathComponent(path).path) }

        try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        await waitUntil { self.model.snapshot != nil && self.mainWindow != nil && self.model.gitStatus != nil }
        if let window = mainWindow {
            window.setContentSize(NSSize(width: 1080, height: 720))
            self.window = window
            bringForward()
        }
        await waitUntil { !self.model.gitTree.isEmpty }
        check("tree marks an unpushed entry", model.gitTree["Social/mastodon"] == .unpushed)
        check("tree marks a changed entry", model.gitTree["Work/vpn"] == .modified)
        check("folders show what is inside", model.gitTree["Work/"] == .modified && model.gitTree["Social/"] == .unpushed)
        for folder in ["Work/", "Social/", "Email/"] { model.setExpanded(folder, true) }
        if !model.isFavorite("Work/github") { model.toggleFavorite("Work/github") }
        await open("Work/github")
        if let window { save(window, "edit-tree") }
        check("tree shows the store", await treeShows { $0.contains("github") && $0.contains("Work") && $0.contains("Email") })

        // Rename an entry: selection, favorite and decrypted view follow.
        await attempt("rename an entry") { try await self.model.rename(self.model.selectedNode!, to: "gh") }
        check("selection follows the rename", model.selection == "Work/gh")
        check("open entry stays decrypted", { if case .loaded(let node, _) = self.model.detail { node.path == "Work/gh" } else { false } }())
        check("favorite follows the rename", model.isFavorite("Work/gh"))
        check("pass committed the rename", await lastSubject() == "Rename Work/github to Work/gh.")
        check("tree shows the renamed entry", await treeShows { $0.contains("gh") && !$0.contains("github") })
        do {
            try await model.rename(model.nodeIndex["Work/gh"]!, to: "gitlab")
            check("refuses a name that is taken", false)
        } catch {
            check("refuses a name that is taken", (error as? StoreEditError) == .alreadyExists("Work/gitlab"))
        }

        // Drag and drop an entry onto another folder.
        check("drop is accepted", model.drop(["Work/gh"], into: "Email"))
        check("dropped entry moved", await waitFor { self.model.nodeIndex["Email/gh"] != nil && self.model.storeActivity == nil })
        check("selection follows the drop", model.selection == "Email/gh")
        check("tree shows the moved entry in its new folder", await treeShows { names in
            guard let email = names.firstIndex(of: "Email"), let work = names.firstIndex(of: "Work"),
                  let gh = names.firstIndex(of: "gh") else { return false }
            return gh > email && gh <= email + 3 && !names[work...].contains("gh")
        })
        check("drop ignores text from elsewhere", !model.drop(["not/an/entry"], into: "Email"))
        check("drop onto its own folder is ignored", !model.drop(["Email/gh"], into: "Email"))

        // New folder, move a folder into it, rename that folder.
        await attempt("create a folder") { try await self.model.createFolder(named: "Archive", in: "") }
        check("new folder is selected", model.selection == "Archive/")
        check("tree shows the new folder", await treeShows { $0.contains("Archive") })
        await attempt("move a folder") { try await self.model.move(self.model.nodeIndex["Social/"]!, into: "Archive") }
        check("moved folder's entries exist", exists("Archive/Social/mastodon.gpg") && !exists("Social"))
        check("expanded state follows the move", model.expandedFolders.contains("Archive/Social/"))
        check("tree shows the folder in its new place", await treeShows { names in
            guard let archive = names.firstIndex(of: "Archive"), let social = names.firstIndex(of: "Social") else { return false }
            return social == archive + 1 && names.contains("mastodon") && names.filter { $0 == "Social" }.count == 1
        })
        await attempt("rename a folder") { try await self.model.rename(self.model.nodeIndex["Archive/"]!, to: "Old") }
        check("renamed folder exists", exists("Old/Social/bluesky.gpg") && !exists("Archive"))
        check("tree shows the renamed folder", await treeShows { names in
            guard let old = names.firstIndex(of: "Old") else { return false }
            return !names.contains("Archive") && names.firstIndex(of: "Social") == old + 1
        })
        do {
            try await model.move(model.nodeIndex["Old/"]!, into: "Old/Social")
            check("refuses moving a folder into itself", false)
        } catch {
            check("refuses moving a folder into itself", (error as? StoreEditError) == .intoItself("Old"))
        }

        // Dragging a folder together with something inside it moves the folder once, without an error.
        check("drop of a folder and its entry is accepted", model.drop(["Old/Social/", "Old/Social/mastodon"], into: "Email"))
        check("the folder moves with its entry inside", await waitFor {
            self.model.storeActivity == nil && exists("Email/Social/mastodon.gpg") && exists("Email/Social/bluesky.gpg")
        })
        check("no error after dropping a folder and its entry", model.actionError == nil)
        await attempt("move the folder back") { try await self.model.move(self.model.nodeIndex["Email/Social/"]!, into: "Old") }

        // Delete an entry (the open one) and a folder.
        await open("Email/gh")
        await model.delete(model.nodeIndex["Email/gh"]!)
        check("deleted entry is gone", !exists("Email/gh.gpg") && model.nodeIndex["Email/gh"] == nil)
        check("tree drops the deleted entry", await treeShows { !$0.contains("gh") && $0.contains("fastmail") })
        check("deleting clears the selection and favorite", model.selection == nil && !model.isFavorite("Email/gh"))
        check("pass committed the delete", await lastSubject() == "Remove Email/gh from store.")
        await model.delete(model.nodeIndex["Old/"]!)
        check("deleted folder is gone", !exists("Old"))
        check("tree drops the deleted folder", await treeShows { !$0.contains("Old") && !$0.contains("Social") })
        check("no errors reported", model.actionError == nil)

        // Commit the outside change, push, then pull a change made in another clone.
        let pending = (try? await model.pendingChanges()) ?? []
        check("commit sheet lists the change", pending.contains { $0.hasSuffix("Work/vpn.gpg") })
        await attempt("commit") { try await self.model.commit(message: "Rotate VPN password") }
        check("commit is in the log", await lastSubject() == "Rotate VPN password")
        check("committed entry is marked unpushed", await waitFor { self.model.gitTree["Work/vpn"] == .unpushed })
        model.push()
        check("push clears the marks", await waitFor { self.model.storeActivity == nil && self.model.gitTree.isEmpty && self.model.gitStatus?.ahead == 0 })

        let remote = store.deletingLastPathComponent().appendingPathComponent("remote.git")
        let clone = store.deletingLastPathComponent().appendingPathComponent("clone")
        _ = try? await ProcessRunner.run(git, arguments: ["clone", "--quiet", remote.path, clone.path],
                                         environment: model.configuration.processEnvironment())
        _ = await gitOutput(["-c", "user.name=Other", "-c", "user.email=other@example.com", "mv", "Email/fastmail.gpg", "Email/fastmail-old.gpg"], in: clone)
        _ = await gitOutput(["-c", "user.name=Other", "-c", "user.email=other@example.com", "commit", "--quiet", "-m", "Rename on another Mac"], in: clone)
        _ = await gitOutput(["push", "--quiet"], in: clone)
        model.fetch()
        check("fetch sees the remote change", await waitFor { self.model.storeActivity == nil && self.model.gitStatus?.behind == 1 })
        model.showIncomingAndOutgoing()
        check("incoming lists the other Mac's commit", await waitFor {
            !self.model.isFetchingRemoteChanges && self.model.remoteChanges?.incoming.first?.subject == "Rename on another Mac"
        })
        let renamed = model.remoteChanges?.incoming.first?.files.first
        check("incoming names the renamed entry", model.remoteChanges?.incoming.first?.files.count == 1 && renamed?.kind == .renamed
              && renamed?.path == "Email/fastmail-old" && renamed?.oldPath == "Email/fastmail" && renamed?.isEntry == true)
        check("nothing outgoing", model.remoteChanges?.outgoingCount == 0 && model.remoteChangesProblem == nil)
        await pause(0.6)
        if let sheet = window?.attachedSheet { save(sheet, "incoming-outgoing") }
        model.pull()
        check("pulling empties the incoming list", await waitFor { self.model.storeActivity == nil && self.model.remoteChanges?.incomingCount == 0 })
        model.showRemoteChanges = false
        check("closing the sheet forgets the lists", model.remoteChanges == nil)
        _ = await waitFor { self.window?.attachedSheet == nil }
        check("pull brings it in", await waitFor { self.model.storeActivity == nil && self.model.nodeIndex["Email/fastmail-old"] != nil })
        check("tree shows the pulled rename", await treeShows { $0.contains("fastmail-old") && !$0.contains("fastmail") })
        check("nothing left to push or pull", await waitFor { self.model.gitStatus?.ahead == 0 && self.model.gitStatus?.behind == 0 })
        check("no errors reported", model.actionError == nil)

        // Add and edit entries.
        func decrypted(_ path: String) async -> String {
            (try? await PassCLIDecryptor(configuration: model.configuration).decrypt(entry: path))
                .map { String(decoding: $0, as: UTF8.self) } ?? ""
        }
        func loadedEntry(_ path: String) -> PassEntry? {
            if case .loaded(let node, .text(let entry)) = model.detail, node.path == path { return entry }
            return nil
        }
        model.newEntry(in: "Work")
        check("new entry opens the editor", await waitFor { self.model.entryEditor != nil })
        check("new entry starts with a generated password", model.editorDraft.password.count == 20)
        model.editorDraft.details = "username: new-user\nurl: https://new.example\n\nCreated by the edit check.\n"
        let created = model.editorDraft.text
        await attempt("add an entry") { try await self.model.saveEntry(named: "newsite", in: "Work") }
        check("editor closes and forgets the draft", model.entryEditor == nil && model.editorDraft == EntryDraft())
        check("new entry is shown without decrypting again", loadedEntry("Work/newsite")?.username?.value == "new-user")
        check("new entry is stored exactly", await decrypted("Work/newsite") == created)
        check("pass committed the new entry", await lastSubject() == "Add given password for Work/newsite to store.")
        check("tree shows the new entry", await treeShows { $0.contains("newsite") })

        model.editCurrentEntry()
        check("edit opens the editor with the entry", await waitFor { self.model.entryEditor != nil } && model.editorDraft.text == created)
        model.editorDraft.password = PassphraseGenerator.generate(.init(words: 5))
        let edited = model.editorDraft.text
        await attempt("save an edit") { try await self.model.saveEntry(named: "", in: "") }
        check("edit is stored exactly", await decrypted("Work/newsite") == edited)
        check("edit is shown", loadedEntry("Work/newsite")?.password == model.currentEntry?.password && model.currentEntry?.raw == edited)
        await pause(1.5)
        check("saving doesn't flag the entry as changed on disk", !model.entryChangedOnDisk)

        model.editCurrentEntry()
        _ = await waitFor { self.model.entryEditor != nil }
        model.editorDraft.password = "conflict"
        let newsite = store.appendingPathComponent("Work/newsite.gpg")
        try? FileManager.default.removeItem(at: newsite)
        try? FileManager.default.copyItem(at: store.appendingPathComponent("Work/gitlab.gpg"), to: newsite)
        do {
            try await model.saveEntry(named: "", in: "")
            check("refuses to overwrite a change made meanwhile", false)
        } catch {
            check("refuses to overwrite a change made meanwhile", error is EntryEditError)
        }
        model.closeEditor()

        model.newEntry(in: "Work")
        _ = await waitFor { self.model.entryEditor != nil }
        do {
            try await model.saveEntry(named: "gitlab", in: "Work")
            check("refuses a new entry with a taken name", false)
        } catch {
            check("refuses a new entry with a taken name", (error as? StoreEditError) == .alreadyExists("Work/gitlab"))
        }
        model.lock(.manual)
        check("locking closes the editor and clears the draft", model.entryEditor == nil && model.editorDraft == EntryDraft())
        model.demoUnlock()

        // Templates: switching fills in fields, clears or generates the password, and keeps edits.
        model.newEntry(in: "Finance")
        _ = await waitFor { self.model.entryEditor != nil }
        check("new entries start as a Login", model.editorTemplateID == "login" && model.editorDraft.details == EntryTemplate.login.details)
        model.applyTemplate(.named("card"))
        check("card template: its fields, no generated password",
              model.editorDraft.details == EntryTemplate.named("card").details && model.editorDraft.password.isEmpty)
        model.applyTemplate(.named("wifi"))
        check("wi-fi template: generates a password again", model.editorDraft.password.count == 20
              && model.editorDraft.details == EntryTemplate.named("wifi").details)
        model.applyTemplate(.named("card"))
        model.editorDraft.details = model.editorDraft.details
            .replacingOccurrences(of: "cardholder: ", with: "cardholder: Alex Devlin")
            .replacingOccurrences(of: "card number: ", with: "card number: 4111 1111 1111 1111")
        model.editorDraft.password = "2468"
        model.applyTemplate(.named("identity"))
        check("switching keeps details and a password you typed", model.editorDraft.details.contains("Alex Devlin") && model.editorDraft.password == "2468")
        await attempt("save a card") { try await self.model.saveEntry(named: "visa", in: "Finance") }
        check("empty template fields are left out", await decrypted("Finance/visa") == "2468\ncardholder: Alex Devlin\ncard number: 4111 1111 1111 1111\n")
        check("card number is masked in the viewer", loadedEntry("Finance/visa")?.fields.first { $0.key == "card number" }?.isSensitive == true)

        // Replace the password, keep the rest.
        await open("Work/aws-console")
        let before = model.currentEntry?.raw ?? ""
        model.requestReplacePassword()
        check("replace password asks first", model.replacePasswordRequest?.path == "Work/aws-console")
        model.replacePasswordRequest = nil
        model.replaceCurrentPassword(copyAfterwards: false)
        check("password replaced", await waitFor { (self.model.currentEntry?.raw ?? before) != before })
        let after = await decrypted("Work/aws-console")
        let oldDraft = EntryDraft(text: before), newDraft = EntryDraft(text: after)
        check("new password is stored, everything else unchanged",
              newDraft.password != oldDraft.password && newDraft.password.count == 20 && newDraft.details == oldDraft.details)
        check("pass committed the new password", await lastSubject() == "Add given password for Work/aws-console to store.")
        await pause(1.5)
        check("replacing doesn't flag the entry as changed on disk", !model.entryChangedOnDisk)

        // Restore the version from before the new password.
        check("history lists the replaced version", await waitFor { self.model.entryHistory.count > 1 })
        model.showHistory = true
        if let previous = model.entryHistory.dropFirst().first { model.selectHistoryVersion(previous) }
        check("the earlier version decrypts", await waitFor { if case .loaded = self.model.historyVersion { true } else { false } })
        check("restore is offered", model.canRestoreHistoryVersion)
        await pause(0.6)
        if let sheet = window?.attachedSheet { save(sheet, "history-restore") }
        if case .loaded(let version, _) = model.historyVersion { model.restoreHistoryVersion(version) }
        check("restore puts the earlier version back", await waitFor { self.model.storeActivity == nil && self.model.currentEntry?.raw == before })
        check("the restored version is stored exactly", await decrypted("Work/aws-console") == before)
        check("restoring closes History and drops the old version", !model.showHistory && model.historyVersion == nil)
        check("pass committed the restore", await lastSubject() == "Add given password for Work/aws-console to store.")
        await pause(1.5)
        check("restoring doesn't flag the entry as changed on disk", !model.entryChangedOnDisk && model.actionError == nil)
        _ = await waitFor { self.window?.attachedSheet == nil }

        // Duplicate with pass cp.
        guard let github = model.nodeIndex["Work/gitlab"] else { return finish("no Work/gitlab") }
        check("duplicate suggests a free name", model.suggestedDuplicateName(for: github) == "gitlab copy")
        await attempt("duplicate an entry") { try await self.model.duplicate(github, as: "gitlab copy") }
        check("the copy is selected", model.selection == "Work/gitlab copy")
        check("the copy has the same contents", await decrypted("Work/gitlab copy") == (await decrypted("Work/gitlab")))
        check("pass committed the copy", await lastSubject() == "Copy Work/gitlab to Work/gitlab copy.")
        check("tree shows the copy", await treeShows { $0.contains("gitlab copy") || $0.contains("copy") })
        do {
            try await model.duplicate(github, as: "aws-console")
            check("refuses to duplicate onto a taken name", false)
        } catch {
            check("refuses to duplicate onto a taken name", (error as? StoreEditError) == .alreadyExists("Work/aws-console"))
        }
        if let finance = model.nodeIndex["Finance/"] {
            await attempt("duplicate a folder") { try await self.model.duplicate(finance, as: "Finance copy") }
            check("the folder copy has its entries", exists("Finance copy/visa.gpg") && exists("Finance copy/acme-bank.gpg"))
        }

        // Recently deleted: the demo store's deleted entry, then one deleted here, then restore.
        check("trash lists the demo's deleted entry", model.deletedEntries.contains { $0.path == "Shopping/old-forum" })
        check("moves and renames aren't listed as deleted", model.deletedEntries.allSatisfy { model.nodeIndex[$0.path] == nil })
        let visaText = await decrypted("Finance/visa")
        if let visa = model.nodeIndex["Finance/visa"] { await model.delete(visa) }
        check("a deleted entry appears in the trash", await waitFor { self.model.deletedEntries.first?.path == "Finance/visa" })
        model.setExpanded(DeletedEntry.trashID, true)
        check("tree shows Recently Deleted", await treeShows { $0.contains("Recently Deleted") || $0.contains("Deleted") })
        if let visa = model.deletedEntries.first(where: { $0.path == "Finance/visa" }) {
            model.selection = visa.id
            check("selecting it shows the deleted entry", { if case .deleted(let e) = self.model.detail { e == visa } else { false } }())
            model.showLastVersion(of: visa)
            let loaded = await waitFor {
                if case .loaded(_, .text(let entry)) = self.model.historyVersion { entry.password == "2468" } else { false }
            }
            check("its last version decrypts", loaded)
            model.lock(.manual)
            check("locking clears the decrypted version", model.historyVersion == nil)
            model.demoUnlock()
            check("restore keeps the old name when it's free", model.restorePath(for: visa) == "Finance/visa")
            model.selection = visa.id
            model.restore(visa)
            check("restore selects the entry", await waitFor { self.model.selection == "Finance/visa" })
            check("restored exactly", await decrypted("Finance/visa") == visaText)
            check("restored entry leaves the trash", !model.deletedEntries.contains(visa))
            check("pass committed the restore", await lastSubject() == "Add given password for Finance/visa to store.")
        }

        // Delete permanently: refused with uncommitted changes, asks for Touch ID, then erases the
        // entry from local and remote history.
        if let forum = model.deletedEntries.first(where: { $0.path == "Shopping/old-forum" }) {
            let remotePath = await gitOutput(["remote", "get-url", "origin"])
            if !(await gitOutput(["status", "--porcelain", "--untracked-files=no"])).isEmpty {
                do {
                    _ = try await model.planScrub(forum)
                    check("refuses with uncommitted changes", false)
                } catch {
                    check("refuses with uncommitted changes", (error as? ScrubError) == .uncommittedChanges)
                }
                _ = await gitOutput(["commit", "--quiet", "-am", "Edit check changes"])
            }
            var prompts: [String] = []
            var grant = false
            model.demoAuthenticator = { prompts.append($0); return grant }
            do {
                let plan = try await model.planScrub(forum)
                check("plan: just the deleted path", plan.paths == ["Shopping/old-forum.gpg"] && plan.commitsToRewrite >= 2)
                check("plan: force push to origin", plan.forcePush?.upstreamName.hasPrefix("origin/") == true)
                do {
                    _ = try await model.permanentlyDelete(forum, plan: plan)
                    check("asks for Touch ID first, and stops if cancelled", false)
                } catch {
                    check("asks for Touch ID first, and stops if cancelled",
                          error is CancellationError && prompts.count == 1 && model.deletedEntries.contains(forum))
                }
                grant = true
                let outcome = try await model.permanentlyDelete(forum, plan: plan)
                if case .done(let result) = outcome {
                    check("erased and force pushed", result.removedCommits >= 2)
                } else {
                    check("erased and force pushed", false)
                }
                check("gone from local history", await gitOutput(["log", "--all", "--format=%H", "--", "Shopping/old-forum.gpg"]).isEmpty)
                check("gone from the remote", await gitOutput(["log", "--all", "--format=%H", "--", "Shopping/old-forum.gpg"],
                                                              in: URL(fileURLWithPath: remotePath)).isEmpty)
                check("leaves Recently Deleted", await waitFor { !self.model.deletedEntries.contains(forum) })
                check("nothing left to force push", model.pendingForcePush == nil)
                check("other entries keep their history", !(await gitOutput(["log", "--format=%H", "--", "Finance/acme-bank.gpg"])).isEmpty)
                check("today's entries are untouched", exists("Finance/visa.gpg") && exists("Finance/acme-bank.gpg"))
            } catch {
                print("      \(error.localizedDescription)")
                check("permanent deletion", false)
            }
            model.demoAuthenticator = nil
        } else {
            check("demo store has old-forum in Recently Deleted", false)
        }

        // Sync: one step that pulls, then pushes.
        _ = await gitOutput(["commit", "--quiet", "--allow-empty", "-m", "Edit check: something to push"])
        await model.refreshGitState()
        check("sync is available with a remote branch", model.canSyncWithRemote)
        model.sync()
        check("sync pushes local commits", await waitFor {
            self.model.storeActivity == nil && self.model.gitStatus?.ahead == 0 && self.model.gitStatus?.behind == 0
        })
        check("sync reported no error", model.actionError == nil)

        // Sync at launch: off by default; when on, pushes quietly, and failures don't raise an alert.
        // Let the sync's own reload finish first, or its older git status can land after this check's.
        _ = await waitFor { !self.model.isScanning && self.model.storeActivity == nil }
        await pause(0.5)
        _ = await gitOutput(["commit", "--quiet", "--allow-empty", "-m", "Edit check: sync at launch"])
        await model.syncOnLaunch()
        await model.refreshGitState()
        check("sync at launch is off by default", model.gitStatus?.ahead == 1)
        UserDefaults.standard.set(true, forKey: SettingsKey.syncOnLaunch)
        await model.syncOnLaunch()
        check("sync at launch pushes", model.gitStatus?.ahead == 0 && model.syncProblem == nil && model.actionError == nil)
        let remoteURL = await gitOutput(["remote", "get-url", "origin"])
        _ = await gitOutput(["remote", "set-url", "origin", store.appendingPathComponent("no-such-remote.git").path])
        _ = await gitOutput(["commit", "--quiet", "--allow-empty", "-m", "Edit check: sync at launch offline"])
        await model.syncOnLaunch()
        check("a failed sync at launch shows quietly, not as an alert", model.syncProblem != nil && model.actionError == nil)
        await pause(0.5)
        if let window { save(window, "sync-problem") }
        _ = await gitOutput(["remote", "set-url", "origin", remoteURL])
        model.sync()
        check("a manual sync clears the problem", await waitFor { self.model.storeActivity == nil && self.model.syncProblem == nil })
        UserDefaults.standard.removeObject(forKey: SettingsKey.syncOnLaunch)

        // Push after each change: off by default; when on, one push for a burst of changes, and a
        // failure shows quietly.
        if let gitlab = model.nodeIndex["Work/gitlab"] {
            await attempt("duplicate with pushing off") { try await self.model.duplicate(gitlab, as: "gitlab push") }
            await pause(3)
            check("push after changes is off by default", model.gitStatus?.ahead == 1)
            UserDefaults.standard.set(true, forKey: SettingsKey.pushAfterChanges)
            await attempt("rename with pushing on") { try await self.model.rename(self.model.nodeIndex["Work/gitlab push"]!, to: "gitlab pushed") }
            await attempt("duplicate right after") { try await self.model.duplicate(self.model.nodeIndex["Work/gitlab pushed"]!, as: "gitlab pushed 2") }
            check("a change is pushed a moment later", await waitFor {
                self.model.storeActivity == nil && self.model.gitStatus?.ahead == 0
            })
            check("the remote has the change", await gitOutput(["rev-parse", "HEAD"]) == (await gitOutput(["rev-parse", "@{upstream}"])))
            let pushedURL = await gitOutput(["remote", "get-url", "origin"])
            _ = await gitOutput(["remote", "set-url", "origin", store.appendingPathComponent("no-such-remote.git").path])
            if let copy = model.nodeIndex["Work/gitlab pushed 2"] { await model.delete(copy) }
            check("a failed push after a change shows quietly, not as an alert", await waitFor {
                self.model.syncProblem?.summary == "Push after change failed" && self.model.storeActivity == nil
            } && model.actionError == nil)
            await pause(0.5)
            if let window { save(window, "push-problem") }
            _ = await gitOutput(["remote", "set-url", "origin", pushedURL])
            if let copy = model.nodeIndex["Work/gitlab pushed"] { await model.delete(copy) }
            check("the next change pushes and clears the problem", await waitFor {
                self.model.storeActivity == nil && self.model.syncProblem == nil && self.model.gitStatus?.ahead == 0
            })
            UserDefaults.standard.removeObject(forKey: SettingsKey.pushAfterChanges)
        } else {
            check("demo store has Work/gitlab", false)
        }

        // Who can read a folder: share Work with a teammate's key, then hand it back to the store's keys.
        if let gpg = model.configuration.tools.gpg {
            _ = try? await ProcessRunner.run(gpg, arguments: ["--batch", "--pinentry-mode", "loopback", "--passphrase", "",
                                                             "--quick-gen-key", "Teammate <mate@example.com>", "default", "default", "never"],
                                             environment: model.configuration.processEnvironment())
        }
        // A teammate's key is public only: drop its secret half, as if it had been imported.
        if let gpg = model.configuration.tools.gpg,
           let mate = await Recipients.publicKeys(configuration: model.configuration).first(where: { $0.name.contains("Teammate") }) {
            _ = try? await ProcessRunner.run(gpg, arguments: ["--batch", "--yes", "--delete-secret-keys", mate.fingerprint],
                                             environment: model.configuration.processEnvironment())
        }
        let publicKeys = await Recipients.publicKeys(configuration: model.configuration)
        check("the teammate's key isn't yours", publicKeys.first { $0.name.contains("Teammate") }?.isYours == false
              && publicKeys.first { $0.name.contains("Demo") }?.isYours == true)
        if let mine = publicKeys.first(where: { $0.name.contains("Demo") }), let mate = publicKeys.first(where: { $0.name.contains("Teammate") }) {
            await open("Work/aws-console")
            let before = await decrypted("Work/aws-console")
            model.recipientsRequest = RecipientsRequest(folder: "Work")
            _ = await waitFor { self.window?.attachedSheet != nil }
            await pause(1.0)
            if let sheet = window?.attachedSheet { save(sheet, "recipients") }
            model.recipientsRequest = nil
            _ = await waitFor { self.window?.attachedSheet == nil }
            let total = model.entriesToReencrypt(inFolder: "Work")
            model.demoAuthenticator = { _ in true }
            var sawProgress = false
            let watcher = Task { @MainActor in
                while !Task.isCancelled {
                    if let progress = self.model.reencryptProgress, progress.total == total { sawProgress = true }
                    try? await Task.sleep(for: .milliseconds(50))
                }
            }
            await attempt("share Work with a teammate") {
                try await self.model.changeRecipients(ofFolder: "Work", to: [mine.fingerprint, mate.fingerprint])
            }
            watcher.cancel()
            check("Work has its own keys", StorePaths.recipients(forFolder: "Work", in: store)?.recipients == [mine.fingerprint, mate.fingerprint])
            check("re-encryption showed progress", sawProgress && model.reencryptProgress == nil)
            check("entries still read the same", await decrypted("Work/aws-console") == before)
            check("pass committed the re-encryption", await lastSubject().hasPrefix("Reencrypt password store using new GPG id"))
            await pause(1.5)
            check("the open entry isn't flagged as changed", !model.entryChangedOnDisk && model.currentEntry != nil)
            check("details show the new keys", await waitFor { self.model.entryMetadata?.recipients?.folderPath == "Work" })
            await attempt("hand Work back to the store's keys") { try await self.model.changeRecipients(ofFolder: "Work", to: []) }
            check("Work uses the store's keys again", StorePaths.recipients(forFolder: "Work", in: store)?.folderPath == "")
            model.demoAuthenticator = nil
        } else {
            check("demo keyring has both keys", false)
        }

        // Set up a store: create one, clone one, then switch back to the demo store.
        let demoStorePath = UserDefaults.standard.string(forKey: SettingsKey.storePath)
        if !model.isFavorite("Work/aws-console") { model.toggleFavorite("Work/aws-console") }
        let setupRoot = store.deletingLastPathComponent()
        model.showStoreSetup = true
        _ = await waitFor { self.window?.attachedSheet != nil }
        await pause(1.0)
        if let sheet = window?.attachedSheet { save(sheet, "store-setup") }
        model.showStoreSetup = false
        _ = await waitFor { self.window?.attachedSheet == nil }
        let keys = await StoreSetup.secretKeys(configuration: model.configuration)
        check("setup lists the demo key", keys.count == 1)
        let createdStore = setupRoot.appendingPathComponent("created-store", isDirectory: true)
        do {
            let outcome = try await model.createStore(at: createdStore, keys: keys.map(\.fingerprint), git: true)
            check("creates a store and switches to it", await waitFor {
                self.model.configuration.storeURL.path == createdStore.path && self.model.snapshot?.entries.isEmpty == true
                    && self.model.storeError == nil
            })
            check("the new store tracks changes with git", await waitFor { self.model.isGitRepository } && outcome.warnings.isEmpty)
        } catch {
            print("      \(error.localizedDescription)")
            check("creates a store and switches to it", false)
        }
        do {
            _ = try await model.createStore(at: createdStore, keys: keys.map(\.fingerprint), git: false)
            check("refuses to create over a store", false)
        } catch {
            check("refuses to create over a store", error is StoreSetup.SetupError)
        }
        // Several stores: each has its own favorites, and switching drops the other store's state.
        check("the store list has the demo store and the new one", model.storeList.stores.count == 2)
        check("a new store starts without favorites", model.favorites.isEmpty)
        if let demo = model.storeList.store(withPath: "") {
            model.switchStore(to: demo)
            check("switching back brings the demo store's favorites", await waitFor {
                self.model.snapshot?.entries.isEmpty == false && !self.model.favorites.isEmpty
            })
            await open("Work/aws-console")
            let newStore = model.storeList.stores.first { !$0.path.isEmpty }!
            model.switchStore(to: newStore)
            check("switching drops the open entry", await waitFor {
                self.model.currentEntry == nil && self.model.snapshot?.entries.isEmpty == true
            } && model.selection == nil && !model.hasDecryptedContent)
            await pause(0.6)
            if let window { save(window, "store-switcher") }
        }
        let cloned = setupRoot.appendingPathComponent("cloned-store", isDirectory: true)
        let remotePath = setupRoot.appendingPathComponent("remote.git").path
        do {
            _ = try await model.cloneStore(from: remotePath, to: cloned)
            check("clones a store and switches to it", await waitFor {
                self.model.configuration.storeURL.path == cloned.path && (self.model.snapshot?.entries.count ?? 0) > 5
            })
            check("the clone tracks its remote", await waitFor { self.model.gitStatus?.ahead == 0 })
        } catch {
            print("      \(error.localizedDescription)")
            check("clones a store and switches to it", false)
        }
        if let demoStorePath {
            UserDefaults.standard.set(demoStorePath, forKey: SettingsKey.storePath)
        } else {
            UserDefaults.standard.removeObject(forKey: SettingsKey.storePath) // PASSWORD_STORE_DIR again
        }
        model.applySettings()
        check("switches back to the demo store", await waitFor { self.model.configuration.storeURL.path == store.path && self.model.snapshot != nil })
        check("the list has all three stores", model.storeList.stores.count == 3)
        for other in model.storeList.stores where !other.path.isEmpty { model.removeStore(other) }
        check("removing forgets the stores but keeps their folders", model.storeList.stores.count == 1
              && FileManager.default.fileExists(atPath: cloned.appendingPathComponent(".gpg-id").path))

        // The app icon is in the bundle.
        check("app icon is bundled", Bundle.main.infoDictionary?["CFBundleIconFile"] as? String == "AppIcon"
              && Bundle.main.url(forResource: "AppIcon", withExtension: "icns") != nil)

        // Shortcuts that would clash with standard menu items.
        var clashes: [String] = []
        func scan(_ menu: NSMenu, _ path: String) {
            for item in menu.items {
                if let sub = item.submenu { scan(sub, path + item.title + " > ") }
                let key = item.keyEquivalent.lowercased(), mods = item.keyEquivalentModifierMask.intersection([.command, .option, .shift, .control])
                if ["n", "e", "g"].contains(key), mods == [.command] || (key == "g" && mods == [.command, .option]) { clashes.append(path + item.title) }
            }
        }
        if let menu = NSApp.mainMenu { scan(menu, "") }
        print("      ⌘N/⌘E/⌥⌘G items: \(clashes)")
        check("⌘N, ⌘E and ⌥⌘G are used once each", Set(clashes).count == clashes.count && clashes.count == 3)

        print("edit check: \(failures == 0 ? "all passed" : "\(failures) failed")")
        exit(failures == 0 ? 0 : 1)
    }

    /// The health report, breach check (online, against the real Have I Been Pwned range API
    /// with the demo's made-up passwords), site icons and screen capture protection.
    private func healthCheck() async {
        var failures = 0
        func check(_ name: String, _ ok: Bool) {
            print("\(ok ? "PASS" : "FAIL")  \(name)")
            if !ok { failures += 1 }
        }
        func waitFor(timeout: Double = 15, _ condition: @escaping @MainActor () -> Bool) async -> Bool {
            await waitUntil(timeout: timeout, condition)
            return condition()
        }
        var report: HealthReport? { if case .finished(let report) = model.health { report } else { nil } }
        func paths(_ issue: HealthIssue) -> Set<String> { Set(report?.findings(with: issue).map(\.node.path) ?? []) }
        var healthWindow: NSWindow? { NSApp.windows.first { $0.title == "Health Report" && $0.isVisible } }
        var appWindows: [NSWindow] { NSApp.windows.filter { $0.isVisible && !ScreenCaptureProtection.isStatusItem($0) } }
        let defaults = UserDefaults.standard
        defaults.set(BreachCheck.off.rawValue, forKey: SettingsKey.breachCheck)
        defaults.set(false, forKey: SettingsKey.siteIcons)
        defaults.set(true, forKey: SettingsKey.hideFromScreenCapture)

        try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        await waitUntil { self.model.snapshot != nil && self.mainWindow != nil }
        mainWindow.map { self.window = $0 }
        bringForward()

        // Window menu and opening the window.
        let windowMenu = NSApp.windowsMenu?.items.map(\.title) ?? []
        check("Window menu lists Health Report", windowMenu.contains("Health Report"))
        model.showHealthReport()
        check("report window opens", await waitFor { healthWindow != nil })
        healthWindow?.setContentSize(NSSize(width: 640, height: 600))

        // Screen capture protection: on by default, for every window.
        await pause(0.5)
        check("windows are hidden from screen capture", appWindows.allSatisfy { $0.sharingType == .none })
        defaults.set(false, forKey: SettingsKey.hideFromScreenCapture)
        check("turning it off shows them again", await waitFor { appWindows.allSatisfy { $0.sharingType == .readOnly } })
        defaults.set(true, forKey: SettingsKey.hideFromScreenCapture)
        check("turning it on hides them", await waitFor { appWindows.allSatisfy { $0.sharingType == .none } })

        // The report, without the breach check.
        model.startHealthReport()
        check("report finishes", await waitFor(timeout: 60) { report != nil })
        check("reused: ebay and reddit, same group", paths(.reused) == ["Shopping/ebay", "Social/reddit"]
              && Set(report?.findings(with: .reused).map(\.reuseGroup) ?? []).count == 1)
        check("weak: printer", paths(.weak).contains("Home/printer"))
        check("old: printer only", paths(.old) == ["Home/printer"])
        check("expired: brokerage", paths(.expired) == ["Finance/brokerage"])
        check("expiring soon: aws", paths(.expiringSoon) == ["Work/aws-console"])
        check("plain http: printer, not the router", paths(.insecureURL) == ["Home/printer"])
        let twoFactor = paths(.missingTwoFactor)
        check("missing one-time codes: amazon and reddit", twoFactor.isSuperset(of: ["Shopping/amazon", "Social/reddit"]))
        check("no one-time code flag where one exists", twoFactor.isDisjoint(with: ["Work/github", "Services/GoogleCloud", "Gaming/steam"]))
        check("binary entry skipped", report?.binary == 1 && report?.failures == 0)
        check("no breach check unless asked", report?.breachChecked == false)
        let dump = String(describing: report)
        check("report holds no passwords", !["admin123", "Rd9!xQ2#kZ7mLp", "gH7!qLm2-vXr9#Tz"].contains { dump.contains($0) })
        check("hosts learned from url: fields", model.siteHosts["Work/github"] == "github.com")
        await pause(0.8)
        if let healthWindow { save(healthWindow, "health") }

        // Opening a finding selects the entry.
        model.open("Home/printer")
        check("a finding opens its entry", await waitFor { self.model.selection == "Home/printer" })
        model.showHealthReport()

        // Locking clears the report.
        model.lock(.manual)
        check("lock clears the report", { if case .idle = self.model.health { true } else { false } }())
        model.demoUnlock()

        // Online breach check (only 5-character prefixes are sent; the unit tests check that).
        defaults.set(BreachCheck.online.rawValue, forKey: SettingsKey.breachCheck)
        model.startHealthReport()
        check("breach check finishes", await waitFor(timeout: 90) { report != nil })
        if let error = report?.breachError { print("      \(error)") }
        check("breach check ran", report?.breachChecked == true)
        check("admin123 is found in breaches", paths(.breached).contains("Home/printer"))
        check("a strong unique password isn't", !paths(.breached).contains("Work/github"))
        defaults.set(BreachCheck.off.rawValue, forKey: SettingsKey.breachCheck)

        // Site icons, fetched from the sites themselves.
        check("no icons while the setting is off", model.siteIcons.isEmpty)
        defaults.set(true, forKey: SettingsKey.siteIcons)
        model.loadSiteIcon("github.com")
        check("github.com icon loads", await waitFor(timeout: 30) { self.model.siteIcons["github.com"] != nil })
        model.loadSiteIcon("192.168.1.1")
        check("no icon fetched for a local address", model.siteIcons["192.168.1.1"] == nil)
        await pause(1)
        if let healthWindow { save(healthWindow, "health-icons") }
        if let window = mainWindow {
            model.setExpanded("Work/", true)
            await pause(1)
            save(window, "tree-icons")
        }
        defaults.set(false, forKey: SettingsKey.siteIcons)
        model.clearSiteIcons()
        check("turning icons off clears them", model.siteIcons.isEmpty)

        print("health check: \(failures == 0 ? "all passed" : "\(failures) failed")")
        exit(failures == 0 ? 0 : 1)
    }

    // MARK: Steps

    private func open(_ path: String) async {
        model.reveal(inTree: path)
        model.selection = path
        await waitForEntry()
        await pause(0.8)
    }

    private func waitForEntry() async {
        await waitUntil {
            if case .loaded = self.model.detail { return true }
            if case .failed = self.model.detail { return true }
            return false
        }
    }

    private func typeFrames(in window: NSWindow, query: String) async -> [Frame] {
        var frames = [Frame(image: capture(window), delay: 1.0)]
        var typed = ""
        for character in query {
            typed.append(character)
            model.demoQuickQuery = typed
            await pause(0.3)
            frames.append(Frame(image: capture(window), delay: 0.4))
        }
        frames[frames.count - 1].delay = 2.0
        return frames
    }

    private var mainWindow: NSWindow? {
        NSApp.windows
            .filter { $0.isVisible && !($0 is NSPanel) && $0.contentView != nil }
            .max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
    }

    private func statusItemButton() -> NSButton? {
        for window in NSApp.windows where window.className.contains("StatusBar") {
            if let button = findButton(in: window.contentView) { return button }
        }
        return nil
    }

    private func findButton(in view: NSView?) -> NSButton? {
        guard let view else { return nil }
        if let button = view as? NSButton { return button }
        for subview in view.subviews { if let found = findButton(in: subview) { return found } }
        return nil
    }

    // MARK: Capture

    struct Frame {
        let image: CGImage?
        var delay: Double
    }

    /// Draws the whole window (title bar and toolbar included) at the display's scale.
    private func capture(_ window: NSWindow) -> CGImage? {
        guard let view = window.contentView?.superview ?? window.contentView else { return nil }
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep.cgImage
    }

    /// Windows draw dimmed when the app is not active, so stay in front while capturing.
    private func bringForward() {
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    private func save(_ window: NSWindow, _ name: String) {
        if !NSApp.isActive { bringForward() }
        guard let image = capture(window) else { return }
        let url = output.appendingPathComponent(name + ".png")
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
    }

    /// Writes an animated GIF at half the capture scale (1x on Retina) to keep files small.
    private func writeGIF(_ frames: [Frame], _ name: String) {
        let images = frames.compactMap { frame in frame.image.map { (downscaled($0, by: 0.5), frame.delay) } }
        guard !images.isEmpty else { return }
        let url = output.appendingPathComponent(name + ".gif")
        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL, UTType.gif.identifier as CFString, images.count, nil) else { return }
        CGImageDestinationSetProperties(destination, [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0],
        ] as CFDictionary)
        for (image, delay) in images {
            guard let image else { continue }
            CGImageDestinationAddImage(destination, image, [
                kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay],
            ] as CFDictionary)
        }
        CGImageDestinationFinalize(destination)
    }

    private func downscaled(_ image: CGImage, by factor: CGFloat) -> CGImage? {
        let width = Int(CGFloat(image.width) * factor), height = Int(CGFloat(image.height) * factor)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    // MARK: Helpers

    private func pause(_ seconds: Double) async {
        try? await Task.sleep(for: .seconds(seconds))
    }

    private func waitUntil(timeout: Double = 15, _ condition: @MainActor () -> Bool) async {
        let deadline = Date.now.addingTimeInterval(timeout)
        while !condition(), Date.now < deadline { await pause(0.1) }
    }

    private func finish(_ message: String) {
        print("Pass for macOS demo capture: \(message) → \(output.path)")
        NSApp.terminate(nil)
    }
}
#endif
