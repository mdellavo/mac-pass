import Foundation

/// The password stores the app knows, for switching between them (say, a personal and a team
/// store). Only names and folder paths: the stores themselves stay where they are, and removing
/// one from the list never touches its files.
public struct StoreList: Codable, Equatable, Sendable {
    public struct Store: Codable, Equatable, Hashable, Identifiable, Sendable {
        public var name: String
        /// As in the `storePath` setting: `""` is pass's default (`$PASSWORD_STORE_DIR` or
        /// `~/.password-store`), anything else an absolute path.
        public var path: String
        public var id: String { path }

        public init(name: String, path: String) {
            self.name = name
            self.path = path
        }

        public func url(defaultStore: URL) -> URL {
            path.isEmpty ? defaultStore : URL(fileURLWithPath: path, isDirectory: true)
        }
    }

    public private(set) var stores: [Store]

    public init(stores: [Store] = []) { self.stores = stores }

    /// `""` for pass's default store (however it is written), otherwise an absolute,
    /// standardized path without a trailing slash.
    public static func normalize(_ path: String, defaultStore: URL) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return "" }
        let expanded = URL(fileURLWithPath: NSString(string: trimmed).expandingTildeInPath, isDirectory: true)
            .standardizedFileURL.path
        return expanded == defaultStore.standardizedFileURL.path ? "" : expanded
    }

    /// A name from the folder: `~/.password-store` → "password-store", `~/work-pass` → "work-pass".
    public static func defaultName(for url: URL) -> String {
        var name = url.standardizedFileURL.lastPathComponent
        while name.hasPrefix(".") { name.removeFirst() }
        return name.isEmpty ? "Password Store" : name
    }

    public func store(withPath path: String) -> Store? { stores.first { $0.path == path } }

    /// Adds a store (once: the same folder is never listed twice) and returns it.
    @discardableResult
    public mutating func add(path rawPath: String, name: String? = nil, defaultStore: URL) -> Store {
        let path = Self.normalize(rawPath, defaultStore: defaultStore)
        if let existing = store(withPath: path) { return existing }
        let given = name?.trimmingCharacters(in: .whitespaces) ?? ""
        let store = Store(name: given.isEmpty ? uniqueName(Self.defaultName(for: Store(name: "", path: path).url(defaultStore: defaultStore)))
                                              : given,
                          path: path)
        stores.append(store)
        return store
    }

    public mutating func remove(path: String) {
        stores.removeAll { $0.path == path }
    }

    public mutating func rename(path: String, to name: String) {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, let index = stores.firstIndex(where: { $0.path == path }) else { return }
        stores[index].name = name
    }

    public mutating func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        let moving = source.sorted().map { stores[$0] }
        var rest = stores.enumerated().filter { !source.contains($0.offset) }.map(\.element)
        let insertAt = destination - source.filter { $0 < destination }.count
        rest.insert(contentsOf: moving, at: max(0, min(insertAt, rest.count)))
        stores = rest
    }

    private func uniqueName(_ base: String) -> String {
        var name = base
        var number = 2
        while stores.contains(where: { $0.name == name }) {
            name = "\(base) \(number)"
            number += 1
        }
        return name
    }

    /// Settings that belong to one store (favorites, recents) live under their own key. pass's
    /// default store keeps the plain key, so nothing moves for people with one store.
    public static func scopedKey(_ base: String, storePath: String) -> String {
        storePath.isEmpty ? base : base + "@" + storePath
    }
}
