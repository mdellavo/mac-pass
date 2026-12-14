import AppKit
import Carbon.HIToolbox
import PassCore
import SwiftUI

// MARK: - Shared search-and-copy view

/// Type to search, ↩ copies the password, ⌥↩ the username, ⌘↩ opens the entry in the main
/// window, esc closes. Used by the menu bar panel and the global Quick Access panel.
struct QuickAccessView: View {
    @Environment(AppModel.self) private var model
    /// Closes the containing panel.
    let onDismiss: () -> Void
    var showsFooter = false

    @State private var query = ""
    @State private var highlighted: StoreNode.ID?
    @State private var status: Status?
    @FocusState private var searchFocused: Bool

    enum Status: Equatable {
        case working(String)
        case done(String)
        case failed(String)
    }

    private var results: [StoreNode] {
        let entries = model.snapshot?.entries ?? []
        if query.trimmingCharacters(in: .whitespaces).isEmpty { return model.quickAccessSuggestions }
        return StoreSearch.search(entries, query: query).prefix(50).map(\.node)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search passwords", text: $query)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .focused($searchFocused)
                    .onKeyPress(.downArrow) { move(1); return .handled }
                    .onKeyPress(.upArrow) { move(-1); return .handled }
                    .onKeyPress(.escape) { onDismiss(); return .handled }
                    .onKeyPress(keys: [.return]) { press in
                        guard let node = currentNode else { return .handled }
                        if press.modifiers.contains(.command) { open(node) }
                        else if press.modifiers.contains(.shift) { autoType(node) }
                        else if press.modifiers.contains(.option) { copy(node, .username) }
                        else if press.modifiers.contains(.control) { copy(node, .oneTimeCode) }
                        else { copy(node, .password) }
                        return .handled
                    }
            }
            .padding(12)

            Divider()

            ScrollViewReader { proxy in
                List(results, selection: $highlighted) { node in
                    QuickAccessRow(node: node,
                                   onCopyPassword: { copy(node, .password) },
                                   onCopyUsername: { copy(node, .username) },
                                   onAutoType: { autoType(node) },
                                   onOpen: { open(node) })
                        .tag(node.id)
                        .id(node.id)
                }
                .listStyle(.plain)
                .onChange(of: highlighted) { if let highlighted { proxy.scrollTo(highlighted) } }
                .overlay {
                    if results.isEmpty {
                        Text(query.isEmpty ? "Type to search \(model.snapshot?.entries.count ?? 0) entries.\nFavorites and recent entries appear here."
                             : SearchQuery.parse(query).needsContent ? "Filters such as user: and tag: work in the main window’s search."
                             : "No matches")
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Divider()
            footer
        }
        .onAppear {
            searchFocused = true
            highlighted = results.first?.id
        }
        .onChange(of: query) { highlighted = results.first?.id }
        .onChange(of: model.demoQuickQuery) {
            if let demo = model.demoQuickQuery { query = demo }
        }
    }

    @ViewBuilder private var footer: some View {
        HStack(spacing: 12) {
            switch status {
            case .working(let text):
                ProgressView().controlSize(.small)
                Text(text)
            case .done(let text):
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text(text)
            case .failed(let text):
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(text).lineLimit(2)
            case nil:
                Text(showsFooter ? "↩ copy password · ⇧↩ type" : "↩ password · ⌥↩ username · ⌃↩ code · ⇧↩ type · ⌘↩ open")
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .help("↩ copies the password, ⌥↩ the username, ⌃↩ the one-time code; ⇧↩ types the login into \(model.autoTypeTargetName ?? "the app you were using"); ⌘↩ opens the entry")
            }
            Spacer()
            if showsFooter {
                Button("Open Window") { model.showMainWindow(); onDismiss() }
                    .keyboardShortcut("o")
                    .help("Open the Pass for macOS window (⌘O)")
                Menu {
                    Button("Lock") { model.lock(.manual) }
                        .disabled(!model.hasDecryptedContent)
                    Button("Refresh") { Task { await model.refresh() } }
                    SettingsLink { Text("Settings…") }
                    Divider()
                    Button("Quit Pass for macOS") { NSApp.terminate(nil) }
                        .keyboardShortcut("q")
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var currentNode: StoreNode? {
        results.first { $0.id == highlighted } ?? results.first
    }

    private func move(_ delta: Int) {
        let list = results
        guard !list.isEmpty else { return }
        let index = list.firstIndex { $0.id == highlighted } ?? -1
        highlighted = list[min(max(index + delta, 0), list.count - 1)].id
    }

    private func copy(_ node: StoreNode, _ field: AppModel.QuickCopyField) {
        status = .working("Decrypting \(node.name)…")
        Task {
            do {
                let label = try await model.quickCopy(node, field)
                status = .done("\(label) copied")
                try? await Task.sleep(for: .milliseconds(600))
                onDismiss()
            } catch is CancellationError {
                status = nil
            } catch {
                status = .failed(error.localizedDescription)
            }
        }
    }

    private func autoType(_ node: StoreNode) {
        status = .working("Decrypting \(node.name)…")
        Task {
            do {
                try await model.quickAutoType(node) {
                    status = nil
                    onDismiss()
                }
            } catch is CancellationError {
                status = nil
            } catch {
                status = .failed(error.localizedDescription)
            }
        }
    }

    private func open(_ node: StoreNode) {
        model.open(node.id)
        onDismiss()
    }
}

struct QuickAccessRow: View {
    let node: StoreNode
    let onCopyPassword: () -> Void
    let onCopyUsername: () -> Void
    let onAutoType: () -> Void
    let onOpen: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack {
            Image(systemName: "key").foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(node.name)
                if !node.parentPath.isEmpty {
                    Text(node.parentPath).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if hovering {
                Button(action: onCopyUsername) { Image(systemName: "person") }
                    .help("Copy username (⌥↩)")
                Button(action: onCopyPassword) { Image(systemName: "key.horizontal") }
                    .help("Copy password (↩)")
                Button(action: onAutoType) { Image(systemName: "keyboard") }
                    .help("Auto-Type (⇧↩)")
                Button(action: onOpen) { Image(systemName: "arrow.up.forward.app") }
                    .help("Open in Pass for macOS (⌘↩)")
            }
        }
        .buttonStyle(.borderless)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(count: 2, perform: onCopyPassword)
    }
}

// MARK: - Menu bar

struct MenuBarContent: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        QuickAccessView(onDismiss: { dismiss() }, showsFooter: true)
            .frame(width: 380, height: 420)
    }
}

// MARK: - Global Quick Access panel

/// A floating search panel shown by the global hotkey. It is non-activating: the app you were
/// in stays frontmost, so the copied password can go straight back into it.
@MainActor
final class QuickAccessPanelController: NSObject, NSWindowDelegate {
    private weak var model: AppModel?
    private var panel: NSPanel?

    init(model: AppModel) {
        self.model = model
    }

    func toggle() {
        if panel?.isVisible == true { close() } else { show() }
    }

    func show() {
        guard let model else { return }
        let panel = self.panel ?? makePanel()
        self.panel = panel
        // A fresh view each time resets the query and selection.
        panel.contentView = NSHostingView(rootView:
            QuickAccessView(onDismiss: { [weak self] in self?.close() })
                .environment(model)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea()) // fill the panel, including under the hidden title bar
        panel.setContentSize(NSSize(width: 560, height: 380))

        if let screen = NSScreen.main {
            let frame = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: frame.midX - panel.frame.width / 2,
                                         y: frame.minY + frame.height * 0.62))
        }
        panel.makeKeyAndOrderFront(nil)
    }

    func close() {
        panel?.orderOut(nil)
        panel?.contentView = nil
    }

    func windowDidResignKey(_ notification: Notification) {
        // Stay open while a decryption (and its pinentry prompt) is in progress.
        if model?.quickAccessBusy != true { close() }
    }

    private func makePanel() -> NSPanel {
        let panel = KeyablePanel(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 380),
            styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView],
            backing: .buffered, defer: false)
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            panel.standardWindowButton(button)?.isHidden = true
        }
        panel.delegate = self
        return panel
    }
}

