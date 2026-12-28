import Foundation

public struct TokenCounts: Equatable, Sendable {
    /// `input` excludes cached and cache-write tokens for both providers.
    public var input = 0, cacheRead = 0, cacheWrite5m = 0, cacheWrite1h = 0, output = 0
    public init(input: Int = 0, cacheRead: Int = 0, cacheWrite5m: Int = 0, cacheWrite1h: Int = 0, output: Int = 0) {
        self.input = input; self.cacheRead = cacheRead; self.cacheWrite5m = cacheWrite5m; self.cacheWrite1h = cacheWrite1h; self.output = output
    }
    public var total: Int { input + cacheRead + cacheWrite5m + cacheWrite1h + output }
    public var prompt: Int { total - output }
}

/// Published API list prices, USD per million tokens. Checked 28 December 2026:
/// platform.claude.com/docs/en/about-claude/pricing and developers.openai.com/api/docs/pricing.
public enum Pricing {
    struct Rate { var input, read, write5m, write1h, output: Double }
    struct Model { var rate: Rate; var long: (over: Int, rate: Rate)? }

    /// Nil for models without a known price: showing nothing beats showing a wrong cost.
    public static func cost(_ model: String, _ t: TokenCounts, fast: Bool = false) -> Double? {
        guard let m = lookup(model) else { return nil }
        let r = m.long.map { t.prompt > $0.over ? $0.rate : m.rate } ?? m.rate
        let sum = Double(t.input) * r.input + Double(t.cacheRead) * r.read + Double(t.cacheWrite5m) * r.write5m
            + Double(t.cacheWrite1h) * r.write1h + Double(t.output) * r.output
        return sum / 1_000_000 * (fast && model.hasPrefix("claude") ? 2 : 1)
    }

    static func lookup(_ model: String) -> Model? {
        if let m = table[model] { return m }
        // Dated ids such as claude-haiku-4-5-20251001 use the undated model's price.
        let undated = model.replacing(#/-20\d{6}$/#, with: "").replacing(#/-20\d{2}-\d{2}-\d{2}$/#, with: "")
        return table[undated]
    }

    private static func claude(_ i: Double, _ read: Double, _ o: Double) -> Model {
        Model(rate: Rate(input: i, read: read, write5m: i * 1.25, write1h: i * 2, output: o))
    }
    /// Above 272,000 prompt tokens OpenAI doubles input rates and charges 1.5x for output.
    private static func gpt(_ i: Double, _ read: Double, _ o: Double, long: Bool = true) -> Model {
        let r = Rate(input: i, read: read, write5m: i * 1.25, write1h: i * 2.5, output: o)
        return Model(rate: r, long: long ? (272_000, Rate(input: i * 2, read: read * 2, write5m: i * 2.5, write1h: i * 5, output: o * 1.5)) : nil)
    }

    private static let table: [String: Model] = {
        var t: [String: Model] = [
            "claude-fable-5-2": claude(8, 0.2, 40), "claude-mythos-5-2": claude(8, 0.2, 40),
            "claude-fable-5-1": claude(10, 0.25, 50), "claude-mythos-5-1": claude(10, 0.25, 50),
            "claude-fable-5": claude(10, 1, 50), "claude-mythos-5": claude(10, 1, 50),
            "claude-opus-5-6": claude(4, 0.2, 20), "claude-opus-5-5": claude(4, 0.2, 20),
            "claude-opus-4-1": claude(15, 1.5, 75), "claude-opus-4": claude(15, 1.5, 75),
            "claude-sonnet-5-6": claude(2, 0.1, 10), "claude-sonnet-5-5": claude(2, 0.1, 10), "claude-sonnet-5": claude(2, 0.2, 10),
            "claude-haiku-4-5": claude(1, 0.1, 5),
            "gpt-6.3-astra": gpt(8, 0.4, 40), "gpt-6.2-astra": gpt(8, 0.4, 40), "gpt-6-astra": gpt(10, 1, 50),
            "gpt-6.2-sol": gpt(2, 0.1, 10), "gpt-6.1-sol": gpt(2, 0.1, 10), "gpt-6-sol": gpt(2, 0.2, 10),
            "gpt-6.1-terra": gpt(1, 0.05, 5), "gpt-6-luna": gpt(0.1, 0.01, 0.5),
            "gpt-5.6-sol": gpt(5, 0.5, 30), "gpt-5.6-terra": gpt(2, 0.2, 12), "gpt-5.6-luna": gpt(0.2, 0.02, 1.2),
            "gpt-5.5": gpt(5, 0.5, 30), "gpt-5.4": gpt(2.5, 0.25, 15),
            "gpt-5.4-mini": gpt(0.75, 0.075, 4.5, long: false), "gpt-5.4-nano": gpt(0.2, 0.02, 1.25, long: false),
            "gpt-5.3-codex": gpt(1.75, 0.175, 14, long: false), "gpt-5.2": gpt(1.75, 0.175, 14, long: false), "gpt-5.1": gpt(1.25, 0.125, 10, long: false),
        ]
        for m in ["claude-opus-5", "claude-opus-4-8", "claude-opus-4-7", "claude-opus-4-6", "claude-opus-4-5"] { t[m] = claude(5, 0.5, 25) }
        for m in ["claude-sonnet-4-6", "claude-sonnet-4-5", "claude-sonnet-4"] { t[m] = claude(3, 0.3, 15) }
        t["claude-haiku-5-5"] = Model(rate: claude(0.1, 0.01, 0.5).rate, long: (100_000, claude(0.5, 0.05, 2.5).rate))
        return t
    }()

    /// "claude-opus-5-6" -> "Opus 5.6", "gpt-6-astra" -> "GPT-6 Astra"
    public static func displayName(_ id: String) -> String {
        var s = id.replacing(#/-20\d{6}$/#, with: "")
        if s.hasPrefix("claude-") {
            s.removeFirst(7)
            let p = s.split(separator: "-")
            let words = p.filter { Int($0) == nil }.map { $0.capitalized }, nums = p.filter { Int($0) != nil }
            return (words + [nums.joined(separator: ".")]).filter { !$0.isEmpty }.joined(separator: " ")
        }
        if s.hasPrefix("gpt-") {
            let p = s.dropFirst(4).split(separator: "-", maxSplits: 1)
            return "GPT-" + (p.first ?? "") + (p.count > 1 ? " " + p[1].replacingOccurrences(of: "-", with: " ").capitalized : "")
        }
        return s
    }
}
