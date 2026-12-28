import Charts
import SwiftUI
import UsagePalCore

struct PanelView: View {
    @Bindable var store: Store
    var openSettings: () -> Void
    @State private var contentHeight: CGFloat = 320

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                content.padding(16).frame(maxWidth: .infinity, alignment: .leading)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .frame(height: min(max(contentHeight, 200), 580))
            .scrollBounceBehavior(.basedOnSize)
            Divider()
            footer
        }
        .frame(width: 400)
        .font(.system(size: 13))
        .foregroundStyle(Color.ink)
        .tint(.action)
        .background(Color.canvas)
        .background { shortcuts }
    }

    private var isDetail: Bool { switch store.route { case .account, .session: true; default: false } }
    private func goBack() { if case .session = store.route { store.route = .sessions } else { store.route = .now } }

    private var header: some View {
        HStack(spacing: 4) {
            if isDetail {
                Button { goBack() } label: { Label("Back", systemImage: "chevron.backward").frame(minHeight: 28) }.buttonStyle(.plain).foregroundStyle(Color.action)
                Spacer()
            } else {
                tab("Now", .now, badge: store.requests.count)
                tab("Sessions", .sessions)
                tab("History", .history)
                Spacer()
            }
            Menu {
                Button("Refresh now", systemImage: "arrow.clockwise") { Task { await store.refreshLimits(force: true) } }.keyboardShortcut("r")
                Button("Settings…", systemImage: "gearshape", action: openSettings).keyboardShortcut(",")
                Divider()
                Button("Quit UsagePal") { NSApp.terminate(nil) }.keyboardShortcut("q")
            } label: { Text("More") }
                .menuStyle(.borderlessButton).fixedSize().frame(minHeight: 28)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    private func tab(_ t: LocalizedStringKey, _ r: Route, badge: Int = 0) -> some View {
        let on = store.route == r
        return Button { store.route = r } label: {
            HStack(spacing: 5) {
                Text(t).fontWeight(on ? .semibold : .regular)
                if badge > 0 { Text("\(badge)").font(.system(size: 11, weight: .bold)).padding(.horizontal, 6).padding(.vertical, 1).background(Color.warning, in: Capsule()).foregroundStyle(Color.canvas) }
            }
            .padding(.horizontal, 10).frame(minHeight: 28)
            .background(on ? Color.ink.opacity(0.1) : .clear, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityLabel(badge > 0 ? Text("\(Text(t)), \(badge) waiting") : Text(t))
    }

    @ViewBuilder private var content: some View {
        switch store.route {
        case .now: NowView(store: store, openSettings: openSettings)
        case .sessions: SessionsView(store: store)
        case .history: HistoryView(store: store)
        case .account(let id):
            if let a = store.accounts.first(where: { $0.id == id }) { AccountView(store: store, account: a).id(id) } else { Text("This account was removed.") }
        case .session(let id): SessionView(store: store, id: id).id(id)
        }
    }

    private var footer: some View {
        HStack {
            if let u = store.undo {
                Text("Moved “\(u.record.displayTitle)” to the Trash").lineLimit(1)
                Spacer()
                Button("Undo") { store.undoTrash() }.keyboardShortcut("z")
            } else if store.refreshing {
                Text("Checking limits…").foregroundStyle(Color.secondaryInk)
                Spacer()
            } else {
                let last = store.states.values.compactMap { $0.snapshot?.fetchedAt }.max()
                Text(last.map { "Limits checked \(Fmt.ago($0, now: store.now))" } ?? "No readings yet").foregroundStyle(Color.secondaryInk)
                Spacer()
                Button("Refresh") { Task { await store.refreshLimits(force: true) } }.buttonStyle(.plain).foregroundStyle(Color.action).frame(minHeight: 28)
            }
        }
        .font(.system(size: 12)).padding(.horizontal, 16).frame(minHeight: 40)
    }

    private var shortcuts: some View {
        Group {
            Button("") { store.route = .now }.keyboardShortcut("1")
            Button("") { store.route = .sessions }.keyboardShortcut("2")
            Button("") { store.route = .history }.keyboardShortcut("3")
            Button("") { store.route = .sessions }.keyboardShortcut("f")
            Button("", action: openSettings).keyboardShortcut(",")
            Button("") { Task { await store.refreshLimits(force: true) } }.keyboardShortcut("r")
            Button("") { NSApp.terminate(nil) }.keyboardShortcut("q")
        }
        .opacity(0).accessibilityHidden(true)
    }
}

struct SectionTitle: View {
    var text: LocalizedStringKey
    var trailing: String?
    init(_ t: LocalizedStringKey, trailing: String? = nil) { text = t; self.trailing = trailing }
    var body: some View {
        HStack {
            Text(text).font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.secondaryInk).accessibilityAddTraits(.isHeader)
            Spacer()
            if let trailing { Text(trailing).font(.system(size: 12)).foregroundStyle(Color.secondaryInk) }
        }
    }
}

struct Card<C: View>: View {
    @ViewBuilder var content: C
    var body: some View {
        VStack(alignment: .leading, spacing: 8) { content }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.surface, in: RoundedRectangle(cornerRadius: 10))
    }
}

// MARK: Now

struct NowView: View {
    @Bindable var store: Store
    var openSettings: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let p = store.problem {
                Card {
                    Label(p, systemImage: "exclamationmark.triangle").fixedSize(horizontal: false, vertical: true)
                    Button("Dismiss") { store.problem = nil }
                }
            }
            if !store.requests.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    SectionTitle("Needs you", trailing: store.requests.count > 1 ? "\(store.requests.count - 1) more waiting" : nil)
                    // One at a time: the next one arrives as a new, unarmed view, never under a click meant for this one.
                    ForEach(store.requests.prefix(1)) { r in Card { RequestView(store: store, request: r).id(r.id) } }
                }
            }
            if store.accounts.isEmpty {
                Card {
                    Text("Claude Code and Codex weren't found").font(.system(size: 15, weight: .semibold))
                    Text("Install either one and sign in, then add it in Settings.").foregroundStyle(Color.secondaryInk)
                    Button("Open Settings", action: openSettings)
                }
            }
            ForEach(store.accounts) { a in
                Button { store.route = .account(a.id) } label: { AccountCard(store: store, account: a) }.buttonStyle(.plain)
            }
            let stopped = store.stoppedSessions
            if !stopped.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    SectionTitle("Stopped by a limit", trailing: stopped.count > 3 ? "\(stopped.count)" : nil)
                    ForEach(stopped.prefix(3)) { s in LimitStopCard(store: store, session: s, showTitle: true) { store.handoffFor = s.id; store.route = .session(s.id) } }
                }
            }
            if !store.answerPrompts, !store.approvalOfferHidden, !store.accounts.isEmpty {
                Card {
                    Text("Answer permission prompts from here").fontWeight(.semibold)
                    Text("Adds one hook to your Claude Code and Codex settings. Your terminal keeps asking too, and the first answer wins.")
                        .foregroundStyle(Color.secondaryInk).fixedSize(horizontal: false, vertical: true)
                    HStack { Button("Review in Settings", action: openSettings); Button("Not now") { store.approvalOfferHidden = true } }
                }
            }
            let live = store.sessions.filter { $0.status == .working || $0.status == .idle || $0.status == .needsYou }
            if !live.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    SectionTitle("Open sessions", trailing: live.count > 6 ? "\(live.count)" : nil).padding(.bottom, 4)
                    ForEach(live.prefix(6)) { SessionRow(store: store, session: $0) }
                }
            }
            DaySection(store: store)
            if !store.today.isEmpty {
                let cost = store.today.reduce(Double?(0)) { t, d in t.flatMap { x in d.cost.map { x + $0 } } }
                HStack {
                    Text("Today").foregroundStyle(Color.secondaryInk)
                    Spacer()
                    Text("\(Fmt.tokens(store.today.reduce(0) { $0 + $1.tokens })) tokens, \(Fmt.cost(cost)) at API prices").monospacedDigit()
                }
            }
        }
    }
}

