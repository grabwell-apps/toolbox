import XCTest
@testable import ToolboxCore

final class DiagRoundBTests: XCTestCase {
    /// A health log laid out as the NVMe specification describes it.
    func log(temp: Int = 40, spare: UInt8 = 100, threshold: UInt8 = 10, used: UInt8 = 2, warnings: UInt8 = 0, hours: UInt64 = 1000, errors: UInt64 = 0, written: UInt64 = 2_000) -> Data {
        var b = [UInt8](repeating: 0, count: 512)
        b[0] = warnings
        let k = UInt16(temp + 273)
        b[1] = UInt8(k & 0xFF); b[2] = UInt8(k >> 8)
        b[3] = spare; b[4] = threshold; b[5] = used
        func put(_ v: UInt64, _ o: Int) { for i in 0..<8 { b[o + i] = UInt8((v >> (8 * UInt64(i))) & 0xFF) } }
        put(written, 48); put(hours, 128); put(7, 112); put(errors, 160)
        return Data(b)
    }

    func testParseHealthLog() throws {
        let h = try XCTUnwrap(NVMeHealthLog.parse(log(temp: 45, used: 12, hours: 4321, written: 1000)))
        XCTAssertEqual(h.temperature ?? 0, 45 - 0.15, accuracy: 0.11)
        XCTAssertEqual(h.percentageUsed, 12)
        XCTAssertEqual(h.lifeLeft, 88)
        XCTAssertEqual(h.powerOnHours, 4321)
        XCTAssertEqual(h.powerCycles, 7)
        XCTAssertEqual(h.bytesWritten, 512_000_000)
        XCTAssertNil(NVMeHealthLog.parse(Data(count: 512)), "an all-zero answer is no answer")
        XCTAssertNil(NVMeHealthLog.parse(Data(count: 100)))
    }

    func testHighHalfSaturates() throws {
        var d = [UInt8](log())
        d[128 + 9] = 1
        XCTAssertEqual(NVMeHealthLog.parse(Data(d))?.powerOnHours, .max)
    }

    func testIdentifyText() {
        var b = [UInt8](repeating: 0x20, count: 4096)
        for (i, c) in "SN123".utf8.enumerated() { b[4 + i] = c }
        for (i, c) in "Test SSD".utf8.enumerated() { b[24 + i] = c }
        for (i, c) in "1.0".utf8.enumerated() { b[64 + i] = c }
        let id = NVMeHealthLog.identify(Data(b))
        XCTAssertEqual(id?.model, "Test SSD"); XCTAssertEqual(id?.serial, "SN123"); XCTAssertEqual(id?.firmware, "1.0")
    }

    func drive(_ data: Data) -> DriveInfo {
        var d = DriveInfo(id: "disk0", model: "SSD"); d.smartStatus = "Verified"
        d.apply(log: data, identify: nil)
        return d
    }

    func testHealthRules() {
        let t = { (d: DriveInfo) in DriveThresholds.defaults(for: d) }
        let good = drive(log())
        XCTAssertEqual(DriveRules.health(good, thresholds: t(good)), .good)
        XCTAssertEqual(good.lifeLeft, 98)
        XCTAssertEqual(t(good).lifeCaution, 10, "life caution is on once the drive reports its life")
        let worn = drive(log(used: 93))
        XCTAssertEqual(DriveRules.health(worn, thresholds: t(worn)), .caution)
        let spareNear = drive(log(spare: 18, threshold: 10))
        XCTAssertEqual(DriveRules.health(spareNear, thresholds: t(spareNear)), .caution, "early warning near the spare limit")
        let spareOut = drive(log(spare: 8, threshold: 10))
        XCTAssertEqual(DriveRules.health(spareOut, thresholds: t(spareOut)), .bad)
        let ro = drive(log(warnings: 1 << 3))
        XCTAssertEqual(DriveRules.health(ro, thresholds: t(ro)), .bad)
        let hot = drive(log(warnings: 1 << 1))
        XCTAssertEqual(DriveRules.health(hot, thresholds: t(hot)), .caution)
        let errs = drive(log(errors: 2))
        XCTAssertEqual(DriveRules.health(errs, thresholds: t(errs)), .caution)
        var lenient = t(errs); lenient.mediaErrors = 5
        XCTAssertEqual(DriveRules.health(errs, thresholds: lenient), .good)
        var failing = good; failing.smartStatus = "Failing"
        XCTAssertEqual(DriveRules.health(failing, thresholds: t(failing)), .bad)
    }

