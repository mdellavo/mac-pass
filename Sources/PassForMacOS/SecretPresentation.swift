import CoreImage.CIFilterBuiltins
import PassCore
import SwiftUI

// MARK: - One-time codes

/// A live TOTP code with a countdown ring. Codes are short-lived, so they are shown without
/// masking (as other password managers do); the secret itself is never displayed.
struct OneTimeCodeRow: View {
    @Environment(AppModel.self) private var model
    let field: PassEntry.Field

    var body: some View {
        switch Result(catching: { try TOTP(field.value) }) {
        case .success(let totp):
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let code = totp.code(at: context.date)
                let remaining = totp.secondsRemaining(at: context.date)
                HStack(spacing: 10) {
                    Text(TOTP.grouped(code))
                        .font(.title3.monospacedDigit().weight(.medium))
                        .foregroundStyle(remaining <= 5 ? .orange : .primary)
                        .textSelection(.enabled)
                    CountdownRing(fraction: Double(remaining) / Double(totp.period), seconds: remaining)
                    CopyButton(value: code, label: "One-time code")
                    Menu {
                        Button("Show Setup QR Code…") {
                            model.present(field.value.lowercased().hasPrefix("otpauth://") ? field.value
                                          : "otpauth://totp/PassForMacOS?secret=\(field.value)",
                                          label: "One-time password setup", mode: .qrCode)
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("Transfer this one-time password to another authenticator")
                }
            }
        case .failure(let error):
            Text(error.localizedDescription).foregroundStyle(.secondary)
        }
    }
}

struct CountdownRing: View {
    let fraction: Double
    let seconds: Int

    var body: some View {
        ZStack {
            Circle().stroke(.quaternary, lineWidth: 3)
            Circle()
                .trim(from: 0, to: fraction)
                .stroke(seconds <= 5 ? Color.orange : Color.accentColor, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.linear(duration: 1), value: fraction)
            Text("\(seconds)").font(.system(size: 8).monospacedDigit())
        }
        .frame(width: 22, height: 22)
        .accessibilityLabel("\(seconds) seconds left")
    }
}

// MARK: - Large Type and QR code

/// Shows a secret in large characters (numbered, digits and symbols coloured) for typing on
/// another device, or as a QR code. Closes when Pass for macOS loses focus or locks.
struct LargeTypeSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let secret: PresentedSecret

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 20) {
            HStack {
                Text(secret.label).font(.headline)
                Spacer()
                Picker("Show as", selection: Binding(
                    get: { model.presentedSecret?.mode ?? secret.mode },
                    set: { model.presentedSecret?.mode = $0 })) {
                    Text("Large Type").tag(PresentedSecret.Mode.largeType)
                    Text("QR Code").tag(PresentedSecret.Mode.qrCode)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }

            switch model.presentedSecret?.mode ?? secret.mode {
            case .largeType:
                LargeTypeText(value: secret.value)
            case .qrCode:
                QRCodeImage(value: secret.value)
                    .frame(width: 260, height: 260)
                Text("Anyone who can see this code can read the \(secret.label.lowercased()).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Button("Done") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
        .padding(24)
        .frame(minWidth: 480)
    }
}

struct LargeTypeText: View {
    let value: String

    var body: some View {
        let characters = Array(value)
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 44), spacing: 4)], spacing: 10) {
                ForEach(characters.indices, id: \.self) { index in
                    let character = characters[index]
                    VStack(spacing: 2) {
                        Text(character == " " ? "␣" : String(character))
                            .font(.system(size: 40, weight: .medium, design: .monospaced))
                            .foregroundStyle(color(for: character))
                        Text("\(index + 1)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                    .frame(minWidth: 44)
                    .padding(.vertical, 4)
                    .background(index % 2 == 0 ? Color.secondary.opacity(0.08) : .clear,
                                in: RoundedRectangle(cornerRadius: 6))
                }
            }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityLabel("Password in large type")
    }

    private func color(for character: Character) -> Color {
        if character.isNumber { return .blue }
        if character.isLetter { return .primary }
        return .orange
    }
}

struct QRCodeImage: View {
    let value: String

    var body: some View {
        if let image = Self.render(value) {
            Image(decorative: image, scale: 1)
                .interpolation(.none)
                .resizable()
                .scaledToFit()
                .padding(12)
                .background(.white, in: RoundedRectangle(cornerRadius: 8))
        } else {
            Text("Couldn’t make a QR code").foregroundStyle(.secondary)
        }
    }

    static func render(_ value: String) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(value.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)) else { return nil }
        return CIContext().createCGImage(output, from: output.extent)
    }
}

// MARK: - Entry details

struct EntryDetailsSection: View {
    @Environment(AppModel.self) private var model
    let metadata: EntryMetadata

    var body: some View {
        Section("Details") {
            LabeledContent("Path") { Text(metadata.path).textSelection(.enabled) }
            if let modified = metadata.modified {
                LabeledContent("Modified") { Text(modified, format: .dateTime) }
            }
            if let commit = metadata.lastCommit {
                LabeledContent("Last change") {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(commit.subject).lineLimit(2)
                        Text("\(commit.author) · \(commit.date, format: .relative(presentation: .named)) · \(commit.hash)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            if model.entryHistory.count > 1 {
                LabeledContent("History") {
                    Button("\(model.entryHistory.count) Versions…") { model.showHistory = true }
                        .help("Show earlier versions from git (⇧⌘H)")
                }
            }
            if let recipients = metadata.recipients {
                LabeledContent("Encrypted for") {
                    HStack(alignment: .firstTextBaseline) {
                        Text(recipients.recipients.joined(separator: "\n"))
                            .multilineTextAlignment(.trailing)
                            .textSelection(.enabled)
                        Button("Change…") {
                            model.recipientsRequest = RecipientsRequest(folder: (metadata.path as NSString).deletingLastPathComponent)
                        }
                        .disabled(!model.canChangeRecipients)
                        .help("Change who can read the entries in this folder")
                    }
                }
            }
        }
    }
}

/// "⎇ main ↑1 ↓2 · 3 uncommitted · updated 2 hours ago" under the sidebar.
struct GitStatusLine: View {
    let status: GitInfo.Status

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "arrow.triangle.branch")
            Text(status.branch ?? "detached")
            if let ahead = status.ahead, let behind = status.behind, ahead + behind > 0 {
                Text("↑\(ahead) ↓\(behind)").monospacedDigit()
                    .help("\(ahead) to push, \(behind) to pull, as of the last fetch")
            }
            if status.changes > 0 {
                Text("· \(status.changes) uncommitted")
            }
            if let date = status.lastCommitDate {
                Text("· \(date, format: .relative(presentation: .named))")
                    .help("Last commit")
            }
        }
        .lineLimit(1)
    }
}
