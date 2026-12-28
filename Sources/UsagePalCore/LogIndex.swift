import Foundation

public struct DayUsage: Hashable, Sendable {
    public init(day: String, provider: Provider, model: String, tokens: Int, requests: Int, cost: Double?) {
        self.day = day; self.provider = provider; self.model = model; self.tokens = tokens; self.requests = requests; self.cost = cost
    }
    public var day: String // yyyy-MM-dd, local time
    public var provider: Provider
    public var model: String
    public var tokens: Int
    public var requests: Int
    /// Nil when any part of it used a model without a known price.
    public var cost: Double?
}

public struct SessionRecord: Identifiable, Hashable, Sendable {
    public init(id: String, provider: Provider, home: String, path: String, title: String?, cwd: String?, branch: String?, startedAt: Date, lastAt: Date, prompts: Int, tools: Int, lastPrompt: String?, inTurn: Bool, archived: Bool, background: Bool, limitNote: String? = nil) {
        self.id = id; self.provider = provider; self.home = home; self.path = path; self.title = title; self.cwd = cwd; self.branch = branch; self.startedAt = startedAt; self.lastAt = lastAt; self.prompts = prompts; self.tools = tools; self.lastPrompt = lastPrompt; self.inTurn = inTurn; self.archived = archived; self.background = background; self.limitNote = limitNote
    }
    public var id: String
    public var provider: Provider
    public var home: String
    public var path: String
    public var title: String?
    public var cwd: String?
    public var branch: String?
    public var startedAt: Date
    public var lastAt: Date
    public var prompts: Int
    public var tools: Int
    public var lastPrompt: String?
    public var inTurn: Bool
    public var archived: Bool
    public var background: Bool
    /// What the tool said when a usage limit stopped this session. Nil once it has gone on.
    public var limitNote: String?

    public var project: String { cwd.map { ($0 as NSString).lastPathComponent } ?? "Unknown folder" }
    public var displayTitle: String { title ?? lastPrompt.map { String($0.prefix(60)) } ?? project }
}

public struct SessionUsage: Sendable, Equatable {
    public init(tokens: TokenCounts = TokenCounts(), requests: Int = 0, cost: Double? = 0, models: [String: Int] = [:]) {
        self.tokens = tokens; self.requests = requests; self.cost = cost; self.models = models
    }
    public var tokens = TokenCounts()
    public var requests = 0
    public var cost: Double? = 0
    public var models: [String: Int] = [:]
}

