import Foundation
import Network

public struct AgentQuestion: Hashable, Sendable {
    public struct Option: Hashable, Sendable { public var label: String; public var detail: String }
    public var text: String
    public var header: String
    public var options: [Option]
    public var multiple: Bool
}

public struct PermissionRequest: Identifiable, Sendable, Equatable {
    public var id = UUID()
    public var provider: Provider
    public var session: String?
    public var cwd: String?
    public var tool: String
    /// The tool's input exactly as sent, needed to send answers back.
    public var input: Data
    public var receivedAt = Date()

    public var project: String { cwd.map { ($0 as NSString).lastPathComponent } ?? "" }
    var inputObject: [String: Any] { (try? JSONSerialization.jsonObject(with: input)) as? [String: Any] ?? [:] }

    /// Always the full text. A shortened command could hide the part that matters.
    public var detail: String {
        let o = inputObject
        for k in ["command", "file_path", "notebook_path", "url", "plan", "query", "pattern"] {
            if let s = o[k] as? String { return s }
            if let a = o[k] as? [String] { return a.joined(separator: " ") }
        }
        guard !o.isEmpty, let d = try? JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return "" }
        return String(decoding: d, as: UTF8.self)
    }

    public var questions: [AgentQuestion] {
        guard tool == "AskUserQuestion" else { return [] }
        return (inputObject["questions"] as? [[String: Any]] ?? []).compactMap { q in
            guard let t = q["question"] as? String else { return nil }
            let opts = (q["options"] as? [[String: Any]] ?? []).compactMap { o in
                (o["label"] as? String).map { AgentQuestion.Option(label: $0, detail: o["description"] as? String ?? "") }
            }
            return AgentQuestion(text: t, header: q["header"] as? String ?? "", options: opts, multiple: q["multiSelect"] as? Bool ?? false)
        }
    }
}

public enum PermissionDecision: Sendable, Equatable {
    case allowOnce
    case deny
    /// Question text to answer.
    case answers([String: String])
    /// Leave it to the terminal.
    case pass
}

/// Receives permission prompts from the hook over loopback. Nothing is written to disk.
public final class PermissionServer: @unchecked Sendable {
    public enum Event: Sendable { case asked(PermissionRequest), gone(UUID) }

    private let queue = DispatchQueue(label: "usagepal.permissions")
    private var listener: NWListener?
    private var open: [UUID: (NWConnection, PermissionRequest)] = [:]
    private let token: String
    private let onEvent: @Sendable (Event) -> Void
    static let maxBody = 32 << 20

    /// Fixed per macOS user, because Codex asks the user to trust the hook again whenever its text changes.
    public static let defaultPort = UInt16(41_000 + getuid() % 1000)

    public init(token: String, onEvent: @escaping @Sendable (Event) -> Void) {
        self.token = token
        self.onEvent = onEvent
    }

