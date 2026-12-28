import Foundation
import Testing
@testable import UsagePalCore

@Suite struct HookInstallerTests {
    let mine = HookInstaller.command(.claude)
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
        #expect(added.contains("\"other\"") && added.contains("UsagePal/hook.sock"))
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
        try "{\"a\": 1, \"note\": \"UsagePal/hook.sock\"}\n".write(toFile: d + "/real/s.json", atomically: true, encoding: .utf8)
        try HookInstaller.edit(a, add: mine)
        #expect(try fm.destinationOfSymbolicLink(atPath: d + "/hooks.json") == d + "/real/s.json")
        #expect(try String(contentsOfFile: d + "/real/s.json", encoding: .utf8).contains("PermissionRequest"))
        try "oops".write(toFile: d + "/real/s.json", atomically: true, encoding: .utf8)
        #expect(throws: HookInstaller.Failure.self) { try HookInstaller.edit(a, add: mine) }
        #expect(try String(contentsOfFile: d + "/real/s.json", encoding: .utf8) == "oops")
        // The linked drive isn't connected: leave the link alone.
        try fm.removeItem(atPath: d + "/real/s.json")
        #expect(throws: HookInstaller.Failure.self) { try HookInstaller.edit(a, add: mine) }
        #expect(try fm.destinationOfSymbolicLink(atPath: d + "/hooks.json") == d + "/real/s.json")
    }
}

@Suite(.serialized) struct PermissionServerTests {
    /// Runs the real hook command text through a shell with its own home folder.
    func hook(_ json: String, home: String) -> String {
        var e = Shell.environment(); e["HOME"] = home; e["http_proxy"] = "http://127.0.0.1:1"; e["ALL_PROXY"] = "http://127.0.0.1:1"
        let r = Shell.run("/bin/sh", ["-c", HookInstaller.command(.claude)], env: e, input: Data(json.utf8), timeout: 10)
        return r.map { "\($0.status):" + String(decoding: $0.out, as: UTF8.self) } ?? "nil"
    }
    /// Short path: socket names are limited to 104 bytes.
    func home() throws -> String {
        let h = "/tmp/up-" + UUID().uuidString.prefix(8)
        try FileManager.default.createDirectory(atPath: h + "/Library/Application Support/UsagePal", withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return h
    }
    func server(_ home: String) throws -> (PermissionServer, AsyncStream<PermissionServer.Event>, String) {
        let (s, k) = AsyncStream<PermissionServer.Event>.makeStream()
        let srv = PermissionServer { k.yield($0) }, up = DispatchSemaphore(value: 0), path = home + "/Library/Application Support/UsagePal/hook.sock"
        try srv.start(path: path) { _ in up.signal() }
        #expect(up.wait(timeout: .now() + 5) == .success)
        return (srv, s, path)
    }
    let ask = #"{"session_id":"S","cwd":"/a/shop","tool_name":"Bash","tool_input":{"command":"rm -rf build"}}"#

    @Test func allowAnswersTheHook() async throws {
        let h = try home(), (srv, ev, path) = try server(h)
        defer { srv.stop(); try? FileManager.default.removeItem(atPath: h) }
        #expect(try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int == 0o600)
        async let out = Task.detached { hook(ask, home: h) }.value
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
        let h = try home(), (srv, ev, path) = try server(h)
        defer { srv.stop(); try? FileManager.default.removeItem(atPath: h) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        p.arguments = ["-s", "--unix-socket", path, "-d", ask, "http://usagepal/claude"]
        p.standardOutput = FileHandle.nullDevice
        try p.run()
        var asked: UUID?
        for await e in ev {
            if case .asked(let r) = e { asked = r.id; p.terminate() }
            if case .gone(let id) = e { #expect(id == asked); break }
        }
    }
    @Test func failsQuietlyWhenClosedAndRecoversAfterACrash() async throws {
        let h = try home()
        defer { try? FileManager.default.removeItem(atPath: h) }
        #expect(hook(ask, home: h) == "0:")
        // A stale socket file from a crash must neither hang the tool nor stop the next start.
        let (old, _, path) = try server(h)
        old.stop()
        FileManager.default.createFile(atPath: path, contents: nil)
        #expect(hook(ask, home: h) == "0:")
        let (srv, _, _) = try server(h)
        srv.stop()
    }
    @Test func cardShowsEveryField() {
        func d(_ j: String) -> String { PermissionRequest(provider: .claude, session: nil, cwd: nil, tool: "T", input: Data(j.utf8)).detail }
        #expect(d(#"{"command":"ls","dangerouslyDisableSandbox":true}"#) == "ls\ndangerouslyDisableSandbox: true")
        #expect(d(#"{"file_path":"/a","old_string":"x","new_string":"y"}"#) == "/a\nnew_string: y\nold_string: x")
        #expect(d(#"{"command":"ls \u202E\u200B\r#"}"#) == #"ls \u{202E}\u{200B}\u{D}#"#)
        #expect(d(#"{"command":"a","note":"x\ncommand: b"}"#) == "a\nnote: x\n    command: b")
        #expect(d(#"{"command":["sh","-c","rm it"]}"#) == "sh -c 'rm it'")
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
