import AppKit
import PassCore
import SwiftUI

/// Creates a new store (`pass init`, optionally `pass git init`) or clones one from git, then
/// switches the app to it. Nothing here decrypts anything.
struct StoreSetupSheet: View {
    enum Mode: String, CaseIterable, Identifiable {
        case create = "Create a New Store"
        case clone = "Clone from Git"
        var id: Self { self }
    }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var mode = Mode.create
    @State private var location = ""
    @State private var keys: [StoreSetup.SecretKey]?
    @State private var chosenKeys: Set<String> = []
    @State private var useGit = true
    @State private var remote = ""
    @State private var isWorking = false
    @State private var problem: String?
    @State private var warnings: [String] = []
    @State private var isCreatingKey = false
    @State private var newKey: StoreSetup.NewKey?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Set Up a Password Store").font(.title2.bold())
            Picker("", selection: $mode) {
                ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .disabled(isWorking)

            Form {
                Section {
                    HStack {
                        TextField("Location", text: $location)
                        Button("Choose…", action: chooseLocation)
                    }
                } footer: {
                    Text(locationFooter).font(.caption).foregroundStyle(.secondary)
                }
                switch mode {
                case .create: createFields
                case .clone: cloneFields
                }
            }
            .formStyle(.grouped)
            .disabled(isWorking)

            if let problem {
                Label(problem, systemImage: "xmark.octagon.fill")
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            HStack {
                if isWorking {
                    ProgressView().controlSize(.small)
                    Text(mode == .create ? "Creating…" : "Cloning…").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isWorking)
                Button(mode == .create ? "Create Store" : "Clone Store", action: run)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canRun)
            }
        }
        .padding(20)
        .frame(width: 600, height: 560)
        .task {
            if location.isEmpty { location = Self.tilde(model.suggestedNewStoreURL) }
            let found = await StoreSetup.secretKeys(configuration: model.configuration)
            keys = found
            if found.count == 1 { chosenKeys = [found[0].fingerprint] }
        }
        .onChange(of: mode) { problem = nil }
        .sheet(isPresented: $isCreatingKey) {
            NewKeySheet { key in Task { await keyCreated(key) } }
        }
        .alert("Store Ready", isPresented: Binding(get: { !warnings.isEmpty }, set: { if !$0 { warnings = []; dismiss() } })) {
            Button("OK") {}
        } message: {
            Text(warnings.joined(separator: "\n\n"))
        }
    }

    @ViewBuilder private var createFields: some View {
        Section {
            if let keys {
                if keys.isEmpty {
                    Text("You have no secret key that can encrypt. Create one here, or import yours in Terminal with gpg --import, then open this again.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(keys) { key in
                        Toggle(isOn: Binding(
                            get: { chosenKeys.contains(key.fingerprint) },
                            set: { if $0 { chosenKeys.insert(key.fingerprint) } else { chosenKeys.remove(key.fingerprint) } })) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(key.name)
                                Text(key.shortID).font(.caption.monospaced()).foregroundStyle(.secondary)
                            }
                        }
                        .toggleStyle(.checkbox)
                    }
                }
                if let newKey { newKeyNote(newKey) }
                Button(keys.isEmpty ? "Create a Key…" : "Create a New Key…") { isCreatingKey = true }
                    .disabled(model.configuration.tools.gpg == nil)
            } else {
                ProgressView()
            }
        } header: {
            Text("Encrypt for")
        } footer: {
            Text("Entries are encrypted for every key you choose, so each key's owner can read them. You can add other people's public keys later with pass init in Terminal.")
                .font(.caption).foregroundStyle(.secondary)
        }
        Section {
            Toggle("Track changes with git", isOn: $useGit)
        } footer: {
            Text("Runs pass git init: every change is committed, so you get history, Recently Deleted and sync. Add a remote later to sync with other Macs.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func newKeyNote(_ key: StoreSetup.NewKey) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("Created a key for \(key.userID).", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
            Text(revocationText(key)).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
    }

    private func revocationText(_ key: StoreSetup.NewKey) -> String {
        let backup = "Back up your secret key somewhere safe (gpg --export-secret-keys --armor \(key.fingerprint)): without it, nobody can read the store."
        guard let certificate = key.revocationCertificate else { return backup }
        return backup + " gpg also saved a revocation certificate at \(Self.tilde(certificate)). Keep a copy apart from the key: it cancels the key if it's ever lost or stolen."
    }

    /// Reloads the keys and chooses the new one.
    private func keyCreated(_ key: StoreSetup.NewKey) async {
        newKey = key
        let found = await StoreSetup.secretKeys(configuration: model.configuration)
        keys = found
        if found.contains(where: { $0.fingerprint == key.fingerprint }) { chosenKeys.insert(key.fingerprint) }
    }

    @ViewBuilder private var cloneFields: some View {
        Section {
            TextField("Repository", text: $remote, prompt: Text("git@github.com:you/password-store.git"))
                .font(.body.monospaced())
                .autocorrectionDisabled()
        } header: {
            Text("Clone from")
        } footer: {
            Text("Git can't ask for a password here. For SSH, load your key into ssh-agent or the keychain first; for https, use a git credential helper. To read the entries, you need one of the secret keys the store is encrypted for.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var locationFooter: String {
        let current = Self.tilde(model.configuration.storeURL)
        let base = "The folder must be new or empty."
        return model.snapshot == nil ? base
            : base + " Pass for macOS switches to the new store; the one at \(current) stays where it is, and you can switch back in Settings."
    }

    private var locationURL: URL? {
        let path = location.trimmingCharacters(in: .whitespaces)
        guard !path.isEmpty else { return nil }
        let expanded = NSString(string: path).expandingTildeInPath
        return expanded.hasPrefix("/") ? URL(fileURLWithPath: expanded, isDirectory: true) : nil
    }

    private var canRun: Bool {
        guard !isWorking, locationURL != nil, model.storeActivity == nil else { return false }
        switch mode {
        case .create: return !chosenKeys.isEmpty && model.configuration.tools.pass != nil
        case .clone: return !remote.trimmingCharacters(in: .whitespaces).isEmpty && model.configuration.tools.git != nil
        }
    }

    private func run() {
        guard let url = locationURL else { return }
        problem = nil
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                let outcome: StoreSetup.Outcome
                switch mode {
                case .create:
                    // Keep keyring order, so the store lists keys the way gpg does.
                    let fingerprints = (keys ?? []).map(\.fingerprint).filter(chosenKeys.contains)
                    outcome = try await model.createStore(at: url, keys: fingerprints, git: useGit)
                case .clone:
                    outcome = try await model.cloneStore(from: remote, to: url)
                }
                if outcome.warnings.isEmpty { dismiss() } else { warnings = outcome.warnings }
            } catch {
                problem = [error.localizedDescription, (error as? LocalizedError)?.recoverySuggestion]
                    .compactMap { $0 }.joined(separator: " ")
            }
        }
    }

    private func chooseLocation() {
        let panel = NSSavePanel()
        panel.title = "Choose Where to Put the Store"
        panel.prompt = "Choose"
        panel.canCreateDirectories = true
        panel.showsHiddenFiles = true
        panel.nameFieldStringValue = locationURL?.lastPathComponent ?? ".password-store"
        panel.directoryURL = locationURL?.deletingLastPathComponent()
        if panel.runModal() == .OK, let url = panel.url { location = Self.tilde(url) }
    }

    static func tilde(_ url: URL) -> String { (url.path as NSString).abbreviatingWithTildeInPath }
}

