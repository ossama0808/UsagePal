import SwiftUI
import UsagePalCore

extension Color {
    init(light: UInt32, dark: UInt32) {
        self.init(nsColor: NSColor(name: nil) { a in
            let v = a.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: Double(v >> 16 & 255) / 255, green: Double(v >> 8 & 255) / 255, blue: Double(v & 255) / 255, alpha: 1)
        })
    }
    static let canvas = Color(light: 0xEDF3F3, dark: 0x132A31)
    static let surface = Color(light: 0xFFFFFF, dark: 0x1C3840)
    static let ink = Color(light: 0x12292F, dark: 0xEAF3F2)
    static let secondaryInk = Color(light: 0x486067, dark: 0xA9C0C4)
    static let action = Color(light: 0x0B6670, dark: 0x74D0D2)
    static let claude = Color(light: 0x6B4A9C, dark: 0xC6AEF0)
    static let warning = Color(light: 0x8A5200, dark: 0xF2B957)
    static let critical = Color(light: 0xB3261E, dark: 0xFF9C91)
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