struct AccountCard: View {
    var store: Store
    var account: Account
    var body: some View {
        let st = store.states[account.id], limits = st?.snapshot?.limits ?? [], main = st?.snapshot?.tightest(now: store.now)
        Card {
            HStack(alignment: .firstTextBaseline) {
                Text(store.name(account)).font(.system(size: 15, weight: .semibold))
                if let p = st?.snapshot?.plan { Text(p).foregroundStyle(Color.secondaryInk) }
                Spacer()
                if store.paused.contains(account.id) { Label("Paused", systemImage: "pause.circle").foregroundStyle(Color.secondaryInk) }
            }
            if let main {
                LimitView(store: store, account: account, limit: main, large: true)
                ForEach(limits.filter { $0.id != main.id }) { LimitView(store: store, account: account, limit: $0, large: false) }
            } else if st?.error == nil {
                Text("Reading limits…").foregroundStyle(Color.secondaryInk)
            }
            if let e = st?.error { ErrorLine(text: e.message(for: account.provider)) }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens details")
    }
}

struct ErrorLine: View {
    var text: String
    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle").font(.system(size: 12)).foregroundStyle(Color.warning).fixedSize(horizontal: false, vertical: true)
    }
}

struct LimitView: View {
    var store: Store
    var account: Account
    var limit: LimitWindow
    var large: Bool

