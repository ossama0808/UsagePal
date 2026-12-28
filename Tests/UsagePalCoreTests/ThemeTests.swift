import Foundation
import Testing
@testable import UsagePalCore

@Suite struct ThemeTests {
    private func luminance(_ c: UInt32) -> Double {
        let p = [c >> 16 & 255, c >> 8 & 255, c & 255].map { v -> Double in let x = Double(v) / 255; return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
        return 0.2126 * p[0] + 0.7152 * p[1] + 0.0722 * p[2]
    }
    private func contrast(_ a: UInt32, _ b: UInt32) -> Double {
        let (x, y) = (luminance(a), luminance(b))
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }
    private func distance(_ a: UInt32, _ b: UInt32) -> Double {
        sqrt([16, 8, 0].map { s in pow(Double(a >> s & 255) - Double(b >> s & 255), 2) }.reduce(0, +))
    }

    @Test func eightDistinctThemes() {
        #expect(ThemePalette.all.count == 8)
        #expect(Set(ThemePalette.all.map(\.id)).count == 8)
    }
    /// 4.5 to 1 is the usual minimum for small text (WCAG AA).
    @Test(arguments: ThemePalette.all) func everyTextColorIsReadable(_ t: ThemePalette) {
        for (tone, warning, critical) in [(t.light, ThemePalette.warning.light, ThemePalette.critical.light), (t.dark, ThemePalette.warning.dark, ThemePalette.critical.dark)] {
            for back in [tone.canvas, tone.surface] {
                for text in [tone.ink, tone.secondary, tone.action, tone.claude, warning, critical] {
                    #expect(contrast(text, back) >= 4.5, "\(t.name): \(String(text, radix: 16)) on \(String(back, radix: 16)) is \(contrast(text, back))")
                }
            }
            // Claude and Codex sit side by side in the history chart, and neither may pass for a warning.
            #expect(distance(tone.action, tone.claude) > 50, "\(t.name): providers look alike")
            for alarm in [warning, critical] { #expect(min(distance(tone.action, alarm), distance(tone.claude, alarm)) > 50, "\(t.name): an accent looks like a warning") }
        }
    }
}
