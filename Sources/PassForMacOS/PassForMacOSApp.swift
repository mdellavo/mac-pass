import AppKit
import SwiftUI

@main
struct PassForMacOSApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel()
    @AppStorage(SettingsKey.showInMenuBar) private var showInMenuBar = true

    var body: some Scene {
        Window("Pass for macOS", id: "main") {
            ContentView()
                .environment(model)
                .frame(minWidth: 720, minHeight: 440)
                .task {
                    appDelegate.model = model
                    await model.bootstrap()
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
                    model.concealAll()
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    model.refreshKeyExpiryIfStale()
                }
        }
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check Setup…") { model.showDiagnostics = true }
                Button("Create or Clone a Store…") { model.showStoreSetup = true }
                Button("Replace a Key…") { model.showKeyRotation = true }
                    .disabled(!model.canChangeRecipients)
                    .disabled(model.storeActivity != nil)
            }
            CommandGroup(after: .windowArrangement) {
                Button("Quick Access") { model.showQuickAccess() }
            }
            CommandGroup(before: .sidebar) {
                Toggle("Show Raw Contents", isOn: $model.showRawContents)
                    .keyboardShortcut("u", modifiers: [.command, .option])
                Divider()
            }
            CommandGroup(after: .newItem) {
                Menu("Switch Store") { StoreSwitcherItems(model: model, withShortcuts: true) }
                Divider()
                Button("New Entry…") { model.newEntry(in: model.folderForNewItems) }
                    .keyboardShortcut("n")
                    .disabled(!model.canEditStore)
                Button("New Folder…") { model.editRequest = .newFolder(parent: model.folderForNewItems) }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                    .disabled(!model.canEditStore)
                Divider()
                Button("Rename…") { if let node = model.selectedNode { model.editRequest = .rename(node) } }
                    .disabled(!model.canEditStore || model.selectedNode == nil)
                Button("Duplicate…") { if let node = model.selectedNode { model.editRequest = .duplicate(node) } }
                    .disabled(!model.canEditStore || model.selectedNode == nil)
                Button("Move To…") { if let node = model.selectedNode { model.editRequest = .move(node) } }
                    .disabled(!model.canEditStore || model.selectedNode == nil)
                Button("Delete…") { if let node = model.selectedNode { model.deleteRequest = node } }
                    .disabled(!model.canEditStore || model.selectedNode == nil)
            }
            CommandMenu("Git") {
                Button("Commit Changes…") { model.editRequest = .commit }
                    .keyboardShortcut("k")
                    .disabled(!model.canSync || (model.gitStatus?.changes ?? 0) == 0)
                Divider()
                Button("Sync (Pull, Then Push)") { model.sync() }
                    .keyboardShortcut("k", modifiers: [.command, .control])
                    .disabled(!model.canSyncWithRemote)
                Button("Incoming and Outgoing Changes…") { model.showIncomingAndOutgoing() }
                    .keyboardShortcut("k", modifiers: [.command, .control, .shift])
                    .disabled(!model.canSync || model.gitStatus?.ahead == nil)
                Divider()
                Button("Fetch") { model.fetch() }
                    .disabled(!model.canSync)
                Button("Pull") { model.pull() }
                    .keyboardShortcut("k", modifiers: [.command, .option])
                    .disabled(!model.canSync)
                Button("Push") { model.push() }
                    .keyboardShortcut("k", modifiers: [.command, .shift])
                    .disabled(!model.canSync)
                if let push = model.pendingForcePush {
                    Divider()
                    Button("Force Push Rewritten History to \(push.upstreamName)") { model.forcePushPending() }
                        .disabled(!model.canSync)
                }
            }
            CommandGroup(after: .toolbar) {
                Button("Refresh") { Task { await model.refresh() } }
                    .keyboardShortcut("r")
            }
            // ⌘C is left alone so it still copies selected text.
            CommandMenu("Entry") {
                Button("Copy Password") { model.copyPassword() }
                    .keyboardShortcut("c", modifiers: [.command, .shift])
                    .disabled(model.currentEntry == nil)
                Button("Copy Username") { model.copyUsername() }
                    .keyboardShortcut("c", modifiers: [.command, .option])
                    .disabled(model.currentEntry?.username == nil)
                Button("Copy URL") { model.copyURL() }
                    .disabled(model.currentEntry?.url == nil)
                Button("Copy One-Time Code") { model.copyOneTimeCode() }
                    .keyboardShortcut("c", modifiers: [.command, .control])
                    .disabled(model.currentTOTP == nil)
                Button(model.autoTypeTargetName.map { "Auto-Type into \($0)" } ?? "Auto-Type") { model.autoTypeCurrent() }
                    .keyboardShortcut("v", modifiers: [.command, .shift])
                    .disabled(model.currentEntry == nil || model.autoTypeTarget == nil)
                Divider()
                Button(model.isRevealed(RevealKey.password) ? "Hide Password" : "Reveal Password") {
                    model.toggleReveal(RevealKey.password)
                }
                .keyboardShortcut("p", modifiers: [.command, .shift])
                .disabled(model.currentEntry == nil)
                Button("Show Password in Large Type") { model.presentPasswordInLargeType() }
                    .keyboardShortcut("l", modifiers: [.command, .option])
                    .disabled(model.currentEntry == nil)
                Button("Edit Entry…") { model.editCurrentEntry() }
                    .keyboardShortcut("e")
                    .disabled(!model.canEditCurrentEntry)
                Button("Replace Password…") { model.requestReplacePassword() }
                    .disabled(!model.canReplaceCurrentPassword)
                Button("Generate Password…") { model.showGenerator = true }
                    .keyboardShortcut("g", modifiers: [.command, .option])
                Button("Show History…") { model.showHistory = true }
                    .keyboardShortcut("h", modifiers: [.command, .shift])
                    .disabled(model.entryHistory.count < 2)
                Button(model.selectedEntryPath.map(model.isFavorite) == true ? "Remove from Favorites" : "Add to Favorites") {
                    if let path = model.selectedEntryPath { model.toggleFavorite(path) }
                }
                .keyboardShortcut("d")
                .disabled(model.selectedEntryPath == nil)
                Button("Clear Clipboard") { model.clearClipboard() }
                    .disabled(model.clipboardNotice == nil)
                Divider()
                if model.isLocked {
                    Button("Unlock…") { Task { await model.unlock() } }
                        .keyboardShortcut("l")
                } else {
                    Button("Lock") { model.lock(.manual) }
                        .keyboardShortcut("l")
                        .disabled(!model.canLock)
                }
            }
        }

        // Listed in the Window menu.
        Window("Health Report", id: "health") {
            HealthReportView()
                .environment(model)
        }
        .defaultSize(width: 640, height: 560)

        MenuBarExtra("Pass for macOS", systemImage: "key.fill", isInserted: $showInMenuBar) {
            MenuBarContent()
                .environment(model)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var model: AppModel?

    func applicationDidFinishLaunching(_ notification: Notification) {
        UserDefaults.standard.register(defaults: SettingsKey.defaults.merging(GeneratorSettings.defaults) { a, _ in a })
        // Also needed when the binary runs outside an .app bundle (swift run).
        NSApp.setActivationPolicy(UserDefaults.standard.bool(forKey: SettingsKey.showInDock) ? .regular : .accessory)
        ScreenCaptureProtection.start()
        NSApp.activate()
    }

    /// With the menu bar item on, closing the window keeps Pass for macOS running there.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !UserDefaults.standard.bool(forKey: SettingsKey.showInMenuBar)
    }

    /// Clicking the Dock icon with no windows open reopens the main window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { model?.showMainWindow() }
        return true
    }
}
