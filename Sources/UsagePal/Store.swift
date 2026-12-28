import AppKit
import EventKit
import Observation
import UsagePalCore

struct AccountState: Codable {
    var snapshot: UsageSnapshot?
    var error: UsageError?
    var retryAt: Date?
}

struct LiveSession: Identifiable, Hashable {
    var record: SessionRecord
    var status: LiveStatus
    var since: Date
    var pid: pid_t?
    var id: String { record.id }
}

enum Route: Hashable { case now, sessions, history, account(String), session(String) }

enum NoticeKind: String, CaseIterable, Identifiable {
    case runningLow, limitReached, continued, permission, question, turnFinished, sessionEnded, toolUpdate, rest, meeting
    var id: String { rawValue }
    var title: String {
        switch self {
        case .runningLow: "Running low"; case .limitReached: "Limit reached"; case .continued: "Continued after a reset"; case .permission: "Permission requests"
        case .question: "Questions"; case .turnFinished: "Turn finished"; case .sessionEnded: "Session ended"
        case .toolUpdate: "Tool updates"; case .rest: "Break reminders"; case .meeting: "Meetings"
        }
    }
    var detail: String {
        switch self {
        case .runningLow: "A limit is on course to run out before it resets."
        case .limitReached: "A limit is fully used."
        case .continued: "A session you left waiting has gone on."
        case .permission: "A session asks before running something."
        case .question: "A session asks you to choose."
        case .turnFinished: "A session has finished its work and waits for you."
        case .sessionEnded: "A session has closed."
        case .toolUpdate: "Claude Code or Codex has a new version, or installed one."
        case .rest: "Time to rest, eat or stop, on the schedule in Breaks."
        case .meeting: "A meeting is about to start."
        }
    }
    var symbol: String {
        switch self {
        case .runningLow: "exclamationmark.triangle"; case .limitReached: "xmark.octagon"; case .continued: "play.circle"; case .permission: "hand.raised"
        case .question: "questionmark.bubble"; case .turnFinished: "checkmark.circle"; case .sessionEnded: "moon"
        case .toolUpdate: "arrow.down.circle"; case .rest: "cup.and.saucer"; case .meeting: "calendar"
        }
    }
}

struct Notice: Identifiable {
    var id = UUID()
    var kind: NoticeKind
    var title: String
    var body: String
    var route: Route
    var seconds = 9.0
    var actions: [NoticeAction] = []
}

struct NoticeAction: Identifiable {
    var id: String { title }
    var title: String
    var run: @MainActor (Store) -> Void
    init(_ t: String, _ r: @escaping @MainActor (Store) -> Void) { title = t; run = r }
}

struct TrashUndo { var record: SessionRecord; var trashed: URL }

@MainActor @Observable
final class Store {
    var accounts: [Account] = [] { didSet { save(accounts, "accounts") } }
    var paused: Set<String> = [] { didSet { save(paused, "paused") } }
    var states: [String: AccountState] = [:]
    var sessions: [LiveSession] = []
    var today: [DayUsage] = []
    var requests: [PermissionRequest] = []
    var notices: [Notice] = []
    var undo: TrashUndo?
    var route: Route = .now
    var refreshing = false
    var firstIndexDone = false
    var historyVersion = 0
    var problem: String?
    var serverRunning = false
    var now = Date()

    var showLeft = false { didSet { keep(showLeft, "showLeft") } }
    var menuBarAccount = "session" { didSet { keep(menuBarAccount, "menuBarAccount") } }
    var showBackground = false { didSet { defaults.set(showBackground, forKey: "showBackground"); Task { await reloadSessions() } } }
    var answerPrompts = false { didSet { if answerPrompts != oldValue { defaults.set(answerPrompts, forKey: "answerPrompts"); applyHooks() } } }
    var approvalOfferHidden = false { didSet { defaults.set(approvalOfferHidden, forKey: "approvalOfferHidden") } }
    /// Sessions to continue once when their limit resets.
    var autoContinue: Set<String> = [] { didSet { save(autoContinue, "autoContinue") } }
    var handoffFor: String?
    var shortcut: Shortcut? = .standard { didSet { if !demo { defaults.set((try? JSONEncoder().encode(shortcut)) ?? Data(), forKey: "shortcut") } } }
    var shortcutTaken = false
    @ObservationIgnored var lastResetCheck = Date.distantPast
    var mutedNotices: Set<String> = [] { didSet { save(mutedNotices, "mutedNotices") } }

