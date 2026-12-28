import Foundation
import Testing
@testable import UsagePalCore

private let now = Date(timeIntervalSince1970: 1_800_000_000)
private func window(_ used: Double, elapsed: Double, of duration: Double = 18000) -> LimitWindow {
    LimitWindow(id: "s", name: "Session", usedPercent: used, resetsAt: now.addingTimeInterval(duration - elapsed), duration: duration)
}

@Suite struct PaceTests {
    @Test func behindTheClockIsOnPace() {
        let p = Pace(window(10, elapsed: 9000), now: now)
        #expect(p.clockPercent == 50 && p.status == .onPace && p.runsOutAt == nil && p.projectedPercent == 20)
    }
    @Test func fastUseForecastsRunOut() {
        let p = Pace(window(60, elapsed: 9000), now: now)
        #expect(p.status == .fast)
        #expect(abs(p.runsOutAt!.timeIntervalSince(now) - 6000) < 0.01)
        #expect(Pace(window(75, elapsed: 9000), now: now).status == .critical)
    }
    @Test func earlyUseMakesNoForecast() {
        let p = Pace(window(4, elapsed: 60), now: now)
        #expect(p.runsOutAt == nil && p.projectedPercent == nil && p.status == .onPace)
    }
    @Test func edges() {
        #expect(Pace(window(100, elapsed: 9000), now: now).status == .reached)
        #expect(Pace(window(50, elapsed: 18001), now: now).status == .waitingForReset)
        #expect(Pace(window(92, elapsed: 17900), now: now).status == .critical)
        #expect(Pace(LimitWindow(id: "x", name: "", usedPercent: 40, resetsAt: nil, duration: nil), now: now).clockPercent == nil)
        // A reset further away than the window is long (clock skew) must not go negative.
        #expect(Pace(window(1, elapsed: -500), now: now).clockPercent == 0)
    }
    @Test func tightestPrefersWorstStatus() {
        let s = UsageSnapshot(plan: nil, limits: [window(60, elapsed: 17000), window(40, elapsed: 2000)], fetchedAt: now)
        #expect(s.tightest(now: now)?.usedPercent == 40)
    }
}

