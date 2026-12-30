import AppKit
import Combine
import IOKit.ps
import SwiftUI
import ToolboxCore

/// Keep Awake: holds public power assertions while a session runs (indefinitely, for a time, until a time, while an
/// app, a process or a download runs, or while a rule holds). Every outside effect goes through `System`.
final class AwakeTool: ObservableObject, ToolModule {
    let id = "awake"
    let model: AppModel
    weak var controller: AppController?
    var reregister: (() -> Void)?

    @Published var settings: AwakeSettings
    @Published private(set) var state: AwakeState
    /// Shown on the page when something went wrong (macOS refused, closed-lid mode failed).
    @Published var status = ""
    /// The clock (the self-test moves it forward).
    var clock: () -> Date = Date.init

    private(set) var active = false
    private(set) var hold: AwakeHold?
    /// Locked screen (from the lock/unlock notifications).
    var locked = false
    /// Rules ended by hand wait until this time before they may start again.
    private(set) var suppressed: [String: Date] = [:]
    private var download: DownloadWatch?
    private var processSource: DispatchSourceProcess?
    private var ticker: Repeater?
    private var slowTimer: Repeater?
    private var driveTimer: Repeater?
    private var lastNudge = Date.distantPast
    private var screenSaverStarted = false
    /// Connected Bluetooth devices from the last (slow) reading, and when it was asked for.
    private(set) var bluetoothNames: [String] = []
    private var bluetoothAsked = Date.distantPast
    private var reminded = false
    /// Low Power Mode at the last check (only its switching on stops a session).
    private var wasLowPower: Bool?
    /// When the user switched to another account (a timed session's clock pauses until they come back).
    private(set) var switchedAway: Date?
    private(set) var lidModeOn = false
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var powerSource: CFRunLoopSource?
    private let displayWatch = DisplayChangeWatch(settle: 0.5)
    private var reloadTask: DispatchWorkItem?
    lazy var icon = AwakeStatusItem(tool: self)

    init(model: AppModel) {
        self.model = model
        settings = model.toolSettings("awake", default: AwakeSettings())
        state = model.store.load(AwakeState.key, default: AwakeState())
    }

    var session: AwakeSession? { state.session }
    var now: Date { clock() }

    // MARK: Settings

    func save(_ s: AwakeSettings) {
        let old = settings
        settings = s
        model.saveToolSettings(id, s)
        settingsChanged(from: old)
    }

    func update(_ change: (inout AwakeSettings) -> Void) {
        var s = settings
        change(&s)
        if s != settings { save(s) }
    }

    private func saveState() { model.store.save(state, key: AwakeState.key) }

    /// Settings changed (on the page, from the menu, or in the file by the command line): the mode, the screen options
    /// and the icon follow at once.
    private func settingsChanged(from old: AwakeSettings) {
        guard active else { return }
        let modeChanged = old.mode != settings.mode
            || (settings.mode == .duration && old.durationSeconds != settings.durationSeconds)
            || (settings.mode == .until && old.deadline != settings.deadline)
        if modeChanged {
            applyMode()
        } else if old.keepScreenOn != settings.keepScreenOn, var s = state.session {
            // Flipping the screen option keeps the time left.
            s.screenOn = settings.keepScreenOn
            state.session = s
            saveState()
        }
        if old.stopBelowBattery != settings.stopBelowBattery || old.batteryLevel != settings.batteryLevel, var s = state.session, s.byHand {
            // A changed battery limit is checked again against the level now, instead of ending the session at once.
            s.startedBelowBattery = AwakeEngine.startsBelowBattery(conditions(), settings)
            state.session = s
            saveState()
        }
        if old.ownIcon != settings.ownIcon || old.iconStyle != settings.iconStyle || old.highlightIcon != settings.highlightIcon { icon.update() }
        let rulesChanged = old.rules != settings.rules || old.rulesOn != settings.rulesOn
        if rulesChanged { suppressed = [:]; refreshBluetooth(force: true) }
        if rulesChanged || old.screenSaverMinutes != settings.screenSaverMinutes
            || old.keepDrivesAwake != settings.keepDrivesAwake || old.driveInterval != settings.driveInterval || old.drives != settings.drives { updateTimers() }
        refresh()
    }

