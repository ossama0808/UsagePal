import Foundation

/// Asks Codex's own local server for its limits. UsagePal never sees the ChatGPT login.
public enum CodexUsage {
    public static func fetch(_ a: Account, now: Date = Date()) async throws -> UsageSnapshot {
        try await Task.detached {
            guard let exe = Shell.find("codex") else { throw UsageError.notInstalled }
            return try parse(try request(exe, home: a.directory), now: now)
        }.value
    }

    /// One short-lived server per reading: nothing to supervise, and no memory held between readings.
    static func request(_ exe: String, home: String, timeout: TimeInterval = 25) throws -> [String: Any] {
        let p = Process(), inp = Pipe(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = ["app-server"]
        var env = Shell.environment(for: exe)
        env["CODEX_HOME"] = home
        p.environment = env
        p.standardInput = inp
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        Shell.ignoreBrokenPipe(inp)
        do { try p.run() } catch { throw UsageError.notInstalled }
        let deadline = Date().addingTimeInterval(timeout), fd = out.fileHandleForReading.fileDescriptor
        defer {
            try? inp.fileHandleForWriting.close()
            if p.isRunning { p.terminate() }
        }
        let messages: [[String: Any]] = [
            ["id": 0, "method": "initialize", "params": ["clientInfo": ["name": "usagepal", "title": "UsagePal", "version": "1"]]],
            ["method": "initialized"],
            ["id": 1, "method": "account/rateLimits/read"],
        ]
        for m in messages {
            let d = try JSONSerialization.data(withJSONObject: m) + Data([10])
            do { try inp.fileHandleForWriting.write(contentsOf: d) } catch { throw UsageError.server("its local server stopped") }
        }
        var buf = Data()
        while true {
            // Wait with a deadline: codex can be a wrapper whose child keeps the pipe open after the wrapper is gone.
            var f = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let left = Int32(max(deadline.timeIntervalSinceNow, 0) * 1000), r = poll(&f, 1, left)
            if r < 0, errno == EINTR { continue }
            var chunk = [UInt8](repeating: 0, count: 65536)
            let n = r > 0 ? read(fd, &chunk, chunk.count) : 0
            guard n > 0 else { throw UsageError.server("its local server didn't answer") }
            buf.append(contentsOf: chunk[..<n])
            while let i = buf.firstIndex(of: 10) {
                let line = buf[buf.startIndex..<i]
                buf = Data(buf[(i + 1)...])
                guard let o = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any], o["id"] as? Int == 1 else { continue }
                if let r = o["result"] as? [String: Any] { return r }
                let m = (o["error"] as? [String: Any])?["message"] as? String ?? "unknown"
                if m.localizedCaseInsensitiveContains("auth") || m.localizedCaseInsensitiveContains("login") { throw UsageError.notSignedIn }
                throw UsageError.server(String(m.prefix(120)))
            }
        }
    }

    static func parse(_ r: [String: Any], now: Date) throws -> UsageSnapshot {
        var buckets: [[String: Any]] = []
        if let main = r["rateLimits"] as? [String: Any] { buckets.append(main) }
        let mainId = buckets.first?["limitId"] as? String
        for (id, b) in (r["rateLimitsByLimitId"] as? [String: Any] ?? [:]).sorted(by: { $0.key < $1.key }) where id != mainId {
            if let b = b as? [String: Any] { buckets.append(b) }
        }
        var limits: [LimitWindow] = []
        for (i, b) in buckets.enumerated() {
            for slot in ["primary", "secondary"] {
                guard let w = b[slot] as? [String: Any], let used = (w["usedPercent"] as? NSNumber)?.doubleValue else { continue }
                let mins = (w["windowDurationMins"] as? NSNumber)?.doubleValue
                let extra = i == 0 ? nil : (b["limitName"] ?? b["limitId"]) as? String
                limits.append(LimitWindow(id: "\(b["limitId"] as? String ?? "codex"):\(slot)",
                                          name: windowName(mins) + (extra.map { ", \($0)" } ?? ""), usedPercent: used,
                                          resetsAt: (w["resetsAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) },
                                          duration: mins.map { $0 * 60 }))
            }
        }
        guard !limits.isEmpty else { throw UsageError.server("no limits in the reply") }
        let plan = (buckets.first?["planType"] as? String).flatMap { $0 == "unknown" ? nil : $0.replacingOccurrences(of: "_", with: " ").capitalized }
        return UsageSnapshot(plan: plan, limits: limits, fetchedAt: now)
    }

    static func windowName(_ mins: Double?) -> String {
        switch mins {
        case .some(..<1440): return "Session"
        case .some(1440): return "Daily"
        case .some(10080): return "Weekly"
        case .some(40000...): return "Monthly"
        case .some(let m): return "\(Int((m / 1440).rounded()))-day"
        case nil: return "Limit"
        }
    }
}
