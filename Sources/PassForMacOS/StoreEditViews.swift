import PassCore
import SwiftUI

/// The sheet for an `EditRequest`.
struct EditSheet: View {
    let request: EditRequest

    var body: some View {
        switch request {
        case .rename(let node): RenameSheet(node: node)
        case .duplicate(let node): DuplicateSheet(node: node)
        case .move(let node): MoveSheet(node: node)
        case .newFolder(let parent): NewFolderSheet(parent: parent)
        case .commit: CommitSheet()
        }
    }
}

/// Shared frame for the edit sheets: title, content, an inline error, and the buttons.
private struct EditSheetFrame<Content: View>: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let message: String?
    let action: String
    let canSubmit: Bool
    let submit: () async throws -> Void
    @ViewBuilder let content: Content
    @State private var error: String?
    @State private var working = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.headline)
            if let message {
                Text(message).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            content
            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if working { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(action) { run() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSubmit || working)
            }
        }
        .padding(20)
        .frame(width: 420)
    }

    private func run() {
        working = true
        error = nil
        Task {
            defer { working = false }
            do {
                try await submit()
                dismiss()
            } catch {
                self.error = [error.localizedDescription, (error as? LocalizedError)?.recoverySuggestion]
                    .compactMap { $0 }.joined(separator: " ")
            }
        }
    }
}

struct RenameSheet: View {
    @Environment(AppModel.self) private var model
    let node: StoreNode
    @State private var name = ""

    var body: some View {
        EditSheetFrame(
            title: node.kind == .folder ? "Rename Folder" : "Rename Entry",
            message: node.kind == .folder
                ? "Renames “\(node.path)” and everything in it with pass mv."
                : "Renames “\(node.path)” with pass mv.",
            action: "Rename",
            canSubmit: !name.trimmingCharacters(in: .whitespaces).isEmpty && name != node.name,
            submit: { try await model.rename(node, to: name) }
        ) {
            TextField("Name", text: $name)
                .textFieldStyle(.roundedBorder)
                .onAppear { name = node.name }
        }
    }
}

struct DuplicateSheet: View {
    @Environment(AppModel.self) private var model
    let node: StoreNode
    @State private var name = ""

    var body: some View {
        EditSheetFrame(
            title: node.kind == .folder ? "Duplicate Folder" : "Duplicate Entry",
            message: (node.kind == .folder
                ? "Copies “\(node.path)” and everything in it with pass cp, in the same folder."
                : "Copies “\(node.path)” with pass cp, in the same folder. Change the copy afterwards to make it a new account.")
                + " pass commits the copy.",
            action: "Duplicate",
            canSubmit: !name.trimmingCharacters(in: .whitespaces).isEmpty && name != node.name,
            submit: { try await model.duplicate(node, as: name) }
        ) {
            TextField("Name", text: $name)
                .textFieldStyle(.roundedBorder)
                .onAppear { name = model.suggestedDuplicateName(for: node) }
        }
    }
}

struct NewFolderSheet: View {
    @Environment(AppModel.self) private var model
    let parent: String
    @State private var name = ""

    var body: some View {
        EditSheetFrame(
            title: "New Folder",
            message: "In \(parent.isEmpty ? "the top level of the store" : "“\(parent)”"). Git starts tracking it once it holds an entry.",
            action: "Create",
            canSubmit: !name.trimmingCharacters(in: .whitespaces).isEmpty,
            submit: { try await model.createFolder(named: name, in: parent) }
        ) {
            TextField("Name", text: $name)
                .textFieldStyle(.roundedBorder)
        }
    }
}

struct MoveSheet: View {
    @Environment(AppModel.self) private var model
    let node: StoreNode
    /// Destination folder path; `""` is the top level.
    @State private var destination: String?

    var body: some View {
        let folders = model.allFolders.filter {
            node.kind != .folder || ($0.path != node.path && !$0.path.hasPrefix(node.path + "/"))
        }
        EditSheetFrame(
            title: "Move “\(node.name)”",
            message: "Pass re-encrypts it if the destination uses different keys, which may ask for your passphrase.",
            action: "Move",
            canSubmit: destination != nil && destination != node.parentPath,
            submit: { try await model.move(node, into: destination ?? "") }
        ) {
            List(selection: $destination) {
                Label("Store (top level)", systemImage: "externaldrive")
                    .tag("")
                ForEach(folders) { folder in
                    Label(folder.name, systemImage: "folder")
                        .padding(.leading, CGFloat(folder.path.split(separator: "/").count - 1) * 16)
                        .tag(folder.path)
                }
            }
            .frame(height: 240)
            .listStyle(.bordered)
        }
    }
}

struct CommitSheet: View {
    @Environment(AppModel.self) private var model
    @State private var message = "Update password store."
    @State private var changes: [String]?
    @State private var loadError: String?

