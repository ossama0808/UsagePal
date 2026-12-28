import Foundation
import Testing
@testable import UsagePalCore

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
private func rec(_ p: Provider, path: String = "/none", cwd: String? = "/w", home: String? = nil) -> SessionRecord {
    SessionRecord(id: "S1", provider: p, home: home ?? Account.standard(p).directory, path: path, title: "Fix login", cwd: cwd, branch: "main", startedAt: t0, lastAt: t0, prompts: 1, tools: 0, lastPrompt: "x", inTurn: false, archived: false, background: false)
}

@Suite struct ContinueTests {
    let note = "You've hit your 5-hour limit · resets 6pm"
    func snap(session: Double, reset: Date?, weekly: Double = 20, fable: Double = 0, fetched: Date) -> UsageSnapshot {
        UsageSnapshot(plan: nil, limits: [LimitWindow(id: "session", name: "Session", usedPercent: session, resetsAt: reset, duration: 18000),
                                          LimitWindow(id: "weekly_all", name: "Weekly", usedPercent: weekly, resetsAt: t0 + 300_000, duration: 604_800),
                                          LimitWindow(id: "weekly_scoped:Fable", name: "Weekly, Fable", usedPercent: fable, resetsAt: t0 + 300_000, duration: 604_800)], fetchedAt: fetched)
    }

    @Test func waitsForTheRightReset() {
        // Still used up, also when the reading sits just under 100.
        #expect(snap(session: 100, reset: t0 + 600, fetched: t0 + 60).blocker(note: note, stoppedAt: t0)?.id == "session")
        #expect(snap(session: 99.2, reset: t0 + 600, fetched: t0 + 60).blocker(note: note, stoppedAt: t0)?.id == "session")
        // A new window has begun, or none is running.
        #expect(snap(session: 3, reset: t0 + 18_700, fetched: t0 + 700).blocker(note: note, stoppedAt: t0) == nil)
        #expect(snap(session: 0, reset: nil, fetched: t0 + 700).blocker(note: note, stoppedAt: t0) == nil)
        // The session is free again but the week is used up.
        #expect(snap(session: 0, reset: nil, weekly: 100, fetched: t0 + 700).blocker(note: note, stoppedAt: t0)?.id == "weekly_all")
        // Another model's limit doesn't matter, its own does.
        #expect(snap(session: 0, reset: nil, fable: 100, fetched: t0 + 700).blocker(note: note, stoppedAt: t0) == nil)
        #expect(snap(session: 0, reset: nil, fable: 100, fetched: t0 + 700).blocker(note: "You've hit your Fable limit", stoppedAt: t0) != nil)
    }
    @Test func oldReadingsAreNotTrusted() {
        #expect(!snap(session: 0, reset: nil, fetched: t0 - 5).isFresh(since: t0, now: t0 + 10))
        #expect(!snap(session: 100, reset: t0 + 600, fetched: t0 + 60).isFresh(since: t0, now: t0 + 601))
        #expect(snap(session: 0, reset: nil, fetched: t0 + 700).isFresh(since: t0, now: t0 + 701))
    }

