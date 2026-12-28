import ServiceManagement
import SwiftUI
import UsagePalCore

private enum Pane: String, CaseIterable {
    case general, appearance, widget, accounts, prompts, notices, breaks, calendar, privacy
    var title: String { rawValue.capitalized }
    var symbol: String {
        switch self {
        case .general: "gearshape"; case .appearance: "paintpalette"; case .widget: "macwindow.on.rectangle"; case .breaks: "cup.and.saucer"; case .calendar: "calendar"; case .accounts: "person.2"
        case .prompts: "hand.raised"; case .notices: "bell"; case .privacy: "lock"
        }
    }
}

/// A settings page: each section is a card in the theme's colors. (The system's grouped form doesn't allow its cards to be recolored.)
struct Page<C: View>: View {
    @ViewBuilder var content: C
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Group(sections: content) { sections in
                    ForEach(sections) { s in
                        VStack(alignment: .leading, spacing: 8) {
                            if !s.header.isEmpty { s.header.font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.secondaryInk).padding(.leading, 4).accessibilityAddTraits(.isHeader) }
                            VStack(alignment: .leading, spacing: 0) {
                                ForEach(s.content) { row in
                                    if row.id != s.content.first?.id { Rectangle().fill(Color.ink.opacity(0.1)).frame(height: 1).padding(.leading, 14) }
                                    row.padding(.horizontal, 14).padding(.vertical, 10).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                }
                            }
                            .background(Color.surface, in: RoundedRectangle(cornerRadius: 12))
                            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.ink.opacity(0.1)))
                            if !s.footer.isEmpty { s.footer.padding(.horizontal, 4) }
                        }
                    }
                }
            }
            .padding(20)
        }
        .font(.system(size: 13)).toggleStyle(RowToggle()).labeledContentStyle(Row())
    }
}

struct RowToggle: ToggleStyle {
    func makeBody(configuration c: Configuration) -> some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 2) { c.label }.accessibilityHidden(true)
            Spacer(minLength: 0)
            Toggle(isOn: c.$isOn) { c.label }.toggleStyle(.switch).labelsHidden().controlSize(.small)
        }
    }
}

struct Row: LabeledContentStyle {
    func makeBody(configuration c: Configuration) -> some View { HStack(spacing: 16) { VStack(alignment: .leading, spacing: 2) { c.label }; Spacer(minLength: 0); c.content } }
}

