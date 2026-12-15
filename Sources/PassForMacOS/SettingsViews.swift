import AppKit
import LocalAuthentication
import PassCore
import SwiftUI

/// Settings, one short tab per subject, so each fits without scrolling.
struct SettingsView: View {
    enum Tab: String {
        case general, stores, security, privacy, autoType, advanced
    }

    /// Remembers the last tab between openings.
    @AppStorage("settingsTab") private var tab = Tab.general.rawValue

    var body: some View {
        TabView(selection: $tab) {
            GeneralSettingsView()
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag(Tab.general.rawValue)
            StoresSettingsView()
                .tabItem { Label("Stores", systemImage: "externaldrive") }
                .tag(Tab.stores.rawValue)
            SecuritySettingsView()
                .tabItem { Label("Security", systemImage: "lock") }
                .tag(Tab.security.rawValue)
            PrivacySettingsView()
                .tabItem { Label("Privacy", systemImage: "hand.raised") }
                .tag(Tab.privacy.rawValue)
            AutoTypeSettingsView()
                .tabItem { Label("Auto-Type", systemImage: "keyboard") }
                .tag(Tab.autoType.rawValue)
            AdvancedSettingsView()
                .tabItem { Label("Advanced", systemImage: "wrench.and.screwdriver") }
                .tag(Tab.advanced.rawValue)
        }
        .frame(width: 560)
    }
}

/// A settings tab: a grouped form as tall as its contents, so the window fits each tab.
private struct SettingsForm<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        Form { content }
            .formStyle(.grouped)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A section footer: left-aligned, so several lines read like a paragraph.
struct SettingsFooter: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 10) // in line with the section headers
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - General

struct GeneralSettingsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage(SettingsKey.showInMenuBar) private var showInMenuBar = true
    @AppStorage(SettingsKey.showInDock) private var showInDock = true
    @AppStorage(SettingsKey.quickAccessHotKey) private var hotKey = HotKeyPreset.shiftCommandSpace.rawValue
    @State private var opensAtLogin = AppBehavior.opensAtLogin
    @State private var loginError: String?

    var body: some View {
        SettingsForm {
            Section {
                Toggle("Open at login", isOn: Binding(
                    get: { opensAtLogin },
                    set: { enabled in
                        do {
                            try AppBehavior.setOpensAtLogin(enabled)
                            loginError = nil
                        } catch {
                            loginError = error.localizedDescription
                        }
                        opensAtLogin = AppBehavior.opensAtLogin
                    }))
                if let loginError {
                    Text(loginError).font(.caption).foregroundStyle(.red)
                }
                Toggle("Show in menu bar", isOn: $showInMenuBar)
                    .onChange(of: showInMenuBar) { if !showInMenuBar { showInDock = true } }
                Toggle("Show in Dock", isOn: $showInDock)
                    .onChange(of: showInDock) {
                        if !showInDock { showInMenuBar = true }
                        model.applyAppBehavior()
                    }
            } header: {
                Text("App")
            } footer: {
                SettingsFooter("At least one of the menu bar and the Dock stays on.")
            }
            Section {
                Picker("Shortcut", selection: $hotKey) {
                    ForEach(HotKeyPreset.allCases) { Text($0.title).tag($0.rawValue) }
                }
                .onChange(of: hotKey) { model.applyAppBehavior() }
                if !model.hotKeyRegistered {
                    Label("Another app already uses this shortcut. Choose a different one.", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.red)
                }
            } header: {
                Text("Quick Access")
            } footer: {
                SettingsFooter("Opens a search panel over any app. ↩ copies the password, ⌥↩ the username, ⇧↩ types them in.")
            }
        }
    }
}

// MARK: - Stores

struct StoresSettingsView: View {
    @AppStorage(SettingsKey.syncOnLaunch) private var syncOnLaunch = false
    @AppStorage(SettingsKey.pushAfterChanges) private var pushAfterChanges = false

    var body: some View {
        SettingsForm {
            StoreListSettings()
            Section {
                Toggle("Sync when Pass for macOS opens", isOn: $syncOnLaunch)
                Toggle("Push after each change", isOn: $pushAfterChanges)
            } header: {
                Text("Git Sync")
            } footer: {
                SettingsFooter("Pulls, then pushes, in the background: at launch, or a moment after each change made here. It only fast-forwards; if both sides changed, it stops and says so under the tree. Only encrypted files move.")
            }
        }
    }
}

// MARK: - Security

struct SecuritySettingsView: View {
    @AppStorage(SettingsKey.lockOnScreenLock) private var lockOnScreenLock = true
    @AppStorage(SettingsKey.idleLockMinutes) private var idleLockMinutes = 5
    @AppStorage(SettingsKey.clearAgentOnLock) private var clearAgentOnLock = false
    @AppStorage(SettingsKey.requireAuthentication) private var requireAuthentication = AuthenticationRequirement.off.rawValue
    @AppStorage(SettingsKey.unlockWithTouchID) private var unlockWithTouchID = true
    @AppStorage(SettingsKey.hideFromScreenCapture) private var hideFromScreenCapture = true
    @Environment(AppModel.self) private var model