    /// The secret the hook sends, created once and readable only by this user.
    public static func loadToken(directory: String = AppFiles.directory) throws -> String {
        let f = directory + "/hook-auth"
        if let s = try? String(contentsOfFile: f, encoding: .utf8), let t = s.split(separator: " ").last?.trimmingCharacters(in: .whitespacesAndNewlines), t.count == 64 { return t }
        var b = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, 32, &b) == errSecSuccess else { throw CocoaError(.fileWriteUnknown) }
        let t = b.map { String(format: "%02x", $0) }.joined()
        try? FileManager.default.removeItem(atPath: f)
        guard FileManager.default.createFile(atPath: f, contents: Data("X-UsagePal-Token: \(t)\n".utf8), attributes: [.posixPermissions: 0o600]) else { throw CocoaError(.fileWriteUnknown) }
        return t
    }

    public func start(port: UInt16 = defaultPort, state: @escaping @Sendable (Bool) -> Void) throws {
        let p = NWParameters.tcp
        p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
        p.allowLocalEndpointReuse = true
        let l = try NWListener(using: p)
        l.newConnectionHandler = { [weak self] c in self?.accept(c) }
        l.stateUpdateHandler = { s in
            switch s { case .ready: state(true); case .failed: state(false); default: break }
        }
        l.start(queue: queue)
        listener = l
    }

    public func stop() {
        queue.sync {
            listener?.cancel()
            open.values.forEach { $0.0.cancel() }
            open = [:]
        }
    }

    private func accept(_ c: NWConnection) {
        c.start(queue: queue)
        read(c, Data())
        queue.asyncAfter(deadline: .now() + 10) { [weak self, weak c] in
            guard let self, let c, !self.open.values.contains(where: { $0.0 === c }) else { return }
            c.cancel()
        }
    }

    private func read(_ c: NWConnection, _ buf: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] d, _, done, err in
            guard let self else { return }
            var buf = buf
            if let d { buf.append(d) }
            if buf.count > Self.maxBody { return self.reply(c, 413) }
            if let r = Self.split(buf) {
                guard r.body.count >= r.length else { return done || err != nil ? c.cancel() : self.read(c, buf) }
                return self.handle(c, r.path, r.headers, r.body.prefix(r.length))
            }
            if done || err != nil || buf.count > 65536 { return c.cancel() }
            self.read(c, buf)
        }
    }

    static func split(_ d: Data) -> (path: String, headers: [String: String], length: Int, body: Data)? {
        guard let e = d.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let lines = String(decoding: d[..<e.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let first = lines[0].split(separator: " ")
        var h: [String: String] = [:]
        for l in lines.dropFirst() {
            guard let i = l.firstIndex(of: ":") else { continue }
            h[l[..<i].lowercased()] = l[l.index(after: i)...].trimmingCharacters(in: .whitespaces)
        }
        return (first.count > 1 && first[0] == "POST" ? String(first[1]) : "", h, max(Int(h["content-length"] ?? "") ?? 0, 0), Data(d[e.upperBound...]))
    }

    private func handle(_ c: NWConnection, _ path: String, _ h: [String: String], _ body: Data) {
        let given = Array((h["x-usagepal-token"] ?? "").utf8), want = Array(token.utf8)
        // Compares every byte so timing says nothing about the token.
        guard given.count == want.count, zip(given, want).reduce(0, { $0 | ($1.0 ^ $1.1) }) == 0 else { return reply(c, 403) }
        guard let p = Provider(rawValue: String(path.dropFirst())), let o = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let tool = o["tool_name"] as? String, let input = try? JSONSerialization.data(withJSONObject: o["tool_input"] as? [String: Any] ?? [:]) else { return reply(c, 400) }
        let r = PermissionRequest(provider: p, session: o["session_id"] as? String, cwd: o["cwd"] as? String, tool: tool, input: input)
        open[r.id] = (c, r)
        onEvent(.asked(r))
        // When the terminal is answered first, the tool stops curl and the connection closes.
        func watch() {
            c.receive(minimumIncompleteLength: 1, maximumLength: 1024) { [weak self] _, _, done, err in
                guard let self, self.open[r.id] != nil else { return }
                if done || err != nil { self.open[r.id] = nil; c.cancel(); self.onEvent(.gone(r.id)) } else { watch() }
            }
        }
        watch()
    }

    /// Returns false when the prompt was already answered elsewhere.
    @discardableResult
    public func answer(_ id: UUID, _ d: PermissionDecision) -> Bool {
        queue.sync {
            guard let (c, r) = open.removeValue(forKey: id) else { return false }
            reply(c, 200, Self.body(r, d))
            return true
        }
    }

    static func body(_ r: PermissionRequest, _ d: PermissionDecision) -> Data {
        var decision: [String: Any]
        switch d {
        case .pass: return Data()
        case .allowOnce: decision = ["behavior": "allow"]
        case .deny: decision = ["behavior": "deny", "message": "The user denied this in UsagePal."]
        case .answers(let a):
            var input = r.inputObject
            input["answers"] = a
            decision = ["behavior": "allow", "updatedInput": input]
        }
        return (try? JSONSerialization.data(withJSONObject: ["hookSpecificOutput": ["hookEventName": "PermissionRequest", "decision": decision]])) ?? Data()
    }

    private func reply(_ c: NWConnection, _ code: Int, _ body: Data = Data()) {
        let head = "HTTP/1.1 \(code) \(code == 200 ? "OK" : "Error")\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        c.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in c.cancel() })
    }
}
