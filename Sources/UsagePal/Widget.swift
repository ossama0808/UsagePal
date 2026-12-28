import SwiftUI
import UsagePalCore

/// Sits on the desktop under every window. Drawn by UsagePal itself, because macOS may not offer widgets from apps that Apple hasn't signed.
struct WidgetView: View {
    var store: Store
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(store.accounts) { a in account(a) }
            if store.accounts.isEmpty { Text("Add Claude Code or Codex in Settings.") }
            if store.widgetSize == "full" { today; week; now }
            footer
        }
        .font(.system(size: 12)).foregroundStyle(Color.ink)
        .padding(16).frame(width: 340)
        .background(Color.canvas.opacity(store.widgetSolid ? 1 : 0.88), in: RoundedRectangle(cornerRadius: 22))
        .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(Color.ink.opacity(0.14)))
        .fixedSize()
    }

    private func account(_ a: Account) -> some View {
        let st = store.states[a.id], limits = st?.snapshot?.limits ?? [], worst = st?.snapshot?.tightest(now: store.now).map { Pace($0, now: store.now).status }
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Circle().fill(a.provider.color).frame(width: 9, height: 9).accessibilityHidden(true)
                Text(store.name(a)).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                if let p = st?.snapshot?.plan { Text(p).foregroundStyle(Color.secondaryInk) }
                Spacer(minLength: 4)
                if store.paused.contains(a.id) { Text("Paused").foregroundStyle(Color.secondaryInk) }
                else if st?.error != nil { Label("Not updating", systemImage: "exclamationmark.triangle").foregroundStyle(Color.warning) }
                else if let w = worst { Label(w.label, systemImage: w.symbol).foregroundStyle(w.color) }
            }
            ForEach(limits) { l in
                let p = Pace(l, now: store.now), over = p.status == .waitingForReset
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(l.name).lineLimit(1)
                        Spacer(minLength: 4)
                        Text(over ? "has reset" : l.resetsAt.map { "resets in " + Fmt.span($0.timeIntervalSince(store.now)) } ?? "").foregroundStyle(Color.secondaryInk).lineLimit(1)
                        Text(over ? "–" : "\(l.percent(left: store.showLeft))% \(store.showLeft ? "left" : "used")").fontWeight(.semibold).lineLimit(1).fixedSize()
                    }.monospacedDigit()
                    LoadLine(used: l.usedPercent, pace: p, color: p.status == .reached || p.status == .critical ? .critical : a.provider.color, stale: st?.error != nil || over, height: 6)
                }.accessibilityElement(children: .combine)
            }
            if limits.isEmpty { Text(st?.error?.message(for: a.provider) ?? "Reading limits…").foregroundStyle(Color.secondaryInk).fixedSize(horizontal: false, vertical: true) }
        }
    }

    private func title(_ t: String, _ r: String) -> some View {
        HStack { Text(t).fontWeight(.semibold); Spacer(); Text(r).foregroundStyle(Color.secondaryInk).monospacedDigit() }
    }
    private func cost(_ d: [DayUsage]) -> Double? { d.reduce(Double?(0)) { t, x in t.flatMap { v in x.cost.map { v + $0 } } } }

    private var today: some View {
        let d = store.today, top = Dictionary(grouping: d, by: \.model).mapValues { $0.reduce(0) { $0 + $1.tokens } }.max { $0.value < $1.value }
        return VStack(alignment: .leading, spacing: 6) {
            title("Today", store.now.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)))
            HStack(alignment: .top) {
                stat(Fmt.tokens(d.reduce(0) { $0 + $1.tokens }), "tokens")
                stat(d.reduce(0) { $0 + $1.requests }.formatted(), "requests")
                stat(d.isEmpty ? "$0" : Fmt.cost(cost(d)), "at API prices")
            }
            if let top { HStack { Text("Top model").foregroundStyle(Color.secondaryInk); Spacer(); Text(Pricing.displayName(top.key)).lineLimit(1) } }
        }
    }
    private func stat(_ v: String, _ t: String) -> some View {
        VStack(alignment: .leading, spacing: 1) { Text(v).font(.system(size: 15, weight: .semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6); Text(t).font(.system(size: 11)).foregroundStyle(Color.secondaryInk) }
            .frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
    }

    private var week: some View {
        let keys = (0..<7).reversed().map { Calendar.current.date(byAdding: .day, value: -$0, to: store.now)! }
        let by = Dictionary(grouping: store.week, by: \.day)
        let totals = keys.map { k in Provider.allCases.map { p in (p, (by[Store.dayKey(k)] ?? []).filter { $0.provider == p }.reduce(0) { $0 + $1.tokens }) } }
        let sums = totals.map { $0.reduce(0) { $0 + $1.1 } }, top = max(sums.max() ?? 0, 1)
        return VStack(alignment: .leading, spacing: 6) {
            title("7 days", "\(Fmt.tokens(sums.reduce(0, +))) tokens, \(Fmt.cost(cost(store.week)))")
            HStack(alignment: .bottom, spacing: 8) {
                ForEach(0..<7, id: \.self) { i in
                    VStack(spacing: 3) {
                        VStack(spacing: 1) {
                            Spacer(minLength: 0)
                            ForEach(totals[i], id: \.0) { p, n in if n > 0 { Rectangle().fill(p.color.opacity(i == 6 ? 1 : 0.6)).frame(height: max(46 * CGFloat(n) / CGFloat(top), 2)) } }
                        }
                        .frame(maxWidth: .infinity).frame(height: 48).background(Color.ink.opacity(0.06)).clipShape(RoundedRectangle(cornerRadius: 4))
                        Text(sums[i] == 0 ? "0" : Fmt.tokens(sums[i])).font(.system(size: 10)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                        Text(keys[i].formatted(.dateTime.weekday(.narrow))).font(.system(size: 10)).foregroundStyle(Color.secondaryInk)
                    }.accessibilityElement(children: .ignore).accessibilityLabel("\(keys[i].formatted(.dateTime.weekday(.wide))), \(Fmt.tokens(sums[i])) tokens")
                }
            }
        }
    }

    private var now: some View {
        let live = store.sessions.filter { !$0.record.background }, n = { (s: LiveStatus) in live.filter { $0.status == s }.count }
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top) { stat("\(n(.working))", "working"); stat("\(n(.idle))", "ready for you"); stat("\(max(n(.needsYou), store.requests.count))", "need an answer") }
            HStack { Text("At the keyboard").foregroundStyle(Color.secondaryInk); Spacer(); Text("\(Fmt.span(store.day.worked)), \(store.day.gaps.count) breaks") }.monospacedDigit()
            if let m = store.meetings.next(store.now) { HStack { Text(m.title).foregroundStyle(Color.secondaryInk).lineLimit(1); Spacer(); Text(m.start <= store.now ? "On now" : Fmt.time(m.start)) } }
        }
    }

    private var footer: some View {
        let t = store.states.values.compactMap { $0.snapshot?.fetchedAt }.max()
        return Text(t.map { "Updated " + Fmt.ago($0, now: store.now) } ?? "No readings yet").font(.system(size: 11)).foregroundStyle(Color.secondaryInk)
    }
}

