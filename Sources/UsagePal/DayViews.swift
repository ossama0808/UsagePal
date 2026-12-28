import SwiftUI
import UsagePalCore

// MARK: Settings, Breaks

struct BreaksPane: View {
    @Bindable var store: Store
    private static let labels = ["Break", "Meal", "Meeting", "Exercise", "Errand", "Worked elsewhere"]

    var body: some View {
        let d = store.day
        Page {
            Section {
                VStack(alignment: .leading, spacing: 14) {
                    DayTimeline(day: d, plan: store.rest, now: store.now)
                    HStack(alignment: .top) {
                        stat(Fmt.span(d.worked), "at the keyboard")
                        stat(Fmt.span(d.longest), "longest without a break")
                        stat("\(d.gaps.count)", "breaks")
                        if let w = store.rest.windDown { stat(d.worked(after: d.at(w)) < 60 ? "0 min" : Fmt.span(d.worked(after: d.at(w))), "after \(Fmt.time(d.at(w)))") }
                    }
                }.padding(.vertical, 4)
                ForEach(d.gaps.filter { $0.planned || $0.label != nil || $0.span.length >= 900 }.suffix(8)) { g in
                    HStack(spacing: 8) {
                        Text("\(Fmt.time(g.span.start)) to \(Fmt.time(g.span.end))").monospacedDigit()
                        Text(Fmt.span(g.span.length)).foregroundStyle(Color.secondaryInk)
                        Spacer()
                        Pick(label: "What was this?", shown: g.label ?? (g.planned ? "Break" : "Away"), options: Self.labels + ["Away"]) { store.day.label(g, $0 == "Away" ? nil : $0) }
                    }
                }
                LabeledContent {
                    if d.ended == nil { Button("End the day") { store.endDay() } } else { Button("Reopen today") { store.day.ended = nil } }
                } label: {
                    Text(d.ended == nil ? "End of the day" : "The day has ended")
                    Text(d.ended == nil ? "Shows a wrap-up and stops today's reminders." : "No more reminders until tomorrow.").foregroundStyle(Color.secondaryInk)
                }
            } header: { Text("Today") } footer: {
                Text("A pause of 5 minutes or more counts as a break. UsagePal notes only when the keyboard and mouse are in use, never what you do, and keeps just today.").modifier(Footnote())
            }
            Section("Reminders") {
                Toggle(isOn: $store.rest.on) {
                    Text("Remind me to rest")
                    Text("Never during a call, or while a session waits for your answer.").foregroundStyle(Color.secondaryInk)
                }
                if store.rest.on {
                    LabeledContent("Days") { days }
                    Choice("After this long without a break", $store.rest.stretch, [45, 60, 90, 120, 150].map { ($0, Fmt.span(Double($0) * 60)) })
                    time("Lunch", $store.rest.lunch, 750)
                    time("Dinner", $store.rest.dinner, 1110)
                    time("Wind down", $store.rest.windDown, 1290)
                    time("Stop for the night", $store.rest.stop, 1380)
                }
            }
            Section("Taking a break") {
                Choice("Length", $store.rest.breakMinutes, [5, 10, 15, 20].map { ($0, "\($0) min") })
                Toggle("Cover the screen during a break", isOn: $store.rest.coverScreen)
                LabeledContent("Take a break now") { Button("Start") { store.startBreak(store.rest.breakMinutes) }.disabled(store.breakEnds != nil) }
            }
        }
    }

