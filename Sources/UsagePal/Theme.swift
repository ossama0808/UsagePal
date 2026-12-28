import SwiftUI
import UsagePalCore

extension Color {
    init(light: UInt32, dark: UInt32) {
        self.init(nsColor: NSColor(name: nil) { a in
            let v = a.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: Double(v >> 16 & 255) / 255, green: Double(v >> 8 & 255) / 255, blue: Double(v & 255) / 255, alpha: 1)
        })
    }
    // Computed, so any view that uses one redraws when the theme changes.
    static var canvas: Color { Look.shared.palette.color(\.canvas) }
    static var surface: Color { Look.shared.palette.color(\.surface) }
    static var ink: Color { Look.shared.palette.color(\.ink) }
    static var secondaryInk: Color { Look.shared.palette.color(\.secondary) }
    static var action: Color { Look.shared.palette.color(\.action) }
    static var claude: Color { Look.shared.palette.color(\.claude) }
    static let warning = Color(light: ThemePalette.warning.light, dark: ThemePalette.warning.dark)
    static let critical = Color(light: ThemePalette.critical.light, dark: ThemePalette.critical.dark)
}

extension ThemePalette { func color(_ k: KeyPath<Tone, UInt32>) -> Color { Color(light: light[keyPath: k], dark: dark[keyPath: k]) } }

enum Mode: String, CaseIterable {
    case system, light, dark
    var name: String { switch self { case .system: "Match system"; case .light: "Light"; case .dark: "Dark" } }
    var symbol: String { switch self { case .system: "circle.lefthalf.filled"; case .light: "sun.max"; case .dark: "moon" } }
    var appearance: NSAppearance? { switch self { case .system: nil; case .light: NSAppearance(named: .aqua); case .dark: NSAppearance(named: .darkAqua) } }
}

/// The chosen theme and light or dark mode, shared by every window.
@Observable final class Look {
    nonisolated(unsafe) static let shared = Look()
    var themeID: String { didSet { save(themeID, "theme") } }
    var mode: Mode { didSet { save(mode.rawValue, "appearance") } }
    var palette: ThemePalette { ThemePalette.all.first { $0.id == themeID } ?? ThemePalette.all[0] }

    @ObservationIgnored private let demo = CommandLine.arguments.contains("--demo")
    private func save(_ v: String, _ k: String) { if !demo { UserDefaults.standard.set(v, forKey: k) } }

    private init() {
        let a = CommandLine.arguments
        if a.contains("--demo") {
            mode = a.contains("--dark") ? .dark : .light
            themeID = a.firstIndex(of: "--theme").flatMap { $0 + 1 < a.count ? a[$0 + 1] : nil } ?? "harbor"
        } else {
            mode = UserDefaults.standard.string(forKey: "appearance").flatMap(Mode.init) ?? .system
            themeID = UserDefaults.standard.string(forKey: "theme") ?? "harbor"
        }
    }
}

extension Provider { var color: Color { self == .claude ? .claude : .action } }

extension PaceStatus {
    var color: Color {
        switch self { case .onPace, .waitingForReset: .secondaryInk; case .fast: .warning; case .critical, .reached: .critical }
    }
    var symbol: String {
        switch self {
        case .onPace: "checkmark.circle"; case .fast: "exclamationmark.triangle"; case .critical: "exclamationmark.triangle.fill"
        case .reached: "xmark.octagon.fill"; case .waitingForReset: "arrow.clockwise.circle"
        }
    }
}

extension LiveStatus {
    var color: Color { switch self { case .needsYou: .warning; case .working: .action; case .idle, .ended: .secondaryInk } }
    var symbol: String { switch self { case .needsYou: "hand.raised.fill"; case .working: "circle.fill"; case .idle: "circle"; case .ended: "checkmark" } }
}

/// The signature element: use as a solid bar, the clock as a ring-and-line mark, the forecast as hatching.
struct LoadLine: View {
    var used: Double
    var pace: Pace
    var color: Color
    var stale = false
    var height: CGFloat = 8