    func testAttributesAndIssues() {
        let d = drive(log(spare: 15, threshold: 10, errors: 1))
        let t = DriveThresholds.defaults(for: d)
        let a = DriveAttributes.list(d, thresholds: t, fahrenheit: false)
        XCTAssertEqual(a.first { $0.id == "availableSpare" }?.level, .near)
        XCTAssertEqual(a.first { $0.id == "mediaErrors" }?.level, .near)
        XCTAssertEqual(a.first { $0.id == "powerOnHours" }?.value, 1000)
        let lines = DriveIssues.lines(d, thresholds: t)
        XCTAssertTrue(lines.contains { $0.contains("15%") } && lines.contains { $0.contains("media errors") })
        XCTAssertEqual(DriveAttributes.values(d)["mediaErrors"], 1)
        var plain = DriveInfo(id: "disk9", model: "USB")
        plain.smartStatus = ""
        XCTAssertTrue(DriveAttributes.list(plain, thresholds: DriveThresholds.defaults(for: plain), fahrenheit: false).isEmpty)
        XCTAssertEqual(DriveIssues.lines(plain, thresholds: DriveThresholds.defaults(for: plain)), [L("This drive doesn't report its health to macOS.")])
    }

    func testErrorAlarmAndHistory() {
        let d = drive(log())
        let t0 = Date()
        let r1 = DriveReading(date: t0, health: .good, temperature: 40, lifeLeft: 98, attributes: ["mediaErrors": 0, "powerOnHours": 10])
        let r2 = DriveReading(date: t0.addingTimeInterval(200), health: .caution, temperature: 40, lifeLeft: 98, attributes: ["mediaErrors": 2, "powerOnHours": 10])
        let alarms = DriveAlarms.check(d, now: r2, last: r1, thresholds: DriveThresholds.defaults(for: d), lastTemperatureAlarm: nil, fahrenheit: false)
        XCTAssertTrue(alarms.contains { $0.kind == .errorsUp && $0.text.contains("[0] -> [2]") && $0.isWarning })
        var h = DriveHistory()
        XCTAssertTrue(h.add(r1))
        var same = r1; same.date = t0.addingTimeInterval(300); same.attributes?["powerOnHours"] = 11
        XCTAssertTrue(h.add(same), "a changed attribute is written")
        XCTAssertEqual(h.points.last?.value("powerOnHours"), 11)
        XCTAssertEqual(h.points.last?.value("lifeLeft"), 98)
    }

    func testReportRawDumps() {
        let d = drive(log())
        let text = DriveReport.text([d], thresholds: { DriveThresholds.defaults(for: $0) }, hideSerial: true, fahrenheit: false, app: "A", version: "1", os: "macOS", date: Date(), rawDumps: true)
        XCTAssertTrue(text.contains(L("Health log")) && text.contains("00000000  ") && text.contains(L("Power-on hours")))
        let short = DriveReport.text([d], thresholds: { DriveThresholds.defaults(for: $0) }, hideSerial: true, fahrenheit: false, app: "A", version: "1", os: "macOS", date: Date())
        XCTAssertFalse(short.contains("00000000  "))
    }

