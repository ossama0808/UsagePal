import Foundation

/// When to rest. Times are minutes after midnight; anything before 4 am belongs to the evening before.
public struct RestSchedule: Codable, Equatable, Sendable {
    public var on = false
    public var days: Set<Int>
    public var stretch = 90
    public var lunch: Int? = 750
    public var dinner: Int? = 1110
    public var windDown: Int? = 1290
    public var stop: Int? = 1380
    public var breakMinutes = 5
    public var coverScreen = true

    /// Starts with the working days of this Mac's region, so Sunday to Thursday where the weekend is Friday and Saturday.
    public init(calendar: Calendar = .current) {
        let today = Date()
        days = Set((0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: today) }.filter { !calendar.isDateInWeekend($0) }.map { calendar.component(.weekday, from: $0) })
    }
}

public enum Reminder: String, Codable, Sendable { case stretch, lunch, dinner, windDown, stop }

/// One day at the keyboard, from 4 am to 4 am. Holds only start and end times, never what was typed or which app was used.
public struct DayLog: Codable, Equatable, Sendable {
    public struct Span: Codable, Equatable, Sendable {
        public var start, end: Date
        public init(start: Date, end: Date) { self.start = start; self.end = end }
        public var length: TimeInterval { end.timeIntervalSince(start) }
    }
    public struct Gap: Equatable, Sendable, Identifiable {
        public var span: Span
        public var label: String?
        public var planned: Bool
        public var id: String { DayLog.key(span.start) }
        public var isAway: Bool { label == nil && !planned && span.length >= 900 }
    }
    /// A pause this long counts as a break. Ten seconds short of five minutes, so a five-minute break always counts.
    public static let pause: TimeInterval = 290

    public var start: Date
    public var active: [Span] = []
    public var labels: [String: String] = [:]
    public var planned: [Date] = []
    public var fired: Set<String> = []
    public var snoozedUntil: Date?
    public var ended: Date?

    public init(start: Date) { self.start = start }

    static func key(_ d: Date) -> String { String(Int(d.timeIntervalSince1970)) }

    public static func dayStart(_ now: Date, calendar: Calendar = .current) -> Date {
        func four(_ d: Date) -> Date { calendar.date(bySettingHour: 4, minute: 0, second: 0, of: calendar.startOfDay(for: d)) ?? calendar.startOfDay(for: d) }
        let t = four(now)
        return t <= now ? t : four(calendar.date(byAdding: .day, value: -1, to: now)!)
    }

    /// Moves on to the day that `now` is in. Flying to another time zone shifts the start by a few hours, but it's still the same day.
    public mutating func roll(to now: Date, calendar: Calendar = .current) {
        let s = Self.dayStart(now, calendar: calendar)
        if s == start { return }
        if abs(s.timeIntervalSince(start)) < 12 * 3600 { start = s } else { self = DayLog(start: s) }
    }

    /// The moment a schedule time falls on during this day.
    public func at(_ minutes: Int, calendar: Calendar = .current) -> Date {
        let midnight = calendar.startOfDay(for: start)
        let day = minutes < 240 ? calendar.date(byAdding: .day, value: 1, to: midnight)! : midnight
        return calendar.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: day) ?? day
    }

    /// Call every few seconds. Only recent input counts, because the idle clock can't be trusted right after sleep.
    public mutating func record(now: Date, idle: TimeInterval) {
        guard idle >= 0, idle < 30 else { return }
        let t = max(now.addingTimeInterval(-idle), start)
        guard let last = active.last else { active = [Span(start: t, end: t)]; return }
        if t.timeIntervalSince(last.end) < Self.pause { active[active.count - 1].end = max(last.end, t) } else { active.append(Span(start: t, end: t)) }
    }

    public var gaps: [Gap] {
        zip(active, active.dropFirst()).map { a, b in
            let s = Span(start: a.end, end: b.start)
            return Gap(span: s, label: labels[Self.key(s.start)], planned: planned.contains { $0 >= s.start.addingTimeInterval(-60) && $0 < s.end })
        }
    }
    public mutating func label(_ g: Gap, _ text: String?) { labels[g.id] = text }

    public var worked: TimeInterval { active.reduce(0) { $0 + $1.length } }
    public var longest: TimeInterval { active.map(\.length).max() ?? 0 }
    public func worked(after d: Date) -> TimeInterval { active.reduce(0) { $0 + max($1.end.timeIntervalSince(max($1.start, d)), 0) } }

    /// The reminder to give now, if any. One at a time, the most important first.
    public func due(_ s: RestSchedule, now: Date, calendar: Calendar = .current) -> Reminder? {
        guard s.on, ended == nil, s.days.contains(calendar.component(.weekday, from: start)), snoozedUntil.map({ $0 <= now }) ?? true,
              let last = active.last, now.timeIntervalSince(last.end) < Self.pause else { return nil }
        if let m = s.stop, now >= at(m, calendar: calendar), !fired.contains(Reminder.stop.rawValue) { return .stop }
        if let m = s.windDown, now >= at(m, calendar: calendar), !fired.contains(Reminder.windDown.rawValue), !fired.contains(Reminder.stop.rawValue) { return .windDown }
        for (r, m) in [(Reminder.lunch, s.lunch), (.dinner, s.dinner)] {
            guard let m, !fired.contains(r.rawValue) else { continue }
            let t = at(m, calendar: calendar)
            let ate = gaps.contains { $0.span.length >= 900 && $0.span.end > t.addingTimeInterval(-1800) } || last.start > t
            if now >= t.addingTimeInterval(900), now < t.addingTimeInterval(7200), !ate { return r }
        }
        if now.timeIntervalSince(last.start) >= Double(s.stretch) * 60, !fired.contains(key(.stretch)) { return .stretch }
        return nil
    }

    private func key(_ r: Reminder) -> String { r == .stretch ? "stretch-" + Self.key(active.last?.start ?? start) : r.rawValue }
    public mutating func markGiven(_ r: Reminder) { fired.insert(key(r)) }
    public mutating func snooze(_ r: Reminder, until d: Date) { fired.remove(key(r)); snoozedUntil = d }
}