    /// Without a working login there are no new readings, so the last known reset time decides.
    @Test func expectedLimitFromAnOlderReading() {
        let old = snap(session: 88, reset: t0 + 600, weekly: 91, fetched: t0 - 200)
        #expect(old.expected(note: note, stoppedAt: t0)?.id == "session")
        #expect(old.expected(note: "You've hit your weekly limit", stoppedAt: t0)?.id == "weekly_all")
        #expect(snap(session: 88, reset: t0 - 10, fetched: t0 - 200).expected(note: note, stoppedAt: t0) == nil)
    }
    @Test func extraCodexAllowanceDoesNotHoldBackTheMainOne() {
        func s(_ main: Double, _ extra: Double) -> UsageSnapshot {
            UsageSnapshot(plan: nil, limits: [LimitWindow(id: "codex:primary", name: "Session", usedPercent: main, resetsAt: t0 + 600, duration: 18000),
                                              LimitWindow(id: "codex_other:primary", name: "Other", usedPercent: extra, resetsAt: t0 + 90000, duration: 604_800)], fetchedAt: t0 + 5)
        }
        #expect(s(2, 100).blocker(note: "You've hit your Codex usage limit", stoppedAt: t0 - 9999) == nil)
        #expect(s(100, 100).blocker(note: "You've hit your Codex usage limit", stoppedAt: t0)?.id == "codex:primary")
    }
    @Test func handoffTextSurvivesAMissingFolder() throws {
        let f = NSTemporaryDirectory() + "usagepal-" + UUID().uuidString
        try "keep me".write(toFile: f, atomically: true, encoding: .utf8)
        let r = Shell.run("/bin/zsh", ["-c", LiveSessions.handoffCommand(to: .standard(.codex), cwd: "/nonexistent-usagepal", file: f)], timeout: 5)
        #expect(r?.status != 0)
        #expect(FileManager.default.fileExists(atPath: f))
    }