    /// The settings value was changed in the file (command line `set`): picked up after a short pause.
    func reloadFromStore() {
        reloadTask?.cancel()
        let task = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let fresh = self.model.toolSettings(self.id, default: AwakeSettings())
            if fresh != self.settings { let old = self.settings; self.settings = fresh; self.settingsChanged(from: old) }
        }
        reloadTask = task
        if System.selfTest { task.perform() } else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: task) }
    }

    // MARK: Starting and stopping the tool

    func setActive(_ on: Bool) {
        if on == active { return }
        active = on
        if on {
            settings = model.toolSettings(id, default: AwakeSettings())
            state = model.store.load(AwakeState.key, default: AwakeState())
            locked = System.selfTest ? false : AwakeTool.screenIsLocked()
            wasLowPower = System.powerState().lowPower
            switchedAway = nil
            startWatching()
            checkLidRecord()
            // The chosen mode resumes (a duration starts its full length again; a passed deadline moves 5 min ahead).
            state.session = nil
            if settings.mode.isSavedMode && settings.mode != .off {
                applyMode()
            } else if settings.startAtLaunch {
                startPreset(settings.defaultPreset, notify: false)
            }
            refreshBluetooth(force: true)
            refresh()
            updateTimers()
            icon.update()
        } else {
            stopWatching()
            endSession(reason: nil)
            icon.remove()
        }
    }

    /// Starts (or stops) the session the chosen mode stands for.
    func applyMode() {
        let (s, moved) = AwakeEngine.session(for: settings, now: now)
        if let moved {
            settings.deadline = moved
            model.saveToolSettings(id, settings)
        }
        if let s { begin(s) } else if session?.byHand ?? false { endSession(reason: .byHand) }
    }

    // MARK: Sessions

    /// Starts a session, replacing any other.
    func begin(_ new: AwakeSession, notify: Bool = true) {
        var s = new
        s.startedBelowBattery = s.byHand && AwakeEngine.startsBelowBattery(conditions(), settings)
        if state.session != nil { finish(reason: .replaced, notify: false) }
        state.session = s
        saveState()
        reminded = false
        screenSaverStarted = false
        download = s.kind == .file ? DownloadWatch(path: s.target, quiet: TimeInterval(settings.downloadQuiet), now: now) : nil
        watchProcess(s.kind == .process ? Int32(s.target) : nil)
        if settings.closedLid && !lidModeOn { setLidMode(true) }
        updateHold()
        // macOS refused (already reported).
        if state.session == nil { return }
        if notify { tell(AwakeText.started(s, now: now)) }
        model.log.log("Keep Awake: started (\(s.kind.rawValue))")
        model.recordActivity(.awakeSessions, 1)
        updateTimers()
        ui()
    }

    /// Ends the session (reason nil: quietly, e.g. the tool was switched off).
    func endSession(reason: AwakeEndReason?) {
        guard state.session != nil else { updateHold(); return }
        finish(reason: reason, notify: reason != nil)
        updateTimers()
        ui()
    }

    private func finish(reason: AwakeEndReason?, notify: Bool) {
        guard let s = state.session else { return }
        if settings.statistics { state.stats.record(now.timeIntervalSince(s.startDate), now: now) }
        if reason == .byHand && !s.byHand { suppressed[s.target] = now.addingTimeInterval(Double(ruleRearm(s.target)) * 60) }
        state.session = nil
        saveState()
        download = nil
        watchProcess(nil)
        // A session ended by itself (or by hand) goes back to off; the saved mode follows so a restart doesn't resume it.
        if reason != nil && reason != .replaced && s.byHand && settings.mode != .off {
            settings.mode = .off
            model.saveToolSettings(id, settings)
        }
        updateHold()
        if lidModeOn { setLidMode(false) }
        if notify, let r = reason, r != .replaced { tell(AwakeText.ended(r)) }
        model.log.log("Keep Awake: ended (\(reason?.rawValue ?? "quietly"))")
    }

    private func ruleRearm(_ id: String) -> Int { settings.rules.first { $0.id == id }?.rearmMinutes ?? 30 }

    /// A preset from the menu or the icon (0 = indefinitely); the choice is saved as the mode.
    func startPreset(_ seconds: Int, notify: Bool = true) {
        var s = settings
        if seconds <= 0 { s.mode = .indefinite } else { s.mode = .duration; s.setDuration(seconds) }
        settings = s
        model.saveToolSettings(id, s)
        let (session, _) = AwakeEngine.session(for: s, now: now)
        if let session { begin(session, notify: notify) }
    }

    func startIndefinitely() { startPreset(0) }

    func startUntil(_ date: Date) {
        update { $0.deadline = date.timeIntervalSince1970; $0.mode = .until }
        if session?.kind != .until { applyMode() }
    }

    func startWhile(app: AppRef) {
        setModeOffQuietly()
        begin(AwakeSession(kind: .app, started: now, screenOn: settings.keepScreenOn, target: app.bundleID, targetName: app.name))
    }

    func startWhile(pid: Int32, screen: Bool) {
        setModeOffQuietly()
        begin(AwakeSession(kind: .process, started: now, screenOn: screen, target: "\(pid)", targetName: System.processName(pid)))
    }

    func startWhile(file: String) {
        setModeOffQuietly()
        begin(AwakeSession(kind: .file, started: now, screenOn: settings.keepScreenOn, target: file, targetName: (file as NSString).lastPathComponent))
    }

    private func setModeOffQuietly() {
        if settings.mode != .off { settings.mode = .off; model.saveToolSettings(id, settings) }
    }

    /// Off: ends the session and sets the mode to off (shows in Settings at once).
    func stop() {
        if settings.mode != .off { settings.mode = .off; model.saveToolSettings(id, settings) }
        endSession(reason: .byHand)
    }

    /// The icon's click: start with the default duration, or stop.
    func toggle() { if session == nil { startPreset(settings.defaultPreset) } else { stop() } }

    func extend(by seconds: Int? = nil) {
        guard let s = session else { return startPreset(seconds ?? settings.extendMinutes * 60) }
        state.session = AwakeEngine.extend(s, by: seconds ?? settings.extendMinutes * 60, now: now)
        reminded = false
        saveState()
        updateTimers()
        ui()
    }

    func setScreenOn(_ on: Bool) { update { $0.keepScreenOn = on } }

    // MARK: What macOS is asked for

    func conditions() -> AwakeConditions {
        var c = AwakeConditions(now: now)
        let p = System.powerState()
        c.locked = locked
        c.hasBattery = p.hasBattery
        c.batteryLevel = p.level
        c.onPower = p.onPower
        c.lowPower = p.lowPower
        c.externalDisplays = System.externalDisplayCount()
        c.runningApps = System.runningAppIDs
        c.frontApp = System.frontApp?.bundleID
        c.volumes = System.mountedVolumeNames
        let need = AwakeEngine.neededKinds(settings)
        if need.contains(.usbDevice) { c.usbDevices = System.awakeUSBNames() }
        if need.contains(.bluetoothDevice) { c.bluetoothDevices = bluetoothNames }
        if need.contains(.ipAddress) || need.contains(.vpn) { (c.addresses, c.vpn) = System.awakeAddresses() }
        if need.contains(.dnsServer) { c.dnsServers = System.awakeDNSServers() }
        if need.contains(.audioOutput) || need.contains(.audioPlaying) { (c.audioOutput, c.audioPlaying) = System.awakeAudio() }
        if need.contains(.cpuAbove) { c.cpu = System.awakeCPUPercent(now: now) }
        if need.contains(.idle) { c.idleSeconds = System.idleSeconds }
        return c
    }

    /// Re-reads the Bluetooth devices when a rule needs them (at most every 30 s; off the main thread outside the
    /// self-test), then re-checks the rules.
    func refreshBluetooth(force: Bool = false) {
        guard AwakeEngine.neededKinds(settings).contains(.bluetoothDevice) else { bluetoothNames = []; return }
        guard force || now.timeIntervalSince(bluetoothAsked) >= 30 else { return }
        bluetoothAsked = now
        if System.selfTest { bluetoothNames = System.awakeBluetoothNames(); return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let names = System.awakeBluetoothNames()
            DispatchQueue.main.async {
                guard let self, names != self.bluetoothNames else { return }
                self.bluetoothNames = names
                self.refresh()
            }
        }
    }

    /// Re-checks every condition: ends a session whose condition went, starts or ends rule sessions, and adjusts what
    /// is held.
    func refresh() {
        guard active else { return }
        var c = conditions()
        c.lowPowerTurnedOn = wasLowPower == false && c.lowPower
        wasLowPower = c.lowPower
        if switchedAway != nil { return updateHold() }
        if let s = session {
            if let r = AwakeEngine.shouldEnd(s, c, settings) { endSession(reason: r) }
            else if s.kind == .process, !System.isProcessAlive(Int32(s.target) ?? 0) { endSession(reason: .processEnded) }
        }
        let rule = AwakeEngine.activeRule(settings, c, suppressedUntil: suppressed)
        if let s = session, s.kind == .rule, rule?.id != s.target {
            endSession(reason: .ruleEnded)
        }
        // A rule doesn't start below the battery limit (it would only be stopped again at once).
        if session == nil, let r = rule, !AwakeEngine.belowBatteryLimit(c, settings) {
            begin(AwakeSession(kind: .rule, started: now, screenOn: r.keepScreenOn, target: r.id, targetName: r.summary, byHand: false))
        }
        updateHold()
        ui()
    }

    /// Takes, changes or gives back the power assertions to match the session.
    func updateHold(force: Bool = false) {
        let want = AwakeEngine.hold(session, conditions(), settings)
        let have = AwakeEngine.Hold(system: hold?.system ?? false, display: hold?.display ?? false)
        guard want != have || force else { return }
        System.release(hold)
        hold = nil
        guard want.system else { return }
        hold = System.holdAwake(system: want.system, display: want.display, reason: L("Keep Awake in Grabwell Toolbox"))
        if hold == nil {
            // macOS refused: say so instead of silently showing "off".
            report(L("macOS didn't accept the request to keep the Mac awake, so it may sleep as usual."))
            if let s = state.session {
                state.session = nil
                saveState()
                if s.byHand && settings.mode != .off { settings.mode = .off; model.saveToolSettings(id, settings) }
            }
            ui()
        }
    }

    // MARK: Timers

    /// One-second ticks only while a countdown runs or a download is watched; slower checks only while needed.
    func updateTimers() {
        ticker?.invalidate(); ticker = nil
        slowTimer?.invalidate(); slowTimer = nil
        driveTimer?.invalidate(); driveTimer = nil
        guard active else { return }
        if session?.end != nil || download != nil || session?.kind == .process {
            ticker = Repeater("awake.countdown", every: 1, tolerance: 0.2) { [weak self] in self?.tick() }
        }
        let needsSlow = settings.rules.contains { $0.enabled && ($0.kind.isPolled || $0.also.contains { $0.kind.isPolled }) }
            || (session != nil && (settings.moveCursor || AwakeEngine.screenSaverMinutes(session, settings) > 0))
        if needsSlow { slowTimer = Repeater("awake.rule-checks", every: 5, tolerance: 0.2) { [weak self] in self?.slowTick() } }
        if session != nil && settings.keepDrivesAwake && !settings.drives.isEmpty {
            driveTimer = Repeater("awake.drives", every: TimeInterval(settings.driveInterval), tolerance: 0.1) { [weak self] in self?.touchDrives() }
        }
    }

    /// Every second: the countdown, the end time, reminders, a download's progress.
    func tick() {
        guard let s = session else { return updateTimers() }
        guard switchedAway == nil else { return }
        if AwakeEngine.reminderDue(s, minutes: settings.reminderMinutes, now: now) && !reminded {
            reminded = true
            System.notify(L("Keep Awake ends soon"), body: Lf(L("%@ left. Extend it from the menu bar."), AwakeDuration.label(s.remaining(at: now) ?? 0)))
        }
        if var d = download {
            let done = d.update(size: System.fileSize(d.path), now: now)
            download = d
            if done { return endSession(reason: .downloadDone) }
        }
        if let r = AwakeEngine.shouldEnd(s, conditions(), settings) { return endSession(reason: r) }
        if s.kind == .process, !System.isProcessAlive(Int32(s.target) ?? 0) { return endSession(reason: .processEnded) }
        ui()
    }

    /// Every 5 s while needed: rules on a schedule or battery level, moving the pointer, the screen saver.
    func slowTick() {
        refreshBluetooth()
        refresh()
        guard session != nil else { return }
        let idle = System.idleSeconds
        if settings.moveCursor {
            let due = settings.moveCursorWhenIdle ? idle >= Double(settings.moveCursorSeconds) : now.timeIntervalSince(lastNudge) >= Double(settings.moveCursorSeconds)
            if due && now.timeIntervalSince(lastNudge) >= Double(settings.moveCursorSeconds) { lastNudge = now; System.nudgePointer() }
        }
        let saverMinutes = AwakeEngine.screenSaverMinutes(session, settings)
        if saverMinutes > 0 {
            if idle >= Double(saverMinutes * 60) {
                if !screenSaverStarted && !(settings.screenSaverSkipRemote && System.isRemoteSession) {
                    screenSaverStarted = true
                    System.startScreenSaver()
                }
            } else { screenSaverStarted = false }
        }
    }

    func touchDrives() {
        for d in settings.drives where !System.touchDrive(d) {
            report(Lf(L("The drive “%@” couldn't be kept awake (it may be read-only or not connected)."), (d as NSString).lastPathComponent))
        }
    }

    // MARK: Watching the Mac (event-driven; nothing here runs in the self-test)

    private func startWatching() {
        guard !System.selfTest else { return System.record("awake watch") }
        let ws = NSWorkspace.shared.notificationCenter
        func on(_ c: NotificationCenter, _ n: Notification.Name, _ f: @escaping (Notification) -> Void) {
            observers.append((c, c.addObserver(forName: n, object: nil, queue: .main, using: f)))
        }
        on(ws, NSWorkspace.willSleepNotification) { [weak self] _ in self?.willSleep() }
        on(ws, NSWorkspace.didWakeNotification) { [weak self] _ in self?.updateHold(force: true); self?.refresh() }
        on(ws, NSWorkspace.sessionDidResignActiveNotification) { [weak self] _ in self?.userSwitched() }
        on(ws, NSWorkspace.sessionDidBecomeActiveNotification) { [weak self] _ in self?.userReturned() }
        for n in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
                  NSWorkspace.didActivateApplicationNotification, NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            on(ws, n) { [weak self] _ in self?.refresh() }
        }
        let dist = DistributedNotificationCenter.default()
        on(dist, Notification.Name("com.apple.screenIsLocked")) { [weak self] _ in self?.lockChanged(true) }
        on(dist, Notification.Name("com.apple.screenIsUnlocked")) { [weak self] _ in self?.lockChanged(false) }
        on(NotificationCenter.default, .NSProcessInfoPowerStateDidChange) { [weak self] _ in DispatchQueue.main.async { self?.refresh() } }
        on(NotificationCenter.default, AppModel.toolSettingsReloaded) { [weak self] _ in self?.reloadFromStore() }
        if let src = IOPSNotificationCreateRunLoopSource({ ctx in
            guard let ctx else { return }
            let tool = Unmanaged<AwakeTool>.fromOpaque(ctx).takeUnretainedValue()
            DispatchQueue.main.async { tool.powerChanged() }
        }, Unmanaged.passUnretained(self).toOpaque())?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), src, .defaultMode)
            powerSource = src
        }
        displayWatch.onSettled = { [weak self] in self?.refresh() }
        displayWatch.start()
    }

    private func stopWatching() {
        for (c, o) in observers { c.removeObserver(o) }
        observers = []
        if let src = powerSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), src, .defaultMode) }
        powerSource = nil
        displayWatch.stop()
        ticker?.invalidate(); ticker = nil
        slowTimer?.invalidate(); slowTimer = nil
        driveTimer?.invalidate(); driveTimer = nil
    }

    /// The user put the Mac to sleep: a session started by hand ends when that option is on.
    func willSleep() {
        if settings.endOnSleep, let s = session, s.byHand { endSession(reason: .sleep) }
    }

    func userSwitched() {
        if settings.endOnUserSwitch, session != nil { return endSession(reason: .userSwitch) }
        switchedAway = now
    }

    /// Back in this account: a session with a time limit carries on with the time it had left (an end time stays).
    func userReturned() {
        guard let away = switchedAway else { return }
        switchedAway = nil
        if var s = state.session, s.kind == .duration || (s.kind == .indefinite && s.end != nil), let end = s.end {
            s.end = end + now.timeIntervalSince(away)
            state.session = s
            saveState()
        }
        refresh()
        updateTimers()
    }

    func lockChanged(_ isLocked: Bool) {
        locked = isLocked
        updateHold()
    }

    /// The power source changed: rules and battery limits are checked, and the request is placed again.
    func powerChanged() {
        refresh()
        if session != nil { updateHold(force: true) }
    }

    private func watchProcess(_ pid: Int32?) {
        processSource?.cancel(); processSource = nil
        guard let pid, !System.selfTest else { return }
        let src = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        src.setEventHandler { [weak self] in
            guard let self, self.session?.kind == .process, self.session?.target == "\(pid)" else { return }
            self.endSession(reason: .processEnded)
        }
        src.resume()
        processSource = src
    }

    /// Whether the screen is locked right now (at start; afterwards the notifications keep track). Hypothesis: the
    /// session dictionary's lock flag.
    static func screenIsLocked() -> Bool {
        guard let d = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (d["CGSSessionScreenIsLocked"] as? Bool) ?? false
    }

    // MARK: Closed-lid mode (administrator password, system-wide)

    func setLidMode(_ on: Bool) {
        switch System.setSleepDisabled(on) {
        case .success:
            lidModeOn = on
            state.lidModeOn = on
            saveState()
            model.log.log("Keep Awake: closed-lid mode \(on ? "on" : "off")")
        case .failure(let e):
            if on {
                report(e.cancelled ? L("Closed-lid mode wasn't turned on (no password given). The Mac stays awake only while the lid is open.")
                                   : Lf(L("Closed-lid mode couldn't be turned on: %@"), e.message))
            } else {
                lidModeOn = false
                state.lidModeOn = false
                saveState()
                report(L("Sleep with the lid closed couldn't be turned back on. Turn closed-lid mode on and off again, or run “sudo pmset -a disablesleep 0” in Terminal."))
            }
        }
    }

    /// At start: only when the app's own record says it turned closed-lid mode on (and didn't turn it off: it quit or
    /// crashed during a session) and sleep is still off is the user offered to turn it back on. Sleep switched off by
    /// other tools is left alone.
    func checkLidRecord() {
        guard state.lidModeOn else { return }
        switch LidModeRecord.atStart(recordSaysOn: state.lidModeOn, sleepDisabled: System.isSleepDisabled) {
        case .nothing: return
        case .forgetRecord:
            state.lidModeOn = false
            saveState()
        case .offerRestore:
            if System.ask("awake-lid-restore", title: L("Your Mac is set never to sleep"),
                          text: L("Keep Awake turned closed-lid mode on and couldn't turn it off (the app quit during a session), so the Mac doesn't sleep even with the lid closed. Turn normal sleep back on? macOS asks for an administrator password."),
                          buttons: [L("Turn Sleep Back On"), L("Leave It")]) == 0 {
                lidModeOn = true
                setLidMode(false)
            } else {
                // Left as it is by choice: the Mac's setting is the user's from now on.
                state.lidModeOn = false
                saveState()
            }
        }
    }

    // MARK: Telling the user

    func tell(_ t: (title: String, body: String)) {
        if settings.notify { System.notify(t.title, body: t.body, id: "awake") }
        if !settings.sound.isEmpty { System.play(settings.sound) }
    }

    func report(_ text: String) {
        status = text
        model.log.log("Keep Awake: \(text)")
        if !System.selfTest, controller?.windows.visibleCount == 0 { System.notify(L("Keep Awake"), body: text) }
    }

    /// Refreshes the icons and anything showing the state.
    func ui() {
        icon.update()
        controller?.refreshStatusItem()
        objectWillChange.send()
    }

    // MARK: ToolModule

    var busyDescription: String? { nil }

    func menuItems() -> [NSMenuItem] { AwakeMenu.items(self, compact: settings.ownIcon) }

    func settingsContent() -> AnyView { AnyView(AwakeSettingsPage(tool: self, model: model)) }

    static func cmd(_ id: String, _ title: String) -> ShortcutCommand { ShortcutCommand(id: "awake.\(id)", title: title, owner: "awake") }
    var commands: [ShortcutCommand] {
        [AwakeTool.cmd("toggle", L("Keep awake (default duration) or allow sleep")),
         AwakeTool.cmd("screen", L("Keep the screen on, or let it sleep")),
         AwakeTool.cmd("extend", L("Add time to Keep Awake")),
         AwakeTool.cmd("screensaver", L("Start the screen saver"))]
    }

    func perform(_ commandID: String) {
        switch commandID {
        case "awake.toggle": toggle()
        case "awake.screen": setScreenOn(!settings.keepScreenOn)
        case "awake.extend": extend()
        case "awake.screensaver": System.startScreenSaver()
        default: break
        }
    }

    var openWindow: (() -> Void)? { nil }

    var menuBarText: String? {
        guard !settings.ownIcon, settings.showTimeLeft else { return nil }
        return AwakeText.short(session, now: now)
    }

    func run(_ action: String, arguments: [String]) throws -> String {
        switch action {
        case "start":
            let r: AwakeCLI.Request
            do { r = try AwakeCLI.parseStart(arguments, now: now) } catch { throw ToolError(message: error.localizedDescription) }
            let screen = r.screen ?? settings.keepScreenOn
            if r.followSettings { applyMode(); if session == nil { startIndefinitely() } }
            else if let pid = r.pid {
                guard pid != getpid() else { throw ToolError(message: AwakeCLI.ownPID.message) }
                guard System.isProcessAlive(pid) else { throw ToolError(message: AwakeCLI.noProcess.message) }
                startWhile(pid: pid, screen: screen)
            } else if let app = r.app {
                guard System.runningAppIDs.contains(app) else { throw ToolError(message: Lf(L("%@ isn't running."), app)) }
                startWhile(app: AppRef(bundleID: app, name: NSRunningApplication.runningApplications(withBundleIdentifier: app).first?.localizedName ?? app))
            } else if let f = r.file {
                guard System.fileSize(f) != nil else { throw ToolError(message: Lf(L("There is no file at %@."), f)) }
                startWhile(file: f)
            } else if let u = r.until {
                update { $0.keepScreenOn = screen }
                startUntil(u)
            } else {
                update { $0.keepScreenOn = screen }
                startPreset(r.seconds ?? 0)
            }
            return AwakeText.state(session, now: now)
        case "stop":
            do { try AwakeCLI.checkNoParameters(arguments) } catch { throw ToolError(message: error.localizedDescription) }
            stop(); return AwakeText.state(nil, now: now)
        case "toggle":
            do { try AwakeCLI.checkNoParameters(arguments) } catch { throw ToolError(message: error.localizedDescription) }
            toggle(); return AwakeText.state(session, now: now)
        case "extend":
            let words = AwakeCLI.normalise(arguments).filter { !$0.hasPrefix("-") }
            var secs: Int?
            if let w = words.first { guard let s = AwakeDuration.parse(w) else { throw ToolError(message: AwakeCLI.badTime.message) }; secs = s }
            extend(by: secs)
            return AwakeText.state(session, now: now)
        case "status":
            do { try AwakeCLI.checkNoParameters(arguments, allowed: ["--json"]) } catch { throw ToolError(message: error.localizedDescription) }
            return AwakeCLI.status(state, settings: settings, json: arguments.contains("--json"), now: now)
        default: throw ToolError(message: Lf(L("Keep Awake has no action “%@”."), action))
        }
    }

    var settingEntries: [SettingEntry] {
        let page = id, title = descriptor.name, sym = descriptor.symbol
        func e(_ a: String, _ t: String, _ k: [String] = []) -> SettingEntry { SettingEntry(id: "awake.\(a)", title: t, page: page, pageTitle: title, symbol: sym, keywords: k) }
        return [
            e("mode", L("Keep awake: mode, duration, until a time"), ["duration", "timer", "until", "indefinitely", "deadline"]),
            e("screen", L("Keep the screen on; screen off while locked"), ["display", "lock", "screen"]),
            e("presets", L("Durations in the menu and the default duration"), ["preset", "default", "duration"]),
            e("icon", L("Keep Awake menu bar icon"), ["icon", "menu bar", "countdown", "time left"]),
            e("rules", L("Rules: external display, apps, power, drives, schedule"), ["trigger", "automatic", "display", "app", "schedule", "power"]),
            e("battery", L("Stop on low battery or Low Power Mode"), ["battery", "low power"]),
            e("session", L("When sessions end"), ["sleep", "user", "switch", "launch", "start"]),
            e("notify", L("Keep Awake notifications and sounds"), ["notification", "sound", "reminder"]),
            e("extras", L("Drives, moving the pointer, screen saver"), ["drive", "disk", "cursor", "mouse", "screen saver", "idle"]),
            e("lid", L("Closed-lid mode"), ["lid", "clamshell", "closed"]),
            e("stats", L("Keep Awake statistics"), ["statistics", "history"]),
        ]
    }

    var defaultSettings: [String: Any] { JSONObject.encode(AwakeSettings()) ?? [:] }

    func resetSettings() { save(AwakeSettings()) }

    func resetStatistics() {
        state.stats = AwakeStats()
        saveState()
        objectWillChange.send()
    }
}
