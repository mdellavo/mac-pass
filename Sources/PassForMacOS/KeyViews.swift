import AppKit
import PassCore
import SwiftUI

/// Imports someone's public key, from a file, pasted text or their mail domain (Web Key
/// Directory). Shows what's in it first (`KeyImport.preview`, which changes nothing) and asks the
/// user to check the fingerprint with its owner. Never signs or trusts the key.
struct ImportKeySheet: View {
    enum Source: String, CaseIterable, Identifiable {
        case file = "File", paste = "Paste", email = "Email"
        var id: Self { self }
    }

    var onImport: ([String]) -> Void

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var source = Source.file
    @State private var pasted = ""
    @State private var email = ""
    @State private var fileName: String?
    @State private var preview: KeyImport.Preview?
    @State private var known: Set<String> = []
    @State private var checkedFingerprint = false
    @State private var isWorking = false
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Import a Public Key").font(.title2.bold())
            Text("Import a teammate’s public key so you can share folders with them. Nothing is imported until you’ve seen what it holds.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Picker("", selection: $source) {
                ForEach(Source.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .onChange(of: source) { reset() }

            sourceFields.disabled(isWorking)

            if let preview { previewList(preview) } else { Spacer(minLength: 0) }

            if let problem {
                Label(problem, systemImage: "xmark.octagon.fill").foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            HStack {
                if isWorking { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Import", action: runImport)
                    .keyboardShortcut(.defaultAction)
                    .disabled(isWorking || preview == nil || !checkedFingerprint || newKeys.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 580, height: 560)
        .task { known = Set(await Recipients.publicKeys(configuration: model.configuration).map(\.fingerprint)) }
    }

    @ViewBuilder private var sourceFields: some View {
        switch source {
        case .file:
            HStack {
                Button("Choose File…", action: chooseFile)
                Text(fileName ?? "A .asc, .gpg or .pub file with the key").foregroundStyle(.secondary).lineLimit(1)
            }
        case .paste:
            VStack(alignment: .leading, spacing: 6) {
                TextEditor(text: $pasted)
                    .font(.caption.monospaced())
                    .frame(height: 90)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(.quaternary))
                    .overlay(alignment: .topLeading) {
                        if pasted.isEmpty {
                            Text("-----BEGIN PGP PUBLIC KEY BLOCK-----").font(.caption.monospaced())
                                .foregroundStyle(.tertiary).padding(6).allowsHitTesting(false)
                        }
                    }
                HStack {
                    Button("Paste from Clipboard") {
                        pasted = NSPasteboard.general.string(forType: .string) ?? ""
                        Task { await load(Data(pasted.utf8)) }
                    }
                    Button("Show Key") { Task { await load(Data(pasted.utf8)) } }
                        .disabled(pasted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        case .email:
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    TextField("Email", text: $email, prompt: Text("alex@example.com"))
                        .autocorrectionDisabled()
                        .onSubmit(lookUp)
                    Button("Look Up", action: lookUp)
                        .disabled(email.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                Text("Asks the address’s mail domain for the key (Web Key Directory, over https). The domain learns that someone looked up this address; nothing else is sent, and no key server is used.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var newKeys: [Recipients.PublicKey] { preview?.keys.filter { !known.contains($0.fingerprint) } ?? [] }

    private func previewList(_ preview: KeyImport.Preview) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            List(preview.keys) { key in
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(key.name).font(.headline)
                        Spacer()
                        if known.contains(key.fingerprint) { badge("Already imported", .secondary) }
                        if !key.isUsable { badge("Can’t encrypt", .red) }
                    }
                    ForEach(key.userIDs.dropFirst(), id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
                    Text(KeyImport.grouped(key.fingerprint))
                        .font(.body.monospaced())
                        .textSelection(.enabled)
                }
                .padding(.vertical, 2)
            }
            .frame(minHeight: 110)
            Toggle("I checked this fingerprint with its owner (in person, by phone, or another channel I trust)", isOn: $checkedFingerprint)
                .toggleStyle(.checkbox)
                .disabled(newKeys.isEmpty)
            Text("Anyone can publish a key with someone else’s name on it. Compare the whole fingerprint before you share a folder with it. gpg encrypts only to keys you’ve signed, so afterwards run gpg --lsign-key followed by the fingerprint in Terminal.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func badge(_ text: String, _ color: Color) -> some View {
        Text(text).font(.caption2.weight(.medium))
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }

    private func reset() {
        preview = nil
        problem = nil
        checkedFingerprint = false
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = "Choose a file holding a public key."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        reset()
        fileName = url.lastPathComponent
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard size <= KeyImport.maxBytes else { problem = KeyImport.ImportError.tooLarge.localizedDescription; return }
        guard let data = try? Data(contentsOf: url) else { problem = "Couldn’t read \(url.lastPathComponent)."; return }
        Task { await load(data) }
    }

    private func load(_ data: Data) async {
        reset()
        await working { try await KeyImport.preview(data, configuration: model.configuration) }
    }

    private func lookUp() {
        reset()
        let email = email
        let configuration = model.configuration
        Task { await working { try await KeyImport.lookup(email: email, configuration: configuration) } }
    }

    private func working(_ body: () async throws -> KeyImport.Preview) async {
        isWorking = true
        defer { isWorking = false }
        do {
            preview = try await body()
        } catch {
            problem = [error.localizedDescription, (error as? LocalizedError)?.recoverySuggestion].compactMap { $0 }.joined(separator: " ")
        }
    }

    private func runImport() {
        guard let preview else { return }
        let configuration = model.configuration
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                let imported = try await KeyImport.importKeys(preview, configuration: configuration)
                onImport(imported)
                dismiss()
            } catch {
                problem = [error.localizedDescription, (error as? LocalizedError)?.recoverySuggestion].compactMap { $0 }.joined(separator: " ")
            }
        }
    }
}

/// Replaces one key with another in every `.gpg-id` that names it, then re-encrypts those folders
/// one by one (`AppModel.replaceKey`). The plan is shown before anything runs.
struct KeyRotationSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var keys: [Recipients.PublicKey]?
    @State private var inUse: [Recipients.PublicKey] = []
    @State private var oldKey: String?
    @State private var newKey: String?
    @State private var plan: [KeyRotation.Change] = []
    @State private var acceptLosingAccess = false
    @State private var isWorking = false
    @State private var currentFolder: Int?
    @State private var problem: String?
    @State private var showImport = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Replace a Key").font(.title2.bold())
            Text("Swap one key for another in every folder that’s encrypted for it, for example when you or a teammate move to a new key. Each folder is re-encrypted with pass and committed.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)

            if let keys {
                Form {
                    Picker("Replace", selection: $oldKey) {
                        Text("Choose a key").tag(String?.none)
                        ForEach(inUse) { key in Text(label(key)).tag(Optional(key.fingerprint)) }
                    }
                    Picker("With", selection: $newKey) {
                        Text("Choose a key").tag(String?.none)
                        ForEach(candidates(keys)) { key in Text(label(key)).tag(Optional(key.fingerprint)) }
                    }
                }
                .formStyle(.grouped)
                .frame(height: 120)
                .disabled(isWorking)

                List {
                    Section(plan.isEmpty ? "Folders" : "\(plan.count) folder\(plan.count == 1 ? "" : "s") to re-encrypt") {
                        if plan.isEmpty {
                            Text(oldKey == nil || newKey == nil ? "Choose both keys to see which folders change."
                                 : "No folder is encrypted for that key.").foregroundStyle(.secondary)
                        }
                        ForEach(Array(plan.enumerated()), id: \.element.id) { index, change in
                            HStack {
                                Image(systemName: icon(index)).foregroundStyle(index == currentFolder ? Color.accentColor : .secondary)
                                Text(change.folder.isEmpty ? "Top level" : change.folder)
                                Spacer()
                                Text("\(change.entries) entr\(change.entries == 1 ? "y" : "ies")").foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            warnings
            if let problem {
                Label(problem, systemImage: "xmark.octagon.fill").foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            HStack {
                Button("Import a Key…") { showImport = true }.disabled(isWorking)
                if isWorking, let index = currentFolder, let progress = model.reencryptProgress {
                    ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1))).frame(width: 100)
                    Text("Folder \(index + 1) of \(plan.count): \(progress.done) of \(progress.total)").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isWorking)
                Button("Replace Key", action: run)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canRun)
            }
        }
        .padding(20)
        .frame(width: 620, height: 600)
        .interactiveDismissDisabled(isWorking)
        .task { await load() }
        .onChange(of: oldKey) { updatePlan() }
        .onChange(of: newKey) { updatePlan() }
        .sheet(isPresented: $showImport) {
            ImportKeySheet { imported in
                Task {
                    await load()
                    if let first = imported.first, keys?.contains(where: { $0.fingerprint == first && $0.isUsable }) == true {
                        newKey = first
                    }
                }
            }
        }
    }

    private func label(_ key: Recipients.PublicKey) -> String {
        "\(key.name) (\(key.shortID))\(key.isYours ? " · you" : "")"
    }

    private func candidates(_ keys: [Recipients.PublicKey]) -> [Recipients.PublicKey] {
        keys.filter { $0.isUsable && $0.fingerprint != oldKey }
            .sorted { ($0.isYours ? 0 : 1, $0.name) < ($1.isYours ? 0 : 1, $1.name) }
    }

    private func icon(_ index: Int) -> String {
        guard isWorking || currentFolder != nil, let current = currentFolder else { return "folder" }
        return index < current ? "checkmark.circle.fill" : index == current ? "arrow.triangle.2.circlepath" : "folder"
    }

    private var chosenNew: Recipients.PublicKey? { keys?.first { $0.fingerprint == newKey } }

    /// Folders where, after the change, none of the keys is yours.
    private var foldersYouLose: [String] {
        guard let keys else { return [] }
        return plan.filter { change in
            !change.recipients.contains { Recipients.key(for: $0, in: keys)?.isYours == true }
        }.map { $0.folder.isEmpty ? "the top level" : $0.folder }
    }

    @ViewBuilder private var warnings: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !plan.isEmpty {
                if let chosenNew, !chosenNew.isTrusted {
                    Label("gpg won’t encrypt to \(chosenNew.name) until you sign the key. Check its fingerprint with its owner, then run gpg --lsign-key \(chosenNew.fingerprint) in Terminal.",
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .textSelection(.enabled)
                }
                if !foldersYouLose.isEmpty {
                    Label("None of your keys will be able to read \(foldersYouLose.joined(separator: ", ")) on this Mac.",
                          systemImage: "exclamationmark.octagon.fill")
                        .foregroundStyle(.red)
                    Toggle("I understand, and someone else will keep access", isOn: $acceptLosingAccess)
                        .toggleStyle(.checkbox)
                }
                Text("Earlier versions in git history stay encrypted for the old key, and copies made before stay readable with it. If the old key was lost or stolen, revoke it too, and change the passwords it protected.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var canRun: Bool {
        guard !isWorking, !plan.isEmpty, model.canChangeRecipients, let chosenNew, chosenNew.isUsable else { return false }
        return foldersYouLose.isEmpty || acceptLosingAccess
    }

    private func load() async {
        let found = await Recipients.publicKeys(configuration: model.configuration)
        inUse = KeyRotation.keysInUse(storeRoot: model.configuration.storeURL, keys: found)
        keys = found
        updatePlan()
    }

    private func updatePlan() {
        acceptLosingAccess = false
        guard let keys, let old = keys.first(where: { $0.fingerprint == oldKey }),
              let new = keys.first(where: { $0.fingerprint == newKey }) else { plan = []; return }
        plan = KeyRotation.plan(replacing: old, with: new, keys: keys, storeRoot: model.configuration.storeURL)
    }

    private func run() {
        problem = nil
        isWorking = true
        currentFolder = 0
        let plan = plan
        Task {
            defer {
                isWorking = false
                currentFolder = nil
            }
            do {
                try await model.replaceKey(plan) { index in currentFolder = index }
                dismiss()
            } catch is CancellationError {
            } catch {
                problem = [error.localizedDescription, (error as? LocalizedError)?.recoverySuggestion]
                    .compactMap { $0 }.joined(separator: " ")
                await load() // only the folders still to do
            }
        }
    }
}
