import CryptoKit
import Foundation

/// Reads limits with the login Claude Code already keeps on this Mac.
/// The login is read each time, held only for the request, and never refreshed, changed or saved:
/// refreshing would rotate it and sign Claude Code out.
public enum ClaudeUsage {
    struct Login { var token: String; var expiresAt: Date?; var plan: String? }

    static func keychainService(for a: Account) -> String {
        if a.isDefault { return "Claude Code-credentials" }
        let hash = SHA256.hash(data: Data(a.directory.utf8)).map { String(format: "%02x", $0) }.joined()
        return "Claude Code-credentials-" + hash.prefix(8)
    }

    static func login(_ a: Account) throws -> Login {
        // /usr/bin/security is what Claude Code itself uses, so macOS already trusts it with this item.
        // It also keeps working after UsagePal updates, when an unsigned app's own access would be asked again.
        let r = Shell.run("/usr/bin/security", ["find-generic-password", "-s", keychainService(for: a), "-w"], timeout: 60)
        if let r, r.status == 0, let l = parseLogin(r.out) { return l }
        if let d = FileManager.default.contents(atPath: a.directory + "/.credentials.json"), let l = parseLogin(d) { return l }
        if let r, r.timedOut || r.status == 128 || r.status == 51 || r.status == 36 { throw UsageError.keychainDenied }
        throw UsageError.notSignedIn
    }

    static func parseLogin(_ d: Data) -> Login? {
        guard let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let c = o["claudeAiOauth"] as? [String: Any], let t = c["accessToken"] as? String, !t.isEmpty else { return nil }
        let exp = (c["expiresAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) }
        return Login(token: t, expiresAt: exp, plan: planName(c["subscriptionType"] as? String, c["rateLimitTier"] as? String))
    }

    static func planName(_ type: String?, _ tier: String?) -> String? {
        guard let type else { return nil }
        let multiple = tier?.split(separator: "_").last.flatMap { $0.hasSuffix("x") ? String($0.dropLast()) : nil }
        return type.capitalized + (multiple.map { " \($0)×" } ?? "")
    }

    public static func fetch(_ a: Account, now: Date = Date()) async throws -> UsageSnapshot {
        let l = try await Task.detached { try login(a) }.value
        if let e = l.expiresAt, e <= now { throw UsageError.loginExpired }
        var q = URLRequest(url: URL(string: "https://api.anthropic.com/api/oauth/usage")!, timeoutInterval: 20)
        q.setValue("Bearer " + l.token, forHTTPHeaderField: "Authorization")
        q.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        q.setValue("application/json", forHTTPHeaderField: "Accept")
        q.setValue("UsagePal", forHTTPHeaderField: "User-Agent")
        let data: Data, resp: URLResponse
        do { (data, resp) = try await session.data(for: q) } catch { throw UsageError.offline }
        let http = resp as! HTTPURLResponse
        switch http.statusCode {
        case 200: break
        case 401, 403: throw UsageError.loginExpired
        case 429: throw UsageError.rateLimited(retryAfter: Double(http.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 900)
        default: throw UsageError.server("status \(http.statusCode)")
        }
        return try parse(data, plan: l.plan, now: now)
    }

    /// No cookies or disk cache: nothing about the login should outlive the request.
    private static let session = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse,
                        newRequest: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    }

    static func parse(_ data: Data, plan: String?, now: Date) throws -> UsageSnapshot {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw UsageError.server("unreadable reply") }
        var limits: [LimitWindow] = []
        for l in o["limits"] as? [[String: Any]] ?? [] {
            guard let used = ((l["percent_precise"] ?? l["percent"]) as? NSNumber)?.doubleValue, let kind = l["kind"] as? String else { continue }
            let session = l["group"] as? String == "session"
            let scope = l["scope"] as? [String: Any]
            let model = (scope?["model"] as? [String: Any])?["display_name"] as? String ?? scope?["surface"] as? String
            limits.append(LimitWindow(id: model.map { "\(kind):\($0)" } ?? kind,
                                      name: session ? "Session" : model.map { "Weekly, \($0)" } ?? "Weekly",
                                      usedPercent: used, resetsAt: date(l["resets_at"]), duration: session ? 5 * 3600 : 7 * 86400))
        }
        if limits.isEmpty { // the older reply format
            for (key, id, name, secs) in [("five_hour", "session", "Session", 5 * 3600.0), ("seven_day", "weekly_all", "Weekly", 7 * 86400.0),
                                          ("seven_day_opus", "weekly_scoped:Opus", "Weekly, Opus", 7 * 86400.0),
                                          ("seven_day_sonnet", "weekly_scoped:Sonnet", "Weekly, Sonnet", 7 * 86400.0)] {
                guard let w = o[key] as? [String: Any], let u = (w["utilization"] as? NSNumber)?.doubleValue else { continue }
                limits.append(LimitWindow(id: id, name: name, usedPercent: u, resetsAt: date(w["resets_at"]), duration: secs))
            }
        }
        guard !limits.isEmpty else { throw UsageError.server("no limits in the reply") }
        return UsageSnapshot(plan: plan, limits: limits, fetchedAt: now)
    }

    static func date(_ v: Any?) -> Date? { (v as? String).flatMap(ISO.parse) }
}

public enum ISO {
    private static let fraction = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let plain = Date.ISO8601FormatStyle()
    public static func parse(_ s: String) -> Date? { (try? fraction.parse(s)) ?? (try? plain.parse(s)) }
}
