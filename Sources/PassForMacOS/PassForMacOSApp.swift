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
        }
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check Setup…") { model.showDiagnostics = true }
            }
            CommandGroup(after: .windowArrangement) {
                Button("Quick Access") { model.showQuickAccess() }
            }
            CommandGroup(before: .sidebar) {
                Toggle("Show Raw Contents", isOn: $model.showRawContents)
                    .keyboardShortcut("u", modifiers: [.command, .option])
                Divider()
            }
            CommandGroup(after: .toolbar) {
                Button("Reload Store") { Task { await model.reloadStore() } }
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
                Button("Lock") { model.lock(.manual) }
                    .keyboardShortcut("l")
                    .disabled(!model.hasDecryptedContent)
            }
        }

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
        UserDefaults.standard.register(defaults: SettingsKey.defaults)
        // Also needed when the binary runs outside an .app bundle (swift run).
        NSApp.setActivationPolicy(UserDefaults.standard.bool(forKey: SettingsKey.showInDock) ? .regular : .accessory)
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
