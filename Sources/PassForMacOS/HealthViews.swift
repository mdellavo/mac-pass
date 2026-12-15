import AppKit
import PassCore
import SwiftUI

// MARK: - Health report window

struct HealthReportView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            BreachCheckControls()
                .padding(12)
        }
        .frame(minWidth: 520, minHeight: 420)
    }

    @ViewBuilder private var content: some View {
        switch model.health {
        case .idle:
            ContentUnavailableView {
                Label("Health Report", systemImage: "stethoscope")
            } description: {
                Text("Finds weak, reused, old and expired passwords, sites that offer one-time codes you haven't set up, plain http addresses, and entries encrypted for other keys than their folder's. Every entry is decrypted on this Mac to check it; the report keeps entry names only and is cleared when Pass for macOS locks.")
            } actions: {
                Button("Check Passwords") { model.startHealthReport() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.snapshot?.entries.isEmpty ?? true)
            }
        case .running(let progress):
            VStack(spacing: 12) {
                switch progress {
                case .decrypting(let done, let total):
                    ProgressView(value: Double(done), total: Double(max(total, 1))) {
                        Text("Checking \(done) of \(total) entries…")
                    }
                case .checkingBreaches(let done, let total):
                    ProgressView(value: Double(done), total: Double(max(total, 1))) {
                        Text(BreachCheck.current == .online ? "Asking Have I Been Pwned…" : "Searching the breach file…")
                    }
                case .checkingKeys:
                    ProgressView { Text("Checking which keys entries are encrypted for…") }
                }
                Button("Cancel") { model.cancelHealthReport() }
            }
            .frame(maxWidth: 320)
        case .failed(let message):
            ContentUnavailableView {
                Label("Can't Check", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("Try Again") { model.startHealthReport() }
            }
        case .finished(let report):
            HealthReportList(report: report)
        }
    }
}

struct HealthReportList: View {
    @Environment(AppModel.self) private var model
    let report: HealthReport

    var body: some View {
        let counts = report.issueCounts
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(report.findings.isEmpty ? (report.keyWarnings.isEmpty ? "No problems found" : "A key needs attention")
                         : "\(report.findings.count) of \(report.checked) entries need attention")
                        .font(.headline)
                    Text(summary).font(.caption).foregroundStyle(.secondary)
                    if let error = report.breachError {
                        Label(error, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                    }
                }
                Spacer()
                Button("Check Again") { model.startHealthReport() }
            }
            .padding(12)
            Divider()
            if report.findings.isEmpty && report.keyWarnings.isEmpty {
                ContentUnavailableView("No Problems Found", systemImage: "checkmark.seal",
                                       description: Text("Nothing weak, reused, old, expired or on plain http."))
            } else {
                List {
                    if !report.keyWarnings.isEmpty {
                        Section {
                            ForEach(report.keyWarnings) { warning in
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(warning.summary())
                                    Text(warning.expires.formatted(date: .long, time: .omitted) + " · " + warning.name)
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        } header: {
                            HStack {
                                Label("Keys expiring", systemImage: "calendar.badge.exclamationmark").foregroundStyle(.red)
                                Spacer()
                                Text("\(report.keyWarnings.count)").monospacedDigit().foregroundStyle(.secondary)
                            }
                        } footer: {
                            HStack(alignment: .firstTextBaseline) {
                                Text("Once a key expires, gpg won’t encrypt for it, so pass can’t save entries in the folders that use it. Reading still works.")
                                    .font(.caption).foregroundStyle(.secondary)
                                Button("Show How to Fix…") {
                                    model.showMainWindow()
                                    model.showDiagnostics = true
                                }.controlSize(.small)
                            }
                        }
                    }
                    ForEach(HealthIssue.allCases.filter { counts[$0] != nil }) { issue in
                        Section {
                            ForEach(report.findings(with: issue)) { finding in
                                HealthFindingRow(finding: finding, issue: issue)
                            }
                        } header: {
                            HStack {
                                Label(issue.title, systemImage: issue.symbol).foregroundStyle(issue.tint)
                                Spacer()
                                Text("\(counts[issue] ?? 0)").monospacedDigit().foregroundStyle(.secondary)
                            }
                        } footer: {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(issue.explanation).font(.caption).foregroundStyle(.secondary)
                                if issue == .wrongKeys { ReencryptButtons(report: report) }
                            }
                        }
                    }
                }
            }
        }
    }

    private var summary: String {
        var parts = ["Checked \(report.date.formatted(date: .omitted, time: .shortened))"]
        if report.binary > 0 { parts.append("\(report.binary) file\(report.binary == 1 ? "" : "s") skipped") }
        if report.failures > 0 { parts.append("\(report.failures) couldn't be decrypted") }
        parts.append(report.breachChecked ? "breach check done" : "no breach check")
        return parts.joined(separator: " · ")
    }
}