@Suite struct ProviderTests {
    @Test func claudeReply() throws {
        let j = #"{"limits":[{"kind":"session","group":"session","percent":12,"percent_precise":11.7,"resets_at":"2026-12-28T11:30:00+00:00"},{"kind":"weekly_all","group":"weekly","percent":12,"resets_at":"2026-12-29T11:00:00.123456+00:00"},{"kind":"weekly_scoped","group":"weekly","percent":0,"resets_at":null,"scope":{"model":{"display_name":"Fable"}}}]}"#
        let s = try ClaudeUsage.parse(Data(j.utf8), plan: "Max 5×", now: now)
        #expect(s.limits.map(\.name) == ["Session", "Weekly", "Weekly, Fable"])
        #expect(s.limits[0].usedPercent == 11.7 && s.limits[0].duration == 18000)
        #expect(s.limits[1].resetsAt != nil && s.limits[2].resetsAt == nil)
    }
    @Test func claudeOldReplyAndGarbage() throws {
        let j = #"{"five_hour":{"utilization":5,"resets_at":"2026-12-28T11:30:00Z"},"seven_day_opus":null}"#
        #expect(try ClaudeUsage.parse(Data(j.utf8), plan: nil, now: now).limits.map(\.id) == ["session"])
        #expect(throws: UsageError.self) { try ClaudeUsage.parse(Data("<html>".utf8), plan: nil, now: now) }
        #expect(throws: UsageError.self) { try ClaudeUsage.parse(Data("{}".utf8), plan: nil, now: now) }
    }
    @Test func claudeLogin() {
        let l = ClaudeUsage.parseLogin(Data(#"{"claudeAiOauth":{"accessToken":"t","expiresAt":1800000000000,"subscriptionType":"max","rateLimitTier":"default_claude_max_5x"}}"#.utf8))
        #expect(l?.plan == "Max 5×" && l?.expiresAt == now)
        #expect(ClaudeUsage.parseLogin(Data("{}".utf8)) == nil)
        #expect(ClaudeUsage.keychainService(for: .standard(.claude)) == "Claude Code-credentials")
        #expect(ClaudeUsage.keychainService(for: Account(provider: .claude, directory: "/x")).count == "Claude Code-credentials-".count + 8)
    }
    @Test func codexReply() throws {
        let j = #"{"rateLimits":{"limitId":"codex","primary":{"usedPercent":20,"windowDurationMins":300,"resetsAt":1800001000},"secondary":{"usedPercent":3,"windowDurationMins":10080,"resetsAt":1800100000},"planType":"plus"},"rateLimitsByLimitId":{"codex":{"limitId":"codex","primary":{"usedPercent":20}},"spark":{"limitId":"spark","limitName":"Spark","primary":{"usedPercent":1,"windowDurationMins":300,"resetsAt":1800001000}}}}"#
        let s = try CodexUsage.parse(try JSONSerialization.jsonObject(with: Data(j.utf8)) as! [String: Any], now: now)
        #expect(s.plan == "Plus" && s.limits.map(\.name) == ["Session", "Weekly", "Session, Spark"])
        #expect(CodexUsage.windowName(43200) == "Monthly" && CodexUsage.windowName(nil) == "Limit")
    }
}

@Suite struct PricingTests {
    @Test func costs() {
        let t = TokenCounts(input: 1_000_000, output: 1_000_000)
        #expect(Pricing.cost("claude-opus-5-6", t) == 24)
        #expect(Pricing.cost("claude-opus-5-6", t, fast: true) == 48)
        #expect(Pricing.cost("claude-haiku-4-5-20251001", t) == 6)
        #expect(Pricing.cost("gpt-6-astra", TokenCounts(input: 100_000, output: 100_000)) == 6)
        #expect(Pricing.cost("gpt-6-astra", TokenCounts(input: 300_000, output: 100_000)) == 13.5)
        #expect(Pricing.cost("some-new-model", t) == nil)
    }
    @Test func names() {
        #expect(Pricing.displayName("claude-opus-5-6") == "Opus 5.6")
        #expect(Pricing.displayName("claude-haiku-4-5-20251001") == "Haiku 4.5")
        #expect(Pricing.displayName("gpt-6-astra") == "GPT-6 Astra")
    }
}

@Suite struct LogTests {
    let dir = NSTemporaryDirectory() + "usagepal-" + UUID().uuidString
    var account: Account { Account(provider: .claude, directory: dir) }
    func write(_ rel: String, _ s: String) throws -> String {
        let p = dir + "/" + rel
        try FileManager.default.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try Data(s.utf8).write(to: URL(fileURLWithPath: p))
        return p
    }
    func reply(_ id: String, out: Int = 10) -> String {
        #"{"type":"assistant","sessionId":"S1","timestamp":"2026-12-28T10:00:00.000Z","message":{"id":"\#(id)","model":"claude-opus-5-6","content":[{"type":"tool_use"}],"usage":{"input_tokens":5,"cache_read_input_tokens":100,"cache_creation_input_tokens":30,"cache_creation":{"ephemeral_1h_input_tokens":20},"output_tokens":\#(out)}}}"# + "\n"
    }
    let prompt = #"{"type":"user","sessionId":"S1","cwd":"/a/shop","gitBranch":"main","timestamp":"2026-12-28T09:59:00.000Z","message":{"role":"user","content":"Fix 100% of it"}}"# + "\n"

    @Test func claudeCountsEachReplyOnceAndResumes() async throws {
        let p = try write("projects/x/S1.jsonl", prompt + reply("m1") + reply("m1") + "not json\n" + String(reply("m2").dropLast(40)))
        let ix = try LogIndex(path: dir + "/db")
        #expect(await ix.refresh([account]))
        var u = try await ix.usage(session: "S1")
        #expect(u.requests == 1 && u.tokens == TokenCounts(input: 5, cacheRead: 100, cacheWrite5m: 10, cacheWrite1h: 20, output: 10))
        // The half-written line is completed later, then another arrives.
        let h = FileHandle(forWritingAtPath: p)!
        h.seekToEndOfFile()
        h.write(Data((String(reply("m2").suffix(40)) + reply("m3")).utf8))
        #expect(await ix.refresh([account]))
        u = try await ix.usage(session: "S1")
        #expect(u.requests == 3)
        #expect(await ix.refresh([account]) == false)
        let s = try await ix.sessions(search: "100%")
        #expect(s.count == 1 && s[0].project == "shop" && s[0].prompts == 1 && s[0].branch == "main")
        #expect(try await ix.sessions(search: "zzz").isEmpty)
        // Rewritten file: read again, never counted twice.
        _ = try write("projects/x/S1.jsonl", prompt + reply("m1"))
        await ix.refresh([account])
        #expect(try await ix.usage(session: "S1").requests == 3)
    }

    @Test func codexSkipsRepeatsAndCopiedHistory() async throws {
        func tc(_ ord: Int, _ total: Int) -> String {
            #"{"type":"event_msg","ordinal":\#(ord),"timestamp":"2026-12-28T10:00:00Z","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":\#(total)},"last_token_usage":{"input_tokens":100,"cached_input_tokens":60,"output_tokens":10,"total_tokens":110}}}}"# + "\n"
        }
        let head = #"{"type":"session_meta","ordinal":0,"timestamp":"2026-12-28T10:00:00Z","payload":{"id":"C1","cwd":"/a/api","subagent_history_start_ordinal":3}}"# + "\n"
        let model = #"{"type":"turn_context","payload":{"model":"gpt-6-astra"}}"# + "\n"
        _ = try write("sessions/2026/a.jsonl", head + model + tc(2, 500) + tc(4, 610) + tc(5, 610) + tc(6, 720))
        let ix = try LogIndex(path: dir + "/db")
        await ix.refresh([Account(provider: .codex, directory: dir)])
        let u = try await ix.usage(session: "C1")
        #expect(u.requests == 2 && u.tokens.input == 80 && u.tokens.cacheRead == 120)
        #expect(u.models == ["gpt-6-astra": 220])
    }

    @Test func handMadeForkCountsOnlyNewUsage() async throws {
        func tc(_ time: String, _ total: Int) -> String {
            #"{"type":"event_msg","timestamp":"2026-12-28T\#(time)Z","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":\#(total)},"last_token_usage":{"input_tokens":10,"total_tokens":10}}}}"# + "\n"
        }
        func head(_ id: String, _ t: String, _ extra: String = "") -> String { #"{"type":"session_meta","timestamp":"2026-12-28T\#(t)Z","payload":{"id":"\#(id)"\#(extra)}}"# + "\n" }
        _ = try write("real/2026/a.jsonl", head("P", "10:00:00") + tc("10:01:00", 10) + tc("10:02:00", 20))
        _ = try write("real/2026/b.jsonl", head("F", "11:00:00", #","forked_from_id":"P""#) + tc("10:01:00", 10) + tc("11:00:01", 20) + tc("11:05:00", 30))
        // The folder itself is a link, as with dotfiles or a second drive.
        try FileManager.default.createSymbolicLink(atPath: dir + "/sessions", withDestinationPath: dir + "/real")
        let ix = try LogIndex(path: dir + "/db")
        let a = Account(provider: .codex, directory: dir)
        await ix.refresh([a])
        #expect(try await ix.usage(session: "P").requests == 2)
        #expect(try await ix.usage(session: "F").requests == 1)
        #expect(try await ix.session(id: "F")?.id == "F")
        #expect(try await ix.session(id: "nope") == nil)
    }

    @Test func databaseIsPrivate() async throws {
        _ = try write("projects/x/S1.jsonl", prompt)
        FileManager.default.createFile(atPath: dir + "/db", contents: nil, attributes: [.posixPermissions: 0o644])
        let ix = try LogIndex(path: dir + "/db")
        await ix.refresh([account])
        for f in ["db", "db-wal", "db-shm"] {
            #expect(try FileManager.default.attributesOfItem(atPath: dir + "/" + f)[.posixPermissions] as? Int == 0o600)
        }
    }

    @Test func archivedSessionReturnsWhenActive() async throws {
        let p = try write("projects/x/S1.jsonl", prompt)
        let ix = try LogIndex(path: dir + "/db")
        await ix.refresh([account])
        try await ix.setArchived("S1", true)
        #expect(try await ix.sessions().isEmpty)
        let h = FileHandle(forWritingAtPath: p)!
        h.seekToEndOfFile(); h.write(Data(reply("m1").utf8))
        await ix.refresh([account])
        #expect(try await ix.sessions().count == 1)
    }
}

@Suite struct LiveTests {
    @Test func claudeFile() {
        let d = Data(#"{"pid":42,"sessionId":"S","status":"busy","statusUpdatedAt":1800000000000,"name":"n"}"#.utf8)
        #expect(LiveSessions.parse(d) { _, _ in true } == LiveClaudeSession(id: "S", pid: 42, name: "n", status: .working, since: now))
        #expect(LiveSessions.parse(d) { _, _ in false } == nil)
    }
    @Test func reusedProcessNumberIsNotTheSession() throws {
        let h = NSTemporaryDirectory() + "usagepal-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: h + "/sessions", withIntermediateDirectories: true)
        func put(_ ms: Double) throws { try Data(#"{"pid":\#(getpid()),"sessionId":"S","status":"idle","statusUpdatedAt":\#(ms)}"#.utf8).write(to: URL(fileURLWithPath: h + "/sessions/1.json")) }
        try put(Date().timeIntervalSince1970 * 1000)
        #expect(LiveSessions.claude(home: h).count == 1)
        try put(1_000_000)
        #expect(LiveSessions.claude(home: h).isEmpty)
    }
    @Test func openTranscriptIsInUse() throws {
        let p = NSTemporaryDirectory() + "usagepal-" + UUID().uuidString
        try Data().write(to: URL(fileURLWithPath: p))
        let s = SessionRecord(id: "C1", provider: .codex, home: "/x", path: p, title: nil, cwd: nil, branch: nil, startedAt: now, lastAt: now, prompts: 0, tools: 0, lastPrompt: nil, inTurn: false, archived: false, background: false)
        #expect(!LiveSessions.isInUse(s))
        let h = FileHandle(forReadingAtPath: p)!
        #expect(LiveSessions.isInUse(s))
        try h.close()
    }
    @Test func codexAndResume() {
        var s = SessionRecord(id: "C1", provider: .codex, home: "/x", path: "", title: nil, cwd: "/a/it's; rm", branch: nil, startedAt: now, lastAt: now, prompts: 0, tools: 0, lastPrompt: nil, inTurn: true, archived: false, background: false)
        #expect(LiveSessions.codex(s, now: now) == .working && LiveSessions.codex(s, now: now + 3600) == .ended)
        s.inTurn = false
        #expect(LiveSessions.codex(s, now: now + 60) == .idle)
        #expect(LiveSessions.resumeCommand(s) == #"cd '/a/it'\''s; rm' && CODEX_HOME='/x' codex resume 'C1'"#)
        // Apostrophe plus a combining accent must not end the quoting.
        let nasty = "/a/'\u{301}; touch /tmp/usagepal-pwned; '\u{301}"
        let r = Shell.run("/bin/sh", ["-c", "printf %s " + Shell.quote(nasty)], timeout: 5)
        #expect(r.map { Array($0.out) } == Array(nasty.utf8))
        #expect(LiveSessions.ancestors(of: getpid()).first == getppid())
    }
}

@Suite struct CodexServerTests {
    func script(_ body: String) throws -> String {
        let p = NSTemporaryDirectory() + "usagepal-" + UUID().uuidString
        try ("#!/bin/sh\n" + body).write(toFile: p, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: p)
        return p
    }
    @Test func answers() throws {
        let r = try CodexUsage.request(script(#"read a; read b; read c; echo noise; echo '{"id":1,"result":{"ok":1}}'"#), home: "/tmp", timeout: 5)
        #expect(r["ok"] as? Int == 1)
    }
    /// Without the pipe guard, the early exit would kill this whole test process.
    @Test func earlyExitAndHungChildEndAsErrors() throws {
        let quits = try script("exit 1")
        for _ in 0..<5 { #expect(throws: UsageError.self) { try CodexUsage.request(quits, home: "/tmp", timeout: 5) } }
        let t = Date()
        #expect(throws: UsageError.self) { try CodexUsage.request(script("sleep 6 & wait"), home: "/tmp", timeout: 1) }
        #expect(Date().timeIntervalSince(t) < 4)
    }
}

@Test(arguments: [(0.0, 0), (13.4, 13), (13.9, 14), (99.6, 100), (104, 100)])
func shownPercentRoundsLikeAnthropic(_ used: Double, _ shown: Int) {
    let l = LimitWindow(id: "w", name: "Weekly", usedPercent: used, resetsAt: nil, duration: nil)
    #expect(l.percent() == shown)
    #expect(l.percent(left: true) == 100 - shown)
}

@Test func menuBarShowsSessionUntilAnotherLimitRunsOut() {
    let t = Date()
    func snap(_ weekly: Double) -> UsageSnapshot {
        UsageSnapshot(plan: nil, limits: [LimitWindow(id: "w", name: "Weekly", usedPercent: weekly, resetsAt: t + 300_000, duration: 604_800),
                                          LimitWindow(id: "s", name: "Session", usedPercent: 0, resetsAt: nil, duration: 18_000)], fetchedAt: t)
    }
    #expect(snap(13.9).headline(now: t)?.id == "s")
    #expect(snap(100).headline(now: t)?.id == "w")
}
