import AppKit
import SwiftUI
import UsagePalCore

/// Going on after a limit: wait for the reset, or hand the work to the other tool.
extension Store {
    enum LimitStop { case waiting(LimitWindow), ready, checking }

    func account(of s: SessionRecord) -> Account? { accounts.first { $0.provider == s.provider && $0.directory == s.home } }

    func limitStop(_ s: SessionRecord) -> LimitStop? {
        guard let note = s.limitNote else { return nil }
        if demo { return states[Account.standard(s.provider).id]?.snapshot?.limits.first.map { .waiting($0) } }
        guard let a = account(of: s), let st = states[a.id], st.error == nil, let u = st.snapshot, u.isFresh(since: s.lastAt, now: now) else { return .checking }
        return u.blocker(note: note, stoppedAt: s.lastAt, now: now).map { .waiting($0) } ?? .ready
    }

    /// Stopped sessions worth showing: from the last day, or waiting for their reset.
    var stoppedSessions: [SessionRecord] {
        sessions.map(\.record).filter { $0.limitNote != nil && !$0.background && (autoContinue.contains($0.id) || now.timeIntervalSince($0.lastAt) < 86400) }
    }

    /// Continues each session you switched on, once, as soon as its limit has really reset.
    func checkAutoContinue() async {
        guard !demo, !autoContinue.isEmpty else { return }
        var waiting = false
        for id in autoContinue {
            guard let s = await sessionIfKnown(id) else { continue }
            guard let state = limitStop(s) else { autoContinue.remove(id); continue } // you already went on yourself
            guard case .ready = state else {
                if case .waiting(let l) = state, let r = l.resetsAt, r > now { continue }
                waiting = true
                continue
            }
            // Removing it first means it can never start twice.
            if autoContinue.remove(id) != nil { continueNow(s, inBackground: true) }
        }
        if waiting, Date().timeIntervalSince(lastResetCheck) > 60 { lastResetCheck = .now; await refreshLimits() }
    }

    func continueNow(_ s: SessionRecord, inBackground: Bool = false) {
        Task {
            let open = await Task.detached { LiveSessions.isInUse(s) }.value
            await runInTerminal(LiveSessions.continueCommand(s, copy: open), s.provider, activate: !inBackground)
            if inBackground {
                post(.continued, "Continuing “\(s.displayTitle)”", open ? "The limit reset. It runs in a copy, because the original is still open." : "The limit reset, so it is going on in your terminal.", .session(s.id))
            }
        }
    }

    /// Where a session can move to: the first watched account of the other tool.
    func handoffTarget(_ s: SessionRecord) -> Account? { accounts.first { $0.provider != s.provider && !paused.contains($0.id) } }

    func handOff(_ s: SessionRecord, text: String, to a: Account) {
        let f = AppFiles.directory + "/handoff-\(UUID().uuidString).txt"
        guard FileManager.default.createFile(atPath: f, contents: Data(text.utf8), attributes: [.posixPermissions: 0o600]) else { problem = "Couldn't prepare the hand-off."; return }
        Task { await runInTerminal(LiveSessions.handoffCommand(to: a, cwd: s.cwd, file: f), a.provider) }
    }

    /// Opens a small script in the default terminal: works everywhere and needs no Automation permission. The script deletes itself.
    func runInTerminal(_ command: String, _ p: Provider, activate: Bool = true) async {
        let f = AppFiles.directory + "/run-\(UUID().uuidString).command"
        let script = await Task.detached { Shell.script(command, tool: p == .claude ? "claude" : "codex") }.value
        guard FileManager.default.createFile(atPath: f, contents: Data(script.utf8), attributes: [.posixPermissions: 0o700]) else { problem = "Couldn't open a terminal."; return }
        let c = NSWorkspace.OpenConfiguration()
        c.activates = activate
        let u = URL(fileURLWithPath: f)
        guard let app = NSWorkspace.shared.urlForApplication(toOpen: u) else { problem = "No app on this Mac opens terminal commands."; return }
        do { _ = try await NSWorkspace.shared.open([u], withApplicationAt: app, configuration: c) } catch { problem = "Couldn't open a terminal: \(error.localizedDescription)" }
    }
}

struct LimitStopCard: View {
    @Bindable var store: Store
    var session: SessionRecord
    var showTitle = false
    var handOff: () -> Void

    var body: some View {
        if let state = store.limitStop(session) {
            Card {
                if showTitle {
                    Button { store.route = .session(session.id) } label: { Text(session.displayTitle).fontWeight(.semibold).lineLimit(1).contentShape(Rectangle()) }.buttonStyle(.plain)
                } else { Text("Stopped by a limit").fontWeight(.semibold) }
                switch state {
                case .waiting(let l):
                    Text(l.resetsAt.map { "\(l.name) limit reached. Resets \(Fmt.time($0))." } ?? "\(l.name) limit reached.").foregroundStyle(Color.secondaryInk)
                    HStack {
                        Text("Continue when it resets")
                        Spacer()
                        Toggle("Continue when it resets", isOn: Binding(get: { store.autoContinue.contains(session.id) }, set: { if $0 { store.autoContinue.insert(session.id) } else { store.autoContinue.remove(session.id) } }))
                            .toggleStyle(.switch).controlSize(.small).labelsHidden()
                    }
                    if store.autoContinue.contains(session.id) {
                        Text("UsagePal opens a terminal and asks it to go on, once. Your Mac must be awake. It still asks before running anything it normally asks about.")
                            .font(.system(size: 12)).foregroundStyle(Color.secondaryInk).fixedSize(horizontal: false, vertical: true)
                    }
                case .ready:
                    Text("The limit has reset.").foregroundStyle(Color.secondaryInk)
                    Button("Continue now") { store.continueNow(session) }
                case .checking: Text("Checking whether the limit has reset…").foregroundStyle(Color.secondaryInk)
                }
                if case .ready = state {} else if let a = store.handoffTarget(session) { Button("Continue in \(a.provider.name)…", action: handOff) }
            }
        }
    }
}

