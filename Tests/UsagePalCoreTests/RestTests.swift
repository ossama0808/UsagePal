import Foundation
import Testing
@testable import UsagePalCore

@Suite struct RestTests {
    let cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Asia/Riyadh")!; return c }()
    func t(_ h: Int, _ m: Int = 0, day: Int = 28) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: h, minute: m))! }
    var plan: RestSchedule { var s = RestSchedule(calendar: cal); s.on = true; s.days = Set(1...7); return s }
    func log(_ spans: [(Date, Date)]) -> DayLog { var l = DayLog(start: DayLog.dayStart(spans[0].0, calendar: cal)); l.active = spans.map { .init(start: $0.0, end: $0.1) }; return l }

    @Test func aDayRunsFromFourToFour() {
        #expect(DayLog.dayStart(t(3, 59, day: 29), calendar: cal) == t(4))
        #expect(DayLog.dayStart(t(4), calendar: cal) == t(4))
        #expect(DayLog(start: t(4)).at(60, calendar: cal) == t(1, 0, day: 29))
    }
    @Test func shortPausesJoinAndLongOnesAreBreaks() {
        var l = DayLog(start: t(4))
        l.record(now: t(9), idle: 0); l.record(now: t(9, 4), idle: 2)
        #expect(l.active.count == 1)
        l.record(now: t(9, 30), idle: 1)
        #expect(l.active.count == 2 && l.gaps.count == 1 && l.gaps[0].isAway)
        l.label(l.gaps[0], "Meal")
        #expect(l.gaps[0].label == "Meal" && !l.gaps[0].isAway)
    }
    @Test func nothingIsCountedRightAfterSleep() {
        var l = log([(t(9), t(10))])
        l.record(now: t(18), idle: 600)
        #expect(l.active.count == 1 && l.worked == 3600)
    }
    @Test func longStretchOncePerStretch() {
        var l = log([(t(9), t(10, 31))])
        #expect(l.due(plan, now: t(10, 31), calendar: cal) == .stretch)
        l.markGiven(.stretch)
        #expect(l.due(plan, now: t(10, 32), calendar: cal) == nil)
        l.snooze(.stretch, until: t(10, 42))
        #expect(l.due(plan, now: t(10, 33), calendar: cal) == nil)
        l.active[0].end = t(10, 43)
        #expect(l.due(plan, now: t(10, 43), calendar: cal) == .stretch)
    }
    @Test func mealsOnlyWhenStillWorking() {
        #expect(log([(t(12), t(12, 46))]).due(plan, now: t(12, 46), calendar: cal) == .lunch)
        #expect(log([(t(12), t(12, 40))]).due(plan, now: t(12, 40), calendar: cal) == nil)
        #expect(log([(t(11), t(12, 25)), (t(12, 45), t(12, 50))]).due(plan, now: t(12, 50), calendar: cal) == nil)
    }
    @Test func eveningAndRestDays() {
        var l = log([(t(23), t(23, 5))])
        #expect(l.due(plan, now: t(23, 5), calendar: cal) == .stop)
        l.markGiven(.stop)
        #expect(l.due(plan, now: t(23, 5), calendar: cal) == nil)
        var off = plan; off.days = []
        #expect(log([(t(23), t(23, 5))]).due(off, now: t(23, 5), calendar: cal) == nil)
        l = log([(t(23), t(23, 5))]); l.ended = t(23, 1)
        #expect(l.due(plan, now: t(23, 5), calendar: cal) == nil)
        #expect(log([(t(21), t(22))]).worked(after: t(21, 30)) == 1800)
    }
    @Test func onlyRealMeetingLinks() {
        #expect(Meeting.joinLink(in: [nil, "Join: https://us02web.zoom.us/j/123?pwd=a"])?.host() == "us02web.zoom.us")
        #expect(Meeting.joinLink(in: ["See https://example.com/x then https://meet.google.com/abc-defg-hij"])?.host() == "meet.google.com")
        for bad in ["https://zoom.us.evil.com/j/1", "https://evilzoom.us/j/1", "http://zoom.us/j/1", "https://zoom.us@evil.com/j/1", "https://zoom.us", "https://meet.google.com/linkredirect?dest=https://evil.com/login"] { #expect(Meeting.joinLink(in: [bad]) == nil, "\(bad)") }
    }
    @Test func whichMeetingToJoin() {
        let u = URL(string: "https://meet.google.com/abc")
        let m = [Meeting(id: "a", title: "A", start: t(10), end: t(11), link: u), Meeting(id: "b", title: "B", start: t(11), end: t(12), link: u), Meeting(id: "c", title: "C", start: t(9), end: t(12), link: nil)]
        #expect(m.joinable(t(9, 45)) == nil)
        #expect(m.joinable(t(9, 55))?.id == "a")
        #expect(m.joinable(t(10, 55))?.id == "a")
        #expect(m.joinable(t(10, 59))?.id == "b")
        #expect(m.running(t(12, 30)) == nil && m.next(t(12, 30)) == nil)
    }
    @Test func travelKeepsTheDayAndMidnightDoesNot() {
        var dubai = cal; dubai.timeZone = TimeZone(identifier: "Asia/Dubai")!
        var l = log([(t(9), t(10))]); l.ended = t(10)
        l.roll(to: t(15), calendar: dubai)
        #expect(l.worked == 3600 && l.ended != nil && l.start == DayLog.dayStart(t(15), calendar: dubai))
        l.roll(to: t(15, 0, day: 29), calendar: dubai)
        #expect(l.active.isEmpty && l.ended == nil)
    }
    @Test func theDayNeverStartsInTheFuture() {
        var ny = cal; ny.timeZone = TimeZone(identifier: "America/New_York")!
        let back = ny.date(from: DateComponents(year: 2026, month: 11, day: 1, hour: 3, minute: 15))!
        #expect(DayLog.dayStart(back, calendar: ny) == ny.date(from: DateComponents(year: 2026, month: 10, day: 31, hour: 4)))
    }
    @Test func versions() {
        #expect(ToolVersion.parse("2.1.9 (Claude Code)") == "2.1.9" && ToolVersion.parse("codex-cli 0.120.0\n") == "0.120.0" && ToolVersion.parse("none") == nil)
        #expect(ToolVersion.isNewer("2.1.10", than: "2.1.9") && !ToolVersion.isNewer("2.1.9", than: "2.1.9"))
    }
}
