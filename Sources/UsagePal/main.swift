import AppKit
import SwiftUI
import UsagePalCore

final class KeyPanel: NSPanel {
    var onEscape: (() -> Void)?
    override var canBecomeKey: Bool { true }
    // SwiftUI only sees Escape when one of its views has focus, so catch it here.
    override func sendEvent(_ e: NSEvent) {
        if e.type == .keyDown, e.keyCode == 53, let onEscape { onEscape() } else { super.sendEvent(e) }
    }
}

/// Buttons on a card answer the first click even though the card never becomes the active window.
final class FirstClickHost<V: View>: NSHostingView<V> { override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true } }

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let store = Store(demo: CommandLine.arguments.contains("--demo"))
    private let updates = Updates()
    private var item: NSStatusItem!
    private var panel: KeyPanel!
    private var cards: KeyPanel!
    private var settings: NSWindow?
    private var whatsNew: NSWindow?
    private var widget: WidgetPanel?
    private var breakWindows: [KeyPanel] = []
    var previousVersion: String?
    private var clickMonitor: Any?
    private var closedAt = Date.distantPast

    func applicationDidFinishLaunching(_ n: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = "UsagePal"
        item.button?.target = self
        item.button?.action = #selector(toggle)
        item.button?.imagePosition = .imageLeading
        item.button?.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)

        panel = makePanel(PanelView(store: store, openSettings: { [weak self] in self?.showSettings() }))
        panel.contentView?.layer?.cornerRadius = 12
        panel.contentView?.layer?.masksToBounds = true
        panel.title = "UsagePal"
        panel.delegate = self
        panel.onEscape = { [weak self] in
            guard let self else { return }
            switch store.route {
            case .account: store.route = .now
            case .session: store.route = .sessions
            default: hide()
            }
        }
        cards = makePanel(CardStack(store: store) { [weak self] r in self?.store.route = r; self?.show() })
        cards.title = "UsagePal notices"
        cards.level = .statusBar
        cards.becomesKeyOnlyIfNeeded = true // takes the keyboard only when you click its answer field
        cards.hasShadow = false
        observeMode()
        observeMenuBar()
        observeCards()
        observeWidget()
        observeBreak()
        NotificationCenter.default.addObserver(self, selector: #selector(placeWidget), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        if CommandLine.arguments.contains("--open") { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.show() } }
        if CommandLine.arguments.contains("--settings") { showSettings() }
        if CommandLine.arguments.contains("--whatsnew") { showWhatsNew(after: "0") }
        if !store.demo {
            observeShortcut()
            observeJoinShortcut()
            if let p = previousVersion, p != WhatsNew.current { showWhatsNew(after: p) }
            UserDefaults.standard.set(WhatsNew.current, forKey: "lastVersion")
        }
    }

    private func observeShortcut() {
        let s = withObservationTracking { store.shortcut } onChange: { [weak self] in Task { @MainActor in self?.observeShortcut() } }
        store.shortcutTaken = !HotKey.set(1, s) { [weak self] in self?.toggle() }
    }
    private func observeJoinShortcut() {
        let (s, on) = withObservationTracking { (store.joinShortcut, store.calendarOn) } onChange: { [weak self] in Task { @MainActor in self?.observeJoinShortcut() } }
        store.joinShortcutTaken = !HotKey.set(2, on ? s : nil) { [weak self] in self?.store.joinCurrent() }
    }

    // MARK: Desktop widget and break screen

    private func observeWidget() {
        let on = withObservationTracking { store.widgetOn } onChange: { [weak self] in Task { @MainActor in self?.observeWidget() } }
        guard on else { widget?.close(); widget = nil; return }
        guard widget == nil else { return }
        let p = WidgetPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.title = "UsagePal widget"
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = NSWindow.Level(Int(CGWindowLevelForKey(.desktopIconWindow)) + 1) // above the icons so it can be dragged, below every normal window
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        p.contentView = FirstClickHost(rootView: WidgetView(store: store))
        p.onClick = { [weak self, weak p] in self?.show(beside: p?.frame) }
        p.appearance = Look.shared.mode.appearance
        // Only a drag is saved, so an unplugged screen never overwrites the place you chose.
        p.onMoved = { [weak self, weak p] in
            guard let p, self?.store.demo == false else { return }
            UserDefaults.standard.set(NSStringFromPoint(NSPoint(x: p.frame.minX, y: p.frame.maxY)), forKey: "widgetTopLeft")
        }
        fit(p)
        widget = p
        placeWidget()
        p.orderFrontRegardless()
        observeWidgetSize()
    }
    /// Its height follows what it shows; the top edge stays put.
    private func observeWidgetSize() {
        guard let w = widget else { return }
        withObservationTracking { _ = (store.widgetSize, store.states.mapValues { "\($0.snapshot?.limits.count ?? 0)\($0.error != nil)" }, store.accounts, store.meetings.count, store.today.count, store.now) } onChange: { [weak self] in Task { @MainActor in self?.observeWidgetSize() } }
        DispatchQueue.main.async { [weak self] in self?.fit(w) }
    }
    /// Where you left it, or the top left corner while that screen is unplugged.
    @objc private func placeWidget() {
        guard let w = widget, let main = NSScreen.main?.visibleFrame else { return }
        let saved = store.demo ? nil : UserDefaults.standard.string(forKey: "widgetTopLeft").map(NSPointFromString)
        let there = saved.map { p in NSScreen.screens.contains { $0.frame.contains(NSPoint(x: p.x + 40, y: p.y - 20)) } } ?? false
        w.setFrameTopLeftPoint(there ? saved! : NSPoint(x: main.minX + 20, y: main.maxY - 20))
    }

    private func observeBreak() {
        let on = withObservationTracking { store.breakEnds != nil && store.rest.coverScreen } onChange: { [weak self] in Task { @MainActor in self?.observeBreak() } }
        guard on != !breakWindows.isEmpty else { return }
        breakWindows.forEach { $0.close() }
        breakWindows = []
        guard on else { return }
        hide()
        for s in NSScreen.screens {
            let p = makePanel(BreakScreen(store: store))
            (p.contentView as? NSHostingView<BreakScreen>)?.sizingOptions = []
            p.title = "UsagePal break"
            p.level = .screenSaver
            p.appearance = Look.shared.mode.appearance
            p.onEscape = { [weak self] in self?.store.endBreak() }
            breakWindows.append(p)
            if store.demo { p.level = .normal; p.setFrame(NSRect(x: s.frame.minX, y: s.frame.minY, width: 960, height: 600), display: true); p.orderBack(nil); return } // for screenshots, without taking over the screen
            p.setFrame(s.frame, display: true)
            p.orderFrontRegardless()
        }
        breakWindows.first?.makeKey()
    }

    /// Shown once after an update, and from Settings.
    private func showWhatsNew(after v: String) {
        let notes = WhatsNew.notes(after: v)
        guard !notes.isEmpty else { return }
        whatsNew?.close()
        let w = NSWindow(contentViewController: NSHostingController(rootView: WhatsNewView(notes: notes) { [weak self] in self?.whatsNew?.close() }))
        w.title = "What's new in UsagePal"
        w.styleMask = [.titled, .closable, .fullSizeContentView]
        w.setContentSize(NSSize(width: 540, height: 640))
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.isMovableByWindowBackground = true
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.center()
        whatsNew = w
        applyMode()
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        w.makeKeyAndOrderFront(nil)
    }

    func applicationWillTerminate(_ n: Notification) { store.shutDown() }
    func applicationShouldHandleReopen(_ a: NSApplication, hasVisibleWindows: Bool) -> Bool { show(); return true }

    private func makePanel<V: View>(_ v: V) -> KeyPanel {
        let p = KeyPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .popUpMenu
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.animationBehavior = .none
        let h = FirstClickHost(rootView: v)
        h.sizingOptions = [.intrinsicContentSize]
        h.wantsLayer = true
        p.contentView = h
        return p
    }

    /// The view decides its height; the window's top edge stays where it is.
    private func fit(_ w: NSWindow) {
        guard let v = w.contentView else { return }
        let s = v.fittingSize
        guard s.width > 0, abs(s.height - w.frame.height) > 0.5 || abs(s.width - w.frame.width) > 0.5 else { return }
        w.setFrame(NSRect(x: w.frame.minX, y: w.frame.maxY - s.height, width: s.width, height: s.height), display: true)
    }

    /// Set on UsagePal's own windows, not the whole app: the menu bar icon has to keep following the menu bar.
    private func observeMode() {
        withObservationTracking { applyMode() } onChange: { [weak self] in Task { @MainActor in self?.observeMode() } }
    }
    private func applyMode() {
        let a = Look.shared.mode.appearance
        for w in [panel, cards, settings, whatsNew, widget] as [NSWindow?] { w?.appearance = a }
    }

    // MARK: Menu bar

    private func observeMenuBar() {
        withObservationTracking { drawMenuBar() } onChange: { [weak self] in Task { @MainActor in self?.observeMenuBar() } }
    }

    private func drawMenuBar() {
        let waiting = store.requests.count, h = store.headline
        item.button?.image = Buoy.image(used: h?.1.usedPercent, needsYou: waiting > 0)
        let text: String
        if waiting > 0 { text = "\(waiting)" }
        else if store.menuBarAccount != "none", let l = h?.1 { text = "\(l.percent(left: store.showLeft))%" }
        else { text = "" }
        item.button?.title = text.isEmpty ? "" : " " + text
        let spoken = waiting > 0 ? "\(waiting) sessions need you" : h.map { "\(store.name($0.0)) \($0.1.name), \($0.1.percent())% used" } ?? "No limits yet"
        item.button?.setAccessibilityLabel("UsagePal, " + spoken)
        item.button?.toolTip = spoken
    }

    // MARK: Panel

    @objc private func toggle() {
        // Clicking the icon first closes the open panel (it loses focus), so don't reopen it at once.
        guard breakWindows.isEmpty else { return } // it would open behind the break screen
        if panel.isVisible { hide() } else if Date().timeIntervalSince(closedAt) > 0.25 { show() }
    }

    /// Under the menu bar icon, or next to the widget that was clicked, which may be on another screen.
    private func show(beside f: NSRect? = nil) {
        guard let b = item.button, let w = b.window else { return }
        let r = w.convertToScreen(b.convert(b.bounds, to: nil)), s = (w.screen ?? NSScreen.main)?.visibleFrame ?? .zero
        let size = panel.contentView?.fittingSize ?? NSSize(width: 400, height: 500)
        panel.setFrame(NSRect(x: min(max(r.midX - size.width / 2, s.minX + 8), s.maxX - size.width - 8), y: min(r.minY, s.maxY) - 6 - size.height, width: size.width, height: size.height), display: true)
        if let f, let v = NSScreen.screens.first(where: { $0.frame.intersects(f) })?.visibleFrame {
            let x = f.maxX + 10 + size.width <= v.maxX ? f.maxX + 10 : f.minX - 10 - size.width
            panel.setFrameOrigin(NSPoint(x: max(x, v.minX + 8), y: max(min(f.maxY, v.maxY - 6) - size.height, v.minY + 8)))
        }
        panel.makeKeyAndOrderFront(nil)
        store.refreshIfOld()
        startFitting()
        clickMonitor = clickMonitor ?? NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in Task { @MainActor in self?.hide() } }
    }

    private func hide() {
        if panel.isVisible { closedAt = .now }
        panel.orderOut(nil)
        fitTimer?.invalidate()
        fitTimer = nil
        if let m = clickMonitor { NSEvent.removeMonitor(m); clickMonitor = nil }
    }

    func windowDidResignKey(_ n: Notification) { if n.object as? NSWindow === panel, !CommandLine.arguments.contains("--open") { hide() } }

    private var fitTimer: Timer?
    // ponytail: polls the wanted height only while the panel is open; switch to a size callback if it ever shows in a profile
    private func startFitting() {
        fitTimer?.invalidate()
        fitTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in MainActor.assumeIsolated { if let self { self.fit(self.panel) } } }
    }

    // MARK: Cards

    private func observeCards() {
        withObservationTracking { _ = store.notices.map(\.id); _ = store.cardRequests.map(\.id); _ = store.quiet } onChange: { [weak self] in Task { @MainActor in self?.observeCards() } }
        guard !(store.notices.isEmpty && store.cardRequests.isEmpty) else { cards.orderOut(nil); return }
        DispatchQueue.main.async { [self] in
            let appearing = !cards.isVisible
            let screen = appearing ? NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main : cards.screen
            let s = cards.contentView?.fittingSize ?? .zero, v = screen?.visibleFrame ?? .zero
            cards.setFrame(NSRect(x: v.maxX - s.width - 4, y: v.maxY - s.height - 4, width: s.width, height: s.height), display: true)
            cards.orderFrontRegardless()
        }
    }

    // MARK: Settings

    private func showSettings() {
        hide()
        if settings == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(store: store, updates: updates, showNotes: { [weak self] in self?.showWhatsNew(after: "0") })))
            w.title = "UsagePal Settings"
            w.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.isMovableByWindowBackground = true
            w.setContentSize(NSSize(width: 760, height: 580))
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.center()
            settings = w
            applyMode()
        }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        settings?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ n: Notification) {
        let w = n.object as? NSWindow
        if w === whatsNew { whatsNew = nil } // drops its animation too
        if (w === settings && whatsNew == nil) || (w !== settings && settings?.isVisible != true) { NSApp.setActivationPolicy(.accessory) }
    }
}

// Treat a terminate signal as a normal quit, so hooks are removed and a waiting update is installed.
signal(SIGTERM, SIG_IGN)
let terminate = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
terminate.setEventHandler { NSApp.terminate(nil) }
terminate.resume()

let app = NSApplication.shared
// Two copies would fight over the prompt connection and remove each other's hooks.
if !CommandLine.arguments.contains("--demo"), let id = Bundle.main.bundleIdentifier,
   let other = NSRunningApplication.runningApplications(withBundleIdentifier: id).first(where: { $0.processIdentifier != getpid() && !$0.isTerminated }) {
    if let u = other.bundleURL { NSWorkspace.shared.open(u) }
    exit(0)
}
let previousVersion = WhatsNew.previousVersion()
let delegate = MainActor.assumeIsolated { AppDelegate() }
MainActor.assumeIsolated { delegate.previousVersion = previousVersion }
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
