import Foundation

public extension UsageSnapshot {
    /// The limit still holding back a session that stopped at `stop` with `note` ("You've hit your 5-hour limit…"), or nil when it can go on.
    /// Only trust nil together with `isFresh`.
    func blocker(note: String, stoppedAt stop: Date, now: Date = Date()) -> LimitWindow? {
        limits.filter { l in
            // A limit on one model only matters if it is the one that stopped the session.
            if let m = l.model, !note.localizedCaseInsensitiveContains(m) { return false }
            // Codex can report separate allowances for special models. Its own is called "codex".
            if l.id.hasSuffix(":primary") || l.id.hasSuffix(":secondary"), !l.id.hasPrefix("codex:") { return false }
            guard l.usedPercent >= 95 else { return false }
            if l.usedPercent >= 100 { return true }
            // Readings can sit just under 100 while the service already refuses, so wait for the window to roll over.
            guard let r = l.resetsAt, let d = l.duration else { return false }
            return stop >= r.addingTimeInterval(-d - 60)
        }.max { ($0.resetsAt ?? .distantPast) < ($1.resetsAt ?? .distantPast) }
    }

    /// The limit that probably stopped the session, from a reading that may be a few minutes older than the stop.
    func expected(note: String, stoppedAt stop: Date) -> LimitWindow? {
        blocker(note: note, stoppedAt: stop) ?? limits.filter { l in
            let weekly = (l.duration ?? 0) > 86400
            return l.model == nil && l.id.hasPrefix("codex:") == note.contains("Codex") && (note.contains("Codex") || weekly == note.localizedCaseInsensitiveContains("weekly"))
                && l.resetsAt.map { $0 > stop } == true
        }.max { $0.usedPercent < $1.usedPercent }
    }

    /// Read after the session stopped, and no limit has reset since.
    func isFresh(since stop: Date, now: Date = Date()) -> Bool {
        fetchedAt > stop && !limits.contains { l in l.usedPercent >= 95 && l.resetsAt.map { $0 <= now } == true }
    }
}

public extension LiveSessions {
    static let continuePrompt = "Continue where you left off. You stopped because of a usage limit, and it has now reset."

    /// Reopens a session and gives it a prompt. `copy` leaves the original alone, for when it is still open somewhere.
    static func continueCommand(_ s: SessionRecord, copy: Bool) -> String {
        var c = resumeCommand(s)
        if copy {
            if s.provider == .claude { c += " --fork-session" }
            else { c = c.replacingOccurrences(of: "codex resume " + Shell.quote(s.id), with: "codex fork " + Shell.quote(s.id)) }
        }
        return c + " " + Shell.quote(continuePrompt)
    }

    /// Starts a new session in the other tool with the text of `file`, which is deleted once read.
    static func handoffCommand(to a: Account, cwd: String?, file: String) -> String {
        let q = Shell.quote
        let env = a.isDefault ? "" : (a.provider == .claude ? "CLAUDE_CONFIG_DIR=" : "CODEX_HOME=") + q(a.directory) + " "
        return (cwd.map { "cd \(q($0)) && " } ?? "") + "P=\"$(cat \(q(file)))\" && rm -f \(q(file)) && " + env + (a.provider == .claude ? "claude" : "codex") + " -- \"$P\""
    }
}

/// Text that lets the other tool pick up a session. Built here from the log, so making it uses no tokens and sends nothing.
public enum Handoff {
    public static func text(_ s: SessionRecord) -> String {
        let (asked, said, files) = read(s)
        var out = ["Continue work that was started in \(s.provider.name).", "Task: \(s.displayTitle)"]
        if let c = s.cwd { out.append("Folder: \(c)" + (s.branch.map { ", branch \($0)" } ?? "")) }
        if !asked.isEmpty { out.append("What I asked for most recently:\n" + asked.suffix(3).map { "- " + clip($0, 700) }.joined(separator: "\n")) }
        if let l = said { out.append("Its last message:\n" + clip(l, 2000)) }
        if !files.isEmpty { out.append("Files it edited:\n" + files.suffix(20).map { "- " + $0 }.joined(separator: "\n")) }
        out.append("Before changing anything, look at the current state of the files (for example with git status and git diff), then carry on from there.")
        return out.joined(separator: "\n\n")
    }

    private static func clip(_ s: String, _ n: Int) -> String { s.count > n ? s.prefix(n) + "…" : s }

