import PassCore
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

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
        .onAppear {
            // Lets the menu bar panel and Quick Access reopen this window after it is closed.
            model.openMainWindow = { [openWindow] in openWindow(id: "main") }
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
                SearchResultsList()
            } else {
                List(model.nodes, children: \.children, selection: $model.selection) { node in
                    NodeRow(node: node, showsFolder: false)
                }
            }
        }
        .searchable(text: $model.searchText, placement: .sidebar, prompt: "Search")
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

// MARK: - Search

struct SearchResultsList: View {
    @Environment(AppModel.self) private var model
    @State private var confirmContentSearch = false

    var body: some View {
        @Bindable var model = model
        let nameResults = model.searchResults
        let nameIDs = Set(nameResults.map(\.id))

        List(selection: $model.selection) {
            Section("Names") {
                if nameResults.isEmpty {
                    Text("No matching names").foregroundStyle(.secondary)
                }
                ForEach(nameResults) { SearchResultRow(result: $0) }
            }

            Section("Inside Entries") {
                switch model.contentSearch {
                case .idle:
                    Button {
                        confirmContentSearch = true
                    } label: {
                        Label("Search inside \(model.snapshot?.entries.count ?? 0) entries…", systemImage: "doc.text.magnifyingglass")
                    }
                    .buttonStyle(.link)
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
        .confirmationDialog("Search inside all entries?", isPresented: $confirmContentSearch) {
            Button("Decrypt and Search") { model.startContentSearch() }
        } message: {
            Text("MacPass will decrypt every entry to search usernames, URLs, other plain fields and notes. Passwords and secret fields are never searched. Results are cleared when you change the search or MacPass locks.")
        }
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