// MARK: Meetings

public struct Meeting: Identifiable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var start, end: Date
    public var link: URL?
    public init(id: String, title: String, start: Date, end: Date, link: URL?) { self.id = id; self.title = title; self.start = start; self.end = end; self.link = link }

    private static let hosts = ["zoom.us", "zoomgov.com", "meet.google.com", "teams.microsoft.com", "teams.live.com", "teams.cloud.microsoft", "webex.com",
                                "facetime.apple.com", "whereby.com", "gotomeeting.com", "goto.com", "chime.aws", "meet.jit.si", "app.slack.com"]
    /// The first link to a known meeting service. Anything else in an invitation is ignored, since anyone can send one.
    public static func joinLink(in texts: [String?]) -> URL? {
        guard let d = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        for t in texts.compactMap({ $0 }) {
            for m in d.matches(in: t, range: NSRange(t.startIndex..., in: t)) {
                guard let u = m.url, u.scheme == "https", u.user == nil, let h = u.host()?.lowercased(), u.path.count > 1 else { continue }
                guard hosts.contains(where: { h == $0 || h.hasSuffix("." + $0) }) else { continue }
                // Meet also has addresses that forward to any website, so accept only meeting codes there.
                if h.hasSuffix("meet.google.com"), u.path.range(of: #"^/([a-z]{3,4}-[a-z]{4}-[a-z]{3,4}|lookup/[\w-]+)/?$"#, options: .regularExpression) == nil { continue }
                return u
            }
        }
        return nil
    }
}

public extension Array where Element == Meeting {
    func running(_ now: Date) -> Meeting? { filter { $0.link != nil && $0.start <= now && $0.end > now }.max { $0.start < $1.start } }
    /// The next meeting with a link starts within ten minutes, or one is on: that's the one to join.
    func joinable(_ now: Date) -> Meeting? {
        let soon = filter { $0.link != nil && $0.start > now && $0.start.timeIntervalSince(now) <= 600 }.min { $0.start < $1.start }
        if let r = running(now) { return soon.map { $0.start.timeIntervalSince(now) <= 120 ? $0 : r } ?? r }
        return soon
    }
    func next(_ now: Date) -> Meeting? { filter { $0.end > now }.min { $0.start < $1.start } }
}

// MARK: New versions of the tools

public enum ToolVersion {
    public static func parse(_ s: String) -> String? { s.range(of: #"\d+\.\d+\.\d+"#, options: .regularExpression).map { String(s[$0]) } }
    public static func isNewer(_ a: String, than b: String) -> Bool { a.compare(b, options: .numeric) == .orderedDescending }

    public static func installed(_ p: Provider) -> String? {
        let tool = p == .claude ? "claude" : "codex"
        guard let path = Shell.find(tool), let r = Shell.run(path, ["--version"], timeout: 10), r.status == 0 else { return nil }
        return parse(String(decoding: r.out, as: UTF8.self))
    }
    /// The newest published version, from the public npm registry. Sends nothing but the package's name.
    public static func latest(_ p: Provider) async -> String? {
        let u = URL(string: "https://registry.npmjs.org/" + (p == .claude ? "@anthropic-ai/claude-code" : "@openai/codex") + "/latest")!
        guard let (d, r) = try? await URLSession.shared.data(for: URLRequest(url: u, timeoutInterval: 15)), (r as? HTTPURLResponse)?.statusCode == 200,
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
        return (j["version"] as? String).flatMap(parse)
    }
}

public extension UsageSnapshot {
    /// The weekly limit that covers every model.
    var weekly: LimitWindow? { limits.first { ($0.duration ?? 0) > 2 * 86400 && $0.model == nil } }
}
