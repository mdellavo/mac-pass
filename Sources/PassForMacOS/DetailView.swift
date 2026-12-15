import PassCore
import SwiftUI

struct DetailView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        content
            .overlay(alignment: .bottom) {
                if let notice = model.clipboardNotice {
                    ClipboardBanner(notice: notice)
                        .padding(.bottom, 16)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.snappy, value: model.clipboardNotice)
    }

    @ViewBuilder private var content: some View {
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
        case .locked(let node, let reason):
            ContentUnavailableView {
                Label("Locked", systemImage: "lock.fill")
            } description: {
                Text(reason.message)
                if reason != .launch { Text("Decrypted contents were cleared.") }
            } actions: {
                if model.isLocked {
                    Button("Unlock with \(SecuritySettingsView.biometryName)") { Task { await model.unlock() } }
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button("Decrypt Again") { model.retry() }
                        .keyboardShortcut(.defaultAction)
                }
            }
            .navigationTitle(node.name)
        case .loaded(let node, let content):
            EntryView(node: node, content: content)
                .safeAreaInset(edge: .top, spacing: 0) {
                    if model.entryChangedOnDisk { ChangedOnDiskBanner() }
                }
        case .trash:
            TrashOverview()
        case .deleted(let entry):
            DeletedEntryView(entry: entry)
        case .removed(let name, let wasFolder):
            ContentUnavailableView {
                Label(wasFolder ? "Folder Removed" : "Entry Removed", systemImage: "questionmark.folder")
            } description: {
                Text("“\(name)” was deleted or moved out of the store.")
            }
        }
    }
}

/// "This entry changed on disk" with a button to decrypt it again.
struct ChangedOnDiskBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.triangle.2.circlepath.circle.fill").foregroundStyle(.orange)
            Text("This entry was changed or re-encrypted on disk since you opened it.")
            Spacer()
            Button("Reload") { model.retry() }
        }
        .font(.callout)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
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
            case .binary(let binary):
                BinaryEntryView(content: binary)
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
                ToolbarItem {
                    Button { model.copyPassword() } label: {
                        Label("Copy Password", systemImage: "key.horizontal")
                    }
                    .help("Copy password (⇧⌘C)")
                }
                ToolbarItem {
                    Button { model.autoTypeCurrent() } label: {
                        Label("Auto-Type", systemImage: "keyboard")
                    }
                    .help(model.autoTypeTargetName.map { "Type the username and password into \($0) (⇧⌘V)" }
                          ?? "Auto-Type (⇧⌘V)")
                    .disabled(model.autoTypeTarget == nil)
                }
                ToolbarItem {
                    Button { model.editCurrentEntry() } label: {
                        Label("Edit", systemImage: "pencil")
                    }
                    .help("Edit this entry (⌘E)")
                    .disabled(!model.canEditCurrentEntry)
                }
                ToolbarItem {
                    let favorite = model.isFavorite(node.path)
                    Button { model.toggleFavorite(node.path) } label: {
                        Label(favorite ? "Remove from Favorites" : "Add to Favorites",
                              systemImage: favorite ? "star.fill" : "star")
                    }
                    .help(favorite ? "Remove from Favorites (⌘D)" : "Add to Favorites (⌘D)")
                }
            }
        }
    }
}

