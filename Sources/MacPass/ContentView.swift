import PassCore
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model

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
                Button { model.lock(.manual) } label: {
                    Label("Lock", systemImage: "lock")
                }
                .help("Clear decrypted contents (⌘L)")
                .disabled(!model.hasDecryptedContent)
                Button { Task { await model.reloadStore() } } label: {
                    Label("Reload", systemImage: "arrow.clockwise")
                }
                .help("Reload the password store (⌘R)")
                .disabled(model.isScanning)
            }
        }
        .sheet(isPresented: $model.showDiagnostics) {
            DiagnosticsView()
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
                    SettingsLink { Text("Choose Store…") }
                }
            } else if !model.searchText.isEmpty {
                List(model.searchResults, selection: $model.selection) { node in
                    NodeRow(node: node, showsFolder: true)
                }
                .overlay {
                    if model.searchResults.isEmpty {
                        ContentUnavailableView.search(text: model.searchText)
                    }
                }
            } else {
                List(model.nodes, children: \.children, selection: $model.selection) { node in
                    NodeRow(node: node, showsFolder: false)
                }
            }
        }
        .searchable(text: $model.searchText, placement: .sidebar, prompt: "Search")
        .onChange(of: model.selection) { model.selectionChanged() }
        .safeAreaInset(edge: .bottom) {
            if let snapshot = model.snapshot {
                Text("\(snapshot.entries.count) entries")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
        }
    }
}

struct NodeRow: View {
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
            Image(systemName: node.kind == .folder ? "folder" : "key")
        }
        .badge(node.kind == .folder ? node.entryCount : 0)
    }
}
