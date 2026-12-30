import Foundation
import XCTest
@testable import ToolboxCore

private let utc: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "UTC")!
    return c
}()
/// Wednesday 2027-01-06 10:00 UTC.
private let wednesday = Date(timeIntervalSince1970: 1_799_229_600)

final class AwakeDurationTests: XCTestCase {
    func testLabelsAndClock() {
        XCTAssertEqual(AwakeDuration.label(0), "Indefinitely")
        XCTAssertEqual(AwakeDuration.label(300), "5 minutes")
        XCTAssertEqual(AwakeDuration.label(3600), "1 hour")
        XCTAssertEqual(AwakeDuration.label(7200), "2 hours")
        XCTAssertEqual(AwakeDuration.label(5400), "1 h 30 min")
        XCTAssertEqual(AwakeDuration.label(45), "45 seconds")
        XCTAssertEqual(AwakeDuration.clock(3725), "1:02:05")
        XCTAssertEqual(AwakeDuration.clock(59), "0:59")
    }

    func testParse() {
        XCTAssertEqual(AwakeDuration.parse("30"), 1800, "a plain number is minutes")
        XCTAssertEqual(AwakeDuration.parse("1h30m"), 5400)
        XCTAssertEqual(AwakeDuration.parse("45s"), 45)
        XCTAssertEqual(AwakeDuration.parse("2:30"), 9000)
        XCTAssertEqual(AwakeDuration.parse("1.5h"), 5400)
        XCTAssertNil(AwakeDuration.parse("0"))
        XCTAssertNil(AwakeDuration.parse("soon"))
        XCTAssertNil(AwakeDuration.parse("1x"))
        XCTAssertNil(AwakeDuration.parse("5h3"))
    }

    func testPresets() throws {
        let list = try AwakeDuration.add(hours: 0, minutes: 45, seconds: 0, to: AwakeDuration.defaultPresets)
        XCTAssertTrue(list.contains(2700))
        XCTAssertEqual(list, list.sorted())
        XCTAssertThrowsError(try AwakeDuration.add(hours: 0, minutes: 5, seconds: 0, to: list)) { XCTAssertEqual($0 as? AwakeDuration.PresetError, .duplicate) }
        XCTAssertThrowsError(try AwakeDuration.add(hours: 0, minutes: 0, seconds: 0, to: list)) { XCTAssertEqual($0 as? AwakeDuration.PresetError, .invalid) }
        XCTAssertThrowsError(try AwakeDuration.add(hours: 0, minutes: 75, seconds: 0, to: list))
        XCTAssertEqual(AwakeDuration.PresetError.duplicate.localizedDescription, "This duration has already been added.")
    }

    func testCustomDurationNeverZero() {
        var s = AwakeSettings()
        s.hours = 0; s.minutes = 0
        XCTAssertEqual(s.durationSeconds, 60, "0 h 0 min counts as one minute")
        s.setDuration(5430)
        XCTAssertEqual([s.hours, s.minutes, s.seconds], [1, 30, 30])
    }
}

final class AwakeScheduleTests: XCTestCase {
    func testWindows() {
        // Wednesday = 3.
        XCTAssertEqual(AwakeSchedule.day(wednesday, calendar: utc), 3)
        XCTAssertTrue(AwakeSchedule.contains(wednesday, days: [1, 2, 3, 4, 5], start: 9 * 60, end: 17 * 60, calendar: utc))
        XCTAssertFalse(AwakeSchedule.contains(wednesday, days: [6, 7], start: 9 * 60, end: 17 * 60, calendar: utc))
        XCTAssertFalse(AwakeSchedule.contains(wednesday, days: [3], start: 11 * 60, end: 17 * 60, calendar: utc))
        // Overnight window started Tuesday 22:00 still holds at Wednesday 01:00, not at 10:00.
        let early = wednesday.addingTimeInterval(-9 * 3600)
        XCTAssertTrue(AwakeSchedule.contains(early, days: [2], start: 22 * 60, end: 2 * 60, calendar: utc))
        XCTAssertFalse(AwakeSchedule.contains(wednesday, days: [2], start: 22 * 60, end: 2 * 60, calendar: utc))
        XCTAssertTrue(AwakeSchedule.contains(wednesday, days: [3], start: 0, end: 0, calendar: utc), "same start and end = all day")
        XCTAssertEqual(AwakeSchedule.text(days: [1, 2, 3, 4, 5], start: 540, end: 1020), "Weekdays 09:00–17:00")
    }
}

final class AwakeEngineTests: XCTestCase {
    func session(_ kind: AwakeModeKind = .indefinite, end: Date? = nil, screen: Bool = true) -> AwakeSession {
        AwakeSession(kind: kind, started: wednesday, end: end, screenOn: screen)
    }

