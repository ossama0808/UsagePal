import Sparkle
import SwiftUI

/// Updates come from GitHub Releases. Sparkle refuses any that aren't signed with UsagePal's own key.
@MainActor final class Updates {
    let controller: SPUStandardUpdaterController?
    init() {
        // Sparkle needs a real app bundle; a bare development build has none.
        controller = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") == nil ? nil
            : SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
    }
}

struct UpdatesSection: View {
    var updates: Updates
    var showNotes: () -> Void
    @State private var auto = false
    var body: some View {
        if let u = updates.controller?.updater {
            Section {
                Toggle("Update automatically", isOn: $auto)
                    .onAppear { auto = u.automaticallyChecksForUpdates && u.automaticallyDownloadsUpdates }
                    .onChange(of: auto) { _, v in u.automaticallyChecksForUpdates = v; u.automaticallyDownloadsUpdates = v }
                LabeledContent("Version \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")") {
                    HStack {
                        Button("What's new", action: showNotes)
                        Button("Check for updates") { NSApp.activate(); u.checkForUpdates() }
                    }
                }
            }
        }
    }
}
