import AppKit
import PassCore
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 220, ideal: 280, max: 420)
        } detail: {
            DetailView()
        }
        .toolbar {
            ToolbarItemGroup {
                if model.hasSetupErrors {
                    Button { model.showDiagnostics = true } label: {
                        Label("Setup problems", systemImage: "exclamationmark.triangle.fill")
                    }
                    .foregroundStyle(.orange)
                    .help("Some setup checks failed")
                }
                if model.isLocked {
                    Button { Task { await model.unlock() } } label: {
                        Label("Unlock", systemImage: "lock.open")
                    }
                    .help("Unlock with \(SecuritySettingsView.biometryName) (⌘L)")
                } else {
                    Button { model.lock(.manual) } label: {
                        Label("Lock", systemImage: "lock")
                    }
                    .help("Lock and clear decrypted contents (⌘L)")
                    .disabled(!model.canLock)
                }
                Button { model.newEntry(in: model.folderForNewItems) } label: {
                    Label("New Entry", systemImage: "plus")
                }
                .help("New entry (⌘N)")
                .disabled(!model.canEditStore)
                Button { model.editRequest = .newFolder(parent: model.folderForNewItems) } label: {
                    Label("New Folder", systemImage: "folder.badge.plus")
                }
                .help("New folder (⇧⌘N)")
                .disabled(!model.canEditStore)
                Button { Task { await model.refresh() } } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .help("Rescan the store, refresh git details and reload a changed entry (⌘R)")
                .disabled(model.isScanning)
            }
        }
        .sheet(isPresented: $model.showDiagnostics) {
            DiagnosticsView()
        }
        .sheet(item: $model.recipientsRequest) { request in
            RecipientsSheet(folder: request.folder)
        }
        .sheet(isPresented: $model.showKeyRotation) {
            KeyRotationSheet()
        }
        .sheet(isPresented: $model.showStoreSetup) {
            StoreSetupSheet()
        }
        .sheet(isPresented: $model.showRemoteChanges) {
            RemoteChangesSheet()
        }
        .sheet(isPresented: $model.showHistory) {
            HistorySheet()
        }
        .sheet(item: $model.presentedSecret) { secret in
            LargeTypeSheet(secret: secret)
        }
        .sheet(item: $model.editRequest) { request in
            EditSheet(request: request)
        }
        .sheet(item: $model.entryEditor, onDismiss: { model.closeEditor() }) { request in
            EntryEditorSheet(request: request)
        }
        .sheet(isPresented: $model.showGenerator) {
            GeneratorSheet()
        }
        .deleteConfirmation(model)
        .replacePasswordConfirmation(model)
        .sheet(item: Binding(get: { model.scrubRequest }, set: { model.scrubRequest = $0 })) { ScrubSheet(entry: $0) }
        .alert(model.actionErrorTitle, isPresented: Binding(
            get: { model.actionError != nil }, set: { if !$0 { model.actionError = nil } })) {
            Button("OK") {}
        } message: {
            Text(model.actionError ?? "")
        }
        .onAppear {
            // Lets the menu bar panel and Quick Access reopen this window after it is closed.
            model.openMainWindow = { [openWindow] in openWindow(id: "main") }
            model.openHealthWindow = { [openWindow] in openWindow(id: "health") }
            model.openSettingsWindow = { [openSettings] in openSettings() }
        }
    }
}

// MARK: - Sidebar