/// Borderless-style panels refuse key status by default; the search field needs it.
private final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

// MARK: - Global hotkey

/// Preset shortcuts for Quick Access.
enum HotKeyPreset: String, CaseIterable, Identifiable {
    case off, shiftCommandSpace, optionSpace, controlOptionSpace, shiftCommandBackslash

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: "Off"
        case .shiftCommandSpace: "⇧⌘Space"
        case .optionSpace: "⌥Space"
        case .controlOptionSpace: "⌃⌥Space"
        case .shiftCommandBackslash: "⇧⌘\\"
        }
    }

    /// Carbon key code and modifier mask.
    var carbon: (keyCode: UInt32, modifiers: UInt32)? {
        switch self {
        case .off: nil
        case .shiftCommandSpace: (UInt32(kVK_Space), UInt32(shiftKey | cmdKey))
        case .optionSpace: (UInt32(kVK_Space), UInt32(optionKey))
        case .controlOptionSpace: (UInt32(kVK_Space), UInt32(controlKey | optionKey))
        case .shiftCommandBackslash: (UInt32(kVK_ANSI_Backslash), UInt32(shiftKey | cmdKey))
        }
    }
}

/// A system-wide shortcut via Carbon `RegisterEventHotKey`, which needs no Accessibility permission.
@MainActor
final class GlobalHotKey {
    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private let action: @MainActor () -> Void

    init(action: @escaping @MainActor () -> Void) {
        self.action = action
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, userData in
            guard let userData else { return noErr }
            let hotKey = Unmanaged<GlobalHotKey>.fromOpaque(userData).takeUnretainedValue()
            MainActor.assumeIsolated { hotKey.action() } // Carbon delivers on the main thread
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handlerRef)
    }

    /// Registers `preset`, replacing any previous shortcut. Returns false if the system refused
    /// (usually because another app already owns that shortcut).
    @discardableResult
    func register(_ preset: HotKeyPreset) -> Bool {
        unregister()
        guard let (keyCode, modifiers) = preset.carbon else { return true }
        let id = EventHotKeyID(signature: OSType(0x4D50_5353), id: 1) // 'MPSS'
        return RegisterEventHotKey(keyCode, modifiers, id, GetApplicationEventTarget(), 0, &hotKeyRef) == noErr
    }

    func unregister() {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        hotKeyRef = nil
    }
}
