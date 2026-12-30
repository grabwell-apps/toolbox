import AppKit
import ToolboxCore

extension SelfTest {
    /// Keep Awake off screen: power requests, the power source, apps, processes, files, the screen saver and the admin
    /// prompt are all stand-ins recorded by `System`; the clock is moved by hand.
    static func awakeChecks(_ model: AppModel, _ c: AppController, _ tool: AwakeTool, _ sc: Scratch) {
        System.resetRecorded()
        var t = Date(timeIntervalSince1970: 1_799_229_600)
        tool.clock = { t }
        System.stubPower = PowerState(hasBattery: true, level: 80, onPower: true, lowPower: false)
        System.stubRunningApps = []
        System.stubExternalDisplays = 0
        _ = model.setEnabled("awake", true)
        c.syncTools()
        tool.icon.update()
        check(tool.active && tool.session == nil && tool.hold == nil, "Keep Awake is on by default and keeps nothing awake until asked")
        check(System.didRecord("awake icon cup.and.saucer"), "its own menu bar icon shows the off state")

        // The icon's click: the default duration (indefinitely).
        tool.toggle()
        check(tool.session?.kind == .indefinite && System.didRecord("awake hold system=true display=false"), "clicking the icon keeps the Mac awake (the screen may sleep)")
        check(tool.settings.mode == .indefinite, "the choice is saved as the mode, so Settings shows it")
        check(System.didRecord("notify Preventing sleep"), "a notification says keeping awake started")
        check(tool.icon.shownSymbol == "cup.and.saucer.fill" && tool.icon.shownTooltip.contains("allow sleep"), "the icon and tooltip show it is on")
        System.resetRecorded()
        tool.setScreenOn(true)
        check(System.didRecord("awake hold system=true display=true"), "Keep Screen On adds the display request")
        tool.lockChanged(true)
        check(tool.hold?.display == false, "locking lets the screen turn off (the default)")
        tool.lockChanged(false)
        check(tool.hold?.display == true, "unlocking keeps the screen on again")
        tool.update { $0.allowScreenOffWhileLocked = false }
        tool.lockChanged(true)
        check(tool.hold?.display == true, "with that option off the screen stays on while locked")
        tool.lockChanged(false)

        // Presets and the countdown.
        tool.startPreset(1800)
        check(tool.session?.kind == .duration && tool.session?.remaining(at: t) == 1800, "a preset starts a timed session")
        check(tool.settings.mode == .duration && tool.settings.minutes == 30 && tool.settings.hours == 0, "the preset shows in Settings")
        check(tool.menuBarText == nil && tool.icon.shownTitle == "30:00", "the time left shows next to Keep Awake's own icon")
        tool.update { $0.ownIcon = false }
        check(tool.menuBarText == "30:00", "without its own icon, the app's icon shows the time left")
        check(AwakeMenu.items(tool, compact: false).contains { $0.title == L("Keep Awake For") }, "the full menu is in the app's menu then")
        tool.update { $0.ownIcon = true }
        check(tool.menuItems().count == 2, "with its own icon the app's menu keeps a short section")
        t = t.addingTimeInterval(600)
        tool.setScreenOn(false)
        check(tool.session?.remaining(at: t) == 1200 && tool.session?.screenOn == false, "flipping Keep Screen On keeps the time left")
        tool.update { $0.minutes = 45 }
        check(tool.session?.remaining(at: t) == 2700, "changing the minutes starts the countdown again")
        tool.extend()
        check(tool.session?.remaining(at: t) == 4500, "Add 30 minutes extends the session")
        tool.update { $0.reminderMinutes = 5 }
        System.resetRecorded()
        t = t.addingTimeInterval(4300)
        tool.tick()
        check(System.didRecord("notify Keep Awake ends soon"), "a reminder comes before the end")
        t = t.addingTimeInterval(201)
        tool.tick()
        check(tool.session == nil && System.didRecord("awake release") && System.didRecord("notify Allowing sleep"), "at the end it allows sleep and says so")
        check(tool.settings.mode == .off, "after the time is up the mode is off")
        check(tool.state.stats.sessions >= 2, "statistics count the sessions")
        tool.update { $0.reminderMinutes = 0; $0.sound = "Glass" }

        // Until a time, and resuming after a restart.
        tool.startUntil(t.addingTimeInterval(3600))
        check(tool.session?.kind == .until && System.didRecord("sound Glass"), "until a date and time (with the chosen sound)")
        tool.update { $0.sound = "" }
        _ = model.setEnabled("awake", false)
        check(tool.hold == nil && tool.icon.item == nil, "switching the tool off gives the request back and removes the icon")
        _ = model.setEnabled("awake", true)
        check(tool.session?.kind == .until && tool.session?.remaining(at: t) == 3600, "the chosen mode resumes after a restart")
        _ = model.setEnabled("awake", false)
        t = t.addingTimeInterval(7200)
        _ = model.setEnabled("awake", true)
        check(tool.session?.remaining(at: t) == 300, "an end time that has passed becomes five minutes from now")
        tool.stop()
        let items = AwakeMenu.items(tool, compact: false)
        check(items.first { $0.title == L("Off") }?.state == .on, "the menu ticks Off")
        check(items.first { $0.title == L("Keep Screen On") }?.isEnabled == false, "the screen options are greyed while off")
        check(items.first { $0.title.hasPrefix(L("Indefinitely")) }?.title == L("Indefinitely") + " " + L("(Default)"), "the default duration is marked (Default)")
        check(items.contains { $0.isAlternate && $0.title == Lf(L("Set %@ as Default"), L("Indefinitely")) }, "⌥ shows Set … as Default")
        tool.startPreset(600)
        let sub = AwakeMenu.items(tool, compact: false).first { $0.title == L("Keep Awake For") }?.submenu
        check(sub?.items.first { $0.title == AwakeDuration.label(600) }?.state == .on, "the running duration is ticked")
        if let set = sub?.items.first(where: { $0.isAlternate && $0.title == Lf(L("Set %@ as Default"), AwakeDuration.label(900)) }) as? ClosureMenuItem {
            set.fire()
        }
        check(tool.settings.defaultPreset == 900, "Set 15 minutes as Default")
        check((try? tool.run("stop", arguments: ["colour=red"])) == nil && tool.session != nil, "an unknown parameter is reported and doesn't stop the session")
        tool.update { $0.defaultPreset = 0 }
        tool.stop()
        check(AwakeStatusItem.opensMenu(rightClick: false, flags: .option) && AwakeStatusItem.opensMenu(rightClick: false, flags: .control)
              && AwakeStatusItem.opensMenu(rightClick: true, flags: []) && !AwakeStatusItem.opensMenu(rightClick: false, flags: []),
              "⌥-click, ⌃-click and right-click open the icon's menu; a plain click toggles")

        // macOS refuses.
        System.stubRefuseAssertion = true
        tool.startIndefinitely()
        check(tool.session == nil && tool.status.contains("didn't accept") && tool.settings.mode == .off, "when macOS refuses, the user is told instead of a silent off")
        System.stubRefuseAssertion = false
        tool.status = ""

        // Battery and Low Power Mode.
        tool.update { $0.stopBelowBattery = true; $0.batteryLevel = 50 }
        tool.startIndefinitely()
        System.stubPower = PowerState(hasBattery: true, level: 40, onPower: false, lowPower: false)
        tool.powerChanged()
        check(tool.session == nil, "on battery below the limit it stops")
        tool.startIndefinitely()
        tool.refresh()
        check(tool.session != nil, "a session started by hand below the limit is kept")
        tool.stop()
        System.stubPower = PowerState(hasBattery: true, level: 60, onPower: false, lowPower: false)
        tool.startIndefinitely()
        tool.update { $0.batteryLevel = 70 }
        check(tool.session != nil, "raising the limit above the level now checks it again instead of stopping the session")
        System.stubPower.level = 50
        tool.update { $0.batteryLevel = 40 }
        System.stubPower.level = 35
        tool.powerChanged()
        check(tool.session == nil, "the new limit applies from then on")
        System.stubPower = PowerState()
        tool.update { $0.stopBelowBattery = false; $0.stopOnLowPower = true }
        tool.startIndefinitely()
        System.stubPower.lowPower = true
        tool.refresh()
        check(tool.session == nil, "Low Power Mode stops it")
        tool.startIndefinitely()
        tool.refresh()
        check(tool.session != nil, "a session started while Low Power Mode is already on keeps running")
        tool.stop()
        System.stubPower = PowerState()
        tool.refresh()
        tool.update { $0.stopOnLowPower = false }

        // While an app, a process or a download runs.
        System.stubRunningApps = ["com.example.player"]
        tool.startWhile(app: AppRef(bundleID: "com.example.player", name: "Player"))
        check(tool.session?.kind == .app && AwakeText.state(tool.session, now: t).contains("Player"), "while an app runs")
        System.stubRunningApps = []
        tool.refresh()
        check(tool.session == nil, "it ends when the app quits")
        System.stubAlivePIDs = [4242]
        _ = try? tool.run("start", arguments: ["arg00=--pid", "arg01=4242"])
        check(tool.session?.kind == .process && tool.session?.target == "4242", "--pid keeps awake while a process runs")
        System.stubAlivePIDs = []
        tool.tick()
        check(tool.session == nil, "it ends when the process ends")
        check((try? tool.run("start", arguments: ["arg00=--pid", "arg01=999"])) == nil, "a process that isn't running is refused")
        check((try? tool.run("start", arguments: ["arg00=--pid", "arg01=\(getpid())"])) == nil, "our own process ID is refused")
        let file = "/tmp/toolbox-selftest.download"
        System.stubFileSizes[file] = 100
        tool.startWhile(file: file)
        check(tool.session?.kind == .file, "while a file downloads")
        t = t.addingTimeInterval(5); tool.tick()
        check(tool.session != nil, "still downloading")
        System.stubFileSizes[file] = nil
        t = t.addingTimeInterval(1); tool.tick()
        check(tool.session == nil, "it ends when the download is complete")

        // Sleep and user switching.
        tool.update { $0.endOnSleep = true; $0.endOnUserSwitch = true }
        tool.startIndefinitely(); tool.willSleep()
        check(tool.session == nil, "putting the Mac to sleep ends a session started by hand (option)")
        tool.startIndefinitely(); tool.userSwitched()
        check(tool.session == nil, "switching to another user ends it (option)")
        tool.update { $0.endOnSleep = false; $0.endOnUserSwitch = false }
        tool.startIndefinitely(); tool.willSleep()
        check(tool.session != nil, "without the option a session carries on after sleep")
        tool.stop()
        tool.startPreset(600)
        tool.userSwitched()
        t = t.addingTimeInterval(900); tool.tick()
        check(tool.session != nil, "while switched to another user the countdown pauses")
        tool.userReturned()
        check(tool.session?.remaining(at: t) == 600, "back again, it carries on with the time it had left")
        tool.stop()

        // Rules.
        var rule = AwakeRule(id: "r1", kind: .externalDisplay)
        rule.rearmMinutes = 10
        tool.update { $0.rules = [rule] }
        System.stubExternalDisplays = 1
        tool.refresh()
        check(tool.session?.kind == .rule && tool.session?.byHand == false, "a rule keeps awake while an external display is connected")
        System.stubExternalDisplays = 0
        tool.refresh()
        check(tool.session == nil, "and stops when it is disconnected")
        System.stubExternalDisplays = 1
        tool.refresh()
        tool.stop()
        tool.refresh()
        check(tool.session == nil, "ended by hand, the rule waits before it applies again")
        t = t.addingTimeInterval(601)
        tool.refresh()
        check(tool.session?.kind == .rule, "after the wait it applies again")
        tool.startPreset(600)
        check(tool.session?.kind == .duration, "a session started by hand wins over a rule")
        System.stubExternalDisplays = 0
        tool.update { $0.rules = [] }
        tool.stop()
        awakeRoundAChecks(tool)

        // Command line and links.
        _ = try? tool.run("start", arguments: ["arg00=1h30m", "arg01=--screen"])
        check(tool.session?.remaining(at: t) == 5400 && tool.session?.screenOn == true, "run awake start 1h30m --screen")
        check((try? tool.run("status", arguments: []))?.contains("remaining") == true, "run awake status")
        _ = try? tool.run("extend", arguments: ["arg00=10m"])
        check(tool.session?.remaining(at: t) == 6000, "run awake extend 10m")
        _ = try? tool.run("stop", arguments: [])
        check(tool.session == nil, "run awake stop")
        check((try? tool.run("start", arguments: ["arg00=--until", "arg01=2020-01-01 10:00"])) == nil && tool.session == nil,
              "an end time already passed is refused and nothing is kept awake")
        tool.setScreenOn(false)
        model.settings.allowURLActions = true
        c.handleURL(URL(string: "\(AppInfo.scheme)://run/awake/start?minutes=15")!)
        check(tool.session?.remaining(at: t) == 900, "a link keeps awake for 15 minutes")
        c.handleURL(URL(string: "\(AppInfo.scheme)://run/awake/toggle")!)
        check(tool.session == nil, "a link toggles it off")
        func cli(_ a: [String]) -> CLIRunner.Outcome {
            guard let inv = try? CLIParser.parse(a + ["--domain", sc.suite]) else { return .init(output: "parse error", code: 2) }
            return CLIRunner.run(inv)
        }
        let st = cli(["run", "awake", "status"])
        check(st.output.hasPrefix("Off"), "the command line reads the state without the app: \(st.output)")
        let bad = cli(["run", "awake", "start", "soon"])
        check(bad.code == 1 && bad.output.contains("time limit"), "a bad time limit fails with a message and a non-zero exit")
        System.resetRecorded()
        _ = cli(["run", "awake", "start", "--parent"])
        check(System.recorded.contains { $0.hasPrefix("open \(AppInfo.scheme)://run/awake/start") && $0.contains("--pid") }, "--parent is sent as the shell's process ID")

        // While keeping awake: drives, the pointer, the screen saver.
        tool.update { $0.moveCursor = true; $0.moveCursorSeconds = 10; $0.screenSaverMinutes = 1; $0.keepDrivesAwake = true; $0.drives = ["/Volumes/Backup"] }
        tool.startIndefinitely()
        System.resetRecorded()
        System.stubIdleSeconds = 120
        t = t.addingTimeInterval(20)
        tool.slowTick()
        check(System.didRecord("nudge pointer") && System.didRecord("screen saver"), "idle: the pointer is nudged and the screen saver starts")
        tool.touchDrives()
        check(System.didRecord("touch drive Backup"), "chosen drives are kept from sleeping")
        System.resetRecorded()
        System.stubRemoteSession = true
        System.stubIdleSeconds = 0; tool.slowTick()
        System.stubIdleSeconds = 120; tool.slowTick()
        check(!System.didRecord("screen saver"), "no screen saver while the screen is shared")
        System.stubRemoteSession = false
        System.stubIdleSeconds = 0
        tool.stop()
        tool.update { $0.moveCursor = false; $0.screenSaverMinutes = 0; $0.keepDrivesAwake = false; $0.drives = [] }

        // Closed-lid mode: an administrator prompt when a session starts and when it ends.
        tool.update { $0.closedLid = true }
        System.resetRecorded()
        tool.startIndefinitely()
        check(System.didRecord("admin /usr/bin/pmset -a disablesleep 1") && tool.lidModeOn, "closed-lid mode asks for the password when a session starts")
        tool.stop()
        check(System.didRecord("admin /usr/bin/pmset -a disablesleep 0") && !tool.lidModeOn, "and turns sleep back on when it ends")
        System.stubAdminResult = .failure(System.AdminError(message: "cancelled", cancelled: true))
        tool.startIndefinitely()
        check(tool.status.contains("wasn't turned on") && tool.session != nil, "no password: it keeps awake with the lid open and says so")
        System.stubAdminResult = .success("")
        tool.stop()
        tool.update { $0.closedLid = false }
        tool.status = ""

        // Shortcuts and start at launch.
        tool.perform("awake.toggle")
        check(tool.session != nil, "the shortcut starts keeping awake")
        tool.perform("awake.screen")
        check(tool.settings.keepScreenOn && tool.hold?.display == true, "the screen shortcut keeps the screen on")
        tool.perform("awake.toggle")
        check(tool.session == nil, "the shortcut stops it")
        tool.update { $0.keepScreenOn = false; $0.startAtLaunch = true; $0.defaultPreset = 600 }
        _ = model.setEnabled("awake", false)
        _ = model.setEnabled("awake", true)
        check(tool.session?.remaining(at: t) == 600, "start keeping awake when the app opens (default duration)")
        tool.stop()

        // The settings value changed in the file (the command line's `set`) is picked up.
        var changed = tool.settings
        changed.keepScreenOn = true
        model.store.save(changed, key: "settings.tool.awake")
        tool.reloadFromStore()
        check(tool.settings.keepScreenOn, "settings changed from outside apply at once")
        tool.resetSettings()
        check(tool.settings == AwakeSettings(), "Restore defaults")
        tool.resetStatistics()
        check(tool.state.stats.sessions == 0, "Reset statistics")
        check(tool.settingEntries.count >= 10 && tool.commands.count == 4, "settings search entries and shortcut commands")
        System.stubRunningApps = []
        System.stubAlivePIDs = []
        System.stubFileSizes = [:]
        tool.clock = Date.init
    }
}