struct SidebarView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Group {
            if let error = model.storeError {
                ContentUnavailableView {
                    Label("No Password Store", systemImage: "folder.badge.questionmark")
                } description: {
                    Text(error)
                } actions: {
                    Button("Create or Clone a Store…") { model.showStoreSetup = true }
                        .buttonStyle(.borderedProminent)
                    SettingsLink { Text("Choose Store…") }
                }
            } else if !model.searchText.isEmpty {
                SearchResultsList()
            } else {
                List(selection: $model.selection) {
                    if !model.favoriteNodes.isEmpty {
                        Section("Favorites") {
                            ForEach(model.favoriteNodes) { node in
                                NodeRow(node: node, showsFolder: true)
                                    .entryContextMenu(node)
                            }
                        }
                    }
                    Section {
                        ForEach(model.nodes) { TreeNodeView(node: $0) }
                        if model.isGitRepository { TrashRow() }
                    } header: {
                        StoreSectionHeader()
                    }
                }
                .onDeleteCommand {
                    if model.canEditStore, let node = model.selectedNode { model.deleteRequest = node }
                }
            }
        }
        .searchable(text: $model.searchText, placement: .sidebar, prompt: "Search")
        .safeAreaInset(edge: .bottom) {
            if let snapshot = model.snapshot {
                VStack(spacing: 2) {
                    if let activity = model.storeActivity {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.mini)
                            Text(activity)
                        }
                    } else {
                        Text("\(snapshot.entries.count) entries")
                    }
                    if let problem = model.syncProblem {
                        HStack(spacing: 4) {
                            Button { model.showSyncProblem() } label: {
                                Label(problem.summary, systemImage: "exclamationmark.triangle")
                            }
                            .buttonStyle(.plain)
                            .help(problem.message)
                            Button { model.syncProblem = nil } label: { Image(systemName: "xmark") }
                                .buttonStyle(.plain)
                                .help("Dismiss")
                        }
                        .foregroundStyle(.orange)
                    }
                    if let warning = model.visibleKeyExpiryWarnings.first {
                        let others = model.visibleKeyExpiryWarnings.count - 1
                        HStack(spacing: 4) {
                            Button { model.showDiagnostics = true } label: {
                                Label(warning.summary() + (others > 0 ? " (+\(others) more)" : ""),
                                      systemImage: warning.isExpired() ? "key.slash" : "calendar.badge.exclamationmark")
                            }
                            .buttonStyle(.plain)
                            .help(warning.detail() + " Click for details.")
                            Button {
                                model.dismissedKeyWarnings.formUnion(model.visibleKeyExpiryWarnings.map(\.fingerprint))
                            } label: { Image(systemName: "xmark") }
                                .buttonStyle(.plain)
                                .help("Dismiss until Pass for macOS opens again")
                        }
                        .foregroundStyle(warning.isExpired() ? .red : .orange)
                    }
                    if let git = model.gitStatus {
                        HStack(spacing: 4) {
                            Button { model.showIncomingAndOutgoing() } label: { GitStatusLine(status: git) }
                                .buttonStyle(.plain)
                                .disabled(git.ahead == nil)
                                .help(git.ahead == nil ? "This branch has no remote branch"
                                      : "Show incoming and outgoing changes")
                            // Click to sync (pull, then push); the arrow opens the other git actions.
                            Menu {
                                GitActions()
                            } label: {
                                Image(systemName: "arrow.triangle.2.circlepath")
                            } primaryAction: {
                                if model.canSyncWithRemote { model.sync() }
                            }
                            .menuStyle(.borderlessButton)
                            .fixedSize()
                            .help(model.canSyncWithRemote
                                  ? "Sync: pull, then push. Click the arrow for commit, fetch, pull and push."
                                  : "Commit, fetch, pull and push")
                        }
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
            }
        }
    }
}

extension View {
    /// Right-click actions for a sidebar row.
    func entryContextMenu(_ node: StoreNode) -> some View {
        modifier(EntryContextMenu(node: node))
    }
}

struct EntryContextMenu: ViewModifier {
    @Environment(AppModel.self) private var model
    let node: StoreNode

    func body(content: Content) -> some View {
        content.contextMenu {
            if node.kind == .entry {
                Button("Copy Password") { model.copyFromList(node, .password) }
                Button("Copy Username") { model.copyFromList(node, .username) }
                Button("Copy One-Time Code") { model.copyFromList(node, .oneTimeCode) }
                Button(model.autoTypeTargetName.map { "Auto-Type into \($0)" } ?? "Auto-Type") {
                    Task {
                        do { try await model.quickAutoType(node) {} } catch is CancellationError {} catch {
                            model.actionErrorTitle = "Couldn’t Auto-Type"
                            model.actionError = error.localizedDescription
                        }
                    }
                }
                .disabled(model.autoTypeTarget == nil)
                Divider()
                Button(model.isFavorite(node.path) ? "Remove from Favorites" : "Add to Favorites") {
                    model.toggleFavorite(node.path)
                }
                Divider()
                Button("Copy Entry Name") {
                    // An entry name is not secret, so no auto-clear.
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(node.path, forType: .string)
                }
            }
            Button("Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([model.fileURL(for: node)])
            }
            Button("Who Can Read…") {
                model.recipientsRequest = RecipientsRequest(folder: node.kind == .folder ? node.path : node.parentPath)
            }
            .disabled(!model.canChangeRecipients)
            Divider()
            Group {
                Button("New Entry…") { model.newEntry(in: node.kind == .folder ? node.path : node.parentPath) }
                if node.kind == .entry {
                    Button("Edit…") {
                        model.selection = node.id
                        Task {
                            // Opens once the entry has been decrypted (after any unlock or passphrase).
                            var waited = 0
                            while !model.canEditCurrentEntry, waited < 600 {
                                try? await Task.sleep(for: .milliseconds(100))
                                waited += 1
                            }
                            if model.selection == node.id { model.editCurrentEntry() }
                        }
                    }
                }
                Divider()
                Button("Rename…") { model.editRequest = .rename(node) }
                Button("Duplicate…") { model.editRequest = .duplicate(node) }
                Button("Move To…") { model.editRequest = .move(node) }
                Button("New Folder…") {
                    model.editRequest = .newFolder(parent: node.kind == .folder ? node.path : node.parentPath)
                }
                Divider()
                Button("Delete…", role: .destructive) { model.deleteRequest = node }
            }
            .disabled(!model.canEditStore)
        }
    }
}