    var body: some View {
        let pace = Pace(limit, now: store.now), read = store.states[account.id]?.snapshot?.fetchedAt ?? .distantPast
        let stale = store.now.timeIntervalSince(read) > 900, reset = pace.status == .waitingForReset
        let shown = "\(limit.percent(left: store.showLeft))%", word = store.showLeft ? "left" : "used"
        VStack(alignment: .leading, spacing: large ? 4 : 1) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(limit.name).foregroundStyle(large ? Color.ink : Color.secondaryInk)
                Spacer()
                if reset { Text("Window reset").foregroundStyle(Color.secondaryInk) } else {
                    Text(shown).font(.system(size: large ? 28 : 13, weight: .semibold)).monospacedDigit()
                    Text(word).foregroundStyle(Color.secondaryInk)
                }
            }
            LoadLine(used: reset ? 0 : limit.usedPercent, pace: pace, color: pace.status == .critical || pace.status == .reached ? .critical : account.provider.color,
                     stale: stale || reset, height: large ? 10 : 6)
            HStack(alignment: .firstTextBaseline) {
                Text(statusText(pace, stale: stale, reset: reset)).foregroundStyle(stale || reset ? Color.secondaryInk : pace.status.color)
                Spacer()
                if stale { Text("As of \(Fmt.time(read))").foregroundStyle(Color.secondaryInk) }
                else if let r = limit.resetsAt, !reset { Text("Resets \(Fmt.time(r))").foregroundStyle(Color.secondaryInk) }
            }
            .font(.system(size: 12)).monospacedDigit()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(store.name(account)), \(limit.name), \(reset ? "window reset" : "\(shown) \(word)"), \(statusText(pace, stale: stale, reset: reset)), as of \(Fmt.ago(read, now: store.now))"))
    }

    private func statusText(_ p: Pace, stale: Bool, reset: Bool) -> String {
        if reset { return "Waiting for new numbers" }
        if stale { return p.status == .reached ? "Limit reached" : "Too old to forecast" }
        if let out = p.runsOutAt, p.status != .onPace, let r = limit.resetsAt { return "Runs out about \(Fmt.time(out)), \(Fmt.span(r.timeIntervalSince(out))) early" }
        if p.status == .reached { return limit.resetsAt.map { "Limit reached, back in \(Fmt.span($0.timeIntervalSince(store.now)))" } ?? "Limit reached" }
        if p.status == .onPace, let c = p.clockPercent, c < 5, limit.usedPercent < 50 { return "Just started" }
        return p.status.label
    }
}

// MARK: Prompts

struct RequestView: View {
    var store: Store
    var request: PermissionRequest
    @State private var armed = false
    @State private var readToEnd = false
    @State private var detailHeight: CGFloat = 32
    @State private var picked: [String: Set<String>] = [:]
    @State private var typed: [String: String] = [:]