    /// Reads the end of the log only: enough for the latest messages, whatever its size.
    static func read(_ s: SessionRecord, last bytes: UInt64 = 4 << 20) -> (asked: [String], said: String?, files: [String]) {
        var asked: [String] = [], said: String?, files: [String] = []
        guard let h = FileHandle(forReadingAtPath: s.path) else { return (s.lastPrompt.map { [$0] } ?? [], nil, []) }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        try? h.seek(toOffset: size > bytes ? size - bytes : 0)
        func file(_ f: String) { files.removeAll { $0 == f }; files.append(f) }
        func texts(_ c: Any?) -> String {
            (c as? String ?? (c as? [[String: Any]])?.compactMap { $0["text"] as? String }.joined(separator: "\n") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        for l in ((try? h.readToEnd()) ?? Data()).split(separator: 10) {
            guard let o = try? JSONSerialization.jsonObject(with: Data(l)) as? [String: Any], o["isSidechain"] as? Bool != true, o["isMeta"] as? Bool != true else { continue }
            if s.provider == .claude {
                guard let m = o["message"] as? [String: Any], o["isApiErrorMessage"] as? Bool != true else { continue }
                let t = texts(m["content"])
                if o["type"] as? String == "user", !t.isEmpty, !t.hasPrefix("<"), !t.hasPrefix("[Request interrupted") { asked.append(t) }
                if o["type"] as? String == "assistant" {
                    if !t.isEmpty { said = t }
                    for b in m["content"] as? [[String: Any]] ?? [] where ["Edit", "Write", "MultiEdit", "NotebookEdit"].contains(b["name"] as? String) {
                        let i = b["input"] as? [String: Any]
                        if let f = (i?["file_path"] ?? i?["notebook_path"]) as? String { file(f) }
                    }
                }
            } else if let p = o["payload"] as? [String: Any] {
                switch p["type"] as? String {
                case "user_message": if let t = p["message"] as? String, !t.isEmpty { asked.append(t.trimmingCharacters(in: .whitespacesAndNewlines)) }
                case "message" where p["role"] as? String == "assistant": let t = texts(p["content"]); if !t.isEmpty { said = t }
                case "custom_tool_call", "function_call":
                    let i = (p["input"] ?? p["arguments"]) as? String ?? ""
                    for m in i.matches(of: #/\*\*\* (?:Update|Add) File: ([^\n\\"`]+)/#) { file(String(m.1).trimmingCharacters(in: .whitespaces)) }
                default: break
                }
            }
        }
        return (asked, said, files)
    }
}

/// Release notes, written once in notes/<version>.md for both GitHub and the app.
public struct ReleaseNotes: Equatable, Sendable, Identifiable {
    public struct Item: Equatable, Sendable {
        public var title: String?
        public var text: String
        public var symbol: String?
    }
    public struct Section: Equatable, Sendable {
        public var title: String
        public var items: [Item]
    }
    public var version: String
    public var sections: [Section]
    public var id: String { version }

    /// Reads "**Heading**" lines and "- " bullets; other lines (install steps) are for GitHub only.
    /// A bullet can open with "**Title:**" and end with an icon name in a comment, which GitHub hides.
    public init(version: String, markdown: String) {
        var found: [Section] = []
        for raw in markdown.split(separator: "\n") {
            let l = raw.trimmingCharacters(in: .whitespaces)
            if let m = l.wholeMatch(of: #/\*\*([^*]+)\*\*/#) { found.append(Section(title: String(m.1), items: [])) }
            else if let m = l.wholeMatch(of: #/- (?:\*\*([^*]+?):?\*\* ?)?(.*?)(?: *<!-- *([a-z0-9.]+) *-->)?/#), !found.isEmpty {
                found[found.count - 1].items.append(Item(title: m.1.map(String.init), text: String(m.2), symbol: m.3.map(String.init)))
            }
        }
        self.version = version
        sections = found.filter { !$0.items.isEmpty }
    }

    /// Notes for every version after `last`, up to `current`, newest first.
    public static func load(from directory: URL, after last: String, upTo current: String) -> [ReleaseNotes] {
        func older(_ a: String, _ b: String) -> Bool { a.compare(b, options: .numeric) == .orderedAscending }
        return ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "md" }.map { ($0.deletingPathExtension().lastPathComponent, $0) }
            .filter { older(last, $0.0) && !older(current, $0.0) }.sorted { older($1.0, $0.0) }
            .compactMap { v, u in (try? String(contentsOf: u, encoding: .utf8)).map { ReleaseNotes(version: v, markdown: $0) } }
            .filter { !$0.sections.isEmpty }
    }
}
