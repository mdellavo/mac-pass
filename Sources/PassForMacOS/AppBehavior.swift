import AppKit
import ServiceManagement

/// Dock icon and login item.
@MainActor
enum AppBehavior {
    /// Shows or hides the Dock icon (and the app in ⌘-Tab).
    static func applyDockVisibility() {
        let showInDock = UserDefaults.standard.bool(forKey: SettingsKey.showInDock)
        let policy: NSApplication.ActivationPolicy = showInDock ? .regular : .accessory
        guard NSApp.activationPolicy() != policy else { return }
        NSApp.setActivationPolicy(policy)
        // Switching to .accessory can hide the windows; bring them back.
        if !showInDock { NSApp.activate() }
    }

    static var opensAtLogin: Bool {
        SMAppService.mainApp.status == .enabled
    }

    /// Registers or unregisters Pass for macOS as a login item. macOS may ask the user to approve
    /// it in System Settings → General → Login Items.
    static func setOpensAtLogin(_ enabled: Bool) throws {
        if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
    }
}