/// Drag to move, click to open UsagePal.
final class WidgetPanel: NSPanel {
    var onClick: (() -> Void)?
    var onMoved: (() -> Void)?
    private var down: (mouse: NSPoint, origin: NSPoint)?
    private var dragged = false
    override var canBecomeKey: Bool { false }
    // Dragging is done here and not by the window server, which would swallow the click.
    override func sendEvent(_ e: NSEvent) {
        switch e.type {
        case .leftMouseDown: down = (NSEvent.mouseLocation, frame.origin); dragged = false
        case .leftMouseDragged:
            guard let d = down else { return }
            let m = NSEvent.mouseLocation, x = m.x - d.mouse.x, y = m.y - d.mouse.y
            if dragged || hypot(x, y) > 3 { dragged = true; setFrameOrigin(NSPoint(x: d.origin.x + x, y: d.origin.y + y)) }
        case .leftMouseUp: if down != nil { if dragged { onMoved?() } else { onClick?() } }; down = nil
        default: super.sendEvent(e)
        }
    }
}

struct WidgetPane: View {
    @Bindable var store: Store
    var body: some View {
        Page {
            Section {
                Toggle(isOn: $store.widgetOn) {
                    Text("Show a widget on the desktop")
                    Text("Drag it anywhere. Click it to open UsagePal.").foregroundStyle(Color.secondaryInk)
                }
                Choice("Shows", $store.widgetSize, [("full", "Everything"), ("limits", "Limits only")])
                Toggle("Solid background", isOn: $store.widgetSolid)
            } footer: {
                Text("It uses your theme and updates while UsagePal runs: limits every 5 minutes, sessions and tokens within seconds. It sits behind your windows.").modifier(Footnote())
            }
        }
    }
}
