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
                                Divider()
                                Button("Delete Permanently…", role: .destructive) { model.scrubRequest = entry }
                                    .disabled(!model.canSync)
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
            Section {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Delete permanently")
                        Text("Erases it from the store’s git history, so it can’t be restored.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Delete Permanently…", role: .destructive) { model.scrubRequest = entry }
                        .disabled(!model.canSync)
                }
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

/// Says exactly what permanently deleting will do, and asks for the entry's name before doing it.
struct ScrubSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let entry: DeletedEntry
    @State private var plan: ScrubPlan?
    @State private var problem: String?
    @State private var confirmation = ""
    @State private var working = false
    @State private var notPushed: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Permanently Delete “\(entry.name)”?", systemImage: "exclamationmark.triangle.fill")
                .font(.headline)
                .symbolRenderingMode(.multicolor)
            if let notPushed {
                Text("“\(entry.name)” was erased from this Mac’s copy of the history, but the force push didn’t go through.")
                Label(notPushed, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Use Git ▸ Force Push Rewritten History when you can. Until then the remote still has the entry; don’t pull or merge from it in Terminal, or the old history comes back.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) }
            } else if let problem {
                Label(problem, systemImage: "xmark.octagon").foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                HStack { Spacer(); Button("Close") { dismiss() }.keyboardShortcut(.cancelAction) }
            } else if let plan {
                details(plan)
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Checking the store’s history…").foregroundStyle(.secondary)
                }
                HStack { Spacer(); Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction) }
            }
        }
        .padding(20)
        .frame(width: 500)
        .task {
            do { plan = try await model.planScrub(entry) } catch {
                problem = [error.localizedDescription, (error as? LocalizedError)?.recoverySuggestion]
                    .compactMap { $0 }.joined(separator: " ")
            }
        }
    }

    @ViewBuilder private func details(_ plan: ScrubPlan) -> some View {
        Text("This erases the entry from the store’s git history. It can’t be undone: Recently Deleted won’t be able to restore it.")
            .fixedSize(horizontal: false, vertical: true)
        VStack(alignment: .leading, spacing: 8) {
            let names = plan.paths.map { String($0.dropLast(4)) }.joined(separator: ", ")
            point("clock.arrow.circlepath",
                  "Removes \(names) from \(plan.commitsToRewrite) commit\(plan.commitsToRewrite == 1 ? "" : "s") on \(plan.branch), the only branch that changes. Commits that only changed this entry are dropped, and later commits get new IDs.")
            if !plan.skippedInUse.isEmpty {
                point("checkmark.shield",
                      "Leaves the history of \(plan.skippedInUse.map { String($0.dropLast(4)) }.joined(separator: ", ")) alone: a current entry uses that name.")
            }
            if let push = plan.forcePush {
                point("arrow.up.circle",
                      "Then force pushes to \(push.upstreamName), but only if nobody has pushed there since. Other clones of the store keep the old history until they clone again or reset to \(push.upstreamName).")
            } else if let upstream = plan.upstream {
                point("arrow.up.circle", "\(upstream) doesn’t have this entry, so nothing is pushed.")
            } else {
                point("arrow.up.circle", "The store has no remote, so nothing is pushed.")
            }
            point("externaldrive",
                  "Copies elsewhere aren’t affected: backups such as Time Machine, other clones, and data the git host keeps (GitHub can keep old commits cached).")
        }
        .font(.callout)
        TextField("Type “\(entry.name)” to confirm", text: $confirmation)
            .textFieldStyle(.roundedBorder)
        HStack {
            if working {
                ProgressView().controlSize(.small)
                Text(model.storeActivity ?? "").font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Cancel", role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
                .disabled(working)
            Button("Delete Permanently", role: .destructive) { run(plan) }
                .disabled(confirmation != entry.name || working || !model.canSync)
        }
    }

    private func point(_ symbol: String, _ text: String) -> some View {
        Label { Text(text).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: symbol) }
    }

    private func run(_ plan: ScrubPlan) {
        working = true
        Task {
            defer { working = false }
            do {
                switch try await model.permanentlyDelete(entry, plan: plan) {
                case .done: dismiss()
                case .notPushed(_, let error):
                    notPushed = [error.localizedDescription, (error as? LocalizedError)?.recoverySuggestion]
                        .compactMap { $0 }.joined(separator: " ")
                }
            } catch is CancellationError {
            } catch {
                problem = [error.localizedDescription, (error as? LocalizedError)?.recoverySuggestion]
                    .compactMap { $0 }.joined(separator: " ")
            }
        }
    }
}
