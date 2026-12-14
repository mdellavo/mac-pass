import Foundation
import Testing
@testable import PassCore

@Suite struct TagsAndExpiryTests {
    let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    func day(_ y: Int, _ m: Int, _ d: Int) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: 12))!
    }

    @Test func readsTagsFromFields() {
        let entry = EntryParser.parse(text: "pw\ntags: work, Finance #bank\nlabel: work\nuser: a")
        #expect(entry.tags == ["work", "Finance", "bank"])
        #expect(entry.fields.first { $0.key == "tags" }?.kind == .tags)
        #expect(entry.fields.first { $0.key == "label" }?.kind == .tags)
        #expect(EntryParser.parse(text: "pw\nuser: a").tags.isEmpty)
    }

    @Test func parsesExpiryDates() throws {
        let parsed = try #require(ExpiryDate.parse("2027-03-31", calendar: calendar))
        #expect(calendar.dateComponents([.year, .month, .day], from: parsed) == DateComponents(year: 2027, month: 3, day: 31))
        let slashes = try #require(ExpiryDate.parse("2027/3/1", calendar: calendar))
        #expect(calendar.component(.day, from: slashes) == 1)
        let month = try #require(ExpiryDate.parse("2028-02", calendar: calendar))
        #expect(calendar.component(.day, from: month) == 29) // leap year: last day of the month
        #expect(ExpiryDate.parse("2027-03-31T10:00:00Z") != nil)
        for bad in ["never", "03/04/2027", "2027-13-01", "2027-02-30", "27-03-31", "", "2027"] {
            #expect(ExpiryDate.parse(bad, calendar: calendar) == nil, "\(bad)")
        }
    }

    @Test func parsesCardExpiryMonths() throws {
        let short = try #require(ExpiryDate.parse("08/27", calendar: calendar))
        #expect(calendar.dateComponents([.year, .month, .day], from: short) == DateComponents(year: 2027, month: 8, day: 31))
        let long = try #require(ExpiryDate.parse("2/2028", calendar: calendar))
        #expect(calendar.dateComponents([.year, .month, .day], from: long) == DateComponents(year: 2028, month: 2, day: 29))
        #expect(ExpiryDate.isMonthOnly("08/27") && ExpiryDate.isMonthOnly("2028-02"))
        #expect(!ExpiryDate.isMonthOnly("2027-03-31") && !ExpiryDate.isMonthOnly("never"))
        for bad in ["13/27", "00/27", "08/7", "08-27", "08/027", "8/27/1"] {
            #expect(ExpiryDate.parse(bad, calendar: calendar) == nil, "\(bad)")
        }
        let card = EntryParser.parse(text: "1234\ncard number: 4111 1111 1111 1111\nexpires: 01/20\n")
        #expect(card.expiryStatus()?.isExpired == true)
    }

    @Test func expiryStatusCountsWholeDays() {
        let now = day(2026, 12, 13)
        #expect(ExpiryStatus(expiry: day(2026, 12, 12), now: now, calendar: calendar) == .expired(daysAgo: 1))
        #expect(ExpiryStatus(expiry: day(2026, 12, 13), now: now, calendar: calendar) == .expiresToday)
        #expect(ExpiryStatus(expiry: day(2026, 12, 20), now: now, calendar: calendar) == .expiringSoon(inDays: 7))
        #expect(ExpiryStatus(expiry: day(2027, 6, 1), now: now, calendar: calendar) == .valid(inDays: 170))
        #expect(ExpiryStatus.expired(daysAgo: 3).isExpired)
        #expect(ExpiryStatus.expiresToday.isExpiringSoon)
        #expect(!ExpiryStatus.valid(inDays: 90).isExpiringSoon)
        #expect(ExpiryStatus.expired(daysAgo: 3).summary == "Expired 3 days ago")
    }

    @Test func entryExpiryUsesFirstDate() {
        let entry = EntryParser.parse(text: "pw\nexpires: never\nexpiry: 2027-01-31")
        #expect(entry.expiry.map { Calendar.current.component(.month, from: $0) } == 1)
        #expect(entry.fields.allSatisfy { $0.kind == .expiry })
        #expect(!entry.fields.contains { $0.isSensitive })
    }
}
