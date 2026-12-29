import UserNotifications
import Testing
import Foundation
@testable import Race_Assistant

@MainActor struct UpdatesTests {
    private let t = Date(timeIntervalSince1970: 1800000000)
    private func suite() -> UserDefaults { UserDefaults(suiteName: UUID().uuidString)! }

    @Test func lifecycle() async throws {
        let d = suite()
        let reader = UpdateReader(version: "0.2.0")
        let box = UpdateInbox(defaults: d)
        func visible(_ now: Date, _ banners: Bool = true) -> [RaceUpdate] {
            box.items(reader, at: now, banners: banners)
        }
        #expect(visible(t).isEmpty)
        var feed = UpdateFeed.sample(now: t)
        let first = feed.messages[0]
        let second = feed.messages[1]
        box.replace(.init(schemaVersion: 1, messages: [first]), now: t)
        #expect(visible(t).count == 1)
        feed.messages.reverse()
        box.replace(feed, now: t)
        #expect(visible(t).map(\.id) == [first.id, second.id])
        #expect(visible(t.addingTimeInterval(-1)).isEmpty)
        box.mark([first])
        box.dismiss(second)
        #expect(visible(t).isEmpty && visible(t, false).count == 2)
        let offline = UpdateInbox(defaults: d)
        #expect(offline.read(first) && offline.items(reader, at: t, banners: true).isEmpty)
        feed.messages[1].revision += 1
        box.replace(feed, now: t)
        #expect(visible(t).count == 1 && !box.read(feed.messages[1]))
        box.mark(feed.messages)
        #expect(visible(first.expiresAt).isEmpty && visible(first.expiresAt, false).count == 2)
        #expect(visible(first.expiresAt.addingTimeInterval(30*86400), false).isEmpty)
        feed.messages[1].enabled = false
        box.replace(feed, now: t)
        #expect(visible(t, false).count == 1)
        box.replace(.init(schemaVersion: 1, messages: []), now: t)
        #expect(visible(t, false).isEmpty)
    }

    @Test func wire() throws {
        var feed = UpdateFeed.sample(now: t)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        #expect(try UpdateFeed.decode(encoder.encode(feed)).messages.count == 2)
        feed.messages[0].action = .init(kind: .external, value: "javascript:alert(0)")
        #expect(throws: Error.self) { try UpdateFeed.decode(encoder.encode(feed)) }
        feed.messages[0] = feed.messages[1]
        #expect(throws: Error.self) { try UpdateFeed.decode(encoder.encode(feed)) }
        #expect(throws: Error.self) { try UpdateFeed.decode(Data("{}".utf8)) }
        #expect(throws: Error.self) { try UpdateFeed.decode(Data(#"{"schemaVersion":2,"messages":[]}"#.utf8)) }
        #expect(RaceUpdate.https("https://a:b@example.org") == nil)
    }

    @Test func audienceAndOptOut() {
        var item = UpdateFeed.sample(now: t).messages[0]
        item.minAppVersion = "0.2.0"
        item.maxAppVersion = "0.10.0"
        item.audience = .init(subscriptions: ["Test"], roles: ["SC"])
        var reader = UpdateReader(version: "0.3.0", subscriptions: ["Test"])
        #expect(!item.matches(reader))
        reader.roles.insert("SC")
        #expect(item.matches(reader))
        reader.version = "0.11.0"
        #expect(!item.matches(reader))
        reader.version = "0.2.0"
        reader.subscriptions.removeAll()
        #expect(!item.matches(reader))
        #expect(!Metrics.production)
        #expect(!Metrics.allowed(consent: false, production: true, demo: false))
        #expect(!Metrics.allowed(consent: true, production: true, demo: true))
        #expect(!Metrics.allowed(consent: true, production: false, demo: false))
        #expect(Metrics.Event.allCases.count == 11)
    }

    @Test func zonesAndCalendar() throws {
        let device = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let track = RaceZone.resolve("track", track: "Europe/Berlin", custom: "", device: device)
        let custom = RaceZone.resolve("custom", track: nil, custom: "America/New_York", device: device)
        #expect(RaceZone.resolve("track", track: nil, custom: "", device: device) == device)
        let dates = ISO8601DateFormatter()
        for (start, expected) in [("2027-03-28T00:30:00Z","03:30"), ("2027-10-31T00:30:00Z","02:30")] {
            let time = try #require(dates.date(from: start))
            let next = time.addingTimeInterval(3600)
            #expect(RaceZone.label(next, zone: track, pattern: "HH:mm") == expected)
            #expect(RaceZone.label(time, zone: custom, pattern: "HH:mm") != RaceZone.label(time, zone: device, pattern: "HH:mm"))
            let plan = PersonalPlan(title: "Private", start: time)
            plan.remind = true
            let before = NotificationManager.planRequest(plan, now: time.addingTimeInterval(-60))?.trigger
            _ = RaceZone.label(plan.start, zone: track, pattern: "HH:mm")
            let after = NotificationManager.planRequest(plan, now: time.addingTimeInterval(-60))?.trigger
            #expect(before != nil && before == after && plan.start == time)
        }
        let d = suite()
        let filter = CalendarFilters(personal: true, subscriptionsOnly: true, seriesFilter: "Test", discipline: "X")
        filter.save(d)
        #expect(CalendarFilters.load(d) == filter)
        let dec = try #require(dates.date(from: "2026-12-31T12:00:00Z"))
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = track
        let days = PlannerGrid.dates(dec, month: false, calendar: cal)
        #expect(days.count == 7 && days.contains { cal.component(.year, from: $0) == 2027 })
        let jan = PlannerGrid.dates(dec.addingTimeInterval(86400), month: true, calendar: cal)
        #expect(jan.contains { cal.component(.day, from: $0) == 31 && cal.component(.month, from: $0) == 1 })
    }
    @Test func watchZoneDoesNotShiftEvents() throws {
        let event = WatchScheduleItem(id: UUID(), title: "Test", start: t.addingTimeInterval(3600), duration: 20,
                                      classes: [], roles: [], isRace: true, remind10Minutes: true,
                                      remind5Minutes: true, remind1Minute: true)
        var schedule = WatchScheduleData(championshipName: "Test", seasonYear: 2027, stageName: "Test",
                                         circuitName: "", myRole: "", events: [event])
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        let old = try decoder.decode(WatchScheduleData.self, from: encoder.encode(schedule))
        #expect(old.displayZoneID == nil)
        schedule.testing = true
        schedule.preliminary = true
        schedule.displayZoneID = "America/New_York"
        let current = try decoder.decode(WatchScheduleData.self, from: encoder.encode(schedule))
        #expect(current.displayZoneID == schedule.displayZoneID)
        #expect(current.reminders(after: t).count == 3)
        #expect(current.reminders(after: t) == old.reminders(after: t))
    }

}