    func testHold() {
        var s = AwakeSettings()
        var c = AwakeConditions(now: wednesday)
        XCTAssertEqual(AwakeEngine.hold(nil, c, s), .none)
        XCTAssertEqual(AwakeEngine.hold(session(screen: false), c, s), .init(system: true, display: false))
        XCTAssertEqual(AwakeEngine.hold(session(), c, s), .init(system: true, display: true))
        c.locked = true
        XCTAssertEqual(AwakeEngine.hold(session(), c, s), .init(system: true, display: false), "locking pauses keep screen on")
        s.allowScreenOffWhileLocked = false
        XCTAssertEqual(AwakeEngine.hold(session(), c, s), .init(system: true, display: true))
    }

    func testEnding() {
        var s = AwakeSettings()
        var c = AwakeConditions(now: wednesday.addingTimeInterval(61))
        XCTAssertEqual(AwakeEngine.shouldEnd(session(.duration, end: wednesday.addingTimeInterval(60)), c, s), .timeUp)
        XCTAssertEqual(AwakeEngine.shouldEnd(session(.until, end: wednesday.addingTimeInterval(60)), c, s), .deadline)
        XCTAssertNil(AwakeEngine.shouldEnd(session(), c, s))
        s.stopBelowBattery = true
        c.onPower = false; c.batteryLevel = 30
        XCTAssertEqual(AwakeEngine.shouldEnd(session(), c, s), .battery)
        var below = session()
        below.startedBelowBattery = true
        XCTAssertNil(AwakeEngine.shouldEnd(below, c, s), "started by hand below the level: not ended by it")
        XCTAssertTrue(AwakeEngine.startsBelowBattery(c, s))
        c.onPower = true
        XCTAssertNil(AwakeEngine.shouldEnd(session(), c, s), "on power the battery limit doesn't apply")
        s.stopOnLowPower = true; c.lowPower = true; c.lowPowerTurnedOn = true
        XCTAssertEqual(AwakeEngine.shouldEnd(session(), c, s), .lowPower)
        var app = AwakeSession(kind: .app, started: wednesday, screenOn: false, target: "com.example.app")
        c.lowPower = false; c.lowPowerTurnedOn = false
        XCTAssertEqual(AwakeEngine.shouldEnd(app, c, s), .appQuit)
        c.runningApps = ["com.example.app"]
        XCTAssertNil(AwakeEngine.shouldEnd(app, c, s))
        app.target = ""
        XCTAssertNil(AwakeEngine.shouldEnd(app, c, s))
    }

    func testRules() {
        var s = AwakeSettings()
        var display = AwakeRule(id: "d", kind: .externalDisplay)
        display.keepScreenOn = true
        var app = AwakeRule(id: "a", kind: .appRunning)
        app.app = AppRef(bundleID: "com.example.player", name: "Player")
        app.onlyOnPower = true
        s.rules = [display, app]
        var c = AwakeConditions(now: wednesday)
        XCTAssertNil(AwakeEngine.activeRule(s, c, suppressedUntil: [:]))
        c.runningApps = ["com.example.player"]
        XCTAssertEqual(AwakeEngine.activeRule(s, c, suppressedUntil: [:])?.id, "a")
        c.onPower = false
        XCTAssertNil(AwakeEngine.activeRule(s, c, suppressedUntil: [:]), "only on power")
        c.externalDisplays = 1
        XCTAssertEqual(AwakeEngine.activeRule(s, c, suppressedUntil: [:])?.id, "d")
        XCTAssertNil(AwakeEngine.activeRule(s, c, suppressedUntil: ["d": wednesday.addingTimeInterval(60)]), "ended by hand: waits to re-arm")
        XCTAssertEqual(AwakeEngine.activeRule(s, c, suppressedUntil: ["d": wednesday.addingTimeInterval(-1)])?.id, "d")
        s.rulesOn = false
        XCTAssertNil(AwakeEngine.activeRule(s, c, suppressedUntil: [:]))
        var battery = AwakeRule(kind: .batteryAbove)
        battery.level = 50
        c.batteryLevel = 60
        XCTAssertTrue(AwakeEngine.holds(battery, c))
        var drive = AwakeRule(kind: .driveMounted)
        drive.volume = "Backup"
        c.volumes = ["Backup"]
        XCTAssertTrue(AwakeEngine.holds(drive, c))
        var sched = AwakeRule(kind: .schedule)
        sched.days = [3]
        XCTAssertTrue(AwakeEngine.holds(sched, c, calendar: utc))
        XCTAssertEqual(AwakeRule(kind: .onPower).summary, "The power adapter is connected")
    }