/// One row of the store tree. Folders expand through `AppModel.expandedFolders`, so the
/// model can reveal an entry (for example when Quick Access opens it).
struct TreeNodeView: View {
    @Environment(AppModel.self) private var model
    let node: StoreNode

    var body: some View {
        if let children = node.children {
            DisclosureGroup(isExpanded: Binding(
                get: { model.expandedFolders.contains(node.id) },
                set: { model.setExpanded(node.id, $0) })) {
                ForEach(children) { TreeNodeView(node: $0) }
            } label: {
                NodeRow(node: node, showsFolder: false)
                    .entryContextMenu(node)
                    .draggable(node.id)
                    .dropTarget(folder: node.path)
            }
            .tag(node.id)
        } else {
            NodeRow(node: node, showsFolder: false)
                .entryContextMenu(node)
                .draggable(node.id)
                .tag(node.id)
        }
    }
}

/// "Store" above the tree; dropping on it moves items to the top level.
struct StoreSectionHeader: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 4) {
            Text(model.storeList.stores.count > 1 ? model.currentStore.name : "Store")
                .lineLimit(1)
            Menu {
                StoreSwitcherItems(model: model)
            } label: {
                Image(systemName: "chevron.up.chevron.down")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Switch store")
            .accessibilityLabel("Switch store")
        }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .dropTarget(folder: "")
            .help("Drop here to move to the top level")
            .contextMenu {
                Button("New Entry…") { model.newEntry(in: "") }
                    .disabled(!model.canEditStore)
                Button("New Folder…") { model.editRequest = .newFolder(parent: "") }
                    .disabled(!model.canEditStore)
                Divider()
                Button("Who Can Read the Store…") { model.recipientsRequest = RecipientsRequest(folder: "") }
                    .disabled(!model.canChangeRecipients)
                Button("Replace a Key…") { model.showKeyRotation = true }
                    .disabled(!model.canChangeRecipients)
            }
    }
}

extension View {
    /// Accepts tree items dropped on a folder (`""` is the top level), with a highlight.
    func dropTarget(folder: String) -> some View {
        modifier(FolderDropTarget(folder: folder))
    }
}

private struct FolderDropTarget: ViewModifier {
    @Environment(AppModel.self) private var model
    let folder: String
    @State private var targeted = false

    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: 4).fill(targeted ? Color.accentColor.opacity(0.25) : .clear))
            .dropDestination(for: String.self) { ids, _ in
                model.drop(ids, into: folder)
            } isTargeted: { targeted = $0 }
    }
}

struct NodeRow: View {
    @Environment(AppModel.self) private var model
    let node: StoreNode
    let showsFolder: Bool

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 1) {
                Text(node.name)
                if showsFolder, !node.parentPath.isEmpty {
                    Text(node.parentPath)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } icon: {
            SiteIconImage(node: node)
        }
        .badge(node.kind == .folder ? node.entryCount : 0)
        .overlay(alignment: .trailing) {
            if let state = model.gitTree[node.id] {
                GitStateMark(state: state)
                    // Folders show a count badge at the trailing edge.
                    .padding(.trailing, node.kind == .folder ? 28 : 0)
            }
        }
    }
}

// MARK: - Search