    var body: some View {
        let qs = request.questions
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(qs.isEmpty ? "Allow \(request.provider.name) to use \(request.tool)?" : "\(request.provider.name) has a question").font(.system(size: 14, weight: .semibold))
                Spacer()
                Text(request.project).foregroundStyle(Color.secondaryInk).lineLimit(1).help(request.cwd ?? "")
            }
            if qs.isEmpty {
                ScrollView {
                    Text(request.detail).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(8).environment(\.layoutDirection, .leftToRight)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { detailHeight = $0 }
                }
                .frame(height: min(detailHeight, 160))
                .onScrollGeometryChange(for: Bool.self) { $0.contentSize.height > 0 && $0.visibleRect.maxY >= $0.contentSize.height - 4 } action: { _, end in if end { readToEnd = true } }
                .background(Color.ink.opacity(0.07), in: RoundedRectangle(cornerRadius: 6))
                HStack {
                    Button("Deny") { store.answer(request, .deny) }.keyboardShortcut("d", modifiers: [.command, .shift])
                    Button("Allow once") { store.answer(request, .allowOnce) }.keyboardShortcut("a", modifiers: [.command, .shift]).disabled(!readToEnd)
                    Spacer()
                    openButton
                }
                .disabled(!armed)
                if !readToEnd, detailHeight > 160 { Text("Scroll to the end to allow this.").font(.system(size: 12)).foregroundStyle(Color.warning) }
            } else {
                ForEach(qs, id: \.text) { question($0) }
                HStack {
                    Button("Send answer") { store.answer(request, .answers(answers(qs))) }.disabled(!armed || answers(qs).count < qs.count)
                    Spacer()
                    Button("Answer in terminal") { store.answer(request, .pass) }.disabled(!armed)
                    openButton
                }
            }
        }
        // A click already on its way when the card appears must not answer it.
        .task { armed = false; try? await Task.sleep(for: .milliseconds(600)); armed = true }
    }

    @ViewBuilder private var openButton: some View {
        if store.canShowApp(request.session) { Button("Show terminal") { store.showApp(request.session) } }
    }

    private func question(_ q: AgentQuestion) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(q.text).fixedSize(horizontal: false, vertical: true)
            ForEach(q.options, id: \.label) { o in
                let on = picked[q.text]?.contains(o.label) == true
                Button {
                    typed[q.text] = nil
                    if q.multiple { picked[q.text, default: []].formSymmetricDifference([o.label]) } else { picked[q.text] = [o.label] }
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: q.multiple ? (on ? "checkmark.square.fill" : "square") : (on ? "largecircle.fill.circle" : "circle")).foregroundStyle(Color.action)
                        VStack(alignment: .leading) {
                            Text(o.label)
                            if !o.detail.isEmpty { Text(o.detail).font(.system(size: 12)).foregroundStyle(Color.secondaryInk).fixedSize(horizontal: false, vertical: true) }
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: 28).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
            }
            TextField("Or type your own answer", text: Binding(get: { typed[q.text] ?? "" }, set: { typed[q.text] = $0; if !$0.isEmpty { picked[q.text] = nil } })).textFieldStyle(.roundedBorder)
        }
    }

    private func answers(_ qs: [AgentQuestion]) -> [String: String] {
        var out: [String: String] = [:]
        for q in qs {
            let t = (typed[q.text] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let p = q.options.map(\.label).filter { picked[q.text]?.contains($0) == true }
            if !t.isEmpty { out[q.text] = t } else if !p.isEmpty { out[q.text] = p.joined(separator: ", ") }
        }
        return out
    }
}

// MARK: Sessions