    func testModesAndExtend() {
        var s = AwakeSettings()
        s.mode = .duration; s.hours = 0; s.minutes = 30
        let d = AwakeEngine.session(for: s, now: wednesday).session
        XCTAssertEqual(d?.remaining(at: wednesday), 1800)
        s.mode = .until
        s.deadline = wednesday.addingTimeInterval(-60).timeIntervalSince1970
        let (u, moved) = AwakeEngine.session(for: s, now: wednesday)
        XCTAssertEqual(moved, wednesday.addingTimeInterval(300).timeIntervalSince1970, "a passed end time moves 5 minutes ahead")
        XCTAssertEqual(u?.remaining(at: wednesday), 300)
        s.mode = .off
        XCTAssertNil(AwakeEngine.session(for: s, now: wednesday).session)
        let ext = AwakeEngine.extend(d!, by: 600, now: wednesday)
        XCTAssertEqual(ext.remaining(at: wednesday), 2400)
        let ind = AwakeEngine.extend(session(), by: 600, now: wednesday)
        XCTAssertEqual(ind.kind, .duration)
        XCTAssertEqual(ind.remaining(at: wednesday), 600)
        XCTAssertTrue(AwakeEngine.reminderDue(ext, minutes: 5, now: wednesday.addingTimeInterval(2400 - 200)))
        XCTAssertFalse(AwakeEngine.reminderDue(ext, minutes: 5, now: wednesday))
    }

    func testTexts() {
        let d = AwakeSession(kind: .duration, started: wednesday, end: wednesday.addingTimeInterval(3725), screenOn: false)
        XCTAssertEqual(AwakeText.short(d, now: wednesday), "1:02:05")
        XCTAssertTrue(AwakeText.state(d, now: wednesday).contains("1:02:05 remaining"))
        XCTAssertTrue(AwakeText.state(d, now: wednesday).contains("screen may sleep"))
        XCTAssertNil(AwakeText.short(session(), now: wednesday))
        XCTAssertEqual(AwakeText.started(d, now: wednesday).title, "Preventing sleep for 1 h 2 min 5 s")
        XCTAssertEqual(AwakeText.ended(.timeUp).title, "Allowing sleep")
        XCTAssertTrue(AwakeText.tooltip(nil, appName: "Keep Awake", now: wednesday).contains("Click to prevent sleep"))
        let p = AwakeSession(kind: .process, started: wednesday, screenOn: true, target: "123", targetName: "make")
        XCTAssertTrue(AwakeText.state(p, now: wednesday).contains("PID: 123"))
    }

    func testDownloadWatch() {
        var w = DownloadWatch(path: "/tmp/x.crdownload", quiet: 30, now: wednesday)
        XCTAssertTrue(DownloadWatch.isPartial(w.path))
        XCTAssertFalse(w.update(size: 10, now: wednesday))
        XCTAssertFalse(w.update(size: 20, now: wednesday.addingTimeInterval(10)))
        XCTAssertFalse(w.update(size: 20, now: wednesday.addingTimeInterval(20)))
        XCTAssertTrue(w.update(size: 20, now: wednesday.addingTimeInterval(41)), "the same size for the quiet time")
        XCTAssertTrue(w.update(size: nil, now: wednesday.addingTimeInterval(42)), "the partial file is gone")
    }

    func testSettingsKeepDefaultsForMissingKeys() {
        let store = SettingsStore(defaults: UserDefaults(suiteName: "app.grabwell.toolbox.unittests.awake.\(getpid())")!)
        store.defaults.set(#"{"mode":"indefinite","presets":[0,60]}"#, forKey: "settings.tool.awake")
        let s = store.load("settings.tool.awake", default: AwakeSettings())
        XCTAssertEqual(s.mode, .indefinite)
        XCTAssertEqual(s.presets, [0, 60])
        XCTAssertEqual(s.batteryLevel, 50)
        XCTAssertTrue(store.problems.isEmpty)
        // A finished session (and a session without an end time) must not come back from the stored value.
        var st = AwakeState()
        st.session = AwakeSession(kind: .duration, started: wednesday, end: wednesday.addingTimeInterval(60), screenOn: true)
        store.save(st, key: AwakeState.key)
        st.session = AwakeSession(kind: .indefinite, started: wednesday, screenOn: false)
        store.save(st, key: AwakeState.key)
        XCTAssertNil(store.load(AwakeState.key, default: AwakeState()).session?.end)
        st.session = nil
        store.save(st, key: AwakeState.key)
        XCTAssertNil(store.load(AwakeState.key, default: AwakeState()).session)
        store.defaults.removePersistentDomain(forName: "app.grabwell.toolbox.unittests.awake.\(getpid())")
    }
}

final class AwakeCLITests: XCTestCase {
    func testStart() throws {
        var r = try AwakeCLI.parseStart(["90"], now: wednesday)
        XCTAssertEqual(r.seconds, 5400)
        r = try AwakeCLI.parseStart(["1h", "--screen"], now: wednesday)
        XCTAssertEqual(r.seconds, 3600)
        XCTAssertEqual(r.screen, true)
        r = try AwakeCLI.parseStart([], now: wednesday)
        XCTAssertNil(r.seconds, "no arguments = indefinitely")
        XCTAssertThrowsError(try AwakeCLI.parseStart(["soon"], now: wednesday)) { XCTAssertEqual($0 as? AwakeCLI.Failure, AwakeCLI.badTime) }
        XCTAssertThrowsError(try AwakeCLI.parseStart(["--pid", "x"], now: wednesday)) { XCTAssertEqual($0 as? AwakeCLI.Failure, AwakeCLI.badPID) }
        XCTAssertThrowsError(try AwakeCLI.parseStart(["--until", "nonsense"], now: wednesday)) { XCTAssertEqual($0 as? AwakeCLI.Failure, AwakeCLI.badDate) }
        XCTAssertThrowsError(try AwakeCLI.parseStart(["--until", "2020-01-01 10:00"], now: wednesday)) { XCTAssertEqual($0 as? AwakeCLI.Failure, AwakeCLI.pastDate) }
        XCTAssertThrowsError(try AwakeCLI.parseStart(["--bogus"], now: wednesday))
    }

