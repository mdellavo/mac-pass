import PassCore
import SwiftUI

/// Commits waiting to be pulled and pushed, with the entries each one touches. Names and commit
/// details only: nothing is decrypted. Opening the sheet fetches, so the lists are current.
struct RemoteChangesSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(12)
            Divider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack {
                Text("Commit details and entry names only: nothing is decrypted.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Fetch") { Task { await model.fetchRemoteChanges() } }
                    .disabled(!model.canSync)
                Button("Pull") { model.pull() }
                    .disabled(!model.canSyncWithRemote || incoming == 0 || outgoing > 0)
                Button("Push") { model.push() }
                    .disabled(!model.canSyncWithRemote || outgoing == 0 || incoming > 0)
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .frame(width: 640, height: 520)
    }

    private var incoming: Int { model.remoteChanges?.incomingCount ?? 0 }
    private var outgoing: Int { model.remoteChanges?.outgoingCount ?? 0 }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Incoming and Outgoing").font(.headline)
                if let upstream = model.remoteChanges?.upstream {
                    Text(upstream).font(.callout.monospaced()).foregroundStyle(.secondary)
                }
                Spacer()
                if model.isFetchingRemoteChanges {
                    ProgressView().controlSize(.small)
                    Text("Fetching…").font(.callout).foregroundStyle(.secondary)
                }
            }
            if let problem = model.remoteChangesProblem {
                Label("Couldn’t fetch, so this is as of the last fetch: \(problem)", systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
            }
            if incoming > 0 && outgoing > 0 {
                Label("Both sides changed. Pass for macOS only pulls when it can fast-forward: pull and merge in Terminal with pass git pull, then refresh.",
                      systemImage: "arrow.triangle.branch")
                    .font(.callout)
                    .foregroundStyle(.orange)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var content: some View {
        if let changes = model.remoteChanges {
            if changes.incomingCount == 0 && changes.outgoingCount == 0 {
                ContentUnavailableView("Up to Date", systemImage: "checkmark.circle",
                                       description: Text("Nothing to pull from or push to \(changes.upstream)."))
            } else {
                List {
                    section("To Pull", count: changes.incomingCount, commits: changes.incoming,
                            empty: "Nothing new on \(changes.upstream).")
                    section("To Push", count: changes.outgoingCount, commits: changes.outgoing,
                            empty: "No commits to push.")
                }
            }
        } else if model.gitStatus?.ahead == nil {
            ContentUnavailableView("No Remote Branch", systemImage: "arrow.triangle.branch",
                                   description: Text(GitSyncError.noUpstream.recoverySuggestion ?? ""))
        } else {
            ProgressView()
        }
    }

    private func section(_ title: String, count: Int, commits: [GitInfo.PendingCommit], empty: String) -> some View {
        Section {
            if commits.isEmpty {
                Text(empty).foregroundStyle(.secondary)
            }
            ForEach(commits) { PendingCommitRow(commit: $0) }
            if count > commits.count {
                Text("and \(count - commits.count) more").foregroundStyle(.secondary)
            }
        } header: {
            Text("\(title) · \(count) \(count == 1 ? "commit" : "commits")")
        }
    }
}

private struct PendingCommitRow: View {
    let commit: GitInfo.PendingCommit

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(commit.subject).lineLimit(2)
            Text("\(commit.author) · \(commit.date, format: .dateTime.year().month().day().hour().minute()) · \(commit.shortHash)")
                .font(.caption)
                .foregroundStyle(.secondary)
            ForEach(commit.files, id: \.self) { file in
                Label {
                    if let oldPath = file.oldPath {
                        Text("\(oldPath) → \(file.path)")
                    } else {
                        Text(file.path)
                    }
                } icon: {
                    Image(systemName: icon(file.kind)).foregroundStyle(color(file.kind))
                }
                .font(.callout)
                .foregroundStyle(file.isEntry ? .primary : .secondary)
                .help(help(file))
            }
        }
        .padding(.vertical, 2)
    }

    private func icon(_ kind: GitInfo.FileChange.Kind) -> String {
        switch kind {
        case .added: "plus.circle"
        case .modified: "pencil.circle"
        case .deleted: "minus.circle"
        case .renamed: "arrow.right.circle"
        }
    }

    private func color(_ kind: GitInfo.FileChange.Kind) -> Color {
        switch kind {
        case .added: .green
        case .modified: .blue
        case .deleted: .red
        case .renamed: .secondary
        }
    }

    private func help(_ file: GitInfo.FileChange) -> String {
        let what = file.isEntry ? "Entry" : "File"
        switch file.kind {
        case .added: return "\(what) added"
        case .modified: return "\(what) changed"
        case .deleted: return "\(what) deleted"
        case .renamed: return "\(what) renamed or moved"
        }
    }
}