    var body: some View {
        GeometryReader { g in
            let w = g.size.width, u = w * min(max(used, 0), 100) / 100
            ZStack(alignment: .leading) {
                Capsule().fill(Color.ink.opacity(0.14)).frame(height: height)
                if let p = pace.projectedPercent, p > used, !stale {
                    Hatch().stroke(color.opacity(0.75), lineWidth: 1.5)
                        .frame(width: w * p / 100, height: height).clipShape(Capsule())
                }
                Capsule().fill(color.opacity(stale ? 0.45 : 1)).frame(width: used > 0 ? max(u, height) : 0, height: height)
                if let c = pace.clockPercent, !stale {
                    ZStack {
                        Rectangle().fill(Color.ink).frame(width: 2, height: height + 7)
                        Circle().fill(Color.canvas).overlay(Circle().stroke(Color.ink, lineWidth: 2)).frame(width: height + 1, height: height + 1)
                    }
                    .frame(width: height + 1)
                    .padding(.leading, min(max(w * c / 100 - (height + 1) / 2, 0), w - height - 1))
                }
            }
            .frame(height: g.size.height)
        }
        .frame(height: height + 8)
        .accessibilityHidden(true)
    }

    private struct Hatch: Shape {
        func path(in r: CGRect) -> Path {
            var p = Path()
            for x in stride(from: -r.height, to: r.width, by: 5) {
                p.move(to: CGPoint(x: x, y: r.maxY))
                p.addLine(to: CGPoint(x: x + r.height, y: r.minY))
            }
            return p
        }
    }
}

/// Bob, the buoy. Rides high with room left, sinks as the limit fills, tips when a session needs you.
enum Buoy {
    static func image(used: Double?, needsYou: Bool, size: CGFloat = 18) -> NSImage {
        let i = NSImage(size: NSSize(width: size, height: size), flipped: false) { _ in
            let s = size / 18
            NSColor.black.set()
            let drop = (used ?? 0) / 100 * 5 * s
            let t = NSAffineTransform()
            t.translateX(by: 9 * s, yBy: 4 * s - drop + 2 * s)
            if needsYou { t.rotate(byDegrees: -18) }
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: NSRect(x: 0, y: 4.2 * s, width: size, height: size)).addClip()
            t.concat()
            let body = NSBezierPath()
            body.move(to: NSPoint(x: -4.5 * s, y: 0))
            body.line(to: NSPoint(x: -2 * s, y: 7 * s))
            body.line(to: NSPoint(x: 2 * s, y: 7 * s))
            body.line(to: NSPoint(x: 4.5 * s, y: 0))
            body.close()
            body.lineJoinStyle = .round
            body.fill()
            NSBezierPath(ovalIn: NSRect(x: -1.6 * s, y: 7.6 * s, width: 3.2 * s, height: 3.2 * s)).fill()
            NSGraphicsContext.restoreGraphicsState()
            let wave = NSBezierPath()
            wave.lineWidth = 1.6 * s
            wave.lineCapStyle = .round
            wave.move(to: NSPoint(x: 1 * s, y: 2.6 * s))
            wave.curve(to: NSPoint(x: 9 * s, y: 2.6 * s), controlPoint1: NSPoint(x: 3.6 * s, y: 5 * s), controlPoint2: NSPoint(x: 6.4 * s, y: 0.4 * s))
            wave.curve(to: NSPoint(x: 17 * s, y: 2.6 * s), controlPoint1: NSPoint(x: 11.6 * s, y: 5 * s), controlPoint2: NSPoint(x: 14.4 * s, y: 0.4 * s))
            wave.stroke()
            return true
        }
        i.isTemplate = true
        return i
    }
}

enum Fmt {
    static func percent(_ v: Double) -> String { "\(Int(v.rounded(.down)))%" }
    static func tokens(_ n: Int) -> String { n.formatted(.number.notation(.compactName).precision(.significantDigits(1...3))) }
    static func cost(_ c: Double?) -> String { c?.formatted(.currency(code: "USD")) ?? "Unknown price" }
    static func time(_ d: Date) -> String {
        Calendar.current.isDateInToday(d) ? d.formatted(date: .omitted, time: .shortened)
            : d.timeIntervalSinceNow < 6 * 86400 && d > .now ? d.formatted(.dateTime.weekday(.abbreviated).hour().minute())
            : d.formatted(.dateTime.day().month(.abbreviated).hour().minute())
    }
    static func hour(_ d: Date) -> String { d.formatted(.dateTime.hour()) }
    static func span(_ s: TimeInterval) -> String {
        let m = max(Int(s / 60), 0)
        if m < 1 { return "under a minute" }
        if m < 60 { return "\(m) min" }
        if m < 1440 { return "\(m / 60) h \(m % 60) min" }
        return "\(m / 1440) d \(m % 1440 / 60) h"
    }
    static func ago(_ d: Date, now: Date) -> String {
        let s = now.timeIntervalSince(d)
        return s < 60 ? "just now" : s < 86400 ? span(s) + " ago" : time(d)
    }
}