struct FieldsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage(SettingsKey.hideNotes) private var hideNotes = false
    let entry: PassEntry

    var body: some View {
        Form {
            if let status = entry.expiryStatus(), status.isExpired || status.isExpiringSoon {
                Section {
                    ExpiryBanner(status: status)
                }
            }
            Section {
                LabeledContent("Password") {
                    HStack(spacing: 8) {
                        SecretValue(value: entry.password, revealKey: RevealKey.password, copyLabel: "Password")
                        Menu {
                            Button("Show in Large Type") { model.present(entry.password, label: "Password", mode: .largeType) }
                            Button("Show as QR Code") { model.present(entry.password, label: "Password", mode: .qrCode) }
                            Divider()
                            Button("Replace with a New Password…") { model.requestReplacePassword() }
                                .disabled(!model.canReplaceCurrentPassword)
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                    }
                }
            }
            if !entry.fields.isEmpty {
                Section("Fields") {
                    ForEach(entry.fields) { FieldRow(field: $0) }
                }
            }
            if !entry.notes.isEmpty {
                Section {
                    if hideNotes && !model.isRevealed(RevealKey.notes) {
                        Text("Notes hidden").foregroundStyle(.secondary)
                    } else {
                        // Fixed width, so aligned text (tables, codes, keys) lines up as written.
                        Text(entry.notes)
                            .font(.system(.body, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } header: {
                    HStack {
                        Text("Notes")
                        Spacer()
                        if hideNotes { RevealButton(revealKey: RevealKey.notes) }
                        CopyButton(value: entry.notes, label: "Notes")
                    }
                }
            }
            if let metadata = model.entryMetadata {
                EntryDetailsSection(metadata: metadata)
            }
        }
        .formStyle(.grouped)
    }
}

struct FieldRow: View {
    let field: PassEntry.Field

    var body: some View {
        LabeledContent(field.displayName) {
            switch field.kind {
            case .otp:
                OneTimeCodeRow(field: field)
            case .tags:
                TagList(tags: TagParser.split(field.value))
            case .expiry:
                ExpiryValue(field: field)
            case _ where field.isSensitive:
                HStack(spacing: 8) {
                    SecretValue(value: field.value, revealKey: RevealKey.field(field.id), copyLabel: field.displayName)
                    if let digits = field.digitsOnly {
                        CopyButton(value: digits, label: "\(field.displayName) Without Spaces", sensitive: true,
                                   symbol: "textformat.123")
                    }
                }
            case .email:
                HStack(spacing: 8) {
                    if let url = field.emailURL {
                        Link(field.value, destination: url)
                            .help("Write to \(field.value) in Mail")
                    } else {
                        Text(field.value).textSelection(.enabled)
                    }
                    CopyButton(value: field.value, label: field.displayName)
                }
            case .phone:
                HStack(spacing: 8) {
                    Text(field.value).textSelection(.enabled)
                    if let url = field.phoneURL {
                        ActionButton(url: url, symbol: "phone", label: "Call \(field.value)")
                    }
                    CopyButton(value: field.value, label: field.displayName)
                }
            case .address:
                HStack(spacing: 8) {
                    Text(field.value).textSelection(.enabled).multilineTextAlignment(.trailing)
                    if let url = field.mapsURL {
                        ActionButton(url: url, symbol: "map", label: "Open in Maps (sends the address to Apple Maps)")
                    }
                    CopyButton(value: field.value, label: field.displayName)
                }
            case .url:
                HStack(spacing: 8) {
                    if let url = Self.webURL(field.value) {
                        Link(field.value, destination: url)
                    } else {
                        Text(field.value).textSelection(.enabled)
                    }
                    CopyButton(value: field.value, label: field.displayName)
                }
            default:
                HStack(spacing: 8) {
                    Text(field.value).textSelection(.enabled)
                    CopyButton(value: field.value, label: field.displayName)
                }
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

/// A small borderless button that opens a link (call, map).
struct ActionButton: View {
    @Environment(\.openURL) private var openURL
    let url: URL
    let symbol: String
    let label: String

    var body: some View {
        Button { openURL(url) } label: { Image(systemName: symbol) }
            .buttonStyle(.borderless)
            .help(label)
            .accessibilityLabel(label)
    }
}

/// Tags as small capsules.
struct TagList: View {
    let tags: [String]

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(tags.enumerated()), id: \.offset) { _, tag in
                Text(tag)
                    .font(.callout)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(.tint.opacity(0.15), in: Capsule())
                    .foregroundStyle(.tint)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Tags: \(tags.joined(separator: ", "))")
    }
}

/// The expiry date with how long is left, colored when expired or close.
struct ExpiryValue: View {
    let field: PassEntry.Field

    var body: some View {
        if let date = ExpiryDate.parse(field.value) {
            let status = ExpiryStatus(expiry: date, now: .now)
            VStack(alignment: .trailing, spacing: 1) {
                if ExpiryDate.isMonthOnly(field.value) {
                    Text(date, format: .dateTime.year().month(.wide))
                } else {
                    Text(date, format: .dateTime.year().month().day())
                }
                Text(status.summary)
                    .font(.caption)
                    .foregroundStyle(status.color)
            }
        } else {
            Text(field.value).textSelection(.enabled)
        }
    }
}

struct ExpiryBanner: View {
    let status: ExpiryStatus

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(status.isExpired ? "This entry has expired" : "This entry expires soon")
                    .fontWeight(.semibold)
                Text(status.summary).foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: status.isExpired ? "exclamationmark.octagon.fill" : "clock.badge.exclamationmark.fill")
                .foregroundStyle(status.color)
        }
    }
}

extension ExpiryStatus {
    var color: Color {
        if isExpired { return .red }
        return isExpiringSoon ? .orange : .secondary
    }
}

/// A value shown as fixed-length dots until revealed, with reveal and copy buttons.
/// Reveal state lives in the model, which hides it again after a delay, on selection
/// change, when the app loses focus, and on lock.
struct SecretValue: View {
    @Environment(AppModel.self) private var model
    let value: String
    let revealKey: String
    let copyLabel: String

    var body: some View {
        HStack(spacing: 8) {
            if model.isRevealed(revealKey) {
                Text(value.isEmpty ? "(empty)" : value)
                    .font(.body.monospaced())
                    .textSelection(.enabled)
            } else {
                Text(PassEntry.mask)
                    .font(.body.monospaced())
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Hidden")
            }
            RevealButton(revealKey: revealKey)
            CopyButton(value: value, label: copyLabel, sensitive: true)
        }
    }
}

struct RevealButton: View {
    @Environment(AppModel.self) private var model
    let revealKey: String

    var body: some View {
        let revealed = model.isRevealed(revealKey)
        Button { model.toggleReveal(revealKey) } label: {
            Image(systemName: revealed ? "eye.slash" : "eye")
        }
        .buttonStyle(.borderless)
        .help(revealed ? "Hide" : "Reveal")
        .accessibilityLabel(revealed ? "Hide" : "Reveal")
    }
}

struct CopyButton: View {
    @Environment(AppModel.self) private var model
    let value: String
    let label: String
    /// Passwords and secret fields: may need Touch ID first.
    var sensitive = false
    var symbol = "doc.on.doc"

    var body: some View {
        Button { model.copy(value, label: label, sensitive: sensitive) } label: {
            Image(systemName: symbol)
        }
        .buttonStyle(.borderless)
        .help("Copy \(label)")
        .accessibilityLabel("Copy \(label)")
    }
}

/// The decrypted text exactly as stored. The password line and secret fields stay masked
/// until "Reveal All".
struct RawContentView: View {
    @Environment(AppModel.self) private var model
    let entry: PassEntry

    var body: some View {
        let revealed = model.isRevealed(RevealKey.raw)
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
                Button { model.toggleReveal(RevealKey.raw) } label: {
                    Label(revealed ? "Hide" : "Reveal All", systemImage: revealed ? "eye.slash" : "eye")
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(.bar)
        }
    }
}

/// "Password copied · clears in 42s".
struct ClipboardBanner: View {
    @Environment(AppModel.self) private var model
    let notice: ClipboardNotice

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "doc.on.clipboard")
            if let clearsAt = notice.clearsAt {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let remaining = max(0, Int(clearsAt.timeIntervalSince(context.date).rounded(.up)))
                    Text("\(notice.label) copied · clears in \(remaining)s")
                        .monospacedDigit()
                }
                Button("Clear Now") { model.clearClipboard() }
                    .buttonStyle(.borderless)
            } else {
                Text("\(notice.label) copied")
            }
        }
        .font(.callout)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
        .shadow(radius: 4, y: 2)
    }
}

// MARK: - Folder

struct FolderView: View {
    @Environment(AppModel.self) private var model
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
                HStack {
                    Text("Encrypted for")
                    Spacer()
                    Button("Change…") { model.recipientsRequest = RecipientsRequest(folder: node.path) }
                        .disabled(!model.canChangeRecipients)
                }
            } footer: {
                if let recipients {
                    Text(recipients.folderPath.isEmpty ? "From .gpg-id at the top of the store"
                         : "From \(recipients.folderPath)/.gpg-id")
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(node.name)
        .navigationSubtitle(node.parentPath)
    }
}
