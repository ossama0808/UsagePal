import AppKit
import EventKit
import UsagePalCore

struct CalendarInfo: Identifiable, Hashable { var id: String; var title: String; var account: String; var color: UInt32; var normallyOn: Bool }

/// Breaks, meetings and tool versions: everything that follows the clock and not the logs.
extension Store {
    static let dayFile = AppFiles.directory + "/today.json"

    func startDay() {
        if let d = FileManager.default.contents(atPath: Self.dayFile), let l = try? JSONDecoder().decode(DayLog.self, from: d) { day = l }
        tasks.append(Task { [weak self] in
            while !Task.isCancelled {
                self?.tick()
                try? await Task.sleep(for: .seconds(15), tolerance: .seconds(3))
            }
        })
        tasks.append(Task { [weak self] in
            try? await Task.sleep(for: .seconds(30)) // let the first readings finish
            while !Task.isCancelled {
                await self?.checkTools()
                try? await Task.sleep(for: .seconds(6 * 3600), tolerance: .seconds(600))
            }
        })
        NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.readCalendar() } }
        readCalendar()
    }

    private func tick() {
        let t = Date()
        now = t
        day.roll(to: t)
        if breakEnds == nil { day.record(now: t, idle: CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)) }
        if t.timeIntervalSince(calendarReadAt) > 300 { readCalendar() }
        if joined.map({ $0.end <= t }) ?? false { joined = nil }
        releaseHeld()
        if !quiet, requests.isEmpty, !muted(.rest), let r = day.due(rest, now: t) { remind(r) }
        meetingNotices(t)
        saveDay()
    }
    func saveDay() {
        guard !demo, day != savedDay, let d = try? JSONEncoder().encode(day) else { return }
        if FileManager.default.createFile(atPath: Self.dayFile, contents: d, attributes: [.posixPermissions: 0o600]) { savedDay = day }
    }

    // MARK: Breaks

    /// Cards wait during a break and during a call. The menu bar still counts sessions that need you.
    var quiet: Bool { breakEnds != nil || (quietInCalls && onCall) }
    var onCall: Bool { joined.map { $0.start <= now && $0.end > now } ?? false }
    func callEnded() { joined = nil; releaseHeld() }

    private func remind(_ r: Reminder) {
        day.markGiven(r)
        let later = NoticeAction("In 10 min") { $0.day.snooze(r, until: .now + 600) }
        let idle = sessions.filter { $0.status == .idle && !$0.record.background }.count
        let work = idle == 0 ? "" : idle == 1 ? " One session is idle: give it something to do first." : " \(idle) sessions are idle: give them something to do first."
        switch r {
        case .stretch:
            post(.rest, "Time for a short break", "\(Fmt.span(day.active.last?.length ?? 0)) at the keyboard without one." + work, .sessions, seconds: 120,
                 actions: [NoticeAction("Take \(rest.breakMinutes) min") { $0.startBreak($0.rest.breakMinutes) }, later])
        case .lunch, .dinner:
            post(.rest, r == .lunch ? "Time for lunch" : "Time for dinner", "You're still at the keyboard." + work, .sessions, seconds: 120,
                 actions: [NoticeAction("Take 30 min") { $0.startBreak(30) }, later])
        case .windDown:
            post(.rest, "Time to wind down", "A good moment to ask your sessions for a hand-off note.", .sessions, seconds: 120, actions: [NoticeAction("End the day") { $0.endDay() }, later])
        case .stop:
            post(.rest, "Time to stop", "\(Fmt.span(day.worked)) at the keyboard today.", .now, seconds: 120, actions: [NoticeAction("End the day") { $0.endDay() }, later])
        }
    }

    func startBreak(_ minutes: Int) {
        guard breakEnds == nil else { return }
        let end = Date().addingTimeInterval(Double(minutes) * 60)
        if !demo { day.planned.append(.now) }
        breakEnds = end
        chime("Glass")
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(Double(minutes) * 60), tolerance: .seconds(1))
            if self?.breakEnds == end { self?.endBreak(finished: true) }
        }
    }
    func endBreak(finished: Bool = false) {
        guard breakEnds != nil else { return }
        breakEnds = nil
        if finished { chime("Hero"); post(.rest, "Break over", "Welcome back.", .now) }
        releaseHeld()
    }

    func endDay() {
        day.ended = .now
        let cost = today.reduce(Double?(0)) { t, d in t.flatMap { x in d.cost.map { x + $0 } } }
        post(.rest, "That's the day", "\(Fmt.span(day.worked)) at the keyboard, \(day.gaps.count) breaks, \(Fmt.tokens(today.reduce(0) { $0 + $1.tokens })) tokens, \(Fmt.cost(cost)) at API prices.", .history, seconds: 30)
    }

    private func releaseHeld() {
        guard !quiet, !held.isEmpty else { return }
        let h = held
        held = []
        if h.count == 1 { show(h[0]) } else {
            show(Notice(kind: h.last!.kind, title: "\(h.count) things happened while you were away", body: h.suffix(3).map(\.title).joined(separator: "\n"), route: .sessions))
        }
    }

    // MARK: Calendar

    static let events = EKEventStore()

    func askForCalendar() {
        Task {
            _ = try? await Self.events.requestFullAccessToEvents()
            readCalendar()
            if calendarAccess != .fullAccess { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")!) }
        }
    }
    func uses(_ c: CalendarInfo) -> Bool { calendarChoice[c.id] ?? c.normallyOn }

    func readCalendar() {
        guard !demo else { return }
        calendarReadAt = .now
        calendarAccess = EKEventStore.authorizationStatus(for: .event)
        guard calendarOn, calendarAccess == .fullAccess else { calendars = []; meetings = []; return }
        let all = Self.events.calendars(for: .event)
        calendars = all.map { c in
            let k = c.color?.usingColorSpace(.sRGB)
            let rgb = k.map { UInt32($0.redComponent * 255) << 16 | UInt32($0.greenComponent * 255) << 8 | UInt32($0.blueComponent * 255) } ?? 0x888888
            // Birthdays, holidays and other people's calendars start switched off.
            return CalendarInfo(id: c.calendarIdentifier, title: c.title, account: c.source?.title ?? "", color: rgb, normallyOn: c.type != .birthday && c.type != .subscription && c.allowsContentModifications)
        }.sorted { ($0.account, $0.title) < ($1.account, $1.title) }
        let on = Set(calendars.filter(uses).map(\.id)), chosen = all.filter { on.contains($0.calendarIdentifier) }
        guard !chosen.isEmpty else { meetings = []; return }
        let from = Calendar.current.startOfDay(for: .now), to = Calendar.current.date(byAdding: .day, value: 2, to: from)!
        meetings = Self.events.events(matching: Self.events.predicateForEvents(withStart: from, end: to, calendars: chosen)).filter { e in
            !e.isAllDay && e.status != .canceled && e.attendees?.first { $0.isCurrentUser }?.participantStatus != .declined
        }.map { Meeting(id: "", title: $0.title ?? "Meeting", start: $0.startDate, end: $0.endDate,
                        link: Meeting.joinLink(in: [$0.url?.absoluteString, $0.location, $0.notes])) }
        // The same invitation in two calendars is one meeting.
        var seen = Set<String>()
        meetings = meetings.compactMap { m in
            var m = m
            m.id = "\(m.link?.absoluteString ?? m.title)-\(Int(m.start.timeIntervalSince1970))"
            return seen.insert(m.id).inserted ? m : nil
        }
        if let j = joined { joined = meetings.first { $0.id == j.id } } // moved, shortened or cancelled
    }

    private func meetingNotices(_ t: Date) {
        guard !muted(.meeting) else { return }
        for m in meetings where m.start > t {
            let left = m.start.timeIntervalSince(t)
            if left <= 75, reminded.insert(m.id + "-join").inserted {
                endBreak() // the break screen would hide it
                post(.meeting, m.title, "Starts at \(Fmt.time(m.start))", .now, seconds: 120, actions: m.link == nil ? [] : [NoticeAction("Join") { $0.join(m) }])
            } else if left <= 600, left > 300, reminded.insert(m.id + "-soon").inserted {
                let idle = sessions.filter { $0.status == .idle && !$0.record.background }.count
                if idle > 0 { post(.meeting, "\(m.title) in \(Int((left / 60).rounded())) min", idle == 1 ? "One session is idle. Give it something to do while you talk." : "\(idle) sessions are idle. Give them something to do while you talk.", .sessions, seconds: 30) }
            }
        }
    }

    func join(_ m: Meeting) {
        guard let u = m.link else { return }
        endBreak()
        if m.end > .now, m.start.timeIntervalSinceNow <= 600 { joined = m }
        NSWorkspace.shared.open(u)
    }
    func joinCurrent() { if let m = meetings.joinable(.now) { join(m) } else { post(.meeting, "No meeting to join", "None with a link is on or starts within 10 minutes.", .now) } }

    // MARK: Tool versions

    func checkTools() async {
        guard !demo, !muted(.toolUpdate) else { return }
        for p in Set(accounts.map(\.provider)) {
            guard let have = await Task.detached(operation: { ToolVersion.installed(p) }).value else { continue }
            if let old = toolVersions[p.rawValue], ToolVersion.isNewer(have, than: old) { post(.toolUpdate, "\(p.name) was updated", "Now version \(have), before \(old).", .now) }
            toolVersions[p.rawValue] = have
            if let new = await ToolVersion.latest(p), ToolVersion.isNewer(new, than: have), toolVersions[p.rawValue + "-told"] != new {
                toolVersions[p.rawValue + "-told"] = new
                post(.toolUpdate, "\(p.name) \(new) is out", "You have \(have).", .now, seconds: 30)
            }
        }
    }
}
