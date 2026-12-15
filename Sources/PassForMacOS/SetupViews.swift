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
