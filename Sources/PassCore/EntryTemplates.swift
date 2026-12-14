import Foundation

/// Starting points for new entries (like 1Password's categories). They only fill in the editor:
/// the result is a plain pass entry, line 1 the password and `key: value` fields after it, so
/// other pass clients read it as usual. Fields left empty are dropped when saving.
public struct EntryTemplate: Identifiable, Sendable, Equatable {
    public let id: String
    public let title: String
    /// An SF Symbol name.
    public let symbol: String
    /// Field keys, in order. Keys the viewer treats as secret (pin, cvv, card number, …) are masked.
    public let fields: [String]
    /// Whether line 1 gets a generated password.
    public let generatesPassword: Bool
    /// A first line for the notes, if any.
    public let notes: String

    public init(id: String, title: String, symbol: String, fields: [String], generatesPassword: Bool, notes: String = "") {
        self.id = id
        self.title = title
        self.symbol = symbol
        self.fields = fields
        self.generatesPassword = generatesPassword
        self.notes = notes
    }

    /// The editor's details text: one `key: ` line per field, then the notes.
    public var details: String {
        var lines = fields.map { $0 + ": " }
        if !notes.isEmpty { lines += (lines.isEmpty ? [] : [""]) + [notes] }
        return lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
    }

    /// `details` without any template's field lines that were left empty (switching templates
    /// keeps edited details, so they can come from an earlier one). Everything else stays exactly
    /// as written.
    public static func removingEmptyFields(from details: String) -> String {
        EntryTemplate(id: "", title: "", symbol: "", fields: all.flatMap(\.fields), generatesPassword: false)
            .removingEmptyFields(from: details)
    }

    /// `details` without this template's field lines that were left empty, and without the notes
    /// line if it is unchanged. Everything else stays exactly as written.
    public func removingEmptyFields(from details: String) -> String {
        let keys = Set(fields.map { $0.lowercased() })
        var lines = details.components(separatedBy: "\n")
        lines.removeAll { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if !notes.isEmpty, trimmed == notes { return true }
            guard trimmed.hasSuffix(":") else { return false }
            return keys.contains(String(trimmed.dropLast()).trimmingCharacters(in: .whitespaces).lowercased())
        }
        // Drop blank lines the removed ones leave at the start and end.
        while let first = lines.first, first.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeFirst() }
        while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeLast() }
        return lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
    }

    public static let login = EntryTemplate(
        id: "login", title: "Login", symbol: "key", fields: ["username", "url"], generatesPassword: true)

    public static let all: [EntryTemplate] = [
        login,
        EntryTemplate(id: "card", title: "Credit Card", symbol: "creditcard",
                      fields: ["cardholder", "card number", "expires", "cvv", "pin"], generatesPassword: false),
        EntryTemplate(id: "bank", title: "Bank Account", symbol: "building.columns",
                      fields: ["bank", "account holder", "account number", "routing number", "iban", "swift", "pin"],
                      generatesPassword: false),
        EntryTemplate(id: "identity", title: "Identity", symbol: "person.text.rectangle",
                      fields: ["full name", "email", "phone", "street address", "birthday"], generatesPassword: false),
        EntryTemplate(id: "note", title: "Secure Note", symbol: "note.text", fields: [], generatesPassword: false),
        EntryTemplate(id: "wifi", title: "Wi-Fi Network", symbol: "wifi",
                      fields: ["ssid", "security"], generatesPassword: true),
        EntryTemplate(id: "server", title: "Server", symbol: "server.rack",
                      fields: ["username", "host", "port", "url"], generatesPassword: true),
        EntryTemplate(id: "database", title: "Database", symbol: "cylinder",
                      fields: ["username", "host", "port", "database", "type"], generatesPassword: true),
        EntryTemplate(id: "api", title: "API Credential", symbol: "curlybraces",
                      fields: ["username", "api key", "url", "expires"], generatesPassword: false),
        EntryTemplate(id: "license", title: "Software License", symbol: "doc.badge.gearshape",
                      fields: ["licensed to", "email", "license key", "version", "url"], generatesPassword: false),
    ]

    public static func named(_ id: String) -> EntryTemplate {
        all.first { $0.id == id } ?? login
    }
}