/// Reads Claude Code and Codex logs into a small local database. Only appended bytes are read after the first pass.
/// The index also outlives the logs: Claude Code deletes transcripts after a while, history here stays.
public actor LogIndex {
    private let db: Database

    public init(path: String) throws {
        db = try Database(path: path)
        try db.exec("""
        CREATE TABLE IF NOT EXISTS files(path TEXT PRIMARY KEY, inode INTEGER, offset INTEGER, state TEXT);
        CREATE TABLE IF NOT EXISTS usage(id TEXT PRIMARY KEY, provider TEXT, home TEXT, session TEXT, ts REAL, model TEXT,
          input INTEGER, cache_read INTEGER, write5m INTEGER, write1h INTEGER, output INTEGER, cost REAL) WITHOUT ROWID;
        CREATE INDEX IF NOT EXISTS usage_ts ON usage(ts);
        CREATE INDEX IF NOT EXISTS usage_session ON usage(session);
        CREATE TABLE IF NOT EXISTS sessions(id TEXT PRIMARY KEY, provider TEXT, home TEXT, path TEXT, title TEXT, cwd TEXT, branch TEXT,
          started REAL, last REAL, prompts INTEGER, tools INTEGER, last_prompt TEXT, in_turn INTEGER, background INTEGER, archived INTEGER DEFAULT 0);
        CREATE INDEX IF NOT EXISTS sessions_last ON sessions(last);
        """)
        try? db.exec("ALTER TABLE sessions ADD COLUMN limit_note TEXT") // fails harmlessly when it is already there
    }

    // MARK: Reading

    /// Carried between reads of the same file.
    struct FileState: Codable {
        var session: String?, cwd: String?, branch: String?, title: String?, lastPrompt: String?, model: String?
        var customTitle = false
        var prompts = 0, tools = 0, lastTotal = 0, historyStart = 0
        var started: Double?, last: Double?
        var parent: String?, forkedAt: Double?
        var inTurn = false, subagent = false, background = false
        var limitNote: String?
        /// Files read by an older version lack this key, so they no longer decode and are read again once.
        var format2 = true
    }

    /// Returns true when anything changed.
    @discardableResult
    public func refresh(_ accounts: [Account]) -> Bool {
        var changed = false
        for a in accounts {
            for f in Self.logFiles(a) {
                if Task.isCancelled { return changed }
                // One unreadable file must not stop the others.
                if (try? ingest(f, account: a)) == true { changed = true }
            }
            if a.provider == .codex, (try? readCodexTitles(a)) == true { changed = true }
        }
        return changed
    }

    static func logFiles(_ a: Account) -> [String] {
        let root = a.directory + (a.provider == .claude ? "/projects" : "/sessions")
        guard let e = FileManager.default.enumerator(at: URL(fileURLWithPath: root).resolvingSymlinksInPath(), includingPropertiesForKeys: nil) else { return [] }
        return e.compactMap { ($0 as? URL)?.path }.filter { $0.hasSuffix(".jsonl") }
            .sorted() // Codex paths start with the date, so a parent is read before its forks
    }

    func ingest(_ path: String, account: Account) throws -> Bool {
        var st = stat()
        guard stat(path, &st) == 0 else { return false }
        let inode = Int(st.st_ino), size = Int(st.st_size)
        var state = FileState(), offset = 0
        try db.run("SELECT inode, offset, state FROM files WHERE path=?", [path]) { r in
            // A replaced or shortened file is read again from the start. Usage ids stop it counting twice.
            guard r.int(0) == inode, r.int(1) <= size, let s = r.string(2),
                  let d = try? JSONDecoder().decode(FileState.self, from: Data(s.utf8)) else { return }
            state = d
            offset = r.int(1)
        }
        guard size > offset else { return false }
        let h = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
        defer { try? h.close() }
        try h.seek(toOffset: UInt64(offset))
        let start = offset
        try db.transaction {
            var carry = Data(), end = false
            while !end {
                try autoreleasepool {
                    guard let chunk = try h.read(upToCount: 4 << 20), !chunk.isEmpty else { end = true; return }
                    carry.append(chunk)
                    var used = 0
                    try carry.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
                        let base = b.baseAddress!
                        while let nl = memchr(base + used, 10, b.count - used) {
                            let len = nl - UnsafeMutableRawPointer(mutating: base + used)
                            try line(UnsafeRawBufferPointer(start: base + used, count: len), account, &state, path)
                            used += len + 1
                        }
                    }
                    // A half-written last line stays unread until its newline arrives.
                    offset += used
                    carry = Data(carry.dropFirst(used))
                }
            }
            guard offset > start else { return }
            let s = String(decoding: try JSONEncoder().encode(state), as: UTF8.self)
            try db.run("INSERT OR REPLACE INTO files VALUES(?,?,?,?)", [path, inode, offset, s])
            try saveSession(state, account, path)
        }
        return offset > start
    }

    private func saveSession(_ s: FileState, _ a: Account, _ path: String) throws {
        guard let id = s.session, let started = s.started, let last = s.last, !s.subagent else { return }
        try db.run("""
        INSERT INTO sessions(id,provider,home,path,title,cwd,branch,started,last,prompts,tools,last_prompt,in_turn,background,limit_note) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
        ON CONFLICT(id) DO UPDATE SET path=excluded.path, title=COALESCE(excluded.title,title), cwd=excluded.cwd, branch=excluded.branch,
          started=MIN(started,excluded.started), last=excluded.last, prompts=excluded.prompts, tools=excluded.tools,
          last_prompt=excluded.last_prompt, in_turn=excluded.in_turn, background=excluded.background, limit_note=excluded.limit_note, archived=CASE WHEN excluded.last>last THEN 0 ELSE archived END
        """, [id, a.provider.rawValue, a.directory, path, s.title, s.cwd, s.branch, started, last, s.prompts, s.tools, s.lastPrompt, s.inTurn ? 1 : 0, s.background ? 1 : 0, s.limitNote])
    }

    private static func has(_ b: UnsafeRawBufferPointer, _ needle: StaticString) -> Bool {
        memmem(b.baseAddress!, b.count, needle.utf8Start, needle.utf8CodeUnitCount) != nil
    }

    private func line(_ b: UnsafeRawBufferPointer, _ a: Account, _ s: inout FileState, _ path: String) throws {
        guard b.count > 2 else { return }
        // Logs hold huge lines (tool output, images). Skip those cheaply before parsing any JSON.
        let wanted = a.provider == .claude
            ? (Self.has(b, "\"type\":\"assistant\"") || (Self.has(b, "\"type\":\"user\"") && !Self.has(b, "\"tool_use_id\"")) || Self.has(b, "-title\""))
            : (Self.has(b, "\"token_count\"") || Self.has(b, "\"session_meta\"") || Self.has(b, "\"turn_context\"") || Self.has(b, "\"task_") || Self.has(b, "\"turn_aborted\"")
                || Self.has(b, "\"user_message\"") || Self.has(b, "_call\""))
        guard wanted, let o = try? JSONSerialization.jsonObject(with: Data(b)) as? [String: Any], let type = o["type"] as? String else { return }
        let ts = (o["timestamp"] as? String).flatMap(ISO.parse)?.timeIntervalSince1970
        if a.provider == .claude { try claude(o, type, ts, a, &s, path) } else { try codex(o, type, ts, a, &s) }
    }

    private func touch(_ s: inout FileState, _ ts: Double?) {
        guard let ts else { return }
        s.started = min(s.started ?? ts, ts)
        s.last = max(s.last ?? ts, ts)
    }

    private func claude(_ o: [String: Any], _ type: String, _ ts: Double?, _ a: Account, _ s: inout FileState, _ path: String) throws {
        if path.contains("/subagents/") { s.subagent = true }
        if s.session == nil { s.session = o["sessionId"] as? String }
        switch type {
        case "ai-title": if !s.customTitle, let t = o["aiTitle"] as? String { s.title = t }
        case "custom-title": if let t = o["customTitle"] as? String { s.title = t; s.customTitle = true }
        case "user":
            if s.cwd == nil {
                s.cwd = o["cwd"] as? String
                // Started by another program (plugins, scripts), not typed by a person.
                s.background = (o["entrypoint"] as? String)?.hasPrefix("sdk") == true
            }
            if let g = o["gitBranch"] as? String, !g.isEmpty, g != "HEAD" { s.branch = g }
            touch(&s, ts)
            guard o["isMeta"] as? Bool != true, o["isSidechain"] as? Bool != true, let m = o["message"] as? [String: Any] else { return }
            let text = m["content"] as? String ?? (m["content"] as? [[String: Any]])?.compactMap { $0["text"] as? String }.last ?? ""
            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty, !t.hasPrefix("<"), !t.hasPrefix("[Request interrupted") else { return }
            s.prompts += 1
            s.lastPrompt = String(t.prefix(300))
            s.limitNote = nil
        case "assistant":
            touch(&s, ts)
            if o["isSidechain"] as? Bool != true {
                let limited = o["isApiErrorMessage"] as? Bool == true && o["error"] as? String == "rate_limit"
                let said = ((o["message"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String
                s.limitNote = limited ? String((said ?? "Usage limit reached").prefix(200)) : nil
            }
            guard let m = o["message"] as? [String: Any], let model = m["model"] as? String, model != "<synthetic>",
                  let id = m["id"] as? String, let u = m["usage"] as? [String: Any], let ts else { return }
            s.tools += (m["content"] as? [[String: Any]] ?? []).filter { $0["type"] as? String == "tool_use" }.count
            func n(_ d: [String: Any]?, _ k: String) -> Int { (d?[k] as? NSNumber)?.intValue ?? 0 }
            let split = u["cache_creation"] as? [String: Any]
            let h1 = n(split, "ephemeral_1h_input_tokens")
            let t = TokenCounts(input: n(u, "input_tokens"), cacheRead: n(u, "cache_read_input_tokens"),
                                cacheWrite5m: max(n(u, "cache_creation_input_tokens") - h1, 0), cacheWrite1h: h1, output: n(u, "output_tokens"))
            // One reply is logged once per content block, so the message id is the unit, not the line.
            try add("claude:" + id, a, s.session, ts, model, t, fast: u["speed"] as? String == "fast")
        default: break
        }
    }

    private func codex(_ o: [String: Any], _ type: String, _ ts: Double?, _ a: Account, _ s: inout FileState) throws {
        guard let p = o["payload"] as? [String: Any] else { return }
        let ordinal = (o["ordinal"] as? NSNumber)?.intValue
        switch type {
        case "session_meta":
            guard s.session == nil else { return } // a forked log repeats its parent's header
            s.session = p["id"] as? String
            s.cwd = p["cwd"] as? String
            s.branch = (p["git"] as? [String: Any])?["branch"] as? String
            s.subagent = (p["source"] as? [String: Any])?["subagent"] != nil
            s.historyStart = (p["subagent_history_start_ordinal"] as? NSNumber)?.intValue ?? 0
            if let f = p["forked_from_id"] as? String { s.parent = f; s.forkedAt = ts }
            touch(&s, ts)
        case "turn_context": s.model = p["model"] as? String ?? s.model
        case "response_item":
            if let t = p["type"] as? String, t.hasSuffix("_call") { s.tools += 1; touch(&s, ts) }
        case "event_msg":
            touch(&s, ts)
            switch p["type"] as? String {
            case "task_started": s.inTurn = true; s.limitNote = nil
            case "task_complete", "turn_aborted":
                s.inTurn = false
                if let e = p["error"] as? [String: Any], e["codex_error_info"] as? String == "usage_limit_exceeded" { s.limitNote = "You've hit your Codex usage limit" }
            case "user_message":
                if let m = (p["message"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !m.isEmpty {
                    s.prompts += 1
                    s.lastPrompt = String(m.prefix(300))
                }
            case "token_count":
                guard let info = p["info"] as? [String: Any], let total = info["total_token_usage"] as? [String: Any],
                      let last = info["last_token_usage"] as? [String: Any], let ts, let session = s.session else { return }
                func n(_ d: [String: Any], _ k: String) -> Int { (d[k] as? NSNumber)?.intValue ?? 0 }
                let sum = n(total, "total_tokens")
                defer { s.lastTotal = sum }
                // Repeated events and history copied from a parent session are not new usage.
                guard sum != s.lastTotal, (ordinal ?? .max) >= s.historyStart else { return }
                if let parent = s.parent, s.historyStart == 0 {
                    // A session forked by hand starts with a copy of its parent's events.
                    var copied = ts < s.forkedAt ?? 0
                    try db.run("SELECT 1 FROM usage WHERE id=?", ["codex:\(parent):\(sum)"]) { _ in copied = true }
                    if copied { return }
                }
                let read = n(last, "cached_input_tokens"), write = n(last, "cache_write_input_tokens")
                let t = TokenCounts(input: max(n(last, "input_tokens") - read - write, 0), cacheRead: read, cacheWrite5m: write, output: n(last, "output_tokens"))
                try add("codex:\(session):\(sum)", a, session, ts, s.model ?? "unknown", t)
            default: break
            }
        default: break
        }
    }

    private func add(_ id: String, _ a: Account, _ session: String?, _ ts: Double, _ model: String, _ t: TokenCounts, fast: Bool = false) throws {
        guard t.total > 0 else { return }
        try db.run("""
        INSERT INTO usage VALUES(?,?,?,?,?,?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET output=excluded.output, cost=excluded.cost WHERE excluded.output>output
        """, [id, a.provider.rawValue, a.directory, session, ts, model, t.input, t.cacheRead, t.cacheWrite5m, t.cacheWrite1h, t.output, Pricing.cost(model, t, fast: fast)])
    }

    private func readCodexTitles(_ a: Account) throws -> Bool {
        guard let d = FileManager.default.contents(atPath: a.directory + "/session_index.jsonl") else { return false }
        var changed = false
        try db.transaction {
            for l in d.split(separator: 10) {
                guard let o = try? JSONSerialization.jsonObject(with: Data(l)) as? [String: Any], let id = o["id"] as? String, let t = o["thread_name"] as? String, !t.isEmpty else { continue }
                if try db.run("UPDATE sessions SET title=? WHERE id=? AND title IS NOT ?", [t, id, t]) > 0 { changed = true }
            }
        }
        return changed
    }

    // MARK: Queries

    public func days(since: Date, home: String? = nil) throws -> [DayUsage] {
        var out: [DayUsage] = []
        try db.run("""
        SELECT date(ts,'unixepoch','localtime') d, provider, model, SUM(input+cache_read+write5m+write1h+output), COUNT(*),
          CASE WHEN COUNT(cost)=COUNT(*) THEN SUM(cost) END
        FROM usage WHERE ts>=? AND (?2 IS NULL OR home=?2) GROUP BY d, provider, model ORDER BY d
        """, [since, home]) { r in
            guard let p = Provider(rawValue: r.string(1) ?? "") else { return }
            out.append(DayUsage(day: r.string(0) ?? "", provider: p, model: r.string(2) ?? "", tokens: r.int(3), requests: r.int(4), cost: r.double(5)))
        }
        return out
    }

    public enum ShareBy: String, CaseIterable, Sendable { case session, project, model }
    /// Who used an account since a moment: each part's share of 1, largest first. The key is a session id, a folder or a model.
    /// Services don't publish how they count towards a limit, so the API price of the work stands in for it.
    public func shares(home: String, since: Date, by: ShareBy, model: String? = nil) throws -> [(key: String, title: String?, share: Double)] {
        let key = switch by { case .session: "u.session"; case .project: "s.cwd"; case .model: "u.model" }
        var out: [(key: String, title: String?, share: Double)] = []
        try db.run("""
        SELECT IFNULL(\(key),''), COALESCE(MAX(s.title), MAX(SUBSTR(s.last_prompt,1,60)), MAX(s.cwd)),
          SUM(COALESCE(u.cost, (u.input+u.write5m+u.write1h)*5e-6 + u.cache_read*5e-7 + u.output*25e-6)) c
        FROM usage u LEFT JOIN sessions s ON s.id=u.session
        WHERE u.home=? AND u.ts>=? AND (?3 IS NULL OR u.model LIKE '%'||?3||'%') GROUP BY 1 ORDER BY c DESC
        """, [home, since, model]) { r in out.append((r.string(0) ?? "", r.string(1), r.double(2) ?? 0)) }
        let total = out.reduce(0) { $0 + $1.share }
        return total > 0 ? out.map { ($0.key, $0.title, $0.share / total) } : []
    }

    public func usage(session: String) throws -> SessionUsage {
        var u = SessionUsage()
        try db.run("""
        SELECT model, SUM(input), SUM(cache_read), SUM(write5m), SUM(write1h), SUM(output), COUNT(*), CASE WHEN COUNT(cost)=COUNT(*) THEN SUM(cost) END
        FROM usage WHERE session=? GROUP BY model
        """, [session]) { r in
            u.tokens.input += r.int(1); u.tokens.cacheRead += r.int(2); u.tokens.cacheWrite5m += r.int(3)
            u.tokens.cacheWrite1h += r.int(4); u.tokens.output += r.int(5)
            u.requests += r.int(6)
            u.models[r.string(0) ?? ""] = (1...5).reduce(0) { $0 + r.int(Int32($1)) }
            u.cost = u.cost.flatMap { c in r.double(7).map { c + $0 } }
        }
        return u
    }

    public func sessions(search: String = "", limit: Int = 200, includeArchived: Bool = false, includeBackground: Bool = true, id: String? = nil) throws -> [SessionRecord] {
        var out: [SessionRecord] = []
        let q = "%" + search.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "%", with: "\\%").replacingOccurrences(of: "_", with: "\\_") + "%"
        try db.run("""
        SELECT id,provider,home,path,title,cwd,branch,started,last,prompts,tools,last_prompt,in_turn,archived,background,limit_note FROM sessions
        WHERE (archived=0 OR ?1) AND (background=0 OR ?4) AND (?5 IS NULL OR id=?5) AND (IFNULL(title,'')||' '||IFNULL(cwd,'')||' '||IFNULL(branch,'')||' '||IFNULL(last_prompt,'')) LIKE ?2 ESCAPE '\\'
        ORDER BY last DESC LIMIT ?3
        """, [includeArchived ? 1 : 0, q, limit, includeBackground ? 1 : 0, id]) { r in
            guard let id = r.string(0), let p = Provider(rawValue: r.string(1) ?? ""), let s = r.date(7), let l = r.date(8) else { return }
            out.append(SessionRecord(id: id, provider: p, home: r.string(2) ?? "", path: r.string(3) ?? "", title: r.string(4), cwd: r.string(5), branch: r.string(6),
                                     startedAt: s, lastAt: l, prompts: r.int(9), tools: r.int(10), lastPrompt: r.string(11), inTurn: r.int(12) == 1, archived: r.int(13) == 1, background: r.int(14) == 1, limitNote: r.string(15)))
        }
        return out
    }

    public func session(id: String) throws -> SessionRecord? {
        try sessions(limit: 1, includeArchived: true, id: id).first
    }

    public func setArchived(_ id: String, _ on: Bool) throws { try db.run("UPDATE sessions SET archived=? WHERE id=?", [on ? 1 : 0, id]) }
    /// Forgets a trashed session but keeps its usage, so past totals stay right.
    public func removeSession(_ id: String) throws { try db.run("DELETE FROM sessions WHERE id=?", [id]) }
    /// Makes the next refresh read this file from the start, to bring back a restored session.
    public func forgetFile(_ path: String) throws { try db.run("DELETE FROM files WHERE path=?", [path]) }
}
