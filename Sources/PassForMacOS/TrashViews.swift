import PassCore
import SwiftUI

/// "Recently Deleted" at the bottom of the tree: entries deleted in git history. Dropping an item
/// on it asks to delete it.
struct TrashRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let entries = model.deletedEntries
        Group {
            if entries.isEmpty {
                label
            } else {
                DisclosureGroup(isExpanded: Binding(
                    get: { model.expandedFolders.contains(DeletedEntry.trashID) },
                    set: { model.setExpanded(DeletedEntry.trashID, $0) })) {
                    ForEach(entries) { entry in
                        DeletedEntryRow(entry: entry)
                            .tag(entry.id)
                            .contextMenu {
                                Button("Restore") { model.restore(entry) }
                                    .disabled(!model.canEditStore)
                            }
                    }
                } label: {
                    label
                }
            }
        }
        .tag(DeletedEntry.trashID)
    }

    private var label: some View {
        Label {
            Text("Recently Deleted")
        } icon: {
            Image(systemName: model.deletedEntries.isEmpty ? "trash" : "trash.fill")
        }
        .badge(model.deletedEntries.count)
        .dropDestination(for: String.self) { ids, _ in
            guard ids.count == 1, let node = ids.first.flatMap({ model.nodeIndex[$0] }), model.canEditStore else { return false }
            model.deleteRequest = node
            return true
        }
        .help("Entries deleted from the store. Their last version is still in git history and can be restored.")
    }
}

struct DeletedEntryRow: View {
    let entry: DeletedEntry

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.name)
                Text([entry.folder.isEmpty ? nil : entry.folder,
                      entry.date.formatted(.relative(presentation: .named))].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: "key").foregroundStyle(.secondary)
        }
    }
}

/// Shown when the Trash row is selected.
struct TrashOverview: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ContentUnavailableView {
            Label("Recently Deleted", systemImage: "trash")
        } description: {
            Text(model.deletedEntries.isEmpty
                 ? "Nothing has been deleted. When you delete an entry, pass commits the deletion and it appears here."
                 : "\(model.deletedEntries.count) deleted entr\(model.deletedEntries.count == 1 ? "y" : "ies"). Their last versions are still in the store’s git history: select one to see it or restore it.")
        }
        .navigationTitle("Recently Deleted")
    }
}

/// A deleted entry: when and how it was deleted, its last version on request, and Restore.
struct DeletedEntryView: View {
    @Environment(AppModel.self) private var model
    let entry: DeletedEntry

    var body: some View {
        let target = model.restorePath(for: entry)
        Form {
            Section {
                LabeledContent("Path", value: entry.path)
                LabeledContent("Deleted") {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(entry.date, format: .dateTime.year().month().day().hour().minute())
                        Text("\(entry.author) · \(String(entry.deletedIn.prefix(7)))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                LabeledContent("Commit", value: entry.subject)
            }
            Section {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(target == entry.path ? "Restore to \(entry.path)" : "Restore as \(target)")
                        Text(target == entry.path
                             ? "pass encrypts it for the folder’s current keys and commits it."
                             : "Another entry has its old name now. pass encrypts it for the folder’s current keys and commits it.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Restore") { model.restore(entry) }
                        .buttonStyle(.borderedProminent)
                        .disabled(!model.canEditStore)
                }
            }
            Section("Last Version") {
                lastVersion
            }
        }
        .formStyle(.grouped)
        .navigationTitle(entry.name)
        .navigationSubtitle(entry.folder.isEmpty ? "Recently Deleted" : "Recently Deleted · \(entry.folder)")
    }

    @ViewBuilder private var lastVersion: some View {
        switch model.historyVersion {
        case .loading(let version) where version == entry.lastVersion:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Decrypting… Enter your passphrase if GnuPG asks for it.").foregroundStyle(.secondary)
            }
        case .failed(let version, let error) where version == entry.lastVersion:
            Label(error.localizedDescription, systemImage: "lock.trianglebadge.exclamationmark").foregroundStyle(.red)
        case .loaded(let version, .binary(let binary)) where version == entry.lastVersion:
            Text("Non-text data, \(binary.data.count.formatted(.byteCount(style: .file))). Restore it to preview it.")
                .foregroundStyle(.secondary)
        case .loaded(let version, .text(let old)) where version == entry.lastVersion:
            let revealed = model.isRevealed(RevealKey.history)
            HStack {
                Text(revealed ? "Showing everything" : "Passwords and secret fields hidden")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button { model.copy(old.password, label: "Deleted password", sensitive: true) } label: {
                    Label("Copy Password", systemImage: "doc.on.doc")
                }
                Button { model.toggleReveal(RevealKey.history) } label: {
                    Label(revealed ? "Hide" : "Reveal All", systemImage: revealed ? "eye.slash" : "eye")
                }
            }
            Text(revealed ? old.raw : old.maskedRaw)
                .font(.body.monospaced())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        default:
            HStack {
                Text("Decrypt the entry as it was when it was deleted.").foregroundStyle(.secondary)
                Spacer()
                Button("Show Last Version") { model.showLastVersion(of: entry) }
            }
        }
    }
}
