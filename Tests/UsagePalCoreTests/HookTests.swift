import Foundation
import Testing
@testable import UsagePalCore

@Suite struct HookInstallerTests {
    let mine = HookInstaller.command(.claude, port: 1)
    @Test func keepsOrderAndOtherHooksAndUndoesExactly() throws {
        let original = """
        {
          "zeta": 1,
          "alpha": true,
          "hooks": {
            "PermissionRequest": [
              {
                "matcher": "*",
                "hooks": [
                  {
                    "type": "command",
                    "command": "other"
                  }
                ]
              }
            ]
          },
          "statusLine": "x"
        }

        """
        let added = try #require(HookInstaller.rewrite(original, add: mine))
        #expect(added.contains("\"other\"") && added.contains("UsagePal/hook-auth"))
        #expect(added.range(of: "zeta")!.lowerBound < added.range(of: "alpha")!.lowerBound)
        #expect(HookInstaller.rewrite(added, add: mine) == added)
        #expect(HookInstaller.rewrite(added, add: nil) == original)
    }
    @Test func emptyAndBrokenFiles() {
        let a = HookInstaller.rewrite("{}", add: mine)!
        #expect(HookInstaller.rewrite(a, add: nil) == "{}\n")
        for bad in ["{ // comment\n}", "[1]", "{\"hooks\":[]}", "{\"hooks\":{\"PermissionRequest\":{}}}"] { #expect(HookInstaller.rewrite(bad, add: mine) == nil) }
    }
    @Test func editsThroughLinksAndRefusesBrokenFiles() throws {
        let d = NSTemporaryDirectory() + "usagepal-" + UUID().uuidString, fm = FileManager.default
        try fm.createDirectory(atPath: d + "/real", withIntermediateDirectories: true)
        try "{\"a\": 1}\n".write(toFile: d + "/real/s.json", atomically: true, encoding: .utf8)
        try fm.createSymbolicLink(atPath: d + "/hooks.json", withDestinationPath: d + "/real/s.json")
        let a = Account(provider: .codex, directory: d)
        // edit() is used directly so the test never writes into the real backups folder.
        try "{\"a\": 1, \"note\": \"UsagePal/hook-auth\"}\n".write(toFile: d + "/real/s.json", atomically: true, encoding: .utf8)
        try HookInstaller.edit(a, add: mine)
        #expect(try fm.destinationOfSymbolicLink(atPath: d + "/hooks.json") == d + "/real/s.json")
        #expect(try String(contentsOfFile: d + "/real/s.json", encoding: .utf8).contains("PermissionRequest"))
        try "oops".write(toFile: d + "/real/s.json", atomically: true, encoding: .utf8)
        #expect(throws: HookInstaller.Failure.self) { try HookInstaller.edit(a, add: mine) }
        #expect(try String(contentsOfFile: d + "/real/s.json", encoding: .utf8) == "oops")
    }
}

@Suite(.serialized) struct PermissionServerTests {
    /// Runs the real hook command text through a shell, with its own token file and port.
    func hook(_ json: String, port: UInt16, home: String, timeout: Double = 10) -> String {
        var e = Shell.environment(); e["HOME"] = home
        let r = Shell.run("/bin/sh", ["-c", HookInstaller.command(.claude, port: port)], env: e, input: Data(json.utf8), timeout: timeout)
        return r.map { "\($0.status):" + String(decoding: $0.out, as: UTF8.self) } ?? "nil"
    }
    func home() throws -> (String, String) {
        let h = NSTemporaryDirectory() + "usagepal-" + UUID().uuidString, d = h + "/Library/Application Support/UsagePal"
        try FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
        return (h, try PermissionServer.loadToken(directory: d))
    }
    func server(_ token: String, _ port: UInt16) throws -> (PermissionServer, AsyncStream<PermissionServer.Event>) {
        let (s, k) = AsyncStream<PermissionServer.Event>.makeStream()
        let srv = PermissionServer(token: token) { k.yield($0) }
        let up = DispatchSemaphore(value: 0)
        try srv.start(port: port) { _ in up.signal() }
        up.wait()
        return (srv, s)
    }
    let ask = #"{"session_id":"S","cwd":"/a/shop","tool_name":"Bash","tool_input":{"command":"rm -rf build"}}"#

    @Test func allowAnswersTheHook() async throws {
        let (h, t) = try home(), (srv, ev) = try server(t, 42101)
        defer { srv.stop() }
        async let out = Task.detached { hook(ask, port: 42101, home: h) }.value
        for await e in ev {
            guard case .asked(let r) = e else { continue }
            #expect(r.detail == "rm -rf build" && r.project == "shop")
            #expect(srv.answer(r.id, .allowOnce))
            #expect(!srv.answer(r.id, .deny))
            break
        }
        #expect(await out.contains(#""behavior":"allow""#))
    }
    @Test func answeredInTerminalRemovesTheCard() async throws {
        let (h, t) = try home(), (srv, ev) = try server(t, 42102)
        defer { srv.stop() }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        p.arguments = ["-s", "-H", "X-UsagePal-Token: \(t)", "-d", ask, "http://127.0.0.1:42102/claude"]
        p.standardOutput = FileHandle.nullDevice
        try p.run()
        _ = h
        var asked: UUID?
        for await e in ev {
            if case .asked(let r) = e { asked = r.id; p.terminate() }
            if case .gone(let id) = e { #expect(id == asked); break }
        }
    }
    @Test func failsQuietlyWhenAppIsClosedOrTokenIsWrong() async throws {
        let (h, _) = try home()
        #expect(hook(ask, port: 42103, home: h) == "0:")
        let (srv, _) = try server(String(repeating: "0", count: 64), 42104)
        defer { srv.stop() }
        #expect(hook(ask, port: 42104, home: h) == "0:")
    }
    @Test func questionsRoundTrip() throws {
        let input = #"{"questions":[{"question":"Which?","header":"H","multiSelect":true,"options":[{"label":"A","description":"a"},{"label":"B"}]}]}"#
        let r = PermissionRequest(provider: .claude, session: nil, cwd: nil, tool: "AskUserQuestion", input: Data(input.utf8))
        #expect(r.questions.first?.options.map(\.label) == ["A", "B"] && r.questions.first?.multiple == true)
        let o = try JSONSerialization.jsonObject(with: PermissionServer.body(r, .answers(["Which?": "A"]))) as! NSDictionary
        #expect(o.value(forKeyPath: "hookSpecificOutput.decision.updatedInput.answers") as? [String: String] == ["Which?": "A"])
        #expect((o.value(forKeyPath: "hookSpecificOutput.decision.updatedInput.questions") as? [Any])?.count == 1)
        #expect(PermissionServer.body(r, .pass).isEmpty)
    }
}