/// One button per folder whose entries don't match its `.gpg-id`: `pass init -p` with the keys it
/// already names, after a confirmation (pass decrypts each entry, so gpg may ask for the passphrase).
private struct ReencryptButtons: View {
    @Environment(AppModel.self) private var model
    let report: HealthReport
    @State private var confirming: String?
    @State private var problem: String?
    @State private var isWorking = false

    var body: some View {
        let folders = Array(Set(report.findings(with: .wrongKeys).compactMap { report.keyFolders[$0.node.path] })).sorted()
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                ForEach(folders, id: \.self) { folder in
                    Button("Re-encrypt \(name(folder))") { confirming = folder }
                        .disabled(isWorking || !model.canChangeRecipients)
                }
                if isWorking, let progress = model.reencryptProgress {
                    ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1))).frame(width: 100)
                }
            }
            if let problem { Text(problem).font(.caption).foregroundStyle(.red).textSelection(.enabled) }
        }
        .confirmationDialog("Re-encrypt \(name(confirming ?? ""))?", isPresented: Binding(
            get: { confirming != nil }, set: { if !$0 { confirming = nil } })) {
            Button("Re-encrypt") { if let folder = confirming { run(folder) } }
        } message: {
            Text("pass decrypts every entry there and encrypts it again for exactly the keys in its .gpg-id, then commits. gpg may ask for your passphrase. Anyone who had a copy before keeps that copy.")
        }
    }

    private func name(_ folder: String) -> String { folder.isEmpty ? "Top Level" : "“\(folder)”" }

    private func run(_ folder: String) {
        problem = nil
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                try await model.reencryptFolder(folder)
            } catch is CancellationError {
            } catch {
                problem = [error.localizedDescription, (error as? LocalizedError)?.recoverySuggestion]
                    .compactMap { $0 }.joined(separator: " ")
            }
        }
    }
}

struct HealthFindingRow: View {
    @Environment(AppModel.self) private var model
    let finding: HealthFinding
    let issue: HealthIssue