    var body: some View {
        SettingsForm {
            Section {
                Toggle("Unlock with \(Self.biometryName)", isOn: guarded($unlockWithTouchID, weakerIf: { !$0 }))
                Picker("Also ask before", selection: guarded($requireAuthentication, weakerIf: {
                    Self.strength($0) < Self.strength(requireAuthentication)
                })) {
                    ForEach(AuthenticationRequirement.allCases) { Text($0.title).tag($0.rawValue) }
                }
            } header: {
                Text("Unlocking")
            } footer: {
                SettingsFooter("Pass for macOS starts locked and decrypts nothing until you unlock. “Also ask” covers revealing, Large Type, QR codes, history and previews, and optionally copying; it then waits 5 minutes before asking again. Your GnuPG passphrase is asked for separately. While locked, turning these down needs \(Self.biometryName) too.")
            }
            Section {
                Toggle("Lock when the screen locks or the Mac sleeps", isOn: $lockOnScreenLock)
                Picker("Lock after inactivity", selection: $idleLockMinutes) {
                    ForEach([1, 5, 15, 60], id: \.self) { Text("\($0) minute\($0 == 1 ? "" : "s")").tag($0) }
                    Text("Never").tag(0)
                }
                Toggle("Also forget GnuPG’s cached passphrases", isOn: $clearAgentOnLock)
            } header: {
                Text("Locking")
            } footer: {
                SettingsFooter("Locking (⌘L) clears everything decrypted from the window. Forgetting passphrases affects every app that uses GnuPG, including pass in Terminal.")
            }
            Section {
                Toggle("Hide windows in screenshots and screen sharing",
                       isOn: guarded($hideFromScreenCapture, weakerIf: { !$0 }))
            } header: {
                Text("Screen Capture")
            } footer: {
                SettingsFooter("Windows appear blank or are left out when apps that respect this capture or share the screen. A safeguard, not a guarantee.")
            }
        }
    }
}

extension SecuritySettingsView {
    /// A binding that applies weaker values only after `allowWeakeningSecurity` (Touch ID when
    /// locked), so Settings is not a way around the lock.
    func guarded<Value: Sendable>(_ binding: Binding<Value>, weakerIf isWeaker: @escaping (Value) -> Bool) -> Binding<Value> {
        Binding(get: { binding.wrappedValue }, set: { newValue in
            guard isWeaker(newValue) else { binding.wrappedValue = newValue; return }
            Task { @MainActor in
                if await model.allowWeakeningSecurity() { binding.wrappedValue = newValue }
            }
        })
    }

    static func strength(_ raw: String) -> Int {
        switch AuthenticationRequirement(rawValue: raw) ?? .off {
        case .off: 0
        case .reveal: 1
        case .revealAndCopy: 2
        }
    }

    /// "Touch ID" on Macs that have it, otherwise the login password.
    static var biometryName: String {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        return context.biometryType == .touchID ? "Touch ID" : "Your Login Password"
    }
}

// MARK: - Privacy

struct PrivacySettingsView: View {
    @AppStorage(SettingsKey.clipboardClearSeconds) private var clipboardClearSeconds = 45
    @AppStorage(SettingsKey.clearClipboardOnLock) private var clearClipboardOnLock = true
    @AppStorage(SettingsKey.revealHideSeconds) private var revealHideSeconds = 30
    @AppStorage(SettingsKey.hideNotes) private var hideNotes = false
    @AppStorage(SettingsKey.rememberRecents) private var rememberRecents = true
    @AppStorage(SettingsKey.skipContentSearchConfirmation) private var skipContentSearchConfirmation = false
    @AppStorage(SettingsKey.siteIcons) private var siteIcons = false
    @Environment(AppModel.self) private var model

