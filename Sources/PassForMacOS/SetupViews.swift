import LocalAuthentication
import AppKit
import PassCore
import SwiftUI

/// The setup check: what Pass for macOS found and how to fix what is missing.
struct DiagnosticsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Setup Check").font(.title2.bold())
            List(model.diagnostics) { check in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    StatusIcon(status: check.status)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(check.title).font(.headline)
                        Text(check.detail)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                        if check.id == "store", check.status != .ok {
                            Button("Create or Clone a Store…") {
                                dismiss()
                                // One sheet at a time: open the setup once this one has gone.
                                Task {
                                    try? await Task.sleep(for: .milliseconds(400))
                                    model.showStoreSetup = true
                                }
                            }
                        }
                        if let fix = check.fixCommand {
                            HStack {
                                Text(fix)
                                    .font(.callout.monospaced())
                                    .textSelection(.enabled)
                                    .padding(6)
                                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                                Button("Copy") {
                                    // Not a secret, so no clipboard auto-clear.
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(fix, forType: .string)
                                }
                            }
                        }
                    }
                }
                .padding(.vertical, 4)
            }
            HStack {
                Button("Check Again") { Task { await model.runDiagnostics() } }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 620, height: 480)
    }
}

struct StatusIcon: View {
    let status: DiagnosticCheck.Status
    var body: some View {
        switch status {
        case .ok: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .warning: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        case .error: Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
        }
    }
}

struct SettingsView: View {
    /// Remembers the last tab between openings.
    @AppStorage("settingsTab") private var tab = "general"

    var body: some View {
        TabView(selection: $tab) {
            GeneralSettingsView()
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag("general")
            SecuritySettingsView()
                .tabItem { Label("Security", systemImage: "lock") }
                .tag("security")
        }
        .frame(width: 540)
    }
}