/// A row with a pop-up menu, drawn in the theme's colors.
struct Choice<T: Hashable>: View {
    var title: String
    @Binding var value: T
    var options: [(T, String)]
    init(_ title: String, _ value: Binding<T>, _ options: [(T, String)]) { self.title = title; _value = value; self.options = options }
    var body: some View {
        let shown = options.first { $0.0 == value }?.1 ?? options[0].1
        LabeledContent(title) {
            Menu {
                Picker(title, selection: $value) { ForEach(options, id: \.0) { Text($0.1).tag($0.0) } }.pickerStyle(.inline).labelsHidden()
            } label: {
                HStack(spacing: 6) { Text(shown); Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(Color.action) }
                    .padding(.horizontal, 10).frame(height: 28).background(Color.ink.opacity(0.07), in: RoundedRectangle(cornerRadius: 7)).contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel(title).accessibilityValue(shown)
        }
    }
}

struct Footnote: ViewModifier {
    func body(content: Content) -> some View {
        content.font(.system(size: 12)).foregroundStyle(Color.secondaryInk).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct SettingsView: View {
    @Bindable var store: Store
    var updates: Updates
    var showNotes: () -> Void
    @State private var pane = CommandLine.arguments.firstIndex(of: "--pane").flatMap { i in CommandLine.arguments.dropFirst(i + 1).first }.flatMap(Pane.init) ?? .general

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                Text(pane.title).font(.system(size: 22, weight: .bold)).accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, 20).padding(.top, 24)
                Group {
                    switch pane {
                    case .general: general
                    case .appearance: AppearancePane()
                    case .accounts: AccountsPane(store: store)
                    case .widget: WidgetPane(store: store)
                    case .breaks: BreaksPane(store: store)
                    case .calendar: CalendarPane(store: store)
                    case .prompts: prompts
                    case .notices: notices
                    case .privacy: privacy
                    }
                }
                .id(pane)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color.canvas)
        }
        .foregroundStyle(Color.ink).tint(.action)
        .frame(minWidth: 660, maxWidth: .infinity, minHeight: 460, maxHeight: .infinity)
        .ignoresSafeArea()
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(Pane.allCases.enumerated()), id: \.element) { i, p in
                Button { pane = p } label: {
                    HStack(spacing: 9) {
                        Image(systemName: p.symbol).frame(width: 20).foregroundStyle(pane == p ? Color.action : .secondaryInk)
                        Text(p.title).fontWeight(pane == p ? .semibold : .regular)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 9).frame(height: 32)
                    .background(pane == p ? Color.action.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityAddTraits(pane == p ? .isSelected : [])
                .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: .command)
            }
            Spacer()
        }
        .font(.system(size: 13)).padding(.horizontal, 10).padding(.top, 52)
        .frame(width: 184).frame(maxHeight: .infinity)
        .background(Color.surface)
    }

    private var general: some View {
        Page {
            Choice("Show limits as", $store.showLeft, [(false, "Used"), (true, "Left")])
            Choice("Menu bar shows", $store.menuBarAccount,
                   [("session", "Session limit"), ("auto", "The fullest limit"), ("week", "This week, all accounts")] + store.accounts.map { ($0.id, store.name($0)) } + [("none", "Icon only")])
            ShortcutRow(title: "Open UsagePal from anywhere", detail: "Works in every app.", shortcut: $store.shortcut, taken: store.shortcutTaken)
            LoginToggle()
            Toggle(isOn: $store.showBackground) {
                Text("Show background sessions")
                Text("Sessions started by plugins and scripts. Their usage always counts.").foregroundStyle(Color.secondaryInk)
            }
            Section("Sound") {
                Toggle("When a card appears", isOn: $store.noticeSound)
                Toggle("When a break starts and ends", isOn: $store.breakSound)
            }
            UpdatesSection(updates: updates, showNotes: showNotes)
        }
    }

    private var prompts: some View {
        Page {
            Section {
                Toggle(isOn: $store.answerPrompts) {
                    Text("Answer permission prompts and questions here")
                    Text("Your terminal still asks. The first answer wins, and UsagePal only ever allows one request at a time.").foregroundStyle(Color.secondaryInk)
                }
            } footer: {
                VStack(alignment: .leading, spacing: 8) {
                    Text("This adds one PermissionRequest hook to:")
                    ForEach(store.accounts) { Text(HookInstaller.settingsPath($0)).font(.system(size: 11, design: .monospaced)).textSelection(.enabled) }
                    Text("Your other settings stay as they are, a backup is kept, and the hook is removed when you turn this off or quit.")
                    if store.accounts.contains(where: { $0.provider == .codex }) {
                        Text("Codex asks you to trust new hooks. After turning this on, type /hooks in Codex and trust the UsagePal hook once.")
                    }
                }.modifier(Footnote())
            }
            if !store.serverRunning { ErrorLine(text: "The local listener isn't running, so prompts stay in the terminal.") }
        }
    }

    private var notices: some View {
        Page {
            Toggle(isOn: $store.noticesOn) {
                Text("Show notices")
                Text("Cards over every app, as things happen.").foregroundStyle(Color.secondaryInk)
            }
            Section("Kinds") { ForEach(NoticeKind.allCases) { k in
                Toggle(isOn: Binding(get: { !store.mutedNotices.contains(k.rawValue) }, set: { if $0 { store.mutedNotices.remove(k.rawValue) } else { store.mutedNotices.insert(k.rawValue) } })) {
                    Label(k.title, systemImage: k.symbol)
                    Text(k.detail).foregroundStyle(Color.secondaryInk)
                }
            } }.disabled(!store.noticesOn).opacity(store.noticesOn ? 1 : 0.5)
        }
    }

    private var privacy: some View {
        Page {
            Text("UsagePal has no account, no server and no tracking.")
            Text("It asks Anthropic for your Claude limits with the login Claude Code already saved. It never changes, renews or stores that login. Codex limits come from Codex itself.")
            Text("Sessions, tokens and costs are read from logs on this Mac and kept in a file only you can open. It checks GitHub for updates, and the npm registry for new versions of Claude Code and Codex unless you turn off Tool updates in Notices.")
            Text("Breaks use only the times your keyboard and mouse were in use today. Meetings are read from this Mac's calendars if you connect them. Neither leaves this Mac.")
            Button("Show UsagePal's files in Finder") { NSWorkspace.shared.open(URL(fileURLWithPath: AppFiles.directory)) }
        }
    }
}

