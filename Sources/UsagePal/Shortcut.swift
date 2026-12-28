import AppKit
import Carbon.HIToolbox
import SwiftUI

/// A system-wide shortcut. Uses the hot key service, which needs no permission and sees only this one combination.
struct Shortcut: Codable, Equatable {
    var code: UInt32
    var flags: UInt
    var key: String
    static let standard = Shortcut(code: UInt32(kVK_ANSI_U), flags: NSEvent.ModifierFlags([.control, .option]).rawValue, key: "U")

    init(code: UInt32, flags: UInt, key: String) { self.code = code; self.flags = flags; self.key = key }

    /// Nil unless it holds ⌃, ⌥ or ⌘: anything less would swallow normal typing.
    init?(_ e: NSEvent) {
        let f = e.modifierFlags.intersection([.control, .option, .command, .shift])
        guard !f.isDisjoint(with: [.control, .option, .command]) else { return nil }
        let named: [Int: String] = [kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓"]
        let k = named[Int(e.keyCode)] ?? e.charactersIgnoringModifiers?.uppercased() ?? ""
        guard !k.isEmpty else { return nil }
        self.init(code: UInt32(e.keyCode), flags: f.rawValue, key: k)
    }

    var label: String {
        let f = NSEvent.ModifierFlags(rawValue: flags)
        return (f.contains(.control) ? "⌃" : "") + (f.contains(.option) ? "⌥" : "") + (f.contains(.shift) ? "⇧" : "") + (f.contains(.command) ? "⌘" : "") + key
    }
    fileprivate var carbon: UInt32 {
        let f = NSEvent.ModifierFlags(rawValue: flags)
        return UInt32((f.contains(.control) ? controlKey : 0) | (f.contains(.option) ? optionKey : 0) | (f.contains(.shift) ? shiftKey : 0) | (f.contains(.command) ? cmdKey : 0))
    }
}

@MainActor enum HotKey {
    private static var ref: EventHotKeyRef?
    private static var installed = false
    private static var action: () -> Void = {}

    /// Returns false when it can't be used. macOS only reports a clash with apps that also ask for exclusive use, so true is no promise.
    static func set(_ s: Shortcut?, action a: @escaping () -> Void) -> Bool {
        action = a
        if let r = ref { UnregisterEventHotKey(r); ref = nil }
        guard let s else { return true }
        if !installed {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in MainActor.assumeIsolated { HotKey.action() }; return noErr }, 1, &spec, nil, nil)
            installed = true
        }
        return RegisterEventHotKey(s.code, s.carbon, EventHotKeyID(signature: 0x55504C31, id: 1), GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &ref) == noErr
    }
}

struct ShortcutRow: View {
    @Bindable var store: Store
    @State private var monitor: Any?
    var body: some View {
        LabeledContent {
            HStack(spacing: 8) {
                if monitor == nil, store.shortcut != nil { Button("Clear") { store.shortcut = nil } }
                Button { monitor == nil ? record() : stop() } label: {
                    Text(monitor != nil ? "Press keys…" : store.shortcut?.label ?? "Set shortcut").monospacedDigit()
                        .padding(.horizontal, 10).frame(minWidth: 70).frame(height: 28)
                        .background(monitor != nil ? Color.action.opacity(0.2) : Color.ink.opacity(0.07), in: RoundedRectangle(cornerRadius: 7)).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityLabel("Shortcut to open UsagePal").accessibilityValue(store.shortcut?.label ?? "None")
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text("Open UsagePal from anywhere")
                Text(monitor != nil ? "Use ⌃, ⌥ or ⌘ with another key. Esc cancels." : "Works in every app.").foregroundStyle(Color.secondaryInk)
            }
        }
        .onDisappear(perform: stop)
        if store.shortcutTaken { ErrorLine(text: "Another app already uses that shortcut. Choose a different one.") }
    }

    private func record() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            if e.keyCode == UInt16(kVK_Escape) { stop(); return nil }
            if let s = Shortcut(e) { store.shortcut = s; stop() } else { NSSound.beep() }
            return nil
        }
    }
    private func stop() { if let m = monitor { NSEvent.removeMonitor(m); monitor = nil } }
}