    private func stat(_ v: String, _ t: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(v).font(.system(size: 17, weight: .semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            Text(t).font(.system(size: 11)).foregroundStyle(Color.secondaryInk).fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
    }

    private var days: some View {
        let c = Calendar.current, order = (0..<7).map { (c.firstWeekday - 1 + $0) % 7 + 1 }
        return HStack(spacing: 4) {
            ForEach(order, id: \.self) { d in
                let on = store.rest.days.contains(d)
                Button { if on { store.rest.days.remove(d) } else { store.rest.days.insert(d) } } label: {
                    Text(c.shortWeekdaySymbols[d - 1]).font(.system(size: 11, weight: on ? .semibold : .regular)).frame(width: 36, height: 28)
                        .background(on ? Color.action.opacity(0.2) : Color.ink.opacity(0.06), in: RoundedRectangle(cornerRadius: 7)).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel(c.weekdaySymbols[d - 1]).accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }

    private func time(_ title: String, _ v: Binding<Int?>, _ standard: Int) -> some View {
        LabeledContent(title) {
            HStack(spacing: 10) {
                if let m = v.wrappedValue {
                    DatePicker(title, selection: Binding(get: { Calendar.current.date(bySettingHour: m / 60, minute: m % 60, second: 0, of: .now) ?? .now },
                                                         set: { let c = Calendar.current.dateComponents([.hour, .minute], from: $0); v.wrappedValue = c.hour! * 60 + c.minute! }),
                               displayedComponents: .hourAndMinute).labelsHidden().datePickerStyle(.stepperField)
                }
                Toggle(title, isOn: Binding(get: { v.wrappedValue != nil }, set: { v.wrappedValue = $0 ? standard : nil })).toggleStyle(.switch).controlSize(.small).labelsHidden()
            }
        }
    }
}

struct Pick: View {
    var label: String, shown: String, options: [String]
    var choose: (String) -> Void
    var body: some View {
        Menu { ForEach(options, id: \.self) { o in Button(o) { choose(o) } } } label: {
            HStack(spacing: 6) { Text(shown); Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(Color.action) }
                .padding(.horizontal, 10).frame(height: 28).background(Color.ink.opacity(0.07), in: RoundedRectangle(cornerRadius: 7)).contentShape(Rectangle())
        }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().accessibilityLabel(label).accessibilityValue(shown)
    }
}

/// The day from 6 am to 2 am: time at the keyboard, time away, meals and the evening.
struct DayTimeline: View {
    var day: DayLog
    var plan: RestSchedule
    var now: Date
    var body: some View {
        let from = min(day.at(360), day.active.first?.start ?? .distantFuture), to = max(day.at(120), now)
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { g in
                let x: (Date) -> CGFloat = { g.size.width * min(max($0.timeIntervalSince(from) / to.timeIntervalSince(from), 0), 1) }
                ZStack(alignment: .topLeading) {
                    Rectangle().fill(Color.ink.opacity(0.08))
                    ForEach([plan.lunch, plan.dinner].compactMap { $0 }, id: \.self) { m in block(x(day.at(m)), x(day.at(m).addingTimeInterval(3600)), Color.claude.opacity(0.28), inset: 0) }
                    ForEach(day.gaps) { p in
                        let a = x(p.span.start), w = x(p.span.end) - a
                        RoundedRectangle(cornerRadius: 3).strokeBorder(Color.action.opacity(0.9), style: StrokeStyle(lineWidth: 1, dash: p.isAway ? [3, 2] : [])).frame(width: max(w, 1), height: 14).offset(x: a, y: 9)
                    }
                    ForEach(day.active, id: \.start) { s in block(x(s.start), max(x(s.end), x(s.start) + 2), Color.ink.opacity(0.75), inset: 9) }
                    ForEach([plan.windDown, plan.stop].compactMap { $0 }, id: \.self) { m in Rectangle().fill(Color.warning).frame(width: 1.5, height: 32).offset(x: x(day.at(m))) }
                    Rectangle().fill(Color.action).frame(width: 2, height: 32).offset(x: x(now) - 1)
                }.clipShape(RoundedRectangle(cornerRadius: 7))
            }.frame(height: 32)
            HStack { Text(Fmt.hour(from)); Spacer(); Text(Fmt.hour(from.addingTimeInterval(to.timeIntervalSince(from) / 2))); Spacer(); Text(Fmt.hour(to)) }.font(.system(size: 11)).foregroundStyle(Color.secondaryInk)
            HStack(spacing: 12) {
                key("At the keyboard") { RoundedRectangle(cornerRadius: 2).fill(Color.ink.opacity(0.75)) }
                key("Away") { RoundedRectangle(cornerRadius: 2).strokeBorder(Color.action, style: StrokeStyle(lineWidth: 1, dash: [3, 2])) }
                key("Meals") { RoundedRectangle(cornerRadius: 2).fill(Color.claude.opacity(0.28)) }
                key("Evening") { Rectangle().fill(Color.warning).frame(width: 2) }
            }.font(.system(size: 11)).foregroundStyle(Color.secondaryInk)
        }.accessibilityElement(children: .ignore).accessibilityLabel("Today's timeline, \(Fmt.span(day.worked)) at the keyboard, \(day.gaps.count) breaks")
    }
    private func block(_ a: CGFloat, _ b: CGFloat, _ c: Color, inset: CGFloat) -> some View { Rectangle().fill(c).frame(width: max(b - a, 1), height: 32 - inset * 2).offset(x: a, y: inset) }
    private func key<V: View>(_ t: String, @ViewBuilder _ v: () -> V) -> some View { HStack(spacing: 5) { v().frame(width: 14, height: 8); Text(t) } }
}

// MARK: Settings, Calendar

struct CalendarPane: View {
    @Bindable var store: Store
    var body: some View {
        Page {
            Section {
                if store.calendarOn, store.calendarAccess == .fullAccess {
                    LabeledContent {
                        Button("Disconnect") { store.calendarOn = false; store.readCalendar() }
                    } label: { Text("Calendars on this Mac"); Text("Connected, read only.").foregroundStyle(Color.secondaryInk) }
                } else {
                    LabeledContent {
                        Button("Connect") { store.calendarOn = true; store.askForCalendar() }
                    } label: {
                        Text("Calendars on this Mac")
                        Text(store.calendarOn && store.calendarAccess == .denied ? "macOS is blocking access. Allow UsagePal in System Settings, Privacy & Security, Calendars." : "UsagePal reads your meetings and never changes them.").foregroundStyle(Color.secondaryInk)
                    }
                }
                LabeledContent {
                    Button("Add account") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Internet-Accounts-Settings.extension")!) }
                } label: { Text("Google, Exchange or another account"); Text("Add it to your Mac with Calendars switched on, and it appears below.").foregroundStyle(Color.secondaryInk) }
            } header: { Text("Accounts") } footer: { Text("Meetings stay on this Mac. After an update, macOS may ask for access again, because UsagePal isn't signed by Apple.").modifier(Footnote()) }
            ForEach(Dictionary(grouping: store.calendars, by: \.account).sorted { $0.key < $1.key }, id: \.key) { account, list in
                Section(account.isEmpty ? "Other" : account) {
                    ForEach(list) { c in
                        Toggle(isOn: Binding(get: { store.uses(c) }, set: { store.calendarChoice[c.id] = $0; store.readCalendar() })) {
                            HStack(spacing: 8) { RoundedRectangle(cornerRadius: 3).fill(Color(light: c.color, dark: c.color)).frame(width: 12, height: 12); Text(c.title) }
                        }
                    }
                }
            }
            Section("Meetings") {
                Toggle(isOn: $store.quietInCalls) {
                    Text("Stay quiet during a call")
                    Text("After you join from UsagePal, cards and sounds wait until the meeting ends.").foregroundStyle(Color.secondaryInk)
                }
                ShortcutRow(title: "Join from anywhere", detail: "Opens the meeting that is on, or starts within 10 minutes.", shortcut: $store.joinShortcut, taken: store.joinShortcutTaken)
            }
            if store.calendarAccess == .fullAccess, store.calendarOn {
                Section("Today and tomorrow") {
                    let list = store.meetings.filter { $0.end > store.now }.prefix(8)
                    if list.isEmpty { Text("No more meetings.").foregroundStyle(Color.secondaryInk) }
                    ForEach(list) { MeetingRow(store: store, meeting: $0) }
                }
            }
        }
    }
}

struct MeetingRow: View {
    var store: Store
    var meeting: Meeting
    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(meeting.title).lineLimit(1)
                Text(meeting.start <= store.now ? "On now, until \(Fmt.time(meeting.end))" : "\(Fmt.time(meeting.start)) to \(meeting.end.formatted(date: .omitted, time: .shortened))").foregroundStyle(Color.secondaryInk)
            }
            Spacer(minLength: 0)
            if let l = meeting.link {
                Button { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(l.absoluteString, forType: .string) } label: { Image(systemName: "link").frame(width: 28, height: 28).contentShape(Rectangle()) }
                    .buttonStyle(.plain).foregroundStyle(Color.action).help("Copy link").accessibilityLabel("Copy link")
                Button("Join") { store.join(meeting) }
            }
        }
    }
}

// MARK: The break itself

struct BreakScreen: View {
    var store: Store
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        let t = Look.shared.palette
        TimelineView(.animation(minimumInterval: 1 / 30, paused: still)) { c in
            let s = still ? 0 : c.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3600)
            ZStack(alignment: .bottom) {
                LinearGradient(colors: [Color(light: t.light.action, dark: t.dark.canvas), Color(light: t.light.claude, dark: t.light.action)], startPoint: .top, endPoint: .bottom)
                Wave(phase: s * 0.4, height: 16).fill(.white.opacity(0.10)).frame(height: 260)
                Wave(phase: s * 0.6 + 2, height: 12).fill(.white.opacity(0.10)).frame(height: 180)
                VStack(spacing: 18) {
                    Image(nsImage: Self.buoy).renderingMode(.template).rotationEffect(.degrees(sin(s * 0.9) * 6), anchor: .bottom).offset(y: sin(s * 1.1) * 7).accessibilityHidden(true)
                    Text("Take a break").font(.system(size: 34, weight: .bold))
                    TimelineView(.periodic(from: .now, by: 1)) { k in
                        let left = max(Int((store.breakEnds ?? k.date).timeIntervalSince(k.date).rounded(.up)), 0)
                        Text(String(format: "%d:%02d", left / 60, left % 60)).font(.system(size: 64, weight: .light)).monospacedDigit()
                    }
                    Text("Stand up, look far away, drink some water. Your sessions keep working.").font(.system(size: 16))
                    Button { store.endBreak() } label: { Text("End the break").fontWeight(.semibold).padding(.horizontal, 20).frame(height: 38).background(.black.opacity(0.28), in: Capsule()).contentShape(Capsule()) }.buttonStyle(.plain)
                }.foregroundStyle(.white).multilineTextAlignment(.center).padding(30).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
    private static let buoy = Buoy.image(used: 0, needsYou: false, size: 120)
}

/// The next meeting and today's time at the keyboard, in the Now tab.
struct DaySection: View {
    var store: Store
    var body: some View {
        if let m = store.meetings.next(store.now), m.start.timeIntervalSince(store.now) < 12 * 3600 {
            VStack(alignment: .leading, spacing: 8) { SectionTitle("Next meeting"); Card { MeetingRow(store: store, meeting: m) } }
        }
        if store.onCall, store.quietInCalls {
            HStack {
                Text(store.held.isEmpty ? "Quiet during your call" : "Quiet during your call, \(store.held.count) waiting").foregroundStyle(Color.secondaryInk)
                Spacer()
                Button("Call ended") { store.callEnded() }
            }
        }
        HStack {
            Text("At the keyboard").foregroundStyle(Color.secondaryInk)
            Spacer()
            Text(Fmt.span(store.day.worked)).monospacedDigit()
            if let e = store.breakEnds { Button("End break, \(Fmt.span(e.timeIntervalSince(store.now))) left") { store.endBreak() } }
            else { Button("Take a break") { store.startBreak(store.rest.breakMinutes) }.keyboardShortcut("t") }
        }
    }
}
