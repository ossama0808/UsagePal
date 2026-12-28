import AppKit
import SwiftUI
import UsagePalCore

enum WhatsNew {
    static let current = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"

    /// The version that ran before this one, or nil on a first install. Read before anything else writes preferences.
    static func previousVersion(_ d: UserDefaults = .standard) -> String? {
        // Versions up to 0.1.2 didn't record themselves, but did leave other preferences behind.
        d.string(forKey: "lastVersion") ?? (d.object(forKey: "SUHasLaunchedBefore") != nil ? "0.1.2" : nil)
    }
    static func notes(after v: String) -> [ReleaseNotes] {
        guard let u = Bundle.main.resourceURL?.appending(path: "notes") else { return [] }
        return ReleaseNotes.load(from: u, after: v, upTo: current)
    }
}

struct WhatsNewView: View {
    var notes: [ReleaseNotes]
    var close: () -> Void
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var shown = false

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    ForEach(notes) { n in
                        VStack(alignment: .leading, spacing: 14) {
                            if notes.count > 1 { Text("Version \(n.version)").font(.system(size: 15, weight: .bold)).accessibilityAddTraits(.isHeader) }
                            ForEach(Array(n.sections.enumerated()), id: \.offset) { _, s in section(s) }
                        }
                    }
                }
                .padding(24).frame(maxWidth: .infinity, alignment: .leading)
                .opacity(shown ? 1 : 0).offset(y: shown ? 0 : 14)
            }
            Divider()
            HStack {
                Link("All releases on GitHub", destination: URL(string: "https://github.com/ossama0808/UsagePal/releases")!).foregroundStyle(Color.action)
                Spacer()
                Button(action: close) {
                    Text("Continue").fontWeight(.semibold).foregroundStyle(Color.canvas).padding(.horizontal, 22).frame(height: 34)
                        .background(Color.action, in: RoundedRectangle(cornerRadius: 9)).contentShape(Rectangle())
                }.buttonStyle(.plain).keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 24).frame(height: 62)
        }
        .font(.system(size: 13)).foregroundStyle(Color.ink).background(Color.canvas)
        .frame(minWidth: 540, maxWidth: .infinity, minHeight: 560, maxHeight: .infinity)
        .ignoresSafeArea()
        .onAppear { if still { shown = true } else { withAnimation(.easeOut(duration: 0.5).delay(0.15)) { shown = true } } }
    }

    /// The light tones are dark enough for white text in every theme, so the header uses them in dark mode too.
    private var header: some View {
        let t = Look.shared.palette
        let a = Color(light: t.light.action, dark: t.light.action), b = Color(light: t.light.claude, dark: t.light.claude)
        return TimelineView(.animation(minimumInterval: 1 / 30, paused: still)) { c in
            let s = still ? 0 : c.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3600)
            ZStack(alignment: .bottom) {
                LinearGradient(colors: [a, b], startPoint: .topLeading, endPoint: .bottomTrailing)
                Image(nsImage: Self.buoy).renderingMode(.template).foregroundStyle(.white)
                    .rotationEffect(.degrees(sin(s * 1.3) * 7), anchor: .bottom).offset(x: 172, y: -20 + sin(s * 1.7) * 5)
                Wave(phase: s * 0.9, height: 7).fill(.white.opacity(0.16)).frame(height: 54)
                Wave(phase: s * 1.4 + 2, height: 5).fill(.white.opacity(0.14)).frame(height: 36)
                VStack(alignment: .leading, spacing: 8) {
                    Text("Version \(WhatsNew.current)").font(.system(size: 12, weight: .semibold)).padding(.horizontal, 10).padding(.vertical, 4).background(.black.opacity(0.22), in: Capsule())
                    Text("What's new in UsagePal").font(.system(size: 27, weight: .bold)).accessibilityAddTraits(.isHeader)
                }
                .foregroundStyle(.white).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading).padding(.leading, 28).padding(.bottom, 14)
            }
        }
        .frame(height: 190).clipped()
    }
    private static let buoy = Buoy.image(used: 0, needsYou: false, size: 112)

    private func section(_ s: ReleaseNotes.Section) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(s.title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.secondaryInk).accessibilityAddTraits(.isHeader)
            ForEach(Array(s.items.enumerated()), id: \.offset) { _, i in
                HStack(alignment: .top, spacing: 14) {
                    Image(systemName: i.symbol ?? (s.title == "Fixed" ? "wrench.and.screwdriver" : s.title == "New" ? "sparkles" : "checkmark"))
                        .font(.system(size: 17, weight: .medium)).foregroundStyle(Color.action).frame(width: 40, height: 40)
                        .background(Color.action.opacity(0.14), in: RoundedRectangle(cornerRadius: 10)).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        if let t = i.title { Text(t).font(.system(size: 14, weight: .semibold)) }
                        Text(i.text).foregroundStyle(i.title == nil ? Color.ink : .secondaryInk).fixedSize(horizontal: false, vertical: true)
                    }.frame(minHeight: 40, alignment: .center)
                    Spacer(minLength: 0)
                }
                .padding(12).background(Color.surface, in: RoundedRectangle(cornerRadius: 12)).accessibilityElement(children: .combine)
            }
        }
    }
}

private struct Wave: Shape {
    var phase: Double
    var height: CGFloat
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: 0, y: r.maxY))
        for x in stride(from: 0, through: r.width, by: 6) { p.addLine(to: CGPoint(x: x, y: height + CGFloat(sin(Double(x) / 46 + phase)) * height)) }
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        return p
    }
}