struct SecuritySettingsView: View {
    @AppStorage(SettingsKey.clipboardClearSeconds) private var clipboardClearSeconds = 45
    @AppStorage(SettingsKey.clearClipboardOnLock) private var clearClipboardOnLock = true
    @AppStorage(SettingsKey.revealHideSeconds) private var revealHideSeconds = 30
    @AppStorage(SettingsKey.hideNotes) private var hideNotes = false
    @AppStorage(SettingsKey.lockOnScreenLock) private var lockOnScreenLock = true
    @AppStorage(SettingsKey.idleLockMinutes) private var idleLockMinutes = 5
    @AppStorage(SettingsKey.clearAgentOnLock) private var clearAgentOnLock = false
    @AppStorage(SettingsKey.rememberRecents) private var rememberRecents = true
    @AppStorage(SettingsKey.skipContentSearchConfirmation) private var skipContentSearchConfirmation = false
    @AppStorage(SettingsKey.requireAuthentication) private var requireAuthentication = AuthenticationRequirement.off.rawValue
    @AppStorage(SettingsKey.unlockWithTouchID) private var unlockWithTouchID = true
    @AppStorage(SettingsKey.hideFromScreenCapture) private var hideFromScreenCapture = true
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            Section {
                Picker("Clear clipboard after", selection: $clipboardClearSeconds) {
                    ForEach([10, 20, 45, 90], id: \.self) { Text("\($0) seconds").tag($0) }
                    Text("Never").tag(0)
                }
                Toggle("Clear clipboard when Pass for macOS locks", isOn: $clearClipboardOnLock)
            } header: {
                Text("Clipboard")
            } footer: {
                Text("Copies are marked so clipboard managers skip them, and they stay off Universal Clipboard. Pass for macOS only clears the clipboard if it still holds what Pass for macOS copied.")
            }
            Section {
                Toggle("Unlock with \(Self.biometryName)", isOn: guarded($unlockWithTouchID, weakerIf: { !$0 }))
                Picker("Also ask for \(Self.biometryName)", selection: guarded($requireAuthentication, weakerIf: {
                    Self.strength($0) < Self.strength(requireAuthentication)
                })) {
                    ForEach(AuthenticationRequirement.allCases) { Text($0.title).tag($0.rawValue) }
                }
            } header: {
                Text(Self.biometryName)
            } footer: {
                Text("When unlocking needs \(Self.biometryName), Pass for macOS starts locked and locks again on ⌘L, screen lock, sleep and inactivity, and decrypts nothing until you unlock. “Also ask” covers revealing, Large Type, QR codes, history and previews, and optionally copying. After you authenticate, it doesn’t ask again for 5 minutes or until it locks. Your GnuPG passphrase is still asked for separately. While locked, turning these down needs \(Self.biometryName) too.")
            }
            Section("Revealing") {
                Picker("Hide revealed secrets after", selection: $revealHideSeconds) {
                    ForEach([10, 30, 60], id: \.self) { Text("\($0) seconds").tag($0) }
                    Text("Never").tag(0)
                }
                Toggle("Hide notes until revealed", isOn: $hideNotes)
                Toggle("Hide windows in screenshots and screen sharing",
                       isOn: guarded($hideFromScreenCapture, weakerIf: { !$0 }))
                    .help("Windows of Pass for macOS appear blank or are left out when the screen is captured or shared, by apps that respect it. A safeguard, not a guarantee.")
                Toggle("Ask before searching inside entries", isOn: Binding(
                    get: { !skipContentSearchConfirmation }, set: { skipContentSearchConfirmation = !$0 }))
            }
            Section {
                Toggle("Remember recently used entries", isOn: $rememberRecents)
                    .onChange(of: rememberRecents) { if !rememberRecents { model.clearRecents() } }
                Button("Clear Recent Entries") { model.clearRecents() }
            } header: {
                Text("History")
            } footer: {
                Text("Recent entries and favorites are stored as entry names in the app's preferences. Their contents are never stored.")
            }
            Section {
                Toggle("Lock when the screen locks or the Mac sleeps", isOn: $lockOnScreenLock)
                Picker("Lock after inactivity", selection: $idleLockMinutes) {
                    ForEach([1, 5, 15, 60], id: \.self) { Text("\($0) minute\($0 == 1 ? "" : "s")").tag($0) }
                    Text("Never").tag(0)
                }
                Toggle("Also forget GnuPG's cached passphrases", isOn: $clearAgentOnLock)
            } header: {
                Text("Locking")
            } footer: {
                Text("Locking clears decrypted contents from the window. Forgetting passphrases runs gpgconf --reload gpg-agent, which affects every app that uses GnuPG, including pass in Terminal.")
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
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

struct GeneralSettingsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage(SettingsKey.showInMenuBar) private var showInMenuBar = true
    @AppStorage(SettingsKey.showInDock) private var showInDock = true
    @AppStorage(SettingsKey.quickAccessHotKey) private var hotKey = HotKeyPreset.shiftCommandSpace.rawValue
    @State private var opensAtLogin = AppBehavior.opensAtLogin
    @State private var loginError: String?
    @AppStorage(SettingsKey.storePath) private var storePath = ""
    @AppStorage(SettingsKey.toolDirectory) private var toolDirectory = ""
    @AppStorage(SettingsKey.backend) private var backend = DecryptBackend.pass.rawValue
    @AppStorage(SettingsKey.autoTypeSequence) private var autoTypeSequence = AutoType.defaultSequence
    @AppStorage(SettingsKey.siteIcons) private var siteIcons = false
    @AppStorage(SettingsKey.syncOnLaunch) private var syncOnLaunch = false
    @AppStorage(SettingsKey.pushAfterChanges) private var pushAfterChanges = false
    @State private var autoTypeAllowed = AutoTyper.isAllowed

    var body: some View {
        Form {
            Section {
                Toggle("Show in menu bar", isOn: $showInMenuBar)
                    .onChange(of: showInMenuBar) { if !showInMenuBar { showInDock = true } }
                Toggle("Show in Dock", isOn: $showInDock)
                    .onChange(of: showInDock) {
                        if !showInDock { showInMenuBar = true }
                        model.applyAppBehavior()
                    }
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
                Picker("Quick Access shortcut", selection: $hotKey) {
                    ForEach(HotKeyPreset.allCases) { Text($0.title).tag($0.rawValue) }
                }
                .onChange(of: hotKey) { model.applyAppBehavior() }
                if !model.hotKeyRegistered {
                    Text("That shortcut is already used by another app. Choose a different one.")
                        .font(.caption).foregroundStyle(.red)
                }
            } header: {
                Text("App")
            } footer: {
                Text("Quick Access opens a search panel over any app: ↩ copies the password, ⌥↩ the username. At least one of the menu bar and the Dock stays on.")
            }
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
                TextField("Default sequence", text: $autoTypeSequence, prompt: Text(AutoType.defaultSequence))
                    .font(.body.monospaced())
            } header: {
                Text("Auto-Type")
            } footer: {
                Text("⇧⌘V (or ⇧↩ in Quick Access) types into the app you used last, and stops if you switch apps. Placeholders: {USERNAME} {PASSWORD} {TOTP} {URL} {S:field} {TAB} {ENTER} {DELAY 500}. An entry can set its own with an autotype: field.")
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                autoTypeAllowed = AutoTyper.isAllowed
            }
            Section {
                Toggle("Show site icons", isOn: $siteIcons)
                    .onChange(of: siteIcons) { if !siteIcons { model.clearSiteIcons() } }
            } header: {
                Text("Site Icons")
            } footer: {
                Text("Downloads each site's own icon over https, without cookies, for entries named after a site (like github.com) or with a url: field you have opened. The sites, and your network, can see the request. Icons are cached in ~/Library/Caches, never in the store; turning this off deletes them.")
            }
            Section {
                Toggle("Sync when Pass for macOS opens", isOn: $syncOnLaunch)
                Toggle("Push after each change", isOn: $pushAfterChanges)
            } header: {
                Text("Git")
            } footer: {
                Text("Each pulls, then pushes your commits, in the background: at launch, or a moment after you save, rename, move, duplicate, delete or restore an entry here. It only fast-forwards: if both sides changed, it stops and says so under the tree. Git only moves encrypted files, so nothing is decrypted.")
            }
            Section("Password Store") {
                HStack {
                    TextField("Location", text: $storePath,
                              prompt: Text(PassConfiguration.defaultStoreURL().path))
                        .onSubmit { model.applySettings() }
                    Button("Choose…", action: chooseStore)
                }
                Text("Leave empty to use $PASSWORD_STORE_DIR or ~/.password-store.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Create or Clone a Store…") {
                    model.showMainWindow()
                    model.showStoreSetup = true
                }
            }
            Section("Tools") {
                Picker("Decrypt using", selection: $backend) {
                    ForEach(DecryptBackend.allCases) { Text($0.title).tag($0.rawValue) }
                }
                .onChange(of: backend) { model.applySettings() }
                TextField("Extra tool folder", text: $toolDirectory, prompt: Text("/opt/homebrew/bin"))
                    .onSubmit { model.applySettings() }
                LabeledContent("gpg", value: model.configuration.tools.gpg?.path ?? "not found")
                LabeledContent("pass", value: model.configuration.tools.pass?.path ?? "not found")
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func chooseStore() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.showsHiddenFiles = true // ~/.password-store is hidden
        panel.directoryURL = model.configuration.storeURL
        if panel.runModal() == .OK, let url = panel.url {
            storePath = url.path
            model.applySettings()
        }
    }
}
