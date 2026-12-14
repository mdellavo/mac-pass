import AppKit
import PassCore
import SwiftUI

/// Adds a new entry or edits the open one: the password line, and every other line verbatim.
/// The draft lives in `AppModel.editorDraft` (cleared on close and lock).
struct EntryEditorSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let request: EntryEditorRequest
    @State private var name = ""
    @State private var folder = ""
    @State private var showGenerator = false
    @State private var error: String?
    @State private var saving = false
    @FocusState private var focus: Focus?
    /// Blurs the details while you're in another app, as revealed secrets hide elsewhere.
    @State private var appActive = NSApp.isActive

    private enum Focus { case name, password, details }

    private var isNew: Bool { if case .new = request { true } else { false } }

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 14) {
            switch request {
            case .new: Text("New Entry").font(.headline)
            case .edit(let node): Text("Edit “\(node.path)”").font(.headline)
            }

            Form {
                if isNew {
                    Picker("Template", selection: Binding(
                        get: { model.editorTemplateID },
                        set: { model.applyTemplate(EntryTemplate.named($0)) })) {
                        ForEach(EntryTemplate.all) { template in
                            Label(template.title, systemImage: template.symbol).tag(template.id)
                        }
                    }
                    Picker("Folder", selection: $folder) {
                        Text("Store (top level)").tag("")
                        ForEach(model.allFolders) { Text($0.path).tag($0.path) }
                    }
                    TextField("Name", text: $name, prompt: Text("github"))
                        .focused($focus, equals: .name)
                }
                LabeledContent("Password") {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Group {
                                if model.isRevealed(RevealKey.editorPassword) {
                                    TextField("Password", text: $model.editorDraft.password)
                                        .font(.system(.body, design: .monospaced))
                                } else {
                                    // Secure fields draw one dot per character. Until you click in,
                                    // show the fixed-length mask instead, so the length doesn't show.
                                    SecureField("Password", text: $model.editorDraft.password)
                                        .overlay {
                                            if focus != .password, !model.editorDraft.password.isEmpty {
                                                Text(PassEntry.mask)
                                                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                                                    .padding(.horizontal, 5)
                                                    .background(Color(nsColor: .textBackgroundColor))
                                                    .clipShape(RoundedRectangle(cornerRadius: 4))
                                                    .padding(1) // keep the field's border visible
                                                    .allowsHitTesting(false) // clicks reach the field
                                            }
                                        }
                                }
                            }
                            .focused($focus, equals: .password)
                            .labelsHidden()
                            Button {
                                model.toggleReveal(RevealKey.editorPassword)
                            } label: {
                                Image(systemName: model.isRevealed(RevealKey.editorPassword) ? "eye.slash" : "eye")
                            }
                            .buttonStyle(.borderless)
                            .help(model.isRevealed(RevealKey.editorPassword) ? "Hide password" : "Show password")
                            Button("Generate…") { showGenerator = true }
                                .popover(isPresented: $showGenerator, arrowEdge: .bottom) {
                                    GeneratorPanel(useTitle: "Use") { value in
                                        model.editorDraft.password = value
                                        showGenerator = false
                                    }
                                    .padding(16)
                                    .frame(width: 380)
                                }
                        }
                        // The estimate hints at the length, so only while editing it or revealed.
                        if focus == .password || model.isRevealed(RevealKey.editorPassword) || model.editorDraft.password.isEmpty {
                            StrengthMeter(password: model.editorDraft.password)
                        } else {
                            Text("Click the password to change it, or Generate a new one.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                LabeledContent("Details") {
                    VStack(alignment: .leading, spacing: 4) {
                        TextEditor(text: $model.editorDraft.details)
                            .font(.system(.body, design: .monospaced))
                            .focused($focus, equals: .details)
                            .blur(radius: appActive ? 0 : 8)
                            .frame(height: 150)
                            .overlay(RoundedRectangle(cornerRadius: 5).stroke(.separator))
                        Text((isNew ? "Template fields left empty are dropped; the rest is saved" : "Saved") + " exactly as written. Use “key: value” lines for fields (username:, url:, tags:, expires:), an otpauth:// line for one-time codes, and anything else for notes.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .formStyle(.columns)

            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Text("pass encrypts it for the folder’s keys and commits it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if saving { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(isNew ? "Add" : "Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(saving || (isNew && name.trimmingCharacters(in: .whitespaces).isEmpty))
            }
        }
        .padding(20)
        .frame(width: 560)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in appActive = false }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in appActive = true }
        .onAppear {
            if case .new(let folder) = request { self.folder = folder }
            focus = isNew ? .name : .details
        }
    }

    private func save() {
        saving = true
        error = nil
        Task {
            defer { saving = false }
            do {
                try await model.saveEntry(named: name, in: folder)
            } catch {
                self.error = [error.localizedDescription, (error as? LocalizedError)?.recoverySuggestion]
                    .compactMap { $0 }.joined(separator: " ")
            }
        }
    }
}

/// A bar and label for a typed password's estimated strength.
struct StrengthMeter: View {
    let password: String

    var body: some View {
        let (strength, bits) = PasswordStrength.estimate(password)
        HStack(spacing: 6) {
            ProgressView(value: min(bits, 100), total: 100)
                .tint(color(strength))
                .frame(width: 120)
            Text(strength == .empty ? "No password" : "\(label(strength)) · about \(Int(bits)) bits (estimate)")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func label(_ strength: PasswordStrength) -> String {
        switch strength {
        case .empty: ""
        case .weak: "Weak"
        case .fair: "Fair"
        case .good: "Good"
        case .strong: "Strong"
        }
    }

    private func color(_ strength: PasswordStrength) -> Color {
        switch strength {
        case .empty, .weak: .red
        case .fair: .orange
        case .good: .yellow
        case .strong: .green
        }
    }
}

/// Password or passphrase generator: options, a preview and its strength in bits. The value
/// lives in `AppModel.generatedValue`. It is shown in full on purpose: it is new, not stored yet,
/// and you need to see a passphrase to judge it.
struct GeneratorPanel: View {
    @Environment(AppModel.self) private var model
    /// The button that takes the value; nil when the container shows its own buttons.
    var useTitle: String?
    var onUse: (String) -> Void = { _ in }

    @AppStorage(GeneratorSettings.mode) private var mode = "password"
    @AppStorage(GeneratorSettings.length) private var length = 20
    @AppStorage(GeneratorSettings.uppercase) private var uppercase = true
    @AppStorage(GeneratorSettings.lowercase) private var lowercase = true
    @AppStorage(GeneratorSettings.digits) private var digits = true
    @AppStorage(GeneratorSettings.symbols) private var symbols = true
    @AppStorage(GeneratorSettings.avoidAmbiguous) private var avoidAmbiguous = false
    @AppStorage(GeneratorSettings.words) private var words = 6
    @AppStorage(GeneratorSettings.separator) private var separator = "-"
    @AppStorage(GeneratorSettings.capitalize) private var capitalize = false
    @AppStorage(GeneratorSettings.includeNumber) private var includeNumber = false
    @State private var bits = 0.0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Kind", selection: $mode) {
                Text("Password").tag("password")
                Text("Passphrase").tag("passphrase")
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            Text(model.generatedValue)
                .font(.system(.title3, design: .monospaced))
                .textSelection(.enabled)
                .lineLimit(3)
                .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 6).fill(.quaternary))

            HStack {
                Text("\(Int(bits)) bits · \(Self.rating(bits))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button { bits = model.regenerate() } label: {
                    Label("Regenerate", systemImage: "arrow.clockwise")
                }
            }

            if mode == "password" {
                HStack {
                    Text("Length")
                    Slider(value: Binding(get: { Double(length) }, set: { length = Int($0) }), in: 8...64, step: 1)
                    Text("\(length)").monospacedDigit().frame(width: 28, alignment: .trailing)
                }
                HStack {
                    Toggle("A–Z", isOn: $uppercase)
                    Toggle("a–z", isOn: $lowercase)
                    Toggle("0–9", isOn: $digits)
                    Toggle("!#$", isOn: $symbols)
                }
                Toggle("Avoid look-alike characters (I l 1 O 0)", isOn: $avoidAmbiguous)
            } else {
                Stepper("Words: \(words)", value: $words, in: PassphraseGenerator.Options.wordRange)
                Picker("Separator", selection: $separator) {
                    Text("Hyphen  -").tag("-")
                    Text("Space").tag(" ")
                    Text("Period  .").tag(".")
                    Text("Underscore  _").tag("_")
                }
                Toggle("Capitalize words", isOn: $capitalize)
                Toggle("Add a number", isOn: $includeNumber)
            }

            if let useTitle {
                HStack {
                    Spacer()
                    Button(useTitle) { onUse(model.generatedValue) }
                        .keyboardShortcut(.defaultAction)
                        .disabled(model.generatedValue.isEmpty)
                }
            }
        }
        .onAppear { bits = model.regenerate() }
        .onChange(of: settingsKey) { bits = model.regenerate() }
    }

    /// Changes whenever an option changes, to regenerate.
    private var settingsKey: String {
        "\(mode)|\(length)|\(uppercase)\(lowercase)\(digits)\(symbols)\(avoidAmbiguous)|\(words)|\(separator)|\(capitalize)\(includeNumber)"
    }

    static func rating(_ bits: Double) -> String {
        switch PasswordStrength.rating(bits: bits) {
        case .empty, .weak: "weak"
        case .fair: "fair"
        case .good: "good"
        case .strong: "strong"
        }
    }
}

/// File → Generate Password…: the generator on its own, with Copy.
struct GeneratorSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Password Generator").font(.headline)
            GeneratorPanel()
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Copy") { model.copy(model.generatedValue, label: "Generated password", sensitive: true) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.generatedValue.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 420)
        .onDisappear { model.generatedValue = "" }
    }
}
