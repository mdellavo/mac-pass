import AppKit
import PassCore
import SwiftUI

/// The setup check: what MacPass found and how to fix what is missing.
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
    @Environment(AppModel.self) private var model
    @AppStorage(SettingsKey.storePath) private var storePath = ""
    @AppStorage(SettingsKey.toolDirectory) private var toolDirectory = ""
    @AppStorage(SettingsKey.backend) private var backend = DecryptBackend.pass.rawValue

    var body: some View {
        Form {
            Section("Password Store") {
                HStack {
                    TextField("Location", text: $storePath,
                              prompt: Text(PassConfiguration.defaultStoreURL().path))
                        .onSubmit { model.applySettings() }
                    Button("Choose…", action: chooseStore)
                }
                Text("Leave empty to use $PASSWORD_STORE_DIR or ~/.password-store.")
                    .font(.caption).foregroundStyle(.secondary)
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
        .frame(width: 520)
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