    var body: some View {
        Button { model.open(finding.node.id) } label: {
            HStack(spacing: 8) {
                SiteIconImage(node: finding.node)
                VStack(alignment: .leading, spacing: 1) {
                    Text(finding.node.path)
                    Text(finding.issues[issue] ?? "").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if issue == .reused, let group = finding.reuseGroup {
                    Text("Group \(group)")
                        .font(.caption.monospacedDigit())
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(.quaternary, in: Capsule())
                }
                let others = finding.issues.keys.filter { $0 != issue }.sorted()
                ForEach(others) { other in
                    Image(systemName: other.symbol).foregroundStyle(other.tint).help(other.title)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Open \(finding.node.path)")
    }
}

extension HealthIssue {
    var symbol: String {
        switch self {
        case .breached: "exclamationmark.shield.fill"
        case .wrongKeys: "key.horizontal"
        case .reused: "square.on.square"
        case .weak: "lock.open"
        case .expired: "calendar.badge.exclamationmark"
        case .expiringSoon: "calendar.badge.clock"
        case .old: "clock.arrow.circlepath"
        case .insecureURL: "network.slash"
        case .missingTwoFactor: "123.rectangle"
        }
    }

    var tint: Color {
        switch self {
        case .breached, .reused, .expired: .red
        case .weak, .insecureURL, .wrongKeys: .orange
        case .expiringSoon, .old: .yellow
        case .missingTwoFactor: .blue
        }
    }
}

/// The breach check choice, with exactly what each option sends.
struct BreachCheckControls: View {
    @Environment(AppModel.self) private var model
    @AppStorage(SettingsKey.breachCheck) private var breachCheck = BreachCheck.off.rawValue
    @AppStorage(SettingsKey.breachFile) private var breachFile = ""
    @State private var fileError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("Breach check", selection: $breachCheck) {
                ForEach(BreachCheck.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .pickerStyle(.segmented)
            .disabled(model.health.isRunning)
            switch BreachCheck(rawValue: breachCheck) ?? .off {
            case .off:
                Text("Passwords aren't compared with known breaches. Nothing is sent anywhere.")
            case .online:
                Text("Sends the first 5 characters of each password's SHA-1 hash to api.pwnedpasswords.com and compares the rest on this Mac. Responses are padded. Passwords, full hashes and entry names never leave the Mac.")
            case .offline:
                HStack {
                    Text(breachFile.isEmpty ? "No file chosen" : (breachFile as NSString).lastPathComponent)
                        .lineLimit(1).truncationMode(.middle)
                    Button("Choose File…", action: chooseFile)
                }
                Text("Searches a downloaded Pwned Passwords file (SHA-1, ordered by hash, tens of gigabytes) on this Mac, with no network access. Get it with Have I Been Pwned's PwnedPasswordsDownloader.")
                if let fileError { Text(fileError).foregroundStyle(.red) }
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = "Choose the Pwned Passwords SHA-1 file (ordered by hash)."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try OfflinePwnedFile(url: url).validate()
            breachFile = url.path
            fileError = nil
        } catch {
            fileError = error.localizedDescription
        }
    }
}

// MARK: - Site icons

/// A site icon for entries whose site is known, with the setting on; otherwise the usual symbol.
struct SiteIconImage: View {
    @Environment(AppModel.self) private var model
    @AppStorage(SettingsKey.siteIcons) private var enabled = false
    let node: StoreNode

    var body: some View {
        let host = enabled ? model.siteHost(for: node) : nil
        Group {
            if let host, let image = model.siteIcons[host] {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 16, height: 16)
                    .clipShape(RoundedRectangle(cornerRadius: 3))
                    .accessibilityLabel(host)
            } else {
                Image(systemName: node.kind == .folder ? "folder" : "key")
            }
        }
        .task(id: host) { if let host { model.loadSiteIcon(host) } }
    }
}

// MARK: - Screen capture

/// Keeps every window of the app out of screenshots, screen recordings and screen sharing
/// (`NSWindow.sharingType = .none`) while the setting is on. Capture tools that ignore the
/// setting can still see the windows, so this is a safeguard, not a guarantee.
@MainActor
enum ScreenCaptureProtection {
    private static var observers: [NSObjectProtocol] = []

    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: SettingsKey.hideFromScreenCapture) }

    static func start() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        // Windows (sheets, popovers and panels included) are checked when they appear, become
        // key or update; the check is a cheap comparison.
        for name in [NSWindow.didUpdateNotification, NSWindow.didBecomeKeyNotification,
                     NSWindow.didChangeOcclusionStateNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { note in
                // Posted on the main queue (queue: .main), so the window is used on the main thread.
                let window = note.object as? NSWindow
                MainActor.assumeIsolated { if let window { apply(to: window) } }
            })
        }
        observers.append(center.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { applyAll() }
        })
        applyAll()
    }

    static func applyAll() {
        for window in NSApp.windows { apply(to: window) }
    }

    /// The menu bar icon's window: it shows only the icon, which is in the menu bar anyway, and
    /// keeps its own sharing type.
    static func isStatusItem(_ window: NSWindow) -> Bool {
        String(describing: type(of: window)) == "NSStatusBarWindow"
    }

    static func apply(to window: NSWindow) {
        guard !isStatusItem(window) else { return }
        let wanted: NSWindow.SharingType = isEnabled ? .none : .readOnly
        if window.sharingType != wanted { window.sharingType = wanted }
    }
}