struct SessionRow: View {
    var store: Store
    var session: LiveSession
    var body: some View {
        Button { store.route = .session(session.id) } label: {
            HStack(spacing: 10) {
                Image(systemName: session.status.symbol).font(.system(size: 10)).foregroundStyle(session.status.color).frame(width: 14)
                VStack(alignment: .leading, spacing: 1) {
                    Text(session.record.displayTitle).lineLimit(1)
                    Text([session.record.provider.name, session.record.project, session.record.branch].compactMap { $0 }.joined(separator: ", "))
                        .font(.system(size: 12)).foregroundStyle(Color.secondaryInk).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 1) {
                    Text(session.status.label).foregroundStyle(session.status.color)
                    Text(session.status == .ended ? Fmt.ago(session.since, now: store.now) : Fmt.span(store.now.timeIntervalSince(session.since))).foregroundStyle(Color.secondaryInk).monospacedDigit()
                }
                .font(.system(size: 12))
            }
            .frame(minHeight: 42).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .contextMenu {
            Button("Resume in terminal") { store.resume(session.record) }
            Button("Copy resume command") { store.copyResume(session.record) }
            Button(session.record.archived ? "Unarchive" : "Archive") { store.archive(session.record) }
            if session.status == .ended { Button("Move to Trash", role: .destructive) { store.trash(session.record) } }
        }
    }
}

struct SessionsView: View {
    @Bindable var store: Store
    @State private var query = ""
    @State private var results: [SessionRecord] = []
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            TextField("Search every session", text: $query).textFieldStyle(.roundedBorder).focused($focused)
            if !query.isEmpty {
                VStack(spacing: 2) {
                    ForEach(results) { r in SessionRow(store: store, session: store.sessions.first { $0.id == r.id } ?? LiveSession(record: r, status: .ended, since: r.lastAt)) }
                }
                if results.isEmpty { Text("No session matches “\(query)”.").foregroundStyle(Color.secondaryInk) }
            } else if store.sessions.isEmpty {
                Text(store.firstIndexDone ? "No sessions yet. Start Claude Code or Codex in a terminal." : "Reading your session history…").foregroundStyle(Color.secondaryInk)
            } else {
                ForEach([LiveStatus.needsYou, .working, .idle, .ended], id: \.self) { st in
                    let g = store.sessions.filter { $0.status == st }
                    if !g.isEmpty {
                        VStack(alignment: .leading, spacing: 2) {
                            SectionTitle(LocalizedStringKey(st.label), trailing: "\(g.count)")
                            ForEach(g.prefix(st == .ended ? 30 : 100)) { SessionRow(store: store, session: $0) }
                        }
                    }
                }
            }
        }
        .task(id: query) {
            guard !query.isEmpty else { return }
            try? await Task.sleep(for: .milliseconds(150))
            if !Task.isCancelled { results = await store.search(query) }
        }
    }
}

struct SessionView: View {
    var store: Store
    var id: String
    @State private var usage: SessionUsage?
    @State private var found: SessionRecord?
    @State private var copied = false