    func testPrecedence() throws {
        var r = try AwakeCLI.parseStart(["30", "--until", "2027-02-01 10:00"], now: wednesday, calendar: utc)
        XCTAssertNil(r.seconds, "an end time beats a time limit")
        XCTAssertNotNil(r.until)
        r = try AwakeCLI.parseStart(["--pid", "77", "--parent"], now: wednesday)
        XCTAssertEqual(r.pid, 77)
        XCTAssertFalse(r.parent, "a given process beats the parent")
        r = try AwakeCLI.parseStart(["--settings", "30", "--pid", "77"], now: wednesday)
        XCTAssertTrue(r.followSettings)
        XCTAssertNil(r.seconds)
        XCTAssertNil(r.pid, "following the settings beats everything")
        r = try AwakeCLI.parseStart(["-t", "10m", "-d"], now: wednesday)
        XCTAssertEqual(r.seconds, 600)
        XCTAssertEqual(r.screen, true)
    }

    func testLinksAndDates() throws {
        XCTAssertEqual(AwakeCLI.normalise(["minutes=30", "screen=1"]), ["--screen", "--duration", "1800s"])
        XCTAssertEqual(AwakeCLI.normalise(["hours=1", "minutes=2", "seconds=90"]), ["--duration", "90s"], "seconds before minutes before hours")
        XCTAssertEqual(AwakeCLI.normalise(["hours=1", "minutes=2"]), ["--duration", "120s"])
        XCTAssertEqual(AwakeCLI.normalise(["minutes=0.01"]), ["--duration", "1s"], "rounded up, never zero")
        XCTAssertEqual(AwakeCLI.normalise(["seconds=1.2"]), ["--duration", "2s"])
        XCTAssertThrowsError(try AwakeCLI.parseStart(["minutes=5", "colour=red"], now: Date()), "unknown parameters are reported")
        XCTAssertEqual(AwakeCLI.normalise(["arg00=1h", "arg01=--screen"]), ["1h", "--screen"])
        let r = try AwakeCLI.parseStart(["hours=2"], now: wednesday)
        XCTAssertEqual(r.seconds, 7200)
        let at = try AwakeCLI.parseDate("09:00", now: wednesday, calendar: utc)
        XCTAssertEqual(at.timeIntervalSince(wednesday), 23 * 3600, "a time already past today means tomorrow")
        let iso = try AwakeCLI.parseDate("2027-01-06T12:30", now: wednesday, calendar: utc)
        XCTAssertEqual(iso.timeIntervalSince(wednesday), 2.5 * 3600)
    }

    func testStatus() {
        var st = AwakeState()
        XCTAssertTrue(AwakeCLI.status(st, settings: AwakeSettings(), json: false, now: wednesday).hasPrefix("Off"))
        st.session = AwakeSession(kind: .duration, started: wednesday, end: wednesday.addingTimeInterval(120), screenOn: true)
        let json = AwakeCLI.status(st, settings: AwakeSettings(), json: true, now: wednesday)
        let o = JSONObject.parse(json)
        XCTAssertEqual(o?["active"] as? Bool, true)
        XCTAssertEqual(o?["secondsLeft"] as? Int, 120)
        XCTAssertEqual(o?["mode"] as? String, "duration")
        var stats = AwakeStats()
        stats.record(100, now: wednesday)
        stats.record(50, now: wednesday)
        XCTAssertEqual(stats.sessions, 2)
        XCTAssertEqual(stats.longestSeconds, 100)
    }
}