    var noticesOn = true { didSet { keep(noticesOn, "noticesOn") } }
    var noticeSound = true { didSet { keep(noticeSound, "noticeSound") } }
    var breakSound = true { didSet { keep(breakSound, "breakSound") } }

    // The day: breaks, meetings, tool versions. See Day.swift.
    var day = DayLog(start: DayLog.dayStart(.now))
    var rest = RestSchedule() { didSet { save(rest, "rest") } }
    var breakEnds: Date?
    var held: [Notice] = []
    var calendarOn = false { didSet { keep(calendarOn, "calendarOn") } }
    var calendarAccess = EKAuthorizationStatus.notDetermined
    var calendarChoice: [String: Bool] = [:] { didSet { save(calendarChoice, "calendarChoice") } }
    var calendars: [CalendarInfo] = []
    var meetings: [Meeting] = []
    var joined: Meeting?
    var quietInCalls = true { didSet { keep(quietInCalls, "quietInCalls") } }
    var joinShortcut: Shortcut? = .join { didSet { if !demo { defaults.set((try? JSONEncoder().encode(joinShortcut)) ?? Data(), forKey: "joinShortcut") } } }
    var joinShortcutTaken = false
    @ObservationIgnored var calendarReadAt = Date.distantPast
    @ObservationIgnored var reminded: Set<String> = []
    @ObservationIgnored var savedDay: DayLog?
    @ObservationIgnored var toolVersions: [String: String] = [:] { didSet { save(toolVersions, "toolVersions") } }

    var widgetOn = false { didSet { keep(widgetOn, "widgetOn") } }
    var widgetSize = "full" { didSet { keep(widgetSize, "widgetSize") } }
    var widgetSolid = false { didSet { keep(widgetSolid, "widgetSolid") } }
    var week: [DayUsage] = []

    @ObservationIgnored let demo: Bool
    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private var index: LogIndex?
    @ObservationIgnored private var server: PermissionServer?
    @ObservationIgnored private var lastStatus: [String: LiveStatus] = [:]
    @ObservationIgnored private var lastPace: [String: PaceStatus] = [:]
    @ObservationIgnored var tasks: [Task<Void, Never>] = []
    private static let statesFile = AppFiles.directory + "/limits.json"

