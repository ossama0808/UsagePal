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
            return parse(d) { kill($0, 0) == 0 || errno == EPERM }
        }
    }

    static func parse(_ d: Data, isAlive: (pid_t) -> Bool) -> LiveClaudeSession? {
        guard let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let id = o["sessionId"] as? String,
              let pid = (o["pid"] as? NSNumber)?.int32Value, pid > 0, isAlive(pid) else { return nil }
        let status: LiveStatus = switch o["status"] as? String {
        case "busy": .working
        case "waiting": .needsYou
        default: .idle
        }
        return LiveClaudeSession(id: id, pid: pid, name: o["name"] as? String, status: status,
                                 since: (o["statusUpdatedAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) })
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
        func q(_ x: String) -> String { "'" + x.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let a = Account(provider: s.provider, directory: s.home)
        let env = a.isDefault ? "" : (s.provider == .claude ? "CLAUDE_CONFIG_DIR=" : "CODEX_HOME=") + q(s.home) + " "
        let cd = s.cwd.map { "cd \(q($0)) && " } ?? ""
        return cd + env + (s.provider == .claude ? "claude --resume " : "codex resume ") + q(s.id)
    }

    /// Parent processes, nearest first. Used to find the terminal or editor a session runs in.
    public static func ancestors(of pid: pid_t) -> [pid_t] {
        var out: [pid_t] = [], p = pid
        while p > 1, out.count < 20 {
            var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride, mib = [CTL_KERN, KERN_PROC, KERN_PROC_PID, p]
            guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { break }
            p = info.kp_eproc.e_ppid
            out.append(p)
        }
        return out
    }
}