    var body: some View {
        let live = store.sessions.first { $0.id == id }
        VStack(alignment: .leading, spacing: 16) {
            if let s = live?.record ?? found {
                VStack(alignment: .leading, spacing: 4) {
                    Text(s.displayTitle).font(.system(size: 17, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                    let st = live?.status ?? .ended
                    Label("\(st.label), last active \(Fmt.ago(s.lastAt, now: store.now))", systemImage: st.symbol).foregroundStyle(st.color)
                }
                ForEach(store.requests.filter { $0.session == id }.prefix(1)) { r in Card { RequestView(store: store, request: r).id(r.id) } }
                if store.handoffFor == id, let t = store.handoffTarget(s) { HandoffCard(store: store, session: s, target: t) { store.handoffFor = nil } }
                else { LimitStopCard(store: store, session: s) { store.handoffFor = id } }
                HStack {
                    if live?.pid != nil { Button("Show terminal") { store.showApp(id) } } else { Button("Resume") { store.resume(s) }.help("Opens this session in your terminal") }
                    Button(copied ? "Copied" : "Copy command") { store.copyResume(s); copied = true }
                    Spacer()
                    Menu("More actions") {
                        if let t = store.handoffTarget(s) { Button("Continue in \(t.provider.name)…") { store.handoffFor = id } }
                        Button("Show transcript in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: s.path)]) }
                        Button(s.archived ? "Unarchive" : "Archive") { store.archive(s) }.keyboardShortcut("e")
                        if live?.status ?? .ended == .ended { Button("Move to Trash", role: .destructive) { store.trash(s) }.keyboardShortcut(.delete) }
                    }.fixedSize()
                }
                if let u = usage {
                    Card {
                        Fact("Tokens", Fmt.tokens(u.tokens.total))
                        Fact("Cost at API prices", Fmt.cost(u.cost))
                        Fact("Replies", "\(u.requests)")
                        Fact("Prompts", "\(s.prompts)")
                        Fact("Tool calls", "\(s.tools)")
                        if u.tokens.prompt > 0 { Fact("Read from cache", Fmt.percent(Double(u.tokens.cacheRead) / Double(u.tokens.prompt) * 100)) }
                    }
                    if !u.models.isEmpty { ModelList(models: u.models) }
                }
                Card {
                    Fact("Tool", s.provider.name)
                    Fact("Folder", s.cwd ?? "Unknown")
                    if let b = s.branch { Fact("Branch", b) }
                    Fact("Started", Fmt.time(s.startedAt))
                }
                if let p = s.lastPrompt {
                    VStack(alignment: .leading, spacing: 6) {
                        SectionTitle("Last prompt")
                        Text(p).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else { Text("This session is no longer on this Mac.").foregroundStyle(Color.secondaryInk) }
        }
        .task(id: live?.record.lastAt) {
            usage = await store.usage(id)
            if live == nil { found = await store.session(id) }
        }
    }
}

struct Fact: View {
    var name: LocalizedStringKey, value: String
    init(_ n: LocalizedStringKey, _ v: String) { name = n; value = v }
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(name).foregroundStyle(Color.secondaryInk)
            Spacer(minLength: 16)
            Text(value).monospacedDigit().lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(value)
        }
        .accessibilityElement(children: .combine)
    }
}

struct ModelList: View {
    var models: [String: Int]
    var body: some View {
        let total = max(models.values.reduce(0, +), 1)
        VStack(alignment: .leading, spacing: 6) {
            SectionTitle("Models")
            Card {
                ForEach(models.sorted { $0.value > $1.value }, id: \.key) { m, n in
                    HStack {
                        Text(Pricing.displayName(m))
                        Spacer()
                        Text(Fmt.tokens(n)).foregroundStyle(Color.secondaryInk)
                        Text((Double(n) / Double(total)).formatted(.percent.precision(.fractionLength(0)))).frame(width: 44, alignment: .trailing)
                    }
                    .monospacedDigit()
                }
            }
        }
    }
}

// MARK: Account and history

struct AccountView: View {
    @Bindable var store: Store
    var account: Account
    var body: some View {
        let st = store.states[account.id], today = store.today.filter { $0.provider == account.provider }
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                Text(store.name(account)).font(.system(size: 17, weight: .semibold))
                if let p = st?.snapshot?.plan { Text(p).foregroundStyle(Color.secondaryInk) }
                Spacer()
                let paused = store.paused.contains(account.id)
                Button(paused ? "Resume checking" : "Pause") {
                    if paused { store.paused.remove(account.id); Task { await store.refreshLimits() } } else { store.paused.insert(account.id) }
                }
            }
            if let e = st?.error { ErrorLine(text: e.message(for: account.provider)) }
            ForEach(st?.snapshot?.limits ?? []) { l in Card { LimitView(store: store, account: account, limit: l, large: true) } }
            Text("The ring marks how much of the window has passed. Hatching shows where use is heading by the reset.")
                .font(.system(size: 12)).foregroundStyle(Color.secondaryInk).fixedSize(horizontal: false, vertical: true)
            UsedByView(store: store, account: account)
            SectionTitle("Today, all \(account.provider.name) accounts")
            Card {
                Fact("Tokens", Fmt.tokens(today.reduce(0) { $0 + $1.tokens }))
                Fact("Replies", "\(today.reduce(0) { $0 + $1.requests })")
                Fact("Cost at API prices", Fmt.cost(today.reduce(Double?(0)) { t, d in t.flatMap { x in d.cost.map { x + $0 } } }))
            }
            if !today.isEmpty { ModelList(models: Dictionary(today.map { ($0.model, $0.tokens) }, uniquingKeysWith: +)) }
            Text("Cost is what this work would cost through the API. It isn't your bill.").font(.system(size: 12)).foregroundStyle(Color.secondaryInk)
        }
    }
}

struct HistoryView: View {
    @Bindable var store: Store
    @State private var range = 30
    @State private var byCost = false
    @State private var days: [DayUsage]?
    @State private var hovered: String?

    private struct Bar: Identifiable { var date: Date; var day: String; var provider: Provider; var value: Double; var id: String { day + provider.rawValue } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Picker("Range", selection: $range) { Text("7 days").tag(7); Text("30 days").tag(30); Text("90 days").tag(90) }.pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                Picker("Show", selection: $byCost) { Text("Tokens").tag(false); Text("Cost").tag(true) }.pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            if let days {
                if days.isEmpty { Text("No usage in this period.").foregroundStyle(Color.secondaryInk) } else {
                    chart(days)
                    let unknown = days.contains { $0.cost == nil }
                    Card {
                        Fact("Tokens", Fmt.tokens(days.reduce(0) { $0 + $1.tokens }))
                        Fact("Cost at API prices", Fmt.cost(days.reduce(0) { $0 + ($1.cost ?? 0) }) + (unknown ? " or more" : ""))
                        Fact("Active days", "\(Set(days.map(\.day)).count) of \(range)")
                        let per = Dictionary(grouping: days, by: \.day).mapValues { $0.reduce(0) { $0 + $1.tokens } }
                        if let top = per.max(by: { $0.value < $1.value }), let d = Self.date(top.key) { Fact("Busiest day", "\(d.formatted(.dateTime.day().month(.abbreviated))), \(Fmt.tokens(top.value))") }
                    }
                    ModelList(models: Dictionary(days.map { ($0.model, $0.tokens) }, uniquingKeysWith: +))
                    if unknown { Text("Some models have no published price, so their cost isn't included.").font(.system(size: 12)).foregroundStyle(Color.secondaryInk) }
                }
            } else { Text("Reading your history…").foregroundStyle(Color.secondaryInk) }
        }
        .task(id: "\(range)-\(store.historyVersion)") { days = await store.days(range) }
    }

    private static func date(_ s: String) -> Date? {
        let p = s.split(separator: "-").compactMap { Int($0) }
        return p.count == 3 ? Store.gregorian.date(from: DateComponents(year: p[0], month: p[1], day: p[2])) : nil
    }

    private func chart(_ days: [DayUsage]) -> some View {
        let bars = Dictionary(grouping: days) { $0.day + $0.provider.rawValue }.values.compactMap { g -> Bar? in
            guard let f = g.first, let d = Self.date(f.day) else { return nil }
            return Bar(date: d, day: f.day, provider: f.provider, value: byCost ? g.reduce(0) { $0 + ($1.cost ?? 0) } : Double(g.reduce(0) { $0 + $1.tokens }))
        }.sorted { ($0.date, $0.provider.rawValue) < ($1.date, $1.provider.rawValue) }
        let end = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: store.now))!
        let start = Calendar.current.date(byAdding: .day, value: -range, to: end)!
        func text(_ v: Double) -> String { byCost ? v.formatted(.currency(code: "USD").precision(.fractionLength(0))) : Fmt.tokens(Int(v)) }
        return VStack(alignment: .leading, spacing: 6) {
            let h = bars.filter { $0.day == hovered }
            Text(h.first.map { b in b.date.formatted(.dateTime.weekday().day().month()) + ": " + h.map { "\($0.provider.name) \(text($0.value))" }.joined(separator: ", ") } ?? "Point at a day for its numbers")
                .font(.system(size: 12)).foregroundStyle(Color.secondaryInk).monospacedDigit()
            Chart(bars) { b in
                BarMark(x: .value("Day", b.date, unit: .day), y: .value(byCost ? "Cost" : "Tokens", b.value))
                    .foregroundStyle(by: .value("Tool", b.provider.name))
                    .opacity(hovered == nil || hovered == b.day ? 1 : 0.5)
            }
            .chartForegroundStyleScale([Provider.claude.name: Color.claude, Provider.codex.name: Color.action])
            .chartXScale(domain: start...end)
            .chartYAxis { AxisMarks(values: .automatic(desiredCount: 3)) { v in AxisGridLine(); AxisValueLabel { if let d = v.as(Double.self) { Text(text(d)) } } } }
            .chartOverlay { p in
                GeometryReader { g in
                    Rectangle().fill(.clear).contentShape(Rectangle()).onContinuousHover { ph in
                        guard case .active(let pt) = ph, let f = p.plotFrame, let d: Date = p.value(atX: pt.x - g[f].minX) else { hovered = nil; return }
                        hovered = Store.dayKey(d)
                    }
                }
            }
            .frame(height: 150)
        }
    }
}