private struct AppearancePane: View {
    private var look = Look.shared
    var body: some View {
        Page {
            Section("Mode") {
                HStack(spacing: 10) {
                    ForEach(Mode.allCases, id: \.self) { m in
                        let on = look.mode == m
                        Button { look.mode = m } label: {
                            Label(m.name, systemImage: m.symbol).fontWeight(on ? .semibold : .regular).frame(maxWidth: .infinity, minHeight: 34)
                                .background(on ? Color.action.opacity(0.16) : Color.ink.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                                .overlay(RoundedRectangle(cornerRadius: 8).stroke(on ? Color.action : .clear, lineWidth: 1.5))
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
            }
            Section("Theme") {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4), spacing: 14) {
                    ForEach(ThemePalette.all) { t in swatch(t) }
                }.padding(.vertical, 6)
            }
        }
    }

    private func swatch(_ t: ThemePalette) -> some View {
        let on = look.palette.id == t.id
        return Button { look.themeID = t.id } label: {
            VStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 6) {
                    Capsule().fill(t.color(\.ink)).frame(width: 30, height: 4)
                    ForEach([(\ThemePalette.Tone.claude, 0.75), (\ThemePalette.Tone.action, 0.45)], id: \.1) { k, part in
                        Capsule().fill(t.color(\.ink).opacity(0.14)).frame(height: 6)
                            .overlay(alignment: .leading) { GeometryReader { g in Capsule().fill(t.color(k)).frame(width: g.size.width * part) } }
                    }
                }
                .padding(9).background(t.color(\.surface), in: RoundedRectangle(cornerRadius: 6))
                .padding(8).background(t.color(\.canvas), in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(on ? Color.action : Color.ink.opacity(0.2), lineWidth: on ? 2.5 : 1))
                HStack(spacing: 4) {
                    if on { Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.action) }
                    Text(t.name).fontWeight(on ? .semibold : .regular)
                }.font(.system(size: 12))
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(t.name).accessibilityAddTraits(on ? .isSelected : [])
    }
}

private struct LoginToggle: View {
    @State private var on = SMAppService.mainApp.status == .enabled
    @State private var error: String?
    var body: some View {
        Toggle("Open at login", isOn: Binding(get: { on }, set: { v in
            do { if v { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }; error = nil }
            catch let e { error = e.localizedDescription }
            on = SMAppService.mainApp.status == .enabled
            if SMAppService.mainApp.status == .requiresApproval { error = "Allow UsagePal in System Settings, General, Login Items." }
        }))
        if let error { ErrorLine(text: error) }
    }
}

private struct AccountsPane: View {
    @Bindable var store: Store
    @State private var removing: Account?
    var body: some View {
        Page {
            Section {
                ForEach(store.accounts) { a in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(store.name(a))
                            Text(a.directory).font(.system(size: 11, design: .monospaced)).foregroundStyle(Color.secondaryInk).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer()
                        Button("Remove") { removing = a }
                    }
                }
            } footer: { Text("Removing an account only stops UsagePal watching it. Your login and logs stay.").modifier(Footnote()) }
            Section {
                ForEach(Provider.allCases, id: \.self) { p in
                    if !store.accounts.contains(.standard(p)) , !store.accounts.contains(where: { $0.provider == p && $0.isDefault }) {
                        Button("Add \(p.name)") { store.addAccount(p, directory: Account.standard(p).directory, label: "") }
                    }
                    Button("Add another \(p.name) login…") { pick(p) }
                }
            } footer: { Text("A second login lives in its own folder: the one you set as CLAUDE_CONFIG_DIR or CODEX_HOME.").modifier(Footnote()) }
        }
        .confirmationDialog("Stop watching \(removing.map(store.name) ?? "")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button("Remove", role: .destructive) { if let a = removing { store.removeAccount(a) } }
        }
    }

    private func pick(_ p: Provider) {
        let o = NSOpenPanel()
        o.canChooseDirectories = true
        o.canChooseFiles = false
        o.showsHiddenFiles = true
        o.directoryURL = URL(fileURLWithPath: NSHomeDirectory())
        o.message = "Choose the \(p.name) folder of the other login"
        guard o.runModal() == .OK, let u = o.url else { return }
        store.addAccount(p, directory: u.path, label: u.lastPathComponent.trimmingCharacters(in: CharacterSet(charactersIn: ".")))
    }
}