    @Test func commands() {
        let p = Shell.quote(LiveSessions.continuePrompt)
        #expect(LiveSessions.continueCommand(rec(.claude), copy: false) == "cd '/w' && claude --resume 'S1' \(p)")
        #expect(LiveSessions.continueCommand(rec(.claude), copy: true) == "cd '/w' && claude --resume 'S1' --fork-session \(p)")
        #expect(LiveSessions.continueCommand(rec(.codex), copy: true) == "cd '/w' && codex fork 'S1' \(p)")
    }
    /// Runs the real script with a stand-in tool: nothing in the text may be run by the shell.
    @Test func handoffArrivesWordForWord() throws {
        let d = NSTemporaryDirectory() + "usagepal it's \(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: d + "/bin", withIntermediateDirectories: true)
        try "#!/bin/sh\npwd > out; printf '%s|' \"$#\" \"$@\" >> out\n".write(toFile: d + "/bin/codex", atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: d + "/bin/codex")
        let text = "-x $(touch pwned) `touch pwned` \"; touch pwned; '\nline two"
        try text.write(toFile: d + "/h.txt", atomically: true, encoding: .utf8)
        let r = Shell.run("/bin/zsh", ["-c", LiveSessions.handoffCommand(to: .standard(.codex), cwd: d, file: d + "/h.txt")], env: ["PATH": d + "/bin:/usr/bin:/bin"], timeout: 5)
        #expect(r?.status == 0)
        let out = try String(contentsOfFile: d + "/out", encoding: .utf8)
        #expect(out.hasSuffix("2|--|" + text + "|"))
        #expect(!FileManager.default.fileExists(atPath: d + "/pwned"))
        #expect(!FileManager.default.fileExists(atPath: d + "/h.txt"))
    }
    @Test func handoffText() throws {
        let f = NSTemporaryDirectory() + "usagepal-" + UUID().uuidString
        try [#"{"type":"user","message":{"content":"Fix the login"}}"#,
             #"{"type":"assistant","message":{"content":[{"type":"text","text":"Looking."},{"type":"tool_use","name":"Edit","input":{"file_path":"/w/a.swift"}}]}}"#,
             #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"1","content":"secret output"}]}}"#,
             #"{"type":"assistant","message":{"content":[{"type":"text","text":"Half done."}]}}"#,
             #"{"type":"assistant","isApiErrorMessage":true,"error":"rate_limit","message":{"content":[{"type":"text","text":"You've hit your limit"}]}}"#].joined(separator: "\n").write(toFile: f, atomically: true, encoding: .utf8)
        let t = Handoff.text(rec(.claude, path: f))
        for part in ["Fix the login", "Half done.", "/w/a.swift", "branch main"] { #expect(t.contains(part)) }
        #expect(!t.contains("secret output") && !t.contains("hit your limit"))
        try [#"{"type":"event_msg","payload":{"type":"user_message","message":"Add tests"}}"#,
             #"{"type":"response_item","payload":{"type":"custom_tool_call","input":"*** Begin Patch\n*** Update File: src/b.ts\n@@"}}"#,
             #"{"type":"response_item","payload":{"type":"message","role":"assistant","content":[{"text":"Added two."}]}}"#].joined(separator: "\n").write(toFile: f, atomically: true, encoding: .utf8)
        let c = Handoff.read(rec(.codex, path: f))
        #expect(c.asked == ["Add tests"] && c.said == "Added two." && c.files == ["src/b.ts"])
    }

    @Test func limitStopsAndShares() async throws {
        let d = NSTemporaryDirectory() + "usagepal-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: d + "/projects/p", withIntermediateDirectories: true)
        func reply(_ s: String, _ id: String, _ out: Int, _ m: String = "claude-opus-5-6") -> String { #"{"type":"assistant","sessionId":"\#(s)","timestamp":"2026-12-28T10:00:00Z","message":{"id":"\#(id)","model":"\#(m)","usage":{"output_tokens":\#(out)}}}"# + "\n" }
        func ask(_ s: String, _ cwd: String) -> String { #"{"type":"user","sessionId":"\#(s)","cwd":"\#(cwd)","timestamp":"2026-12-28T09:59:00Z","message":{"content":"go"}}"# + "\n" }
        let stop = #"{"type":"assistant","sessionId":"A","timestamp":"2026-12-28T10:01:00Z","isApiErrorMessage":true,"error":"rate_limit","message":{"model":"<synthetic>","content":[{"type":"text","text":"You've hit your 5-hour limit"}]}}"# + "\n"
        let a = d + "/projects/p/a.jsonl"
        try (ask("A", "/one") + reply("A", "m1", 300) + stop).write(toFile: a, atomically: true, encoding: .utf8)
        try (ask("B", "/two") + reply("B", "m2", 100)).write(toFile: d + "/projects/p/b.jsonl", atomically: true, encoding: .utf8)
        let ix = try LogIndex(path: d + "/db"), acc = Account(provider: .claude, directory: d)
        await ix.refresh([acc])
        #expect(try await ix.session(id: "A")?.limitNote == "You've hit your 5-hour limit")
        #expect(try await ix.session(id: "B")?.limitNote == nil)
        let s = try await ix.shares(home: d, since: .distantPast, by: .session)
        #expect(s.map(\.key) == ["A", "B"] && abs(s[0].share - 0.75) < 0.001)
        #expect(try await ix.shares(home: d, since: .distantPast, by: .project).map(\.key) == ["/one", "/two"])
        #expect(try await ix.shares(home: d, since: .distantPast, by: .model, model: "Fable").isEmpty)
        #expect(try await ix.shares(home: d, since: Date(), by: .session).isEmpty)
        // Going on clears it.
        let h = FileHandle(forWritingAtPath: a)!; try h.seekToEnd(); try h.write(contentsOf: Data(reply("A", "m3", 1).utf8)); try h.close()
        await ix.refresh([acc])
        #expect(try await ix.session(id: "A")?.limitNote == nil)
    }

    @Test func releaseNotes() throws {
        let n = ReleaseNotes(version: "1", markdown: "Intro\n\n**New**\n- **Themes:** Eight of them. <!-- paintpalette -->\n- Plain one\n\n**Install**\n1. Open it\n")
        #expect(n.sections == [.init(title: "New", items: [.init(title: "Themes", text: "Eight of them.", symbol: "paintpalette"), .init(title: nil, text: "Plain one", symbol: nil)])])
        let d = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        for v in ["0.1.2", "0.2.0", "0.10.0", "0.11.0"] { try "**New**\n- \(v)".write(to: d.appending(path: v + ".md"), atomically: true, encoding: .utf8) }
        #expect(ReleaseNotes.load(from: d, after: "0.1.2", upTo: "0.10.0").map(\.version) == ["0.10.0", "0.2.0"])
        #expect(ReleaseNotes.load(from: d, after: "0.10.0", upTo: "0.10.0").isEmpty)
    }
}
