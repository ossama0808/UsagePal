import ServiceManagement
import SwiftUI
import UsagePalCore

struct SettingsView: View {
    @Bindable var store: Store
    var updates: Updates

    var body: some View {
        TabView {
            Tab("General", systemImage: "gearshape") { general }
            Tab("Accounts", systemImage: "person.2") { AccountsPane(store: store) }
            Tab("Prompts", systemImage: "hand.raised") { prompts }
            Tab("Notices", systemImage: "bell") { notices }
            Tab("Privacy", systemImage: "lock") { privacy }
        }
        .frame(width: 520, height: 440)
    }

    private var general: some View {
        Form {
            Picker("Show limits as", selection: $store.showLeft) { Text("Used").tag(false); Text("Left").tag(true) }
            Picker("Menu bar shows", selection: $store.menuBarAccount) {
                Text("Session limit").tag("session")
                Text("The fullest limit").tag("auto")
                ForEach(store.accounts) { Text(store.name($0)).tag($0.id) }
                Text("Icon only").tag("none")
            }
            LoginToggle()
            Toggle(isOn: $store.showBackground) {
                Text("Show background sessions")
                Text("Sessions started by plugins and scripts. Their usage always counts.")
            }
            UpdatesSection(updates: updates)
        }.formStyle(.grouped)
    }

    private var prompts: some View {
        Form {
            Section {
                Toggle(isOn: $store.answerPrompts) {
                    Text("Answer permission prompts and questions here")
                    Text("Your terminal still asks. The first answer wins, and UsagePal only ever allows one request at a time.")
                }
            } footer: {
                VStack(alignment: .leading, spacing: 8) {
                    Text("This adds one PermissionRequest hook to:")
                    ForEach(store.accounts) { Text(HookInstaller.settingsPath($0)).font(.system(size: 11, design: .monospaced)).textSelection(.enabled) }
                    Text("Your other settings stay as they are, a backup is kept, and the hook is removed when you turn this off or quit.")
                    if store.accounts.contains(where: { $0.provider == .codex }) {
                        Text("Codex asks you to trust new hooks. After turning this on, type /hooks in Codex and trust the UsagePal hook once.")
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            if !store.serverRunning { ErrorLine(text: "The local listener isn't running, so prompts stay in the terminal.") }
        }.formStyle(.grouped)
    }

    private var notices: some View {
        Form {
            ForEach(NoticeKind.allCases) { k in
                Toggle(isOn: Binding(get: { !store.mutedNotices.contains(k.rawValue) }, set: { if $0 { store.mutedNotices.remove(k.rawValue) } else { store.mutedNotices.insert(k.rawValue) } })) {
                    Label(k.title, systemImage: k.symbol)
                    Text(k.detail)
                }
            }
        }.formStyle(.grouped)
    }

    private var privacy: some View {
        Form {
            Text("UsagePal has no account, no server and no tracking.")
            Text("It asks Anthropic for your Claude limits with the login Claude Code already saved. It never changes, renews or stores that login. Codex limits come from Codex itself.")
            Text("Sessions, tokens and costs are read from logs on this Mac and kept in a file only you can open. It checks GitHub for updates.")
            Button("Show UsagePal's files in Finder") { NSWorkspace.shared.open(URL(fileURLWithPath: AppFiles.directory)) }
        }.formStyle(.grouped)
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
        Form {
            Section {
                ForEach(store.accounts) { a in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(store.name(a))
                            Text(a.directory).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer()
                        Button("Remove") { removing = a }
                    }
                }
            } footer: { Text("Removing an account only stops UsagePal watching it. Your login and logs stay.").frame(maxWidth: .infinity, alignment: .leading) }
            Section {
                ForEach(Provider.allCases, id: \.self) { p in
                    if !store.accounts.contains(.standard(p)) , !store.accounts.contains(where: { $0.provider == p && $0.isDefault }) {
                        Button("Add \(p.name)") { store.addAccount(p, directory: Account.standard(p).directory, label: "") }
                    }
                    Button("Add another \(p.name) login…") { pick(p) }
                }
            } footer: { Text("A second login lives in its own folder: the one you set as CLAUDE_CONFIG_DIR or CODEX_HOME.").frame(maxWidth: .infinity, alignment: .leading) }
        }
        .formStyle(.grouped)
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