    var body: some View {
        SettingsForm {
            Section {
                Picker("Clear clipboard after", selection: $clipboardClearSeconds) {
                    ForEach([10, 20, 45, 90], id: \.self) { Text("\($0) seconds").tag($0) }
                    Text("Never").tag(0)
                }
                Toggle("Clear clipboard when Pass for macOS locks", isOn: $clearClipboardOnLock)
            } header: {
                Text("Clipboard")
            } footer: {
                SettingsFooter("Copies are hidden from clipboard managers and kept off Universal Clipboard. Only a copy made here is ever cleared.")
            }
            Section("Showing Secrets") {
                Picker("Hide revealed secrets after", selection: $revealHideSeconds) {
                    ForEach([10, 30, 60], id: \.self) { Text("\($0) seconds").tag($0) }
                    Text("Never").tag(0)
                }
                Toggle("Hide notes until revealed", isOn: $hideNotes)
                Toggle("Ask before searching inside entries", isOn: Binding(
                    get: { !skipContentSearchConfirmation }, set: { skipContentSearchConfirmation = !$0 }))
            }
            Section {
                Toggle("Remember recently used entries", isOn: $rememberRecents)
                    .onChange(of: rememberRecents) { if !rememberRecents { model.clearRecents() } }
                LabeledContent {
                    Button("Clear") { model.clearRecents() }
                        .disabled(model.recents.isEmpty)
                } label: {
                    Text(model.recents.isEmpty ? "No recent entries" : "\(model.recents.count) recent entr\(model.recents.count == 1 ? "y" : "ies")")
                }
            } header: {
                Text("Recents")
            } footer: {
                SettingsFooter("Recents and favorites are kept as entry names only, never contents.")
            }
            Section {
                Toggle("Show site icons", isOn: $siteIcons)
                    .onChange(of: siteIcons) { if !siteIcons { model.clearSiteIcons() } }
                Text("Downloads each site’s own icon over https, without cookies, for entries named after a site or with a url: you’ve opened. The site can see the request. Turning this off deletes the cached icons.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                BreachCheckControls()
            } header: {
                Text("Network")
            } footer: {
                SettingsFooter("Nothing else leaves this Mac, apart from git sync and the key lookups you start.")
            }
        }
    }
}

// MARK: - Auto-Type

struct AutoTypeSettingsView: View {
    @AppStorage(SettingsKey.autoTypeSequence) private var autoTypeSequence = AutoType.defaultSequence
    @State private var autoTypeAllowed = AutoTyper.isAllowed

    var body: some View {
        SettingsForm {
            Section {
                LabeledContent("Accessibility access") {
                    if autoTypeAllowed {
                        Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    } else {
                        Button("Allow in System Settings…") {
                            AutoTyper.requestPermission()
                            AutoTyper.openAccessibilitySettings()
                        }
                    }
                }
            } footer: {
                SettingsFooter("⇧⌘V (or ⇧↩ in Quick Access) types into the app you used last, and stops if you switch apps. It never types into password prompts or this app.")
            }
            Section {
                LabeledContent("Default sequence") {
                    TextField("", text: $autoTypeSequence, prompt: Text(AutoType.defaultSequence))
                        .labelsHidden()
                        .font(.body.monospaced())
                        .multilineTextAlignment(.trailing)
                }
                HStack {
                    Text("Placeholders").foregroundStyle(.secondary)
                    Spacer()
                    Text("{USERNAME} {PASSWORD} {TOTP} {URL} {S:field} {TAB} {ENTER} {DELAY 500}")
                        .font(.caption.monospaced()).foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                        .textSelection(.enabled)
                }
                if autoTypeSequence != AutoType.defaultSequence && !autoTypeSequence.isEmpty {
                    Button("Restore Default") { autoTypeSequence = AutoType.defaultSequence }
                }
            } header: {
                Text("Sequence")
            } footer: {
                SettingsFooter("An entry can set its own with an autotype: line.")
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            autoTypeAllowed = AutoTyper.isAllowed
        }
    }
}

// MARK: - Advanced

struct AdvancedSettingsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage(SettingsKey.toolDirectory) private var toolDirectory = ""
    @AppStorage(SettingsKey.backend) private var backend = DecryptBackend.pass.rawValue

    var body: some View {
        SettingsForm {
            Section {
                Picker("Decrypt using", selection: $backend) {
                    ForEach(DecryptBackend.allCases) { Text($0.title).tag($0.rawValue) }
                }
                .onChange(of: backend) { model.applySettings() }
            } header: {
                Text("Decryption")
            } footer: {
                SettingsFooter("pass show is how pass itself decrypts, with its own settings. gpg directly skips pass, which is a little faster. Either way gpg-agent asks for the passphrase.")
            }
            Section {
                toolRow("gpg", model.configuration.tools.gpg)
                toolRow("pass", model.configuration.tools.pass)
                toolRow("git", model.configuration.tools.git, optional: "needed for history and sync")
                LabeledContent("Extra folder") {
                    HStack {
                        TextField("", text: $toolDirectory, prompt: Text("/opt/homebrew/bin"))
                            .labelsHidden()
                            .onSubmit { model.applySettings() }
                        Button("Choose…", action: chooseToolFolder)
                    }
                }
            } header: {
                HStack {
                    Text("Tools")
                    Spacer()
                    Button("Check Setup…") {
                        model.showMainWindow()
                        model.showDiagnostics = true
                    }
                    .controlSize(.small)
                }
            } footer: {
                SettingsFooter("The extra folder is searched first, then Homebrew’s, MacPorts’ and the system’s.")
            }
        }
    }

    private func toolRow(_ name: String, _ url: URL?, optional: String? = nil) -> some View {
        LabeledContent(name) {
            if let url {
                Text((url.path as NSString).abbreviatingWithTildeInPath)
                    .foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
                    .textSelection(.enabled)
                    .help(url.path)
            } else if let optional {
                Label("Not found, \(optional)", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            } else {
                Label("Not found", systemImage: "xmark.circle.fill").foregroundStyle(.red)
            }
        }
    }

    private func chooseToolFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = "Choose the folder holding gpg and pass."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        toolDirectory = url.path
        model.applySettings()
    }
}
