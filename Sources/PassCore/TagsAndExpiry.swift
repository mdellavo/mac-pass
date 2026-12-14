import Foundation

/// Tags and expiry dates, read from ordinary fields so the entry stays plain `pass`:
///
///     tags: work, finance
///     expires: 2027-03-31
extension PassEntry {
    static let tagKeys: Set<String> = ["tags", "tag", "labels", "label"]
    static let expiryKeys: Set<String> = ["expires", "expiry", "expiration", "expire", "expiration date",
                                          "expires on", "valid until"]

    /// Tags from every tags field, split on commas or spaces, without duplicates (ignoring case).
    public var tags: [String] {
        var seen = Set<String>()
        return fields.filter { $0.kind == .tags }
            .flatMap { TagParser.split($0.value) }
            .filter { seen.insert($0.lowercased()).inserted }
    }

    /// The first expiry field that holds a date.
    public var expiry: Date? {
        fields.lazy.filter { $0.kind == .expiry }.compactMap { ExpiryDate.parse($0.value) }.first
    }

    public func expiryStatus(now: Date = .now, calendar: Calendar = .current) -> ExpiryStatus? {
        expiry.map { ExpiryStatus(expiry: $0, now: now, calendar: calendar) }
    }
}

public enum TagParser {
    /// `"work, finance"`, `"work finance"` and `"#work #finance"` all give `["work", "finance"]`.
    public static func split(_ value: String) -> [String] {
        value.split(whereSeparator: { $0 == "," || $0.isWhitespace })
            .map { $0.hasPrefix("#") ? String($0.dropFirst()) : String($0) }
            .filter { !$0.isEmpty }
    }
}

/// How an expiry date relates to today. Dates are whole days: an entry that expires today is
/// still valid today and expired from tomorrow.
public enum ExpiryStatus: Sendable, Equatable {
    case expired(daysAgo: Int)
    case expiresToday
    case expiringSoon(inDays: Int)
    case valid(inDays: Int)

    /// "Expiring soon" means within this many days.
    public static let warningDays = 30

    public init(expiry: Date, now: Date, calendar: Calendar = .current) {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now),
                                           to: calendar.startOfDay(for: expiry)).day ?? 0
        switch days {
        case ..<0: self = .expired(daysAgo: -days)
        case 0: self = .expiresToday
        case 1...Self.warningDays: self = .expiringSoon(inDays: days)
        default: self = .valid(inDays: days)
        }
    }

    public var isExpired: Bool { if case .expired = self { true } else { false } }

    /// Expires today or within `warningDays`, but not yet expired.
    public var isExpiringSoon: Bool {
        switch self {
        case .expiresToday, .expiringSoon: true
        default: false
        }
    }

    public var summary: String {
        switch self {
        case .expired(let days): days == 1 ? "Expired yesterday" : "Expired \(days) days ago"
        case .expiresToday: "Expires today"
        case .expiringSoon(let days), .valid(let days): days == 1 ? "Expires tomorrow" : "Expires in \(days) days"
        }
    }
}

public enum ExpiryDate {
    /// Reads `2027-03-31`, `2027/03/31`, `2027-03` (the last day of that month) and full
    /// ISO 8601 times, and card dates: `03/27` and `03/2027` (also the last day of the month).
    /// Ambiguous forms such as `03/04/2027` are not guessed at.
    public static func parse(_ text: String, calendar: Calendar = .current) -> Date? {
        let value = text.trimmingCharacters(in: .whitespaces)
        if let date = try? Date(value, strategy: .iso8601) { return date }
        if let (month, year) = cardMonth(value) { return lastDay(year: year, month: month, calendar: calendar) }
        let parts = value.split(whereSeparator: { $0 == "-" || $0 == "/" || $0 == "." })
        guard (2...3).contains(parts.count), parts[0].count == 4,
              parts.allSatisfy({ $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }),
              let year = Int(parts[0]), let month = Int(parts[1]), (1...12).contains(month)
        else { return nil }
        var components = DateComponents(year: year, month: month)
        if parts.count == 3 {
            guard let day = Int(parts[2]), (1...31).contains(day) else { return nil }
            components.day = day
            guard let date = calendar.date(from: components),
                  calendar.component(.month, from: date) == month else { return nil } // e.g. 2027-02-30
            return date
        }
        return lastDay(year: year, month: month, calendar: calendar)
    }

    /// Whether the text names a month rather than a day (`2027-03`, `03/27`, `03/2027`).
    public static func isMonthOnly(_ text: String) -> Bool {
        let value = text.trimmingCharacters(in: .whitespaces)
        if cardMonth(value) != nil { return true }
        let parts = value.split(whereSeparator: { $0 == "-" || $0 == "/" || $0 == "." })
        return parts.count == 2 && parts[0].count == 4 && parse(value) != nil
    }

    /// `MM/YY` or `MM/YYYY`, as printed on cards. Only `/` separates them, so `03-27` stays unread.
    static func cardMonth(_ value: String) -> (month: Int, year: Int)? {
        let parts = value.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, (1...2).contains(parts[0].count), [2, 4].contains(parts[1].count),
              parts.allSatisfy({ $0.allSatisfy { $0.isASCII && $0.isNumber } }),
              let month = Int(parts[0]), (1...12).contains(month), let year = Int(parts[1]) else { return nil }
        return (month, parts[1].count == 2 ? 2000 + year : year)
    }

    static func lastDay(year: Int, month: Int, calendar: Calendar) -> Date? {
        var components = DateComponents(year: year, month: month, day: 1)
        guard let first = calendar.date(from: components),
              let range = calendar.range(of: .day, in: .month, for: first) else { return nil }
        components.day = range.count
        return calendar.date(from: components)
    }
}
