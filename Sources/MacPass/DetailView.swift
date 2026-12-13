import PassCore
import SwiftUI

struct DetailView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        switch model.detail {
        case .empty:
            ContentUnavailableView("No Selection", systemImage: "key",
                                   description: Text("Select an entry to decrypt and view it."))
        case .folder(let node):
            FolderView(node: node, recipients: model.recipients(for: node))
        case .loading(let node):
            VStack(spacing: 12) {
                ProgressView()
                Text("Decrypting \(node.path)…")
                Text("Enter your passphrase if GnuPG asks for it.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle(node.name)
        case .failed(let node, let error):
            ContentUnavailableView {
                Label("Couldn’t Decrypt", systemImage: "lock.trianglebadge.exclamationmark")
            } description: {
                Text(error.localizedDescription)
                if let suggestion = error.recoverySuggestion { Text(suggestion) }
            } actions: {
                Button("Try Again") { model.retry() }
                if case .pinentryUnavailable = error {
                    Button("Check Setup…") { model.showDiagnostics = true }
                }
            }
            .navigationTitle(node.name)
        case .loaded(let node, let content):
            EntryView(node: node, content: content)
                .id(node.id) // fresh reveal state for each entry
        }
    }
}

// MARK: - Entry

struct EntryView: View {
    @Environment(AppModel.self) private var model
    let node: StoreNode
    let content: DecryptedContent

    var body: some View {
        @Bindable var model = model
        Group {
            switch content {
            case .text(let entry) where model.showRawContents:
                RawContentView(entry: entry)
            case .text(let entry):
                FieldsView(entry: entry)
            case .binary(let byteCount):
                ContentUnavailableView("Binary Entry", systemImage: "doc.zipper",
                                       description: Text("This entry holds \(byteCount.formatted(.byteCount(style: .file))) of non-text data. Previews come in a later version."))
            }
        }
        .navigationTitle(node.name)
        .navigationSubtitle(node.parentPath)
        .toolbar {
            if case .text = content {
                ToolbarItem(placement: .principal) {
                    Picker("View", selection: $model.showRawContents) {
                        Label("Fields", systemImage: "list.bullet.rectangle").tag(false)
                        Label("Raw", systemImage: "doc.plaintext").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelStyle(.titleOnly)
                    .help("Show fields or the raw decrypted text (⌥⌘U)")
                }
            }
        }
    }
}

struct FieldsView: View {
    let entry: PassEntry

    var body: some View {
        Form {
            Section {
                LabeledContent("Password") { SecretValue(value: entry.password) }
            }
            if !entry.fields.isEmpty {
                Section("Fields") {
                    ForEach(entry.fields) { FieldRow(field: $0) }
                }
            }
            if !entry.notes.isEmpty {
                Section("Notes") {
                    Text(entry.notes)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .formStyle(.grouped)
    }
}

/// The decrypted text exactly as stored. The password line and secret fields stay masked
/// until "Reveal All", and are masked again when the app loses focus.
struct RawContentView: View {
    @Environment(AppModel.self) private var model
    let entry: PassEntry
    @State private var revealed = false

    var body: some View {
        ScrollView {
            Text(revealed ? entry.raw : entry.maskedRaw)
                .font(.body.monospaced())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .padding(16)
        }
        .background(.background)
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack {
                Text(revealed ? "Showing everything" : "Passwords and secret fields hidden")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                Button { revealed.toggle() } label: {
                    Label(revealed ? "Hide" : "Reveal All", systemImage: revealed ? "eye.slash" : "eye")
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(.bar)
        }
        .onChange(of: model.concealGeneration) { revealed = false }
    }
}

struct FieldRow: View {
    let field: PassEntry.Field

    var body: some View {
        LabeledContent(field.key.capitalized) {
            switch field.kind {
            case .otp:
                // TOTP codes arrive in M5. The secret itself is never displayed.
                Text("One-time code set up")
                    .foregroundStyle(.secondary)
            case .url:
                if let url = Self.webURL(field.value) {
                    Link(field.value, destination: url)
                } else {
                    PlainValue(value: field.value)
                }
            case _ where field.isSensitive:
                SecretValue(value: field.value)
            default:
                PlainValue(value: field.value)
            }
        }
    }

    /// Only http(s) links are made clickable; a bare domain gets https.
    static func webURL(_ value: String) -> URL? {
        let candidate = value.contains("://") ? value : "https://" + value
        guard let url = URL(string: candidate), let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme), url.host != nil else { return nil }
        return url
    }
}

struct PlainValue: View {
    let value: String
    var body: some View {
        Text(value).textSelection(.enabled)
    }
}

/// A value shown as dots until revealed. The dot count is fixed so it does not leak the length.
/// Hides again when the app loses focus.
struct SecretValue: View {
    @Environment(AppModel.self) private var model
    let value: String
    @State private var revealed = false

    var body: some View {
        HStack(spacing: 8) {
            if revealed {
                Text(value.isEmpty ? "(empty)" : value)
                    .font(.body.monospaced())
                    .textSelection(.enabled)
            } else {
                Text(String(repeating: "•", count: 10))
                    .font(.body.monospaced())
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Hidden")
            }
            Button { revealed.toggle() } label: {
                Image(systemName: revealed ? "eye.slash" : "eye")
            }
            .buttonStyle(.borderless)
            .help(revealed ? "Hide" : "Reveal")
            .accessibilityLabel(revealed ? "Hide" : "Reveal")
        }
        .onChange(of: model.concealGeneration) { revealed = false }
    }
}

// MARK: - Folder

struct FolderView: View {
    let node: StoreNode
    let recipients: GPGIDFile?

    var body: some View {
        Form {
            Section {
                LabeledContent("Entries", value: "\(node.entryCount)")
                LabeledContent("Path", value: node.path)
            }
            Section {
                if let recipients {
                    ForEach(recipients.recipients, id: \.self) { Text($0).textSelection(.enabled) }
                } else {
                    Text("No .gpg-id found").foregroundStyle(.secondary)
                }
            } header: {
                Text("Encrypted For")
            } footer: {
                if let recipients {
                    Text("From \(recipients.folderPath.isEmpty ? "the store root" : recipients.folderPath)/.gpg-id")
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(node.name)
        .navigationSubtitle(node.parentPath)
    }
}
