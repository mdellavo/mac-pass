#if DEBUG
import AppKit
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
        if ProcessInfo.processInfo.environment["PASS_MACOS_DEMO_SCENARIO"] == "watch-check" {
            return await watchCheck()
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

        // Lock.
        await open("Finance/acme-bank")
        model.lock(.manual)
        await pause(0.5)
        save(window, "locked")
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
        model.openSettingsWindow?()
        await pause(1.2)
        if let settings = NSApp.windows.first(where: {
            $0.isVisible && $0 !== window && !($0 is NSPanel) && $0.styleMask.contains(.titled) && $0.frame.width > 300
        }) {
            save(settings, "settings")
            settings.close()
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
