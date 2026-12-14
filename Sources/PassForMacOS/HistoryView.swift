import PassCore
import SwiftUI

/// Earlier versions of the open entry from git. A version is decrypted only when selected,
/// shown masked like the raw view, and compared with the current version by field name.
struct HistorySheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var confirmRestore: EntryHistory.Version?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                List(model.entryHistory, selection: Binding(
                    get: { model.historyVersion?.version.id },
                    set: { id in
                        if let version = model.entryHistory.first(where: { $0.id == id }) {
                            model.selectHistoryVersion(version)
                        }
                    })) { version in
                    VersionRow(version: version, isLatest: version.id == model.entryHistory.first?.id)
                        .tag(version.id)
                }
                .frame(width: 280)
                Divider()
                detail
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            HStack {
                Text("Versions come from the store’s git history. Selecting one decrypts it in memory; Restore saves it again with pass.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if case .loaded(let version, let content) = model.historyVersion {
                    let same = isSameAsNow(content)
                    Button("Restore This Version…") { confirmRestore = version }
                        .disabled(!model.canRestoreHistoryVersion || same)
                        .help(same ? "The entry has the same contents now"
                              : model.entryChangedOnDisk ? "The entry changed on disk: close this and reload it first"
                              : "Replace the entry with this version. The current version stays in history.")
                }
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .frame(width: 820, height: 520)
        .confirmationDialog(confirmTitle, isPresented: Binding(
            get: { confirmRestore != nil }, set: { if !$0 { confirmRestore = nil } }),
            presenting: confirmRestore) { version in
            Button("Restore") { model.restoreHistoryVersion(version) }
            Button("Cancel", role: .cancel) {}
        } message: { version in
            Text("The entry becomes what it was on \(version.date.formatted(date: .long, time: .shortened)). pass saves and commits it, encrypted for the folder’s current keys. The current version stays in the history, so you can restore it again.")
        }
    }

    private var confirmTitle: String {
        "Restore “\(model.entryMetadata.map { ($0.path as NSString).lastPathComponent } ?? "entry")” to This Version?"
    }

    /// Whether the selected version holds what the entry holds now.
    private func isSameAsNow(_ content: DecryptedContent) -> Bool {
        if case .loaded(_, let current) = model.detail { return current == content }
        return false
    }

    @ViewBuilder private var detail: some View {
        switch model.historyVersion {
        case nil:
            ContentUnavailableView("Select a Version", systemImage: "clock.arrow.circlepath",
                                   description: Text("Pick a commit to decrypt the entry as it was then."))
        case .loading(let version):
            VStack(spacing: 10) {
                ProgressView()
                Text("Decrypting the version from \(version.date, format: .dateTime)…")
                Text("Enter your passphrase if GnuPG asks for it.").font(.callout).foregroundStyle(.secondary)
            }
        case .failed(_, let error):
            ContentUnavailableView {
                Label("Couldn’t Decrypt", systemImage: "lock.trianglebadge.exclamationmark")
            } description: {
                Text(error.localizedDescription)
                if let suggestion = error.recoverySuggestion { Text(suggestion) }
            }
        case .loaded(let version, .binary(let binary)):
            ContentUnavailableView("Binary Content", systemImage: "doc.zipper",
                                   description: Text("\(version.entryName) held \(binary.data.count.formatted(.byteCount(style: .file))) of non-text data then."))
        case .loaded(let version, .text(let entry)):
            HistoryVersionView(version: version, entry: entry)
        }
    }
}

private struct VersionRow: View {
    let version: EntryHistory.Version
    let isLatest: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(version.date, format: .dateTime.year().month().day().hour().minute())
                if isLatest {
                    Text("Latest").font(.caption2).padding(.horizontal, 5).padding(.vertical, 1)
                        .background(.tint.opacity(0.15), in: Capsule()).foregroundStyle(.tint)
                }
            }
            Text(version.subject).font(.caption).lineLimit(2)
            Text("\(version.author) · \(version.shortHash)")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}

private struct HistoryVersionView: View {
    @Environment(AppModel.self) private var model
    let version: EntryHistory.Version
    let entry: PassEntry

    var body: some View {
        let revealed = model.isRevealed(RevealKey.history)
        VStack(alignment: .leading, spacing: 0) {
            if let current = model.currentEntry {
                ChangeSummary(changes: EntryChanges.between(old: entry, new: current),
                              renamedFrom: version.entryName == model.entryMetadata?.path ? nil : version.entryName)
                    .padding(12)
                Divider()
            }
            HStack {
                Text(revealed ? "Showing everything" : "Passwords and secret fields hidden")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button { model.copy(entry.password, label: "Old password", sensitive: true) } label: {
                    Label("Copy Password", systemImage: "doc.on.doc")
                }
                Button { model.toggleReveal(RevealKey.history) } label: {
                    Label(revealed ? "Hide" : "Reveal All", systemImage: revealed ? "eye.slash" : "eye")
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(.bar)
            ScrollView {
                Text(revealed ? entry.raw : entry.maskedRaw)
                    .font(.body.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .padding(12)
            }
        }
    }
}

/// "Password changed · URL added", by name only.
private struct ChangeSummary: View {
    let changes: EntryChanges
    let renamedFrom: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Compared with the current version").font(.caption).foregroundStyle(.secondary)
            if let renamedFrom { line("Was named \(renamedFrom)", "arrow.right.doc.on.clipboard", .secondary) }
            if changes.isEmpty {
                line("Same contents as now", "equal.circle", .secondary)
            }
            if changes.passwordChanged { line("Password was different", "key", .orange) }
            if !changes.changed.isEmpty { line("Changed since: \(changes.changed.joined(separator: ", "))", "pencil", .secondary) }
            if !changes.added.isEmpty { line("Added since: \(changes.added.joined(separator: ", "))", "plus.circle", .green) }
            if !changes.removed.isEmpty { line("Removed since: \(changes.removed.joined(separator: ", "))", "minus.circle", .red) }
            if changes.notesChanged { line("Notes were different", "note.text", .secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func line(_ text: String, _ icon: String, _ color: Color) -> some View {
        Label { Text(text) } icon: { Image(systemName: icon).foregroundStyle(color) }
            .font(.callout)
    }
}
