import AppKit
import PassCore
import SwiftUI

/// The stores to switch between, for the sidebar's switcher and the File ▸ Switch Store menu.
/// The model is passed in: menu commands don't get the SwiftUI environment.
struct StoreSwitcherItems: View {
    let model: AppModel
    var withShortcuts = false

    var body: some View {
        ForEach(Array(model.storeList.stores.enumerated()), id: \.element.id) { index, store in
            let button = Button {
                model.switchStore(to: store)
            } label: {
                if store.path == model.currentStore.path {
                    Label(store.name, systemImage: "checkmark")
                } else {
                    Text(store.name)
                }
            }
            .disabled(!model.canSwitchStore)
            if withShortcuts, index < 9 {
                button.keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: [.command, .control])
            } else {
                button
            }
        }
        Divider()
        Button("Add Existing Store…") { StoreSwitcherItems.chooseExistingStore(model) }
            .disabled(!model.canSwitchStore)
        Button("Create or Clone a Store…") {
            model.showMainWindow()
            model.showStoreSetup = true
        }
        .disabled(!model.canSwitchStore)
        SettingsLink { Text("Manage Stores…") }
    }

    /// Picks a folder that already holds a store, adds it to the list and switches to it.
    @MainActor static func chooseExistingStore(_ model: AppModel) {
        let panel = NSOpenPanel()
        panel.title = "Choose a Password Store"
        panel.prompt = "Add Store"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.showsHiddenFiles = true // ~/.password-store is hidden
        panel.directoryURL = model.configuration.storeURL.deletingLastPathComponent()
        if panel.runModal() == .OK, let url = panel.url {
            model.addExistingStore(at: url)
        }
    }
}

/// The store list in Settings: rename, reorder, switch, add and forget stores.
struct StoreListSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Section {
            ForEach(model.storeList.stores) { store in
                StoreListRow(store: store)
            }
            .onMove { model.moveStores(fromOffsets: $0, toOffset: $1) }
            HStack {
                Button("Add Existing Store…") { StoreSwitcherItems.chooseExistingStore(model) }
                Button("Create or Clone a Store…") {
                    model.showMainWindow()
                    model.showStoreSetup = true
                }
            }
            .disabled(!model.canSwitchStore)
        } header: {
            Text("Password Stores")
        } footer: {
            SettingsFooter("Switch with File ▸ Switch Store (⌃⌘1 to ⌃⌘9) or the menu above the tree. Each store keeps its own favorites and recents; other settings are shared. Removing a store here only takes it off the list: its folder stays where it is.")
        }
    }
}

private struct StoreListRow: View {
    @Environment(AppModel.self) private var model
    let store: StoreList.Store
    @State private var name = ""

    var body: some View {
        let isCurrent = store.path == model.currentStore.path
        HStack(spacing: 10) {
            Image(systemName: isCurrent ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(isCurrent ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                .help(isCurrent ? "Shown now" : "")
            VStack(alignment: .leading, spacing: 2) {
                TextField("", text: $name, prompt: Text("Name"))
                    .labelsHidden()
                    .textFieldStyle(.plain)
                    .multilineTextAlignment(.leading)
                    .font(.body.weight(.medium))
                    .onSubmit { model.renameStore(store, to: name) }
                Text(location)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(location)
            }
            Spacer()
            if isCurrent {
                Text("Shown now").font(.caption).foregroundStyle(.secondary)
            } else {
                Button("Switch") { model.switchStore(to: store) }
                    .disabled(!model.canSwitchStore)
                Button { model.removeStore(store) } label: { Image(systemName: "minus.circle") }
                    .buttonStyle(.borderless)
                    .help("Remove from the list (the folder stays)")
                    .accessibilityLabel("Remove \(store.name) from the list")
            }
        }
        .onAppear { name = store.name }
        .onChange(of: store.name) { name = store.name }
    }

    private var location: String {
        let url = store.url(defaultStore: PassConfiguration.defaultStoreURL())
        let path = (url.path as NSString).abbreviatingWithTildeInPath
        return store.path.isEmpty ? "\(path) (pass’s default)" : path
    }
}
