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