    func testOldThresholdsDecode() throws {
        let t = try JSONDecoder().decode(DriveThresholds.self, from: Data(#"{"alarmTemperature":55}"#.utf8))
        XCTAssertEqual(t.effectiveSpareMargin, 10); XCTAssertEqual(t.effectiveMediaErrors, 1)
        let r = try JSONDecoder().decode(DriveReading.self, from: Data(#"{"date":0,"health":"good"}"#.utf8))
        XCTAssertNil(r.attributes)
    }

    func testTimeline() {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        let start = cal.date(from: DateComponents(year: 2026, month: 12, day: 26, hour: 10, minute: 0))!   // a Saturday
        let daily = LaunchTimeline.next(["Hour": 3, "Minute": 15], after: start, horizon: 3 * 86_400, limit: 10, calendar: cal)
        XCTAssertEqual(daily.count, 3)
        XCTAssertEqual(cal.dateComponents([.day, .hour, .minute], from: daily[0]), DateComponents(day: 27, hour: 3, minute: 15))
        let monday = LaunchTimeline.next(["Weekday": 1, "Hour": 9, "Minute": 0], after: start, horizon: 7 * 86_400, limit: 10, calendar: cal)
        XCTAssertEqual(monday.count, 1)
        XCTAssertEqual(cal.component(.weekday, from: monday[0]), 2)
        let hourly = LaunchTimeline.next(["Minute": 30], after: start, horizon: 3 * 3600, limit: 10, calendar: cal)
        XCTAssertEqual(hourly.map { cal.component(.hour, from: $0) }, [10, 11, 12])
        var a = LaunchItem(id: "a", category: .userAgents, name: "A", path: "/a.plist"); a.interval = 3600
        var off = LaunchItem(id: "b", category: .userAgents, name: "B", path: "/b.plist"); off.interval = 60; off.disabled = true
        let runs = LaunchTimeline.runs([a, off], from: start, horizon: 3 * 3600, calendar: cal)
        XCTAssertEqual(runs.count, 3)
        XCTAssertTrue(runs.allSatisfy { $0.item.id == "a" })
    }

    func testTagRuleAndScriptApp() {
        let i = LaunchItem(id: "x", category: .userAgents, name: "Sync", path: "/x.plist")
        let f = TaskSmartFolder(name: "T", rules: [TaskSmartFolder.Rule(kind: .hasTag, value: " Work ")])
        XCTAssertTrue(f.matches(i, tags: ["work"]))
        XCTAssertFalse(f.matches(i, tags: ["home"]))
        XCTAssertTrue(TaskSmartFolder.Rule.Kind.hasTag.needsValue)
        let files = ScriptApp.files(name: "My/Tool", script: "echo hi\n", bundleID: "x.y")
        XCTAssertEqual(files.map(\.path), ["Contents/Info.plist", "Contents/MacOS/My-Tool"])
        XCTAssertTrue(String(decoding: files[1].data, as: UTF8.self).hasPrefix("#!/bin/sh\n"))
        XCTAssertTrue(files[1].executable)
    }

    func testAlertTextAndSensorPolling() {
        var r = AlertRule(metric: .temperature, comparison: .above, value: 80)
        XCTAssertEqual(r.text(85), r.message(85))
        r.customText = "Hot: $value °C"
        XCTAssertEqual(r.text(85.04), "Hot: 85 °C")
        let old = try? JSONDecoder().decode(AlertRule.self, from: Data(#"{"id":"1","enabled":true,"metric":"cpu","comparison":"above","value":5,"seconds":0,"sensor":"","charging":"any","keepAfterRecovery":false,"sound":true,"command":""}"#.utf8))
        XCTAssertNotNil(old, "rules saved before flash and own text still load")
        var last: [String: Date] = [:]
        let t = Date()
        let a = [SensorReading(id: "s", name: "S", kind: .fan, value: 1000)]
        let b = [SensorReading(id: "s", name: "S", kind: .fan, value: 2000)]
        _ = SensorPolling.merge(old: [], new: a, periods: ["s": 30], last: &last, now: t)
        XCTAssertEqual(SensorPolling.merge(old: a, new: b, periods: ["s": 30], last: &last, now: t.addingTimeInterval(5))[0].value, 1000)
        XCTAssertEqual(SensorPolling.merge(old: a, new: b, periods: [:], last: &last, now: t.addingTimeInterval(6))[0].value, 2000)
    }

    func testMonitorStylesDecode() throws {
        XCTAssertEqual(try JSONDecoder().decode(MonitorSettings.Style.self, from: Data(#""pie""#.utf8)), .pie)
        XCTAssertEqual(try JSONDecoder().decode(MonitorSettings.Style.self, from: Data(#""bar""#.utf8)), .bar)
    }
}

final class DiagRoundBBrowserTests: XCTestCase {
    func testBrowserMemoryCountsHelpersAndPages() {
        var a = ProcEntry(pid: 1, ppid: 0, name: "Firefox", path: "/Applications/Firefox.app/Contents/MacOS/firefox", uid: 501, user: "u"); a.footprint = 1_000_000_000
        var b = ProcEntry(pid: 2, ppid: 1, name: "plugin-container", path: "/Applications/Firefox.app/Contents/MacOS/plugin-container.app/Contents/MacOS/plugin-container", uid: 501, user: "u"); b.resident = 500_000_000
        var c = ProcEntry(pid: 3, ppid: 0, name: "com.apple.WebKit.WebContent", path: "/System/Library/Frameworks/WebKit.framework/XPC", uid: 501, user: "u"); c.footprint = 250_000_000
        var d = ProcEntry(pid: 4, ppid: 0, name: "Notes", path: "/System/Applications/Notes.app/Contents/MacOS/Notes", uid: 501, user: "u"); d.footprint = 9_000_000_000
        XCTAssertEqual(BrowserMemory.total([a, b, c, d]) ?? 0, 1.75, accuracy: 0.001)
        XCTAssertNil(BrowserMemory.total([d]))
        XCTAssertEqual(AlertRule(metric: .browserMemory, comparison: .above, value: 4).message(4.26), "Web browsers are using 4.3 GB of memory")
    }
}