struct HandoffCard: View {
    var store: Store
    var session: SessionRecord
    var target: Account
    var close: () -> Void
    @State private var text = ""

    var body: some View {
        Card {
            Text("Continue in \(target.provider.name)").font(.system(size: 15, weight: .semibold))
            Text("Opening it sends this text to \(target.provider == .claude ? "Anthropic" : "OpenAI"). Edit it, or remove anything you don't want to share.")
                .foregroundStyle(Color.secondaryInk).fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $text).font(.system(size: 12)).scrollContentBackground(.hidden).frame(height: 190).padding(6)
                .background(Color.ink.opacity(0.07), in: RoundedRectangle(cornerRadius: 6)).accessibilityLabel("Hand-off text")
            HStack {
                Button("Open in \(target.provider.name)") { store.handOff(session, text: text, to: target); close() }
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("Cancel", action: close)
            }
        }
        .task { let s = session; text = store.demo ? "Continue work that was started in \(s.provider.name).\n\nTask: \(s.displayTitle)\n\nFiles it edited:\n- src/checkout.test.ts" : await Task.detached { Handoff.text(s) }.value }
    }
}

/// Which sessions, projects or models used a limit. An estimate, and labelled as one.
struct UsedByView: View {
    var store: Store
    var account: Account
    @State private var limitID = ""
    @State private var by = LogIndex.ShareBy.session
    @State private var rows: [(key: String, title: String?, share: Double)]?

    var body: some View {
        let limits = (store.states[account.id]?.snapshot?.limits ?? []).filter { $0.startedAt != nil && $0.usedPercent > 0 }
        if let limit = limits.first(where: { $0.id == limitID }) ?? limits.first {
            VStack(alignment: .leading, spacing: 8) {
                SectionTitle("What used this limit")
                if limits.count > 1 {
                    Picker("Limit", selection: Binding(get: { limit.id }, set: { limitID = $0 })) { ForEach(limits) { Text($0.name).tag($0.id) } }.pickerStyle(.segmented).labelsHidden()
                }
                Picker("Group by", selection: $by) { Text("Sessions").tag(LogIndex.ShareBy.session); Text("Projects").tag(LogIndex.ShareBy.project); Text("Models").tag(LogIndex.ShareBy.model) }
                    .pickerStyle(.segmented).labelsHidden()
                Card {
                    if let rows {
                        if rows.isEmpty { Text("No work in this Mac's logs since the limit started.").foregroundStyle(Color.secondaryInk) }
                        ForEach(rows.prefix(6), id: \.key) { r in row(r, limit) }
                        let rest = rows.dropFirst(6).reduce(0) { $0 + $1.share }
                        if rest > 0 { row(("", "\(rows.count - 6) more", rest), limit) }
                    } else { Text("Adding it up…").foregroundStyle(Color.secondaryInk) }
                }
                Text("An estimate from the logs on this Mac, weighed by API price. Chats and other computers also count towards your limit, but can't be seen here.")
                    .font(.system(size: 12)).foregroundStyle(Color.secondaryInk).fixedSize(horizontal: false, vertical: true)
            }
            .task(id: "\(limit.id) \(by) \(store.historyVersion) \(limit.startedAt!.timeIntervalSince1970)") { rows = await store.shares(account, limit, by) }
        }
    }

    @ViewBuilder private func row(_ r: (key: String, title: String?, share: Double), _ limit: LimitWindow) -> some View {
        let part = r.share * limit.usedPercent
        let name = switch by {
        case .session: r.title ?? "Deleted session"
        case .project: r.key.isEmpty ? (r.title ?? "Unknown folder") : (r.key as NSString).lastPathComponent
        case .model: r.key.isEmpty ? (r.title ?? "Unknown") : Pricing.displayName(r.key)
        }
        let line = VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(name).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 12)
                Text(part < 1 ? "under 1%" : "about \(Int(part.rounded()))%").foregroundStyle(Color.secondaryInk).monospacedDigit()
            }
            GeometryReader { g in Capsule().fill(Color.ink.opacity(0.1)).overlay(alignment: .leading) { Capsule().fill(account.provider.color).frame(width: max(g.size.width * r.share, 4)) } }
                .frame(height: 5).accessibilityHidden(true)
        }
        .contentShape(Rectangle()).accessibilityElement(children: .combine)
        if by == .session, !r.key.isEmpty, r.title != nil {
            Button { store.route = .session(r.key) } label: { line }.buttonStyle(.plain)
        } else { line.help(by == .project ? r.key : "") }
    }
}
