import SwiftUI
import UsagePalCore

/// Floating cards, top corner of the screen with the pointer. They never take the keyboard.
struct CardStack: View {
    var store: Store
    var open: (Route) -> Void
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        let asks = store.cardRequests
        VStack(spacing: 10) {
            // One prompt at a time, so a new one never slides under the pointer.
            if let r = asks.first {
                shell {
                    RequestView(store: store, request: r).id(r.id)
                    if asks.count > 1 { Text("\(asks.count - 1) more waiting").font(.system(size: 12)).foregroundStyle(Color.secondaryInk) }
                }
            }
            ForEach(store.notices) { n in
                shell {
                    HStack(alignment: .top, spacing: 10) {
                        Button { open(n.route); store.dismiss(n.id) } label: {
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: n.kind.symbol).foregroundStyle(n.kind == .limitReached ? Color.critical : n.kind == .runningLow ? .warning : .action)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(n.title).fontWeight(.semibold).lineLimit(2)
                                    Text(n.body).foregroundStyle(Color.secondaryInk).fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: 0)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        Button { store.dismiss(n.id) } label: { Image(systemName: "xmark").frame(width: 28, height: 28).contentShape(Rectangle()) }
                            .buttonStyle(.plain).foregroundStyle(Color.secondaryInk).accessibilityLabel("Dismiss").help("Dismiss")
                    }
                    if !n.actions.isEmpty { HStack { ForEach(n.actions) { a in Button(a.title) { store.dismiss(n.id); a.run(store) } } }.padding(.leading, 28) }
                }
            }
        }
        .padding(12).frame(width: 384)
        .fixedSize(horizontal: false, vertical: true)
        .animation(still ? nil : .easeOut(duration: 0.18), value: store.notices.map(\.id))
    }

    private func shell<C: View>(@ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8, content: c)
            .font(.system(size: 13)).foregroundStyle(Color.ink).tint(.action)
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.canvas, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.ink.opacity(0.15)))
            .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
    }
}