    var body: some View {
        EditSheetFrame(
            title: "Commit Changes",
            message: "Commits every change in the store, including new files.",
            action: "Commit",
            canSubmit: !(changes ?? []).isEmpty && !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            submit: { try await model.commit(message: message) }
        ) {
            Group {
                if let changes {
                    if changes.isEmpty {
                        Text("There are no changes to commit.").foregroundStyle(.secondary)
                    } else {
                        ScrollView {
                            Text(changes.joined(separator: "\n"))
                                .font(.system(.callout, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(height: min(CGFloat(changes.count) * 18 + 8, 180))
                    }
                } else if let loadError {
                    Text(loadError).foregroundStyle(.red)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            TextField("Message", text: $message)
                .textFieldStyle(.roundedBorder)
        }
        .task {
            do { changes = try await model.pendingChanges() } catch { loadError = error.localizedDescription }
        }
    }
}

/// A small mark after a tree row for its git state.
struct GitStateMark: View {
    let state: GitFileState

    var body: some View {
        Image(systemName: symbol)
            .foregroundStyle(color)
            .imageScale(.small)
            .help(state.label)
            .accessibilityLabel(state.label)
    }

    private var symbol: String {
        switch state {
        case .unpushed: "arrow.up.circle.fill"
        case .added: "plus.circle.fill"
        case .modified: "pencil.circle.fill"
        case .conflicted: "exclamationmark.triangle.fill"
        }
    }

    private var color: Color {
        switch state {
        case .unpushed: .blue
        case .added: .green
        case .modified: .orange
        case .conflicted: .red
        }
    }
}

/// Commit, fetch, pull and push, for the sidebar's git line and the Git menu.
struct GitActions: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button("Commit Changes…") { model.editRequest = .commit }
            .disabled(!model.canSync || (model.gitStatus?.changes ?? 0) == 0)
        Divider()
        Button("Sync (Pull, Then Push)") { model.sync() }
            .disabled(!model.canSyncWithRemote)
        Button("Incoming and Outgoing Changes…") { model.showIncomingAndOutgoing() }
            .disabled(!model.canSync || model.gitStatus?.ahead == nil)
        Divider()
        Button("Fetch") { model.fetch() }
            .disabled(!model.canSync)
        Button("Pull") { model.pull() }
            .disabled(!model.canSync)
        Button("Push") { model.push() }
            .disabled(!model.canSync)
        if let push = model.pendingForcePush {
            Divider()
            Button("Force Push Rewritten History to \(push.upstreamName)") { model.forcePushPending() }
                .disabled(!model.canSync)
        }
    }
}

extension View {
    /// The confirmation for `AppModel.replacePasswordRequest`.
    func replacePasswordConfirmation(_ model: AppModel) -> some View {
        @Bindable var model = model
        return confirmationDialog(
            model.replacePasswordRequest.map { "Replace the password of “\($0.name)”?" } ?? "",
            isPresented: Binding(get: { model.replacePasswordRequest != nil },
                                 set: { if !$0 { model.replacePasswordRequest = nil } }),
            presenting: model.replacePasswordRequest
        ) { _ in
            Button("Replace and Copy") { model.replaceCurrentPassword(copyAfterwards: true) }
            Button("Replace") { model.replaceCurrentPassword(copyAfterwards: false) }
        } message: { _ in
            Text("Generates \(GeneratorSettings.summary) with your generator settings and keeps everything else in the entry as it is. "
                 + (model.isGitRepository ? "The old password stays in the store’s git history." : "The old password can’t be recovered."))
        }
    }

    /// The delete confirmation for `AppModel.deleteRequest`.
    func deleteConfirmation(_ model: AppModel) -> some View {
        modifier(DeleteConfirmation(model: model))
    }
}

private struct DeleteConfirmation: ViewModifier {
    @Bindable var model: AppModel

    func body(content: Content) -> some View {
        let node = model.deleteRequest
        content.confirmationDialog(
            title(node),
            isPresented: Binding(get: { model.deleteRequest != nil }, set: { if !$0 { model.deleteRequest = nil } }),
            presenting: node
        ) { node in
            Button(model.deleteMethod == .trash ? "Move to Trash" : "Delete", role: .destructive) {
                Task { await model.delete(node) }
            }
        } message: { node in
            Text(message(node))
        }
    }

    private func title(_ node: StoreNode?) -> String {
        guard let node else { return "" }
        return node.kind == .folder ? "Delete the folder “\(node.name)”?" : "Delete “\(node.name)”?"
    }

    private func message(_ node: StoreNode) -> String {
        let what = node.kind == .folder
            ? "This deletes \(node.path) and the \(node.entryCount) entr\(node.entryCount == 1 ? "y" : "ies") in it."
            : "This deletes \(node.path)."
        switch model.deleteMethod {
        case .gitCommit:
            return what + " pass rm commits the deletion: it appears under Recently Deleted at the bottom of the tree, where it can be restored from git history (and it stays on the remote until you push)."
        case .trash:
            return what + " The store has no git history, so it is moved to the Trash."
        }
    }
}
