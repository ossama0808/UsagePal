import AppKit
import Carbon.HIToolbox
import SwiftUI

/// A system-wide shortcut. Uses the hot key service, which needs no permission and sees only this one combination.
struct Shortcut: Codable, Equatable {
    var code: UInt32
    var flags: UInt
    var key: String
    static let standard = Shortcut(code: UInt32(kVK_ANSI_U), flags: NSEvent.ModifierFlags([.control, .option]).rawValue, key: "U")
    static let join = Shortcut(code: UInt32(kVK_ANSI_J), flags: NSEvent.ModifierFlags([.control, .option]).rawValue, key: "J")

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
    private static var refs: [UInt32: EventHotKeyRef] = [:]
    private static var actions: [UInt32: () -> Void] = [:]
    private static var installed = false

    /// Returns false when it can't be used. macOS only reports a clash with apps that also ask for exclusive use, so true is no promise.
    static func set(_ id: UInt32, _ s: Shortcut?, action: @escaping () -> Void) -> Bool {
        actions[id] = action
        if let r = refs.removeValue(forKey: id) { UnregisterEventHotKey(r) }
        guard let s else { return true }
        if !installed {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, e, _ in
                var k = EventHotKeyID()
                GetEventParameter(e, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &k)
                MainActor.assumeIsolated { HotKey.actions[k.id]?() }
                return noErr
            }, 1, &spec, nil, nil)
            installed = true
        }
        var r: EventHotKeyRef?
        guard RegisterEventHotKey(s.code, s.carbon, EventHotKeyID(signature: 0x55504C31, id: id), GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &r) == noErr else { return false }
        refs[id] = r
        return true
    }
}

struct ShortcutRow: View {
    var title: String
    var detail: String
    @Binding var shortcut: Shortcut?
    var taken: Bool
    @State private var monitor: Any?
    var body: some View {
        LabeledContent {
            HStack(spacing: 8) {
                if monitor == nil, shortcut != nil { Button("Clear") { shortcut = nil } }
                Button { monitor == nil ? record() : stop() } label: {
                    Text(monitor != nil ? "Press keys…" : shortcut?.label ?? "Set shortcut").monospacedDigit()
                        .padding(.horizontal, 10).frame(minWidth: 70).frame(height: 28)
                        .background(monitor != nil ? Color.action.opacity(0.2) : Color.ink.opacity(0.07), in: RoundedRectangle(cornerRadius: 7)).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityLabel("Shortcut: " + title).accessibilityValue(shortcut?.label ?? "None")
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(monitor != nil ? "Use ⌃, ⌥ or ⌘ with another key. Esc cancels." : detail).foregroundStyle(Color.secondaryInk)
            }
        }
        .onDisappear(perform: stop)
        if taken { ErrorLine(text: "Another app already uses that shortcut. Choose a different one.") }
    }

    private func record() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            if e.keyCode == UInt16(kVK_Escape) { stop(); return nil }
            if let s = Shortcut(e) { shortcut = s; stop() } else { NSSound.beep() }
            return nil
        }
    }
    private func stop() { if let m = monitor { NSEvent.removeMonitor(m); monitor = nil } }
}
