import AppKit
import Combine
import SwiftUI
import ToolboxCore

/// Keep Awake's page below the tool's switch. The originals' General, Duration, Battery and Advanced tabs are cards here.
struct AwakeSettingsPage: View {
    @ObservedObject var tool: AwakeTool
    @ObservedObject var model: AppModel
    @State private var addH = 0
    @State private var addM = 45
    @State private var addS = 0
    @State private var presetError = ""
    /// Redraws the countdown once a second while the page shows.
    @State private var tick = Date()
    private let timer = Timer.publish(every: 1, tolerance: 0.3, on: .main, in: .common).autoconnect()

    func bind<T>(_ kp: WritableKeyPath<AwakeSettings, T>) -> Binding<T> {
        Binding(get: { tool.settings[keyPath: kp] }, set: { v in tool.update { $0[keyPath: kp] = v } })
    }
    func command(_ id: String) -> ShortcutCommand? { tool.commands.first { $0.id == "awake.\(id)" } }

    static let sounds = ["Basso", "Blow", "Bottle", "Frog", "Funk", "Glass", "Hero", "Morse", "Ping", "Pop", "Purr", "Sosumi", "Submarine", "Tink"]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if !tool.status.isEmpty {
                HStack {
                    Label(tool.status, systemImage: "exclamationmark.triangle").font(.callout).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button(L("Dismiss")) { tool.status = "" }.buttonStyle(.link)
                }.padding(10).background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.12)))
            }
            modeCard.anchor("awake.mode")
            screenCard.anchor("awake.screen")
            presetsCard.anchor("awake.presets")
            iconCard.anchor("awake.icon")
            rulesCard.anchor("awake.rules")
            batteryCard.anchor("awake.battery")
            sessionCard.anchor("awake.session")
            notifyCard.anchor("awake.notify")
            extrasCard.anchor("awake.extras")
            lidCard.anchor("awake.lid")
            statsCard.anchor("awake.stats")
            aboutCard
        }
        // Only a running session has a clock to redraw; otherwise the page isn't rebuilt every second.
        .onReceive(timer) { d in if tool.session != nil { tick = d } }
    }

    // MARK: Mode

    var modeCard: some View {
        Card(L("Keep awake"), symbol: "cup.and.saucer") {
            HStack {
                Image(systemName: tool.session == nil ? "moon.zzz" : "cup.and.saucer.fill").foregroundStyle(tool.session == nil ? Color.secondary : Color.accentColor)
                Text(AwakeText.state(tool.session, now: tick)).font(.callout.monospacedDigit())
                Spacer()
                if tool.session?.end != nil { Button(Lf(L("Add %@"), AwakeDuration.label(tool.settings.extendMinutes * 60))) { tool.extend() } }
                if tool.session != nil { Button(L("Allow Sleep")) { tool.stop() } }
            }
            Picker(L("Mode"), selection: Binding(get: { tool.settings.mode }, set: { v in tool.update { $0.mode = v } })) {
                ForEach(AwakeModeKind.chosen, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            if tool.settings.mode == .duration {
                HStack(spacing: 16) {
                    Stepper(Lf(L("%d h"), tool.settings.hours), value: bind(\.hours), in: 0...999)
                    Stepper(Lf(L("%d min"), tool.settings.minutes), value: bind(\.minutes), in: 0...59)
                    Spacer()
                }
                Text(L("Changing the time starts the countdown again. At the end the Mac follows its normal sleep settings."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if tool.settings.mode == .until {
                DatePicker(L("Until"), selection: Binding(get: { tool.settings.deadlineDate ?? Date().addingTimeInterval(3600) },
                                                          set: { d in tool.update { $0.deadline = d.timeIntervalSince1970 } }),
                           in: Date()..., displayedComponents: [.date, .hourAndMinute])
                    .fixedSize()
            }
            HStack {
                Text(L("Shortcut to start or stop")).font(.callout)
                Spacer()
                if let c = command("toggle") { ShortcutField(model: model, command: c) }
            }
            Text(L("Also from the menu bar: While an App Runs ends when that app quits; While a File Downloads ends when the file is complete."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    var screenCard: some View {
        Card(L("Screen"), symbol: "display") {
            Toggle(L("Keep the screen on"), isOn: bind(\.keepScreenOn))
            Text(L("Off: the Mac stays awake but the display may still sleep (and the screen saver may start)."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Toggle(L("Allow the screen to turn off while locked"), isOn: bind(\.allowScreenOffWhileLocked))
                .disabled(!tool.settings.keepScreenOn)
            HStack {
                Text(L("Shortcut to keep the screen on or let it sleep")).font(.callout)
                Spacer()
                if let c = command("screen") { ShortcutField(model: model, command: c) }
            }
        }
    }

    // MARK: Presets

    var presetsCard: some View {
        Card(L("Durations in the menu"), symbol: "list.bullet") {
            Text(L("The default duration is used when you click the menu bar icon.")).font(.caption).foregroundStyle(.secondary)
            ForEach(tool.settings.presets, id: \.self) { p in
                HStack {
                    Text(AwakeDuration.label(p))
                    if p == tool.settings.defaultPreset { Badge(text: L("Default")) }
                    Spacer()
                    if p != tool.settings.defaultPreset { Button(L("Set Default")) { tool.update { $0.defaultPreset = p } }.buttonStyle(.link) }
                    if p > 0 {
                        Button { tool.update { s in s.presets.removeAll { $0 == p }; if s.defaultPreset == p { s.defaultPreset = 0 } } } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless).accessibilityLabel(Lf(L("Remove %@"), AwakeDuration.label(p)))
                    }
                }.font(.callout)
            }
            ViewThatFits(in: .horizontal) {
                HStack { addFields; addButton }
                VStack(alignment: .leading) { addFields; addButton }
            }
            if !presetError.isEmpty { Text(presetError).font(.caption).foregroundStyle(.red) }
            HStack {
                Button(L("Reset Durations…")) {
                    if System.ask("awake-reset-presets", title: L("Reset the durations?"), text: L("Do you really want to reset the durations to the default values?"),
                                  buttons: [L("Reset"), L("Cancel")]) == 0 {
                        tool.update { $0.presets = AwakeDuration.defaultPresets; $0.defaultPreset = 0 }
                    }
                }
                Spacer()
                Stepper(Lf(L("“Add” in the menu adds %d min"), tool.settings.extendMinutes), value: bind(\.extendMinutes), in: AwakeSettings.extendRange, step: 5)
            }
        }
    }

    var addFields: some View {
        HStack(spacing: 10) {
            Stepper(Lf(L("%d h"), addH), value: $addH, in: 0...99).fixedSize()
            Stepper(Lf(L("%d min"), addM), value: $addM, in: 0...59).fixedSize()
            Stepper(Lf(L("%d s"), addS), value: $addS, in: 0...59).fixedSize()
        }
    }

    var addButton: some View {
        Button(L("Add Duration")) {
            do {
                let list = try AwakeDuration.add(hours: addH, minutes: addM, seconds: addS, to: tool.settings.presets)
                tool.update { $0.presets = list }
                presetError = ""
            } catch { presetError = error.localizedDescription }
        }
    }

    // MARK: Menu bar icon

    var iconCard: some View {
        Card(L("Menu bar"), symbol: "menubar.rectangle") {
            Toggle(L("Show Keep Awake's own icon in the menu bar"), isOn: bind(\.ownIcon))
            Text(L("Click it to keep awake with the default duration or to allow sleep; right-click (or ⌃-click) for the menu. Without it, Keep Awake is in the Grabwell Toolbox menu."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Picker(L("Icon"), selection: bind(\.iconStyle)) {
                ForEach(AwakeIconStyle.allCases, id: \.self) { s in Label(s.title, systemImage: s.symbols.on).tag(s) }
            }.disabled(!tool.settings.ownIcon).fixedSize()
            Toggle(L("Show the time left next to the icon"), isOn: bind(\.showTimeLeft))
            Toggle(L("Dim the icon while the Mac may sleep"), isOn: bind(\.highlightIcon)).disabled(!tool.settings.ownIcon)
        }
    }

    // MARK: Rules

    var rulesCard: some View {
        Card(L("Rules"), symbol: "wand.and.stars") {
            Toggle(L("Keep awake by itself while a rule applies"), isOn: bind(\.rulesOn))
            Text(L("The first rule that applies (top to bottom) starts keeping awake; it stops when the rule no longer applies. A session you start yourself always wins."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ForEach(Array(tool.settings.rules.enumerated()), id: \.element.id) { i, r in
                AwakeRuleRow(rule: Binding(get: { tool.settings.rules.indices.contains(i) ? tool.settings.rules[i] : r },
                                           set: { v in tool.update { if $0.rules.indices.contains(i) { $0.rules[i] = v } } }),
                             canMoveUp: i > 0, canMoveDown: i < tool.settings.rules.count - 1,
                             move: { d in tool.update { s in let j = i + d; guard s.rules.indices.contains(j) else { return }; s.rules.swapAt(i, j) } },
                             remove: { tool.update { $0.rules.removeAll { $0.id == r.id } } })
                    .disabled(!tool.settings.rulesOn)
            }
            Menu(L("Add Rule")) {
                ForEach(AwakeRuleKind.allCases, id: \.self) { k in
                    Button(k.title) { tool.update { $0.rules.append(AwakeRule(kind: k)) } }
                }
            }.fixedSize()
        }
    }

    // MARK: Battery

    var batteryCard: some View {
        let hasBattery = System.powerState().hasBattery
        return Card(L("Battery"), symbol: "battery.50") {
            if !hasBattery {
                Label(L("This Mac has no battery, so the battery limit doesn't apply."), systemImage: "info.circle").font(.caption).foregroundStyle(.secondary)
            }
            Group {
                Toggle(Lf(L("Stop when the battery goes below %d %%"), AwakeEngine.batteryLimit(tool.settings)), isOn: bind(\.stopBelowBattery))
                Slider(value: Binding(get: { Double(AwakeEngine.batteryLimit(tool.settings)) }, set: { v in tool.update { $0.batteryLevel = Int(v) } }),
                       in: Double(AwakeSettings.batteryRange.lowerBound)...Double(AwakeSettings.batteryRange.upperBound), step: 5)
                    .disabled(!tool.settings.stopBelowBattery)
                Text(L("Only on battery. A session you start at or below the level isn't stopped by it; changing the level checks it again against the battery now."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }.disabled(!hasBattery)
            // Some Macs without a battery have Low Power Mode too, and macOS doesn't say which: it stays available.
            Toggle(L("Stop when Low Power Mode turns on"), isOn: bind(\.stopOnLowPower))
            Text(L("Only the moment it turns on: a session started while it's already on keeps running."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Button(L("Battery Settings…")) { System.open(.battery) }.buttonStyle(.link)
        }
    }

    // MARK: Sessions

    var sessionCard: some View {
        Card(L("Starting and ending"), symbol: "power") {
            Toggle(Lf(L("Start keeping awake when %@ opens (default duration)"), AppInfo.name), isOn: bind(\.startAtLaunch))
                .fixedSize(horizontal: false, vertical: true)
            Toggle(L("End a session I started when I put the Mac to sleep"), isOn: bind(\.endOnSleep))
            Toggle(L("End when I switch to another user"), isOn: bind(\.endOnUserSwitch))
            Text(L("Otherwise a session with a time limit pauses while you're away and carries on with the time it had left."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Stepper(Lf(L("A download counts as finished when its size stays the same for %d s"), tool.settings.downloadQuiet),
                    value: bind(\.downloadQuiet), in: AwakeSettings.downloadQuietRange, step: 5)
            Text(L("The mode you choose is kept: after quitting or a restart, Indefinitely carries on, a duration starts its full length again and an end time carries on (five minutes more if it has passed)."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Notifications

    var notifyCard: some View {
        Card(L("Notifications and sounds"), symbol: "bell") {
            Toggle(L("Tell me when keeping awake starts and ends"), isOn: bind(\.notify))
            Picker(L("Sound"), selection: bind(\.sound)) {
                Text(L("None")).tag("")
                ForEach(AwakeSettingsPage.sounds, id: \.self) { Text($0).tag($0) }
            }.fixedSize()
            Stepper(tool.settings.reminderMinutes == 0 ? L("No reminder before a timed session ends")
                                                       : Lf(L("Remind me %d min before the end"), tool.settings.reminderMinutes),
                    value: bind(\.reminderMinutes), in: 0...120, step: 5)
            Button(L("Notification Settings…")) { System.open(.notifications) }.buttonStyle(.link)
        }
    }

    // MARK: Extras

    var extrasCard: some View {
        Card(L("While keeping awake"), symbol: "slider.horizontal.3") {
            Toggle(L("Keep external drives from sleeping"), isOn: bind(\.keepDrivesAwake))
            if tool.settings.keepDrivesAwake {
                ForEach(tool.settings.drives, id: \.self) { d in
                    HStack {
                        Label((d as NSString).lastPathComponent, systemImage: "externaldrive")
                        Spacer()
                        Button { tool.update { $0.drives.removeAll { $0 == d } }; System.removeDriveMarker(d) } label: { Image(systemName: "minus.circle") }.buttonStyle(.borderless)
                    }.font(.callout)
                }
                HStack {
                    Button(L("Add Drive…")) { addDrive() }
                    Stepper(Lf(L("Every %d s"), tool.settings.driveInterval), value: bind(\.driveInterval), in: AwakeSettings.driveIntervalRange, step: 10)
                }
                Text(L("A tiny hidden file at the top of the drive is written at that interval, so spinning disks don't stop."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            Toggle(L("Move the pointer a little so apps don't show you as away"), isOn: bind(\.moveCursor))
            if tool.settings.moveCursor {
                Picker(L("When"), selection: bind(\.moveCursorWhenIdle)) {
                    Text(L("After this long without input")).tag(true)
                    Text(L("At this interval")).tag(false)
                }.fixedSize()
                Stepper(Lf(L("%d s"), tool.settings.moveCursorSeconds), value: bind(\.moveCursorSeconds), in: AwakeSettings.moveCursorRange, step: 10)
                if model.status(.accessibility) != .granted {
                    Label(L("Moving the pointer needs Accessibility; without it macOS is only told you are active."), systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
            }
            Divider()
            Stepper(tool.settings.screenSaverMinutes == 0 ? L("Don't start the screen saver")
                                                          : Lf(L("Start the screen saver after %d min without input"), tool.settings.screenSaverMinutes),
                    value: bind(\.screenSaverMinutes), in: 0...240)
            Toggle(L("Not while the screen is shared or used remotely"), isOn: bind(\.screenSaverSkipRemote)).disabled(tool.settings.screenSaverMinutes == 0)
            HStack {
                Text(L("Shortcut to start the screen saver")).font(.callout)
                Spacer()
                if let c = command("screensaver") { ShortcutField(model: model, command: c) }
            }
            Text(L("If “Require password” in Lock Screen settings is set to Immediately, the screen saver also locks the Mac. There is no other public way for an app to lock the screen."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    func addDrive() {
        if System.selfTest { return }
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.directoryURL = URL(fileURLWithPath: "/Volumes")
        p.message = L("Choose a drive (its top folder).")
        if p.runModal() == .OK, let u = p.url { tool.update { if !$0.drives.contains(u.path) { $0.drives.append(u.path) } } }
    }

    // MARK: Closed lid

    var lidCard: some View {
        Card(L("Closed-lid mode"), symbol: "laptopcomputer") {
            Toggle(L("Keep a MacBook awake with the lid closed while keeping awake"), isOn: bind(\.closedLid))
            Text(L("Normal keeping awake stops when you close the lid. This mode turns sleep off for the whole Mac while a session runs and back on when it ends; macOS asks for an administrator password each time. On Apple silicon the built-in display stays off with the lid closed. Watch the temperature in a bag."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text(L("You don't need it with a power adapter, an external display and a keyboard connected: macOS keeps the Mac awake with the lid closed by itself."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if tool.lidModeOn { Label(L("Sleep is off for the whole Mac right now."), systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange) }
        }
    }

    // MARK: Statistics

    var statsCard: some View {
        Card(L("Statistics"), symbol: "chart.bar") {
            Toggle(L("Keep statistics (on this Mac only)"), isOn: bind(\.statistics))
            let st = tool.state.stats
            if st.sessions > 0 {
                Text(Lf(L("%d sessions, %@ in all, longest %@"), st.sessions,
                            AwakeDuration.label(Int(st.totalSeconds) / 60 * 60), AwakeDuration.label(Int(st.longestSeconds) / 60 * 60)))
                    .font(.callout)
            } else {
                Text(L("No sessions recorded yet.")).font(.caption).foregroundStyle(.secondary)
            }
            if let s = tool.session {
                Text(Lf(L("This session: %@ so far"), AwakeDuration.clock(Int(tick.timeIntervalSince(s.startDate))))).font(.caption.monospacedDigit())
            }
            Button(L("Reset Statistics")) { tool.resetStatistics() }.disabled(st.sessions == 0)
        }
    }

    var aboutCard: some View {
        Card(L("How it works"), symbol: "info.circle") {
            Text(L("Keep Awake only asks macOS to stay awake while a session runs; it doesn't change your power settings and needs no password (except closed-lid mode). The same can be done in Terminal with “caffeinate”."))
                .font(.caption).fixedSize(horizontal: false, vertical: true)
            Text(Lf(L("From scripts: %1$@ run awake start 1h30m (or --until 18:30, --screen, --pid 123, --parent, --app com.apple.Safari, --file <path>), stop, toggle, extend 30m, status. Links: %2$@://run/awake/start?minutes=30&screen=1."), AppInfo.cliName, AppInfo.scheme))
                .font(.caption).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button(L("Reset Settings…")) {
                    if System.ask("awake-reset", title: L("Reset Keep Awake settings?"), text: L("Statistics stay."), buttons: [L("Reset"), L("Cancel")]) == 0 { tool.resetSettings() }
                }
            }
        }
    }
}

/// One rule: what it watches, its options, order and removal.
struct AwakeRuleRow: View {
    @Binding var rule: AwakeRule
    let canMoveUp: Bool
    let canMoveDown: Bool
    let move: (Int) -> Void
    let remove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Toggle(isOn: $rule.enabled) { Text(rule.summary).font(.callout.bold()) }
                Spacer()
                Button { move(-1) } label: { Image(systemName: "chevron.up") }.buttonStyle(.borderless).disabled(!canMoveUp).accessibilityLabel(L("Move up"))
                Button { move(1) } label: { Image(systemName: "chevron.down") }.buttonStyle(.borderless).disabled(!canMoveDown).accessibilityLabel(L("Move down"))
                Button(action: remove) { Image(systemName: "trash") }.buttonStyle(.borderless).accessibilityLabel(L("Remove rule"))
            }
            AwakeConditionFields(rule: $rule)
            ForEach(Array(rule.also.enumerated()), id: \.element.id) { i, sub in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Picker(L("Join"), selection: $rule.matchAny) {
                            Text(L("and")).tag(false)
                            Text(L("or")).tag(true)
                        }.labelsHidden().fixedSize().disabled(i > 0)
                        Text(sub.condition).font(.callout).lineLimit(2)
                        Spacer()
                        Button { rule.also.removeAll { $0.id == sub.id } } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless).accessibilityLabel(L("Remove condition"))
                    }
                    AwakeConditionFields(rule: Binding(get: { rule.also.indices.contains(i) ? rule.also[i] : sub },
                                                       set: { v in if rule.also.indices.contains(i) { rule.also[i] = v } }))
                }.padding(.leading, 16)
            }
            Menu(L("Add Condition")) {
                ForEach(AwakeRuleKind.allCases, id: \.self) { k in Button(k.title) { rule.also.append(AwakeRule(kind: k)) } }
            }.fixedSize().font(.caption)
            HStack(spacing: 16) {
                Toggle(L("Keep the screen on"), isOn: $rule.keepScreenOn)
                if rule.kind != .onPower { Toggle(L("Only on power"), isOn: $rule.onlyOnPower) }
            }.font(.caption)
            Stepper(Lf(L("After I end it by hand, wait %d min before it applies again"), rule.rearmMinutes), value: $rule.rearmMinutes, in: 0...600, step: 5)
                .font(.caption)
            Stepper(rule.screenSaverMinutes < 0 ? L("Screen saver: as in Extras") : rule.screenSaverMinutes == 0 ? L("Screen saver: never")
                        : Lf(L("Screen saver after %d min idle"), rule.screenSaverMinutes),
                    value: $rule.screenSaverMinutes, in: -1...120)
                .font(.caption)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
    }
}

/// The options of one condition (a rule's own, or one joined to it).
struct AwakeConditionFields: View {
    @Binding var rule: AwakeRule

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch rule.kind {
            case .appRunning, .appFront:
                Menu(rule.app?.name ?? L("Choose App")) {
                    let running = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.sorted { ($0.localizedName ?? "") < ($1.localizedName ?? "") }
                    ForEach(running, id: \.processIdentifier) { a in
                        Button(a.localizedName ?? "?") { rule.app = AppRef(bundleID: a.bundleIdentifier ?? "", name: a.localizedName ?? "?") }
                    }
                }.fixedSize()
            case .batteryAbove:
                Stepper(Lf(L("Above %d %%"), rule.level), value: $rule.level, in: 5...95, step: 5)
            case .cpuAbove:
                Stepper(Lf(L("Above %d %%"), rule.level), value: $rule.level, in: 5...95, step: 5)
            case .driveMounted:
                TextField(L("Drive name"), text: $rule.volume).frame(maxWidth: 240)
            case .usbDevice, .bluetoothDevice, .audioOutput:
                TextField(L("Part of the device's name"), text: $rule.device).frame(maxWidth: 240)
            case .ipAddress, .dnsServer:
                TextField(L("192.168.1.0/24, 10.0.0.5-20, 172.16.*"), text: $rule.addresses).frame(maxWidth: 320)
            case .idle:
                HStack {
                    Picker(L("Idle"), selection: $rule.idleMore) {
                        Text(L("Idle for more than")).tag(true)
                        Text(L("Used within the last")).tag(false)
                    }.labelsHidden().fixedSize()
                    Stepper(Lf(L("%d min"), rule.idleMinutes), value: $rule.idleMinutes, in: 1...240).fixedSize()
                }
            case .schedule:
                HStack(spacing: 4) {
                    ForEach(1...7, id: \.self) { d in
                        Toggle(AwakeSchedule.dayNames()[d - 1], isOn: Binding(get: { rule.days.contains(d) }, set: { on in
                            if on { if !rule.days.contains(d) { rule.days.append(d); rule.days.sort() } } else { rule.days.removeAll { $0 == d } }
                        })).toggleStyle(.button).controlSize(.small)
                    }
                }
                HStack {
                    Stepper(Lf(L("From %@"), AwakeSchedule.time(rule.startMinute)), value: $rule.startMinute, in: 0...(24 * 60 - 15), step: 15).fixedSize()
                    Stepper(Lf(L("to %@"), AwakeSchedule.time(rule.endMinute)), value: $rule.endMinute, in: 0...(24 * 60 - 15), step: 15).fixedSize()
                }
            case .externalDisplay, .onPower, .vpn, .audioPlaying:
                EmptyView()
            }
            Toggle(L("Reverse: when this is not so"), isOn: $rule.reverse).font(.caption)
        }
    }
}
