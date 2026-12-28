import Foundation

public enum LiveStatus: Int, Sendable, Comparable {
    case needsYou, working, idle, ended
    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
    public var label: String {
        switch self { case .needsYou: "Needs you"; case .working: "Working"; case .idle: "Idle"; case .ended: "Ended" }
    }
}

public struct LiveClaudeSession: Sendable, Equatable {
    public var id: String
    public var pid: pid_t
    public var name: String?
    public var status: LiveStatus
    public var since: Date?
}

public enum LiveSessions {
    /// Claude Code writes one small file per running process. A file whose process has gone means the session ended.
    public static func claude(home: String) -> [LiveClaudeSession] {
        let dir = home + "/sessions"
        return ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).filter { $0.hasSuffix(".json") }.compactMap { f in
            guard let d = FileManager.default.contents(atPath: dir + "/" + f) else { return nil }
            return parse(d) { pid, updated in
                guard let started = startTime(pid) else { return false }
                // macOS reuses process numbers: one that started after the last update is a different program.
                return updated.map { started <= $0.addingTimeInterval(1) } ?? true
            }
        }
    }

    static func parse(_ d: Data, isAlive: (pid_t, Date?) -> Bool) -> LiveClaudeSession? {
        guard let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let id = o["sessionId"] as? String,
              let pid = (o["pid"] as? NSNumber)?.int32Value, pid > 0 else { return nil }
        let since = (o["statusUpdatedAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) }
        guard isAlive(pid, since) else { return nil }
        let status: LiveStatus = switch o["status"] as? String {
        case "busy": .working
        case "waiting": .needsYou
        default: .idle
        }
        return LiveClaudeSession(id: id, pid: pid, name: o["name"] as? String, status: status, since: since)
    }

    /// Codex records turns but not whether its window is still open, so an old silent session counts as ended.
    // ponytail: time-based guess; replace with Codex's thread status if it ever covers other processes.
    public static func codex(_ s: SessionRecord, now: Date = Date()) -> LiveStatus {
        let quiet = now.timeIntervalSince(s.lastAt)
        if s.inTurn { return quiet < 15 * 60 ? .working : .ended }
        return quiet < 30 * 60 ? .idle : .ended
    }

    /// The command that reopens a session, safe for any folder name.
    public static func resumeCommand(_ s: SessionRecord) -> String {
        let q = Shell.quote
        let a = Account(provider: s.provider, directory: s.home)
        let env = a.isDefault ? "" : (s.provider == .claude ? "CLAUDE_CONFIG_DIR=" : "CODEX_HOME=") + q(s.home) + " "
        let cd = s.cwd.map { "cd \(q($0)) && " } ?? ""
        return cd + env + (s.provider == .claude ? "claude --resume " : "codex resume ") + q(s.id)
    }

    private static func info(_ p: pid_t) -> kinfo_proc? {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride, mib = [CTL_KERN, KERN_PROC, KERN_PROC_PID, p]
        return sysctl(&mib, 4, &info, &size, nil, 0) == 0 && size > 0 ? info : nil
    }
    static func startTime(_ p: pid_t) -> Date? {
        info(p).map { Date(timeIntervalSince1970: Double($0.kp_proc.p_starttime.tv_sec) + Double($0.kp_proc.p_starttime.tv_usec) / 1e6) }
    }

    /// Whether anything still uses this session. Checked just before its transcript is moved to the Trash.
    public static func isInUse(_ s: SessionRecord) -> Bool {
        if s.provider == .claude, claude(home: s.home).contains(where: { $0.id == s.id }) { return true }
        // lsof prints the processes that hold the file open, and nothing when there are none.
        guard let r = Shell.run("/usr/sbin/lsof", ["-t", "--", s.path], timeout: 10), !r.timedOut else { return true }
        return !r.out.isEmpty
    }

    /// Parent processes, nearest first. Used to find the terminal or editor a session runs in.
    public static func ancestors(of pid: pid_t) -> [pid_t] {
        var out: [pid_t] = [], p = pid
        while p > 1, out.count < 20 {
            guard let i = info(p) else { break }
            p = i.kp_eproc.e_ppid
            out.append(p)
        }
        return out
    }
}