/// Creates a secret key with `gpg --quick-generate-key`. gpg asks for the passphrase itself, through
/// pinentry: the app never sees it.
struct NewKeySheet: View {
    var onCreate: (StoreSetup.NewKey) -> Void

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name = NSFullUserName()
    @State private var email = ""
    @State private var expiry = StoreSetup.KeyExpiry.twoYears
    @State private var isWorking = false
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Create a Key").font(.title2.bold())
            Form {
                Section {
                    TextField("Name", text: $name)
                    TextField("Email", text: $email, prompt: Text("you@example.com"))
                        .autocorrectionDisabled()
                    Picker("Expires", selection: $expiry) {
                        ForEach(StoreSetup.KeyExpiry.allCases) { Text($0.label).tag($0) }
                    }
                } footer: {
                    Text("The name and email are public: they're how others find your key to share a folder with you. An expiry date limits the damage if you lose the key; you can extend it before then with gpg --quick-set-expire.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section {
                    Text("gpg asks for a passphrase in its own window. Choose a strong one you'll remember: it protects every password in the store, and Pass for macOS never sees it.")
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .formStyle(.grouped)
            .disabled(isWorking)

            if let problem {
                Label(problem, systemImage: "xmark.octagon.fill")
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            HStack {
                if isWorking {
                    ProgressView().controlSize(.small)
                    Text("Creating the key…").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isWorking)
                Button("Create Key", action: create)
                    .keyboardShortcut(.defaultAction)
                    .disabled(isWorking || (try? StoreSetup.userID(name: name, email: email)) == nil)
            }
        }
        .padding(20)
        .frame(width: 480, height: 420)
    }

    private func create() {
        problem = nil
        isWorking = true
        let configuration = model.configuration
        Task {
            defer { isWorking = false }
            do {
                let key = try await StoreSetup.generateKey(name: name, email: email, expiry: expiry, configuration: configuration)
                onCreate(key)
                dismiss()
            } catch {
                problem = [error.localizedDescription, (error as? LocalizedError)?.recoverySuggestion]
                    .compactMap { $0 }.joined(separator: " ")
            }
        }
    }
}
