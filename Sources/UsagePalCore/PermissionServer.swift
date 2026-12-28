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

    public init(provider: Provider, session: String?, cwd: String?, tool: String, input: Data) {
        self.provider = provider; self.session = session; self.cwd = cwd; self.tool = tool; self.input = input
    }

    public var project: String { cwd.map { ($0 as NSString).lastPathComponent } ?? "" }
    var inputObject: [String: Any] { (try? JSONSerialization.jsonObject(with: input)) as? [String: Any] ?? [:] }

    /// Everything the tool was given, main part first. A hidden field could be the one that matters.
    public var detail: String {
        var o = inputObject, parts: [String] = []
        for k in ["command", "file_path", "notebook_path", "url", "plan", "query", "pattern"] {
            if let s = o[k] as? String { parts.append(s); o[k] = nil; break }
            if let a = o[k] as? [String] {
                parts.append(a.map { $0.range(of: #"^[A-Za-z0-9_@%+=:,./-]+$"#, options: .regularExpression) != nil ? $0 : Shell.quote($0) }.joined(separator: " "))
                o[k] = nil
                break
            }
        }
        for (k, v) in o.sorted(by: { $0.key < $1.key }) where !(v is NSNull) {
            // Indenting later lines stops one value from posing as another field.
            if let s = v as? String { parts.append("\(k): " + s.replacingOccurrences(of: "\n", with: "\n    ", options: .literal)) }
            else if let d = try? JSONSerialization.data(withJSONObject: v, options: [.fragmentsAllowed, .prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) { parts.append("\(k): " + String(decoding: d, as: UTF8.self)) }
        }
        return Self.visible(parts.joined(separator: "\n"))
    }

    /// Shows characters that could hide or reorder text (control, bidirectional, zero-width) as codes.
    static func visible(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        for u in s.unicodeScalars {
            switch u.properties.generalCategory {
            case .control where u != "\n" && u != "\t", .format, .lineSeparator, .paragraphSeparator, .privateUse, .unassigned:
                out.append(contentsOf: "\\u{\(String(u.value, radix: 16, uppercase: true))}".unicodeScalars)
            default: out.append(u)
            }
        }
        return String(out)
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

/// Receives permission prompts from the hook over a private socket file. Nothing is written to disk.
public final class PermissionServer: @unchecked Sendable {
    public enum Event: Sendable { case asked(PermissionRequest), gone(UUID) }

    private let queue = DispatchQueue(label: "usagepal.permissions")
    private var listener: NWListener?
    private var open: [UUID: (NWConnection, PermissionRequest)] = [:]
    private var path: String?
    private let onEvent: @Sendable (Event) -> Void
    static let maxBody = 32 << 20

    public static let defaultPath = AppFiles.directory + "/hook.sock"

    public init(onEvent: @escaping @Sendable (Event) -> Void) { self.onEvent = onEvent }

    /// The folder holding the socket must be private: that is what keeps other users out.
    public func start(path: String = defaultPath, state: @escaping @Sendable (Bool) -> Void) throws {
        unlink(path) // left behind by a crash
        let p = NWParameters.tcp
        p.requiredLocalEndpoint = .unix(path: path)
        let l = try NWListener(using: p)
        l.newConnectionHandler = { [weak self] c in self?.accept(c) }
        l.stateUpdateHandler = { s in
            switch s {
            case .ready: chmod(path, 0o600); state(true)
            case .failed: state(false)
            default: break
            }
        }
        l.start(queue: queue)
        listener = l
        self.path = path
    }

    public func stop() {
        queue.sync {
            listener?.cancel()
            open.values.forEach { $0.0.cancel() }
            open = [:]
            if let path { unlink(path) }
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
                return self.handle(c, r.path, r.body.prefix(r.length))
            }
            if done || err != nil || buf.count > 65536 { return c.cancel() }
            self.read(c, buf)
        }
    }

    static func split(_ d: Data) -> (path: String, length: Int, body: Data)? {
        guard let e = d.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let lines = String(decoding: d[..<e.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let first = lines[0].split(separator: " ")
        var h: [String: String] = [:]
        for l in lines.dropFirst() {
            guard let i = l.firstIndex(of: ":") else { continue }
            h[l[..<i].lowercased()] = l[l.index(after: i)...].trimmingCharacters(in: .whitespaces)
        }
        return (first.count > 1 && first[0] == "POST" ? String(first[1]) : "", max(Int(h["content-length"] ?? "") ?? 0, 0), Data(d[e.upperBound...]))
    }

    private func handle(_ c: NWConnection, _ path: String, _ body: Data) {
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
