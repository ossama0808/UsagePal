import Foundation

public enum Provider: String, Codable, CaseIterable, Sendable {
    case claude, codex
    public var name: String { self == .claude ? "Claude Code" : "Codex" }
}

/// One login. Extra accounts are extra config folders (CLAUDE_CONFIG_DIR / CODEX_HOME).
public struct Account: Codable, Hashable, Identifiable, Sendable {
    public var provider: Provider
    public var directory: String
    public var label: String
    public var isDefault: Bool { directory == Account.standard(provider).directory }
    public var id: String { provider.rawValue + ":" + directory }

    public init(provider: Provider, directory: String, label: String = "") {
        self.provider = provider
        self.directory = directory
        self.label = label
    }

    public static func standard(_ p: Provider) -> Account {
        Account(provider: p, directory: NSHomeDirectory() + (p == .claude ? "/.claude" : "/.codex"))
    }
}

public struct LimitWindow: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var usedPercent: Double
    public var resetsAt: Date?
    public var duration: TimeInterval?

    public init(id: String, name: String, usedPercent: Double, resetsAt: Date?, duration: TimeInterval?) {
        self.id = id
        self.name = name
        self.usedPercent = usedPercent
        self.resetsAt = resetsAt
        self.duration = duration
    }

    /// When the current window began, if one is running.
    public var startedAt: Date? { resetsAt.flatMap { r in duration.map { r.addingTimeInterval(-$0) } } }
    /// The model a limit is for, when it covers only one.
    public var model: String? { id.range(of: "weekly_scoped:").map { String(id[$0.upperBound...]) } }

    /// The whole number to show, rounded the way Anthropic rounds it (13.9 is 14). "Left" is taken from it, so the two always add up to 100.
    public func percent(left: Bool = false) -> Int {
        let used = Int(min(max(usedPercent, 0), 100).rounded())
        return left ? 100 - used : used
    }
}

public struct UsageSnapshot: Codable, Hashable, Sendable {
    public var plan: String?
    public var limits: [LimitWindow]
    public var fetchedAt: Date

    public init(plan: String?, limits: [LimitWindow], fetchedAt: Date) {
        self.plan = plan
        self.limits = limits
        self.fetchedAt = fetchedAt
    }
}

public enum UsageError: Error, Equatable, Codable, Sendable {
    case notInstalled, notSignedIn, loginExpired, keychainDenied
    case rateLimited(retryAfter: TimeInterval)
    case offline
    case server(String)

    public func message(for p: Provider) -> String {
        let cli = p == .claude ? "claude" : "codex"
        switch self {
        case .notInstalled: return "\(p.name) isn't installed on this Mac."
        case .notSignedIn: return "No login found. Run \(cli) in a terminal and sign in."
        case .loginExpired: return "The saved login has expired. Use \(p.name) once and it renews itself."
        case .keychainDenied: return "macOS didn't allow access to the \(p.name) login. Try again and choose Allow."
        case .rateLimited: return "Asked too often. UsagePal will try again by itself."
        case .offline: return "Can't connect. Check your internet connection."
        case .server(let m): return "\(p.name) returned an error: \(m)"
        }
    }
}

public enum PaceStatus: String, Codable, Sendable {
    case onPace, fast, critical, reached, waitingForReset

    public var label: String {
        switch self {
        case .onPace: return "On pace"
        case .fast: return "Using it fast"
        case .critical: return "Running out"
        case .reached: return "Limit reached"
        case .waitingForReset: return "Window reset"
        }
    }
}

/// How a limit compares with the clock at one moment.
public struct Pace: Equatable, Sendable {
    /// Share of the window that has passed, 0...100. Nil when the window length is unknown.
    public var clockPercent: Double?
    public var status: PaceStatus
    /// Set only when the limit would be used up before it resets.
    public var runsOutAt: Date?
    /// Expected use at reset, capped at 100.
    public var projectedPercent: Double?

    /// Below this share of the window, an average rate is mostly noise.
    static let minimumClockForForecast = 5.0

    public init(_ w: LimitWindow, now: Date = Date()) {
        let used = min(max(w.usedPercent, 0), 100)
        guard let reset = w.resetsAt else {
            status = used >= 100 ? .reached : used >= 90 ? .critical : .onPace
            return
        }
        if reset <= now { status = .waitingForReset; return }
        guard let duration = w.duration, duration > 0 else {
            status = used >= 100 ? .reached : used >= 90 ? .critical : .onPace
            return
        }
        let elapsed = min(max(duration - reset.timeIntervalSince(now), 0), duration)
        let clock = elapsed / duration * 100
        clockPercent = clock
        if used >= 100 { status = .reached; return }
        if clock >= Self.minimumClockForForecast, used > 0 {
            projectedPercent = min(used / clock * 100, 100)
            let out = now.addingTimeInterval((100 - used) / used * elapsed)
            if out < reset { runsOutAt = out }
        }
        let ahead = used - clock
        if used >= 90 || (runsOutAt != nil && ahead > 20) { status = .critical }
        else if runsOutAt != nil && ahead > 5 { status = .fast }
        else { status = .onPace }
    }
}

public extension UsageSnapshot {
    /// The limit that deserves attention: the one furthest along, worst status first.
    /// The session limit, unless another limit is running out: that one matters more.
    func headline(now: Date = Date()) -> LimitWindow? {
        if let t = tightest(now: now), [.critical, .reached].contains(Pace(t, now: now).status) { return t }
        return limits.min { $0.duration ?? .infinity < $1.duration ?? .infinity }
    }

    func tightest(now: Date = Date()) -> LimitWindow? {
        func rank(_ s: PaceStatus) -> Int {
            switch s { case .reached: 4; case .critical: 3; case .fast: 2; case .onPace: 1; case .waitingForReset: 0 }
        }
        return limits.max { a, b in
            let (x, y) = (rank(Pace(a, now: now).status), rank(Pace(b, now: now).status))
            return x == y ? a.usedPercent < b.usedPercent : x < y
        }
    }
}