    init(demo: Bool = false) {
        self.demo = demo
        if demo { loadDemo(); return }
        showLeft = defaults.bool(forKey: "showLeft")
        menuBarAccount = defaults.string(forKey: "menuBarAccount") ?? "session"
        showBackground = defaults.bool(forKey: "showBackground")
        approvalOfferHidden = defaults.bool(forKey: "approvalOfferHidden")
        mutedNotices = load("mutedNotices") ?? []
        autoContinue = load("autoContinue") ?? []
        if defaults.data(forKey: "shortcut") != nil { shortcut = load("shortcut") } // saved as empty when cleared
        noticesOn = defaults.object(forKey: "noticesOn") as? Bool ?? true
        noticeSound = defaults.object(forKey: "noticeSound") as? Bool ?? true
        breakSound = defaults.object(forKey: "breakSound") as? Bool ?? true
        rest = load("rest") ?? RestSchedule()
        calendarOn = defaults.bool(forKey: "calendarOn")
        calendarChoice = load("calendarChoice") ?? [:]
        quietInCalls = defaults.object(forKey: "quietInCalls") as? Bool ?? true
        if defaults.data(forKey: "joinShortcut") != nil { joinShortcut = load("joinShortcut") }
        toolVersions = load("toolVersions") ?? [:]
        widgetOn = defaults.bool(forKey: "widgetOn")
        widgetSize = defaults.string(forKey: "widgetSize") ?? "full"
        widgetSolid = defaults.bool(forKey: "widgetSolid")
        paused = load("paused") ?? []
        accounts = load("accounts") ?? Provider.allCases.map(Account.standard).filter { FileManager.default.fileExists(atPath: $0.directory) }
        if let d = FileManager.default.contents(atPath: Self.statesFile), let s = try? JSONDecoder().decode([String: AccountState].self, from: d) { states = s }
        for (id, s) in states { for l in s.snapshot?.limits ?? [] { lastPace[id + l.id] = Pace(l).status } }
        do { index = try LogIndex(path: AppFiles.directory + "/history.db") } catch { problem = "UsagePal can't open its history file. Limits still work. (\(error))" }
        removeOldScripts()
        startServer()
        answerPrompts = defaults.bool(forKey: "answerPrompts") // didSet doesn't run here, so apply below
        if answerPrompts { applyHooks() }
        run()
        startDay()
    }

    private func keep(_ v: Any, _ k: String) { if !demo { defaults.set(v, forKey: k) } }
    private func save<T: Encodable>(_ v: T, _ k: String) { if !demo { defaults.set(try? JSONEncoder().encode(v), forKey: k) } }
    private func load<T: Decodable>(_ k: String) -> T? { defaults.data(forKey: k).flatMap { try? JSONDecoder().decode(T.self, from: $0) } }

    // MARK: Refreshing