struct SearchResultsList: View {
    @Environment(AppModel.self) private var model
    @State private var confirmContentSearch = false
    @AppStorage(SettingsKey.skipContentSearchConfirmation) private var skipConfirmation = false

    var body: some View {
        @Bindable var model = model
        let query = model.searchQuery
        let nameResults = model.searchResults
        let nameIDs = Set(nameResults.map(\.id))

        List(selection: $model.selection) {
            if !query.refused.isEmpty {
                Section {
                    Label {
                        Text("Ignored: \(query.refused.joined(separator: ", ")). Passwords, secret fields and one-time codes can’t be searched, and is: takes expired, expiring, otp or tagged.")
                            .font(.caption)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                    }
                }
            }
            if query.needsContent {
                Section("Filters") {
                    Text("Press Return to search inside entries.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Section("Names") {
                    if nameResults.isEmpty {
                        Text("No matching names").foregroundStyle(.secondary)
                    }
                    ForEach(nameResults) { SearchResultRow(result: $0) }
                }
            }

            Section("Inside Entries") {
                switch model.contentSearch {
                case .idle:
                    Button(action: requestContentSearch) {
                        Label("Search inside \(model.snapshot?.entries.count ?? 0) entries…", systemImage: "doc.text.magnifyingglass")
                    }
                    .buttonStyle(.link)
                    .disabled(query.isEmpty)
                    Text("Filters: user: url: tag: folder: is:expired is:expiring is:otp, any field name, and - to exclude.")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                case .running(let done, let total):
                    VStack(alignment: .leading, spacing: 6) {
                        ProgressView(value: Double(done), total: Double(max(total, 1)))
                        HStack {
                            Text("Searched \(done) of \(total)")
                                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                            Spacer()
                            Button("Cancel") { model.cancelContentSearch() }
                                .buttonStyle(.link).font(.caption)
                        }
                    }
                case .finished(let results, let failures):
                    // Entries already listed under Names are not repeated (List ids must be unique).
                    let extra = results.filter { !nameIDs.contains($0.id) }
                    if extra.isEmpty {
                        Text(results.isEmpty ? "No matches inside entries" : "Matches are listed above")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(extra) { ContentResultRow(result: $0) }
                    if failures > 0 {
                        Label("\(failures) entr\(failures == 1 ? "y" : "ies") couldn’t be decrypted", systemImage: "exclamationmark.triangle")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .onSubmit(of: .search) {
            if query.needsContent, case .idle = model.contentSearch { requestContentSearch() }
        }
        .confirmationDialog("Search inside all entries?", isPresented: $confirmContentSearch) {
            Button("Decrypt and Search") { model.startContentSearch() }
        } message: {
            Text("Pass for macOS will decrypt every entry to search usernames, URLs, other plain fields and notes. Passwords and secret fields are never searched. Results are cleared when you change the search or Pass for macOS locks.")
        }
        .dialogSuppressionToggle("Don’t ask again", isSuppressed: $skipConfirmation)
    }

    private func requestContentSearch() {
        if skipConfirmation { model.startContentSearch() } else { confirmContentSearch = true }
    }
}

/// A name-search hit with the matched characters in bold.
struct SearchResultRow: View {
    let result: SearchResult

    var body: some View {
        let node = result.node
        let characters = Array(node.path)
        let nameStart = characters.count - node.name.count
        Label {
            VStack(alignment: .leading, spacing: 1) {
                Text(highlighted(characters, nameStart..<characters.count))
                if !node.parentPath.isEmpty {
                    Text(highlighted(characters, 0..<node.parentPath.count))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } icon: {
            Image(systemName: "key")
        }
    }

    private func highlighted(_ characters: [Character], _ range: Range<Int>) -> AttributedString {
        var output = AttributedString()
        for offset in range {
            var piece = AttributedString(String(characters[offset]))
            if result.matchedOffsets.contains(offset) {
                piece.inlinePresentationIntent = .stronglyEmphasized
            }
            output += piece
        }
        return output
    }
}

/// A content-search hit: the entry plus where the terms were found.
struct ContentResultRow: View {
    let result: ContentSearchResult

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 1) {
                Text(result.node.name)
                ForEach(result.matches.prefix(2)) { match in
                    Text("\(match.fieldKey): \(match.snippet)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if !result.node.parentPath.isEmpty {
                    Text(result.node.parentPath)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        } icon: {
            Image(systemName: "doc.text.magnifyingglass")
        }
    }
}
