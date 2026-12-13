import AppKit
import SwiftUI

@main
struct MacPassApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel()

    var body: some Scene {
        Window("MacPass", id: "main") {
            ContentView()
                .environment(model)
                .frame(minWidth: 720, minHeight: 440)
                .task { await model.bootstrap() }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
                    model.concealAll()
                }
        }
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check Setup…") { model.showDiagnostics = true }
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
                Divider()
                Button(model.isRevealed(RevealKey.password) ? "Hide Password" : "Reveal Password") {
                    model.toggleReveal(RevealKey.password)
                }
                .keyboardShortcut("p", modifiers: [.command, .shift])
                .disabled(model.currentEntry == nil)
                Button("Clear Clipboard") { model.clearClipboard() }
                    .disabled(model.clipboardNotice == nil)
                Divider()
                Button("Lock") { model.lock(.manual) }
                    .keyboardShortcut("l")
                    .disabled(!model.hasDecryptedContent)
            }
        }

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Needed when the binary runs outside an .app bundle (swift run).
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
    }

    // Menu bar mode (M4) will change this.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
