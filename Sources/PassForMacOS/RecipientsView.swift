import PassCore
import SwiftUI

/// Who can read a folder: tick keys from the keyring, then pass re-encrypts every entry in it
/// (`pass init -p`). Keys are names and fingerprints only; nothing is decrypted in the app.
struct RecipientsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let folder: String

    @State private var keys: [Recipients.PublicKey]?
    /// Current `.gpg-id` lines, as written.
    @State private var current: GPGIDFile?
    /// What will be written: key fingerprints, and lines for keys not in the keyring.
    @State private var chosen: [String] = []
    @State private var useParent = false
    @State private var acceptLosingAccess = false
    @State private var isWorking = false
    @State private var problem: String?
    @State private var showImport = false

    private var hasOwnFile: Bool { current?.folderPath == folder }
    /// Counted once when the sheet opens: walking a big store on every redraw would lag.
    @State private var entryCount = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(folder.isEmpty ? "Who Can Read the Store" : "Who Can Read “\(folder)”").font(.title2.bold())
            Text(introduction).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)

            if let keys {
                List {
                    if !folder.isEmpty, hasOwnFile {
                        Toggle("Use the keys of \(parentName) instead", isOn: $useParent)
                            .toggleStyle(.checkbox)
                    }
                    Section("Keys") {
                        ForEach(rows(keys), id: \.token) { row in
                            KeyRow(row: row, isOn: Binding(
                                get: { chosen.contains(row.token) },
                                set: { on in
                                    if on { if !chosen.contains(row.token) { chosen.append(row.token) } }
                                    else { chosen.removeAll { $0 == row.token } }
                                }))
                        }
                    }
                    .disabled(useParent)
                }
                .disabled(isWorking)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            warnings
            if let problem {
                Label(problem, systemImage: "xmark.octagon.fill").foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            HStack {
                Button("Import a Key…") { showImport = true }
                    .disabled(isWorking || useParent)
                if isWorking, let progress = model.reencryptProgress {
                    ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1)))
                        .frame(width: 160)
                    Text("Re-encrypting \(progress.done) of \(progress.total)…").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isWorking)
                Button(entryCount == 1 ? "Re-encrypt 1 Entry" : "Re-encrypt \(entryCount) Entries", action: run)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canRun)
            }
        }
        .padding(20)
        .frame(width: 620, height: 560)
        .interactiveDismissDisabled(isWorking)
        .task { await load() }
        .sheet(isPresented: $showImport) {
            ImportKeySheet { imported in Task { await keysImported(imported) } }
        }
    }

    /// Reloads the keyring and ticks the keys just imported, keeping the other choices.
    private func keysImported(_ fingerprints: [String]) async {
        let found = await Recipients.publicKeys(configuration: model.configuration)
        keys = found
        for fingerprint in fingerprints where found.contains(where: { $0.fingerprint == fingerprint && $0.isUsable })
            && !chosen.contains(fingerprint) {
            chosen.append(fingerprint)
        }
    }

    private var introduction: String {
        var text = "Entries are encrypted for every key ticked here, so each key’s owner can read them."
        if !folder.isEmpty {
            text += hasOwnFile ? " This folder has its own .gpg-id."
                : " Now it uses the keys of \(parentName); choosing keys here gives it its own .gpg-id."
        }
        text += " Subfolders with their own .gpg-id keep their keys."
        return text
    }

    private var parentName: String {
        guard !folder.isEmpty else { return "" }
        let parent = (folder as NSString).deletingLastPathComponent
        let owner = StorePaths.recipients(forFolder: parent, in: model.configuration.storeURL)?.folderPath ?? ""
        return owner.isEmpty ? "the whole store" : "“\(owner)”"
    }

    @ViewBuilder private var warnings: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !useParent, let keys, !chosen.isEmpty {
                let chosenKeys = chosen.compactMap { token in keys.first { $0.fingerprint == token } }
                if !chosenKeys.contains(where: \.isYours) {
                    Label("None of your own keys is ticked: once re-encrypted, you can’t read these entries on this Mac.",
                          systemImage: "exclamationmark.octagon.fill")
                        .foregroundStyle(.red)
                    Toggle("I understand, and someone else will keep access", isOn: $acceptLosingAccess)
                        .toggleStyle(.checkbox)
                }
                if chosenKeys.contains(where: { !$0.isTrusted }) {
                    Label("gpg won’t encrypt to a key you haven’t signed or trusted. Check its fingerprint with its owner, then run gpg --lsign-key <fingerprint> in Terminal.",
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
                if chosen.contains(where: { token in !keys.contains { $0.fingerprint == token } }) {
                    Label("Some keys aren’t in your keyring, so gpg can’t encrypt to them. Import them first (Import a Key…), or untick them.",
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            }
            Text("pass decrypts and re-encrypts \(entryCount == 1 ? "1 entry" : "\(entryCount) entries"), then commits. gpg may ask for your passphrase. Leave Pass for macOS open until it’s done.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var canRun: Bool {
        guard !isWorking, keys != nil, model.canChangeRecipients else { return false }
        if useParent { return true }
        guard !chosen.isEmpty, chosen != initialChoice else { return false }
        let chosenKeys = chosen.compactMap { token in keys?.first { $0.fingerprint == token } }
        return chosenKeys.contains(where: \.isYours) || acceptLosingAccess
    }

    /// The `.gpg-id` as the sheet first showed it, to tell whether anything changed.
    @State private var initialChoice: [String] = []

    private func load() async {
        entryCount = model.entriesToReencrypt(inFolder: folder)
        let found = await Recipients.publicKeys(configuration: model.configuration)
        let file = StorePaths.recipients(forFolder: folder, in: model.configuration.storeURL)
        current = file
        // Known keys become fingerprints; lines naming no key in the keyring stay as written.
        var initial: [String] = []
        for line in file?.recipients ?? [] {
            let token = Recipients.key(for: line, in: found)?.fingerprint ?? line
            if !initial.contains(token) { initial.append(token) }
        }
        chosen = initial
        initialChoice = initial
        keys = found
    }

    struct Row {
        let token: String
        let key: Recipients.PublicKey?
    }

    /// Ticked keys first (in .gpg-id order), then the other keys that can encrypt, yours first.
    private func rows(_ keys: [Recipients.PublicKey]) -> [Row] {
        var rows = initialChoice.map { token in Row(token: token, key: keys.first { $0.fingerprint == token }) }
        let others = keys.filter { $0.isUsable && !initialChoice.contains($0.fingerprint) }
            .sorted { ($0.isYours ? 0 : 1, $0.name) < ($1.isYours ? 0 : 1, $1.name) }
        rows += others.map { Row(token: $0.fingerprint, key: $0) }
        return rows
    }

    private func run() {
        problem = nil
        isWorking = true
        let recipients = useParent ? [] : chosen
        Task {
            defer { isWorking = false }
            do {
                try await model.changeRecipients(ofFolder: folder, to: recipients)
                dismiss()
            } catch is CancellationError {
            } catch {
                problem = [error.localizedDescription, (error as? LocalizedError)?.recoverySuggestion]
                    .compactMap { $0 }.joined(separator: " ")
            }
        }
    }
}

private struct KeyRow: View {
    let row: RecipientsSheet.Row
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.key?.name ?? row.token)
                    Text(row.key?.shortID ?? "Not in your keyring")
                        .font(.caption.monospaced()).foregroundStyle(.secondary)
                }
                Spacer()
                if let key = row.key {
                    if key.isYours { badge("You", .accentColor) }
                    if !key.isUsable { badge("Can’t encrypt", .red) }
                    else if !key.isTrusted { badge("Not trusted", .orange) }
                } else {
                    badge("Missing", .orange)
                }
            }
        }
        .toggleStyle(.checkbox)
    }

    private func badge(_ text: String, _ color: Color) -> some View {
        Text(text).font(.caption2.weight(.medium))
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }
}