    private func run() {
        tasks.append(Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshLimits()
                try? await Task.sleep(for: .seconds(300), tolerance: .seconds(20))
            }
        })
        tasks.append(Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshLogs()
                try? await Task.sleep(for: .seconds(5), tolerance: .seconds(1))
            }
        })
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(5)) // give Wi-Fi a moment
                await self?.refreshLimits()
            }
        }
    }

    /// Opening the panel should never show numbers that are minutes behind.
    func refreshIfOld() {
        let oldest = accounts.filter { !paused.contains($0.id) }.map { states[$0.id]?.snapshot?.fetchedAt ?? .distantPast }.min() ?? .now
        if Date().timeIntervalSince(oldest) > 60 { Task { await refreshLimits() } }
    }

    func refreshLimits(force: Bool = false) async {
        guard !refreshing, !demo else { return }
        refreshing = true
        defer { refreshing = false }
        await withTaskGroup(of: (Account, Result<UsageSnapshot, UsageError>).self) { g in
            for a in accounts where !paused.contains(a.id) {
                if let r = states[a.id]?.retryAt, r > .now { continue } // the service asked us to wait, even for a manual refresh
                g.addTask {
                    do { return (a, .success(try await a.provider == .claude ? ClaudeUsage.fetch(a) : CodexUsage.fetch(a))) }
                    catch let e as UsageError { return (a, .failure(e)) }
                    catch { return (a, .failure(.server(error.localizedDescription))) }
                }
            }
            for await (a, r) in g { apply(a, r) }
        }
        now = .now
        if let d = try? JSONEncoder().encode(states) { try? d.write(to: URL(fileURLWithPath: Self.statesFile), options: .atomic) }
    }

    private func apply(_ a: Account, _ r: Result<UsageSnapshot, UsageError>) {
        guard accounts.contains(a) else { return }
        var s = states[a.id] ?? AccountState()
        switch r {
        case .success(let u):
            s = AccountState(snapshot: u)
            for l in u.limits {
                let p = Pace(l), key = a.id + l.id, old = lastPace[key]
                lastPace[key] = p.status
                guard old != p.status, old != nil || p.status != .onPace else { continue }
                if p.status == .reached { post(.limitReached, "\(name(a)): \(l.name.lowercased()) limit reached", l.resetsAt.map { "Resets \(Fmt.time($0))" } ?? "", .account(a.id)) }
                else if p.status == .critical { post(.runningLow, "\(name(a)): \(l.name.lowercased()) limit running out", p.runsOutAt.map { "At this rate it runs out about \(Fmt.time($0))" } ?? "\(l.percent())% used", .account(a.id)) }
            }
        case .failure(let e):
            s.error = e
            if case .rateLimited(let t) = e { s.retryAt = Date().addingTimeInterval(min(max(t, 60), 3600)) }
        }
        states[a.id] = s
    }

    private func refreshLogs() async {
        guard let index else { return }
        let accounts = accounts
        let changed = await index.refresh(accounts)
        now = .now
        if changed || !firstIndexDone {
            today = (try? await index.days(since: Calendar.current.startOfDay(for: now))) ?? []
            week = await days(7)
            historyVersion += 1
        } else if let d = today.first?.day, d != Self.dayKey(now) { today = [] }
        await reloadSessions()
        firstIndexDone = true
        await checkAutoContinue()
    }

    func shares(_ a: Account, _ l: LimitWindow, _ by: LogIndex.ShareBy) async -> [(key: String, title: String?, share: Double)] {
        if demo {
            switch by {
            case .session: return [("1", "Checkout tests", 0.46), ("2", "Payment webhook retry", 0.31), ("3", "Docs cleanup", 0.18), ("4", "Upgrade dependencies", 0.05)]
            case .project: return [("/Users/me/shop", nil, 0.51), ("/Users/me/api", nil, 0.31), ("/Users/me/site", nil, 0.18)]
            case .model: return [("claude-opus-5-6", nil, 0.88), ("claude-haiku-5-5", nil, 0.12)]
            }
        }
        guard let start = l.startedAt else { return [] }
        return (try? await index?.shares(home: a.directory, since: start, by: by, model: l.model)) ?? []
    }
    /// Unlike `session`, tells "not there" apart from "couldn't read".
    func sessionIfKnown(_ id: String) async -> SessionRecord? {
        guard let index else { return nil }
        do {
            let s = try await index.session(id: id)
            if s == nil { autoContinue.remove(id) }
            return s
        } catch { return nil }
    }

    /// History days are stored as Gregorian dates, whatever calendar the Mac shows.
    static let gregorian = Calendar(identifier: .gregorian)
    static func dayKey(_ d: Date) -> String {
        let c = gregorian.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    func reloadSessions() async {
        guard let index, let recs = try? await index.sessions(limit: 100, includeBackground: showBackground) else { return }
        let homes = accounts.filter { $0.provider == .claude }.map(\.directory)
        let live = await Task.detached { homes.flatMap(LiveSessions.claude) }.value
        let byId = Dictionary(live.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let waiting = Set(requests.compactMap(\.session))
        let new = recs.map { r -> LiveSession in
            var s = LiveSession(record: r, status: .ended, since: r.lastAt)
            if let l = byId[r.id] {
                s.status = l.status; s.since = l.since ?? r.lastAt; s.pid = l.pid
                if r.title == nil, let n = l.name { s.record.title = n }
            } else if r.provider == .codex { s.status = LiveSessions.codex(r) }
            if waiting.contains(r.id) { s.status = .needsYou }
            return s
        }
        if firstIndexDone {
            for s in new where !s.record.background { // nobody is waiting for a background helper
                guard let old = lastStatus[s.id], old != s.status else { continue }
                if old == .working, s.status == .idle { post(.turnFinished, s.record.displayTitle, "\(s.record.provider.name) in \(s.record.project) is ready for you", .session(s.id)) }
                if s.status == .ended, s.record.provider == .claude { post(.sessionEnded, s.record.displayTitle, "\(s.record.provider.name) in \(s.record.project) has closed", .session(s.id)) }
            }
        }
        lastStatus = Dictionary(new.map { ($0.id, $0.status) }, uniquingKeysWith: { a, _ in a })
        let sorted = new.sorted { $0.status == $1.status ? $0.since > $1.since : $0.status < $1.status }
        if sorted != sessions { sessions = sorted }
    }

    func days(_ n: Int) async -> [DayUsage] {
        if demo { return demoHistory(n) }
        let start = Calendar.current.date(byAdding: .day, value: 1 - n, to: Calendar.current.startOfDay(for: .now))!
        return (try? await index?.days(since: start)) ?? []
    }
    func usage(_ id: String) async -> SessionUsage? {
        if demo { return SessionUsage(tokens: TokenCounts(input: 1200, cacheRead: 5_400_000, cacheWrite1h: 310_000, output: 42_000), requests: 61, cost: 4.4, models: ["claude-opus-5-6": 5_753_200]) }
        return try? await index?.usage(session: id)
    }
    func session(_ id: String) async -> SessionRecord? { try? await index?.session(id: id) }
    func search(_ q: String) async -> [SessionRecord] { (try? await index?.sessions(search: q, limit: 100, includeArchived: true, includeBackground: showBackground)) ?? [] }

    // MARK: Limits shown

    func name(_ a: Account) -> String { a.label.isEmpty ? a.provider.name : "\(a.provider.name), \(a.label)" }

    /// The limit shown in the menu bar.
    var headline: (Account, LimitWindow)? {
        if menuBarAccount == "week" {
            let all = accounts.filter { !paused.contains($0.id) }.compactMap { a in states[a.id]?.snapshot?.weekly.map { (a, $0) } }.filter { Pace($0.1, now: now).status != .waitingForReset }
            guard var l = all.first?.1 else { return nil }
            l.usedPercent = all.reduce(0) { $0 + $1.1.usedPercent } / Double(all.count)
            if all.count > 1 { l.name = "Weekly, average of all accounts" }
            return (all[0].0, l)
        }
        if menuBarAccount == "session" {
            let all = accounts.filter { !paused.contains($0.id) }.compactMap { a in states[a.id]?.snapshot?.headline(now: now).map { (a, $0) } }
                .filter { Pace($0.1, now: now).status != .waitingForReset }
            return all.first { [.critical, .reached].contains(Pace($0.1, now: now).status) } ?? all.first
        }
        let all = accounts.filter { !paused.contains($0.id) && (menuBarAccount == "auto" || menuBarAccount == $0.id) }
            .compactMap { a in states[a.id]?.snapshot?.tightest(now: now).map { (a, $0) } }
            .filter { Pace($0.1, now: now).status != .waitingForReset }
        return all.max { $0.1.usedPercent < $1.1.usedPercent }
    }

    func addAccount(_ p: Provider, directory: String, label: String) {
        let a = Account(provider: p, directory: directory, label: label)
        guard !accounts.contains(where: { $0.id == a.id }) else { return }
        accounts.append(a)
        if answerPrompts { applyHooks() }
        Task { await refreshLimits() }
    }

    func removeAccount(_ a: Account) {
        try? HookInstaller.remove(a)
        accounts.removeAll { $0.id == a.id }
        states[a.id] = nil
        paused.remove(a.id)
    }

    // MARK: Prompts

    private func startServer() {
        do {
            let s = PermissionServer { [weak self] e in
                Task { @MainActor in self?.handle(e) }
            }
            try s.start { [weak self] ok in Task { @MainActor in
                self?.serverRunning = ok
                if !ok { self?.problem = "Prompts can't be answered here because its local connection failed. Your terminal still asks." }
            } }
            server = s
        } catch { problem = "Prompts can't be answered here. Your terminal still asks. (\(error.localizedDescription))" }
    }

    private func handle(_ e: PermissionServer.Event) {
        switch e {
        case .asked(let r):
            // The switch is off but an old hook remains: hand it straight back to the terminal.
            guard answerPrompts else { server?.answer(r.id, .pass); return }
            requests.append(r)
        case .gone(let id): requests.removeAll { $0.id == id }
        }
        Task { await reloadSessions() }
    }

    func answer(_ r: PermissionRequest, _ d: PermissionDecision) {
        if !demo { server?.answer(r.id, d) }
        requests.removeAll { $0.id == r.id }
        Task { await reloadSessions() }
    }

    func applyHooks() {
        guard !demo else { return }
        for a in accounts {
            do {
                if answerPrompts { try HookInstaller.install(a) } else { try HookInstaller.remove(a) }
            } catch HookInstaller.Failure.unreadableSettings(let p) {
                problem = "\(name(a)) prompts stay in the terminal: \(p) isn't plain JSON, so UsagePal left it alone."
            } catch { problem = "Couldn't change \(name(a)) settings: \(error.localizedDescription)" }
        }
    }

    /// On quit the hooks go too, so nothing points at an app that isn't there.
    func shutDown() {
        guard !demo else { return }
        saveDay()
        for a in accounts { try? HookInstaller.remove(a) }
        server?.stop()
    }

    // MARK: Notices

    func muted(_ k: NoticeKind) -> Bool { !noticesOn || mutedNotices.contains(k.rawValue) }
    func chime(_ name: String) { if breakSound, !demo { NSSound(named: name)?.play() } }

    func post(_ k: NoticeKind, _ title: String, _ body: String, _ route: Route, seconds: Double = 9, actions: [NoticeAction] = []) {
        guard !muted(k) else { return }
        let n = Notice(kind: k, title: title, body: body, route: route, seconds: seconds, actions: actions)
        if quiet, k != .meeting { held.append(n) } else { show(n) } // a late meeting reminder is useless
    }
    func show(_ n: Notice) {
        if noticeSound, !demo { NSSound(named: "Pop")?.play() }
        notices.append(n)
        if notices.count > 4 { notices.removeFirst() }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(n.seconds))
            self?.dismiss(n.id)
        }
    }
    func dismiss(_ id: UUID) { notices.removeAll { $0.id == id } }

    /// Prompts shown as floating cards. Muted ones still wait in the panel.
    var cardRequests: [PermissionRequest] {
        quiet ? [] : requests.filter { !muted($0.questions.isEmpty ? .permission : .question) }
    }

    // MARK: Session actions

    func archive(_ s: SessionRecord) {
        Task { try? await index?.setArchived(s.id, !s.archived); await reloadSessions(); if route == .session(s.id) { route = .sessions } }
    }

    func trash(_ s: SessionRecord) {
        Task {
            guard await !Task.detached(operation: { LiveSessions.isInUse(s) }).value else {
                problem = "“\(s.displayTitle)” is still open. Close it first, then move it to the Trash."
                route = .now
                return
            }
            do {
                var out: NSURL?
                try FileManager.default.trashItem(at: URL(fileURLWithPath: s.path), resultingItemURL: &out)
                try await index?.removeSession(s.id)
                if let u = out as URL? {
                    undo = TrashUndo(record: s, trashed: u)
                    Task { try? await Task.sleep(for: .seconds(10)); if undo?.trashed == u { undo = nil } }
                }
                route = .sessions
                await reloadSessions()
            } catch { problem = "Couldn't move the session to the Trash: \(error.localizedDescription)" }
        }
    }

    func undoTrash() {
        guard let u = undo else { return }
        undo = nil
        Task {
            do {
                try FileManager.default.moveItem(at: u.trashed, to: URL(fileURLWithPath: u.record.path))
                try await index?.forgetFile(u.record.path)
                await refreshLogs()
            } catch { problem = "Couldn't restore the session. It is still in the Trash. (\(error.localizedDescription))" }
        }
    }

    func copyResume(_ s: SessionRecord) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(LiveSessions.resumeCommand(s), forType: .string)
    }

    func resume(_ s: SessionRecord) { Task { await runInTerminal(LiveSessions.resumeCommand(s), s.provider) } }

    func canShowApp(_ session: String?) -> Bool { sessions.first { $0.id == session }?.pid != nil }
    func showApp(_ session: String?) {
        guard let pid = sessions.first(where: { $0.id == session })?.pid else { return }
        for p in LiveSessions.ancestors(of: pid) {
            if let a = NSRunningApplication(processIdentifier: p), a.activationPolicy == .regular { a.activate(); return }
        }
    }

    // MARK: Demo data, for screenshots and layout checks

    private func loadDemo() {
        let n = Date.now
        accounts = [.standard(.claude), .standard(.codex)]
        states = [
            accounts[0].id: AccountState(snapshot: UsageSnapshot(plan: "Max 5×", limits: [
                LimitWindow(id: "s", name: "Session", usedPercent: 62, resetsAt: n + 9000, duration: 18000),
                LimitWindow(id: "w", name: "Weekly", usedPercent: 31, resetsAt: n + 300_000, duration: 604_800),
                LimitWindow(id: "wf", name: "Weekly, Fable", usedPercent: 8, resetsAt: n + 300_000, duration: 604_800)], fetchedAt: n - 240)),
            accounts[1].id: AccountState(snapshot: UsageSnapshot(plan: "Plus", limits: [
                LimitWindow(id: "s", name: "Session", usedPercent: 18, resetsAt: n + 9900, duration: 18000)], fetchedAt: n)),
        ]
        func s(_ id: String, _ p: Provider, _ t: String, _ dir: String, _ st: LiveStatus, _ ago: Double) -> LiveSession {
            LiveSession(record: SessionRecord(id: id, provider: p, home: Account.standard(p).directory, path: "/tmp/\(id)", title: t, cwd: "/Users/me/\(dir)", branch: "main", startedAt: n - ago - 3000, lastAt: n - ago,
                                              prompts: 7, tools: 48, lastPrompt: "Make the checkout tests pass", inTurn: st == .working, archived: false, background: false), status: st, since: n - ago)
        }
        sessions = [s("1", .claude, "Payment webhook retry", "api", .needsYou, 40), s("2", .codex, "Checkout tests", "shop", .working, 720), s("3", .claude, "Docs cleanup", "site", .working, 180),
                    s("4", .claude, "Upgrade dependencies", "shop", .idle, 1500), s("5", .codex, "Fix login redirect", "api", .ended, 30000)]
        requests = [PermissionRequest(provider: .claude, session: "1", cwd: "/Users/me/api", tool: "Bash", input: Data(#"{"command":"npm run migrate -- --env staging"}"#.utf8))]
        if CommandLine.arguments.contains("--limited") {
            requests = []
            sessions[3].record.limitNote = "You've hit your 5-hour limit"
            autoContinue = ["4"]
            states[accounts[0].id]?.snapshot?.limits[0].usedPercent = 100
        }
        if CommandLine.arguments.contains("--handoff") { handoffFor = "1" }
        if CommandLine.arguments.contains("--ask") { requests = [] }
        if CommandLine.arguments.contains("--long") {
            let c = (1...30).map { "echo step \($0)" }.joined(separator: "\\n")
            requests = [PermissionRequest(provider: .codex, session: "2", cwd: "/Users/me/shop", tool: "Bash", input: Data("{\"command\":\"\(c)\"}".utf8))]
        }
        if CommandLine.arguments.contains("--question") {
            requests.append(PermissionRequest(provider: .claude, session: "3", cwd: "/Users/me/site", tool: "AskUserQuestion", input: Data(#"{"questions":[{"question":"Which docs should I tidy first?","header":"Docs","options":[{"label":"Getting started","description":"Most visited"},{"label":"API reference","description":"Most out of date"}]}]}"#.utf8)))
            post(.turnFinished, "Upgrade dependencies", "Claude Code in shop is ready for you", .session("4"))
        }
        today = demoHistory(1)
        week = demoHistory(7)
        let c = Calendar.current, noon = c.date(bySettingHour: 15, minute: 40, second: 0, of: n)!
        now = noon
        day = DayLog(start: DayLog.dayStart(noon))
        day.active = [(8, 10, 9, 25), (9, 33, 11, 10), (11, 32, 12, 40), (13, 30, 14, 5), (14, 12, 15, 40)].map { a, b, x, y in
            .init(start: c.date(bySettingHour: a, minute: b, second: 0, of: n)!, end: c.date(bySettingHour: x, minute: y, second: 0, of: n)!) }
        if let g = day.gaps.first(where: { $0.span.length > 2400 }) { day.label(g, "Meal") }
        rest.on = true
        calendarOn = true
        calendarAccess = .fullAccess
        calendars = [CalendarInfo(id: "1", title: "Work", account: "iCloud", color: 0x3A87E0, normallyOn: true), CalendarInfo(id: "2", title: "Family", account: "iCloud", color: 0xB04AC8, normallyOn: true),
                     CalendarInfo(id: "3", title: "Holidays", account: "Other", color: 0x4AA564, normallyOn: false)]
        meetings = [Meeting(id: "m", title: "Design review", start: noon + 1500, end: noon + 5100, link: URL(string: "https://meet.google.com/abc-defg-hij")), Meeting(id: "k", title: "Weekly planning", start: noon + 9000, end: noon + 10800, link: nil)]
        if !CommandLine.arguments.contains("--day") { now = n; meetings = meetings.map { var m = $0; m.start = n + $0.start.timeIntervalSince(noon); m.end = n + $0.end.timeIntervalSince(noon); return m } }
        if CommandLine.arguments.contains("--widget") { widgetOn = true }
        if CommandLine.arguments.contains("--call") { meetings[0].start = n - 600; joined = meetings[0] }
        if CommandLine.arguments.contains("--break") { breakEnds = n + 272 }
        if CommandLine.arguments.contains("--rest") {
            requests = []
            show(Notice(kind: .rest, title: "Time for a short break", body: "1 h 31 min at the keyboard without one. One session is idle: give it something to do first.", route: .sessions, seconds: 120, actions: [NoticeAction("Take 5 min") { _ in }, NoticeAction("In 10 min") { _ in }]))
            show(Notice(kind: .meeting, title: "Design review", body: "Starts at 4:05 PM", route: .now, seconds: 120, actions: [NoticeAction("Join") { _ in }]))
        }
        firstIndexDone = true
        serverRunning = true
        if CommandLine.arguments.contains("--errors") {
            requests = []
            sessions = []
            states[accounts[0].id]?.error = .loginExpired
            states[accounts[0].id]?.snapshot?.fetchedAt = n - 7200
            states[accounts[1].id] = AccountState(error: .notInstalled)
        }
        let map: [String: Route] = ["sessions": .sessions, "history": .history, "account": .account(accounts[0].id), "session": .session("1")]
        if let i = CommandLine.arguments.firstIndex(of: "--route"), i + 1 < CommandLine.arguments.count { route = map[CommandLine.arguments[i + 1]] ?? .now }
    }

    private func demoHistory(_ n: Int) -> [DayUsage] {
        (0..<n).reversed().flatMap { i -> [DayUsage] in
            let d = Self.dayKey(Calendar.current.date(byAdding: .day, value: -i, to: .now)!), k = Double((i * 37 + 11) % 23) / 23
            return [DayUsage(day: d, provider: .claude, model: "claude-opus-5-6", tokens: Int(20e6 + 50e6 * k), requests: 210, cost: 18 + 40 * k),
                    DayUsage(day: d, provider: .codex, model: "gpt-6-astra", tokens: Int(6e6 + 20e6 * (1 - k)), requests: 80, cost: 6 + 9 * k)]
        }
    }
}
