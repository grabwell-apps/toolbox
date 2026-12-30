import XCTest
@testable import ToolboxCore

final class AwakeRoundATests: XCTestCase {
    func testAddressPatterns() {
        XCTAssertTrue(AwakeAddressMatch.matches("192.168.1.0/24", "192.168.1.77"))
        XCTAssertFalse(AwakeAddressMatch.matches("192.168.1.0/24", "192.168.2.1"))
        XCTAssertTrue(AwakeAddressMatch.matches("10.0.0.5-20", "10.0.0.20"))
        XCTAssertFalse(AwakeAddressMatch.matches("10.0.0.5-20", "10.0.0.21"))
        XCTAssertTrue(AwakeAddressMatch.matches("10.0.0.5-10.0.1.2", "10.0.0.200"))
        XCTAssertTrue(AwakeAddressMatch.matches("172.16.*", "172.16.4.9"))
        XCTAssertFalse(AwakeAddressMatch.matches("172.16.*", "172.17.4.9"))
        XCTAssertTrue(AwakeAddressMatch.matches("8.8.8.8", "8.8.8.8"))
        XCTAssertTrue(AwakeAddressMatch.matches("fe80::1", "FE80::1"))
        XCTAssertFalse(AwakeAddressMatch.matches("10.0.0.9-3", "10.0.0.5"))
        XCTAssertTrue(AwakeAddressMatch.any("1.1.1.1, 9.9.9.9", ["8.8.8.8", "9.9.9.9"]))
        XCTAssertFalse(AwakeAddressMatch.any("", ["8.8.8.8"]))
    }

    func testOldRulesDecodeWithDefaults() throws {
        let json = #"{"id":"r1","enabled":true,"kind":"externalDisplay","level":50,"volume":"","days":[1],"startMinute":0,"endMinute":60,"onlyOnPower":false,"keepScreenOn":true,"rearmMinutes":30}"#
        let r = try JSONDecoder().decode(AwakeRule.self, from: Data(json.utf8))
        XCTAssertEqual(r.id, "r1")
        XCTAssertTrue(r.keepScreenOn)
        XCTAssertEqual(r.screenSaverMinutes, -1)
        XCTAssertFalse(r.reverse)
        XCTAssertTrue(r.also.isEmpty)
        var full = AwakeRule(id: "x", kind: .idle)
        full.also = [AwakeRule(id: "y", kind: .vpn)]
        full.matchAny = true
        XCTAssertEqual(try JSONDecoder().decode(AwakeRule.self, from: JSONEncoder().encode(full)), full)
    }

    func testJoinedAndReversedConditions() {
        var c = AwakeConditions(now: Date())
        c.externalDisplays = 1
        var r = AwakeRule(id: "a", kind: .externalDisplay)
        r.also = [AwakeRule(kind: .vpn)]
        XCTAssertFalse(AwakeEngine.holds(r, c))
        c.vpn = true
        XCTAssertTrue(AwakeEngine.holds(r, c))
        c.externalDisplays = 0
        XCTAssertFalse(AwakeEngine.holds(r, c))
        r.matchAny = true
        XCTAssertTrue(AwakeEngine.holds(r, c))
        r.also[0].reverse = true
        XCTAssertFalse(AwakeEngine.holds(r, c))
        var s = AwakeSettings(); s.rules = [r]
        XCTAssertEqual(AwakeEngine.neededKinds(s), [.externalDisplay, .vpn])
    }

    func testDeviceSoundCPUIdle() {
        var c = AwakeConditions(now: Date())
        c.usbDevices = ["Elgato Stream Deck"]
        c.audioOutput = "External Headphones"
        c.cpu = 70
        c.idleSeconds = 400
        var usb = AwakeRule(kind: .usbDevice); usb.device = "stream deck"
        XCTAssertTrue(AwakeEngine.holds(usb, c))
        usb.device = ""
        XCTAssertFalse(AwakeEngine.holds(usb, c), "an empty name matches nothing")
        var out = AwakeRule(kind: .audioOutput); out.device = "headphones"
        XCTAssertTrue(AwakeEngine.holds(out, c))
        var cpu = AwakeRule(kind: .cpuAbove); cpu.level = 80
        XCTAssertFalse(AwakeEngine.holds(cpu, c))
        cpu.level = 50
        XCTAssertTrue(AwakeEngine.holds(cpu, c))
        var idle = AwakeRule(kind: .idle); idle.idleMinutes = 5
        XCTAssertTrue(AwakeEngine.holds(idle, c), "idle for more than 5 min")
        idle.idleMore = false
        XCTAssertFalse(AwakeEngine.holds(idle, c))
    }

    func testScreenSaverDelayAndSummary() {
        var s = AwakeSettings()
        s.screenSaverMinutes = 20
        var r = AwakeRule(id: "r", kind: .vpn)
        r.screenSaverMinutes = 3
        s.rules = [r]
        let session = AwakeSession(kind: .rule, started: Date(), screenOn: false, target: "r", byHand: false)
        XCTAssertEqual(AwakeEngine.screenSaverMinutes(session, s), 3)
        XCTAssertEqual(AwakeEngine.screenSaverMinutes(AwakeSession(kind: .indefinite, started: Date(), screenOn: false), s), 20)
        s.rules[0].screenSaverMinutes = -1
        XCTAssertEqual(AwakeEngine.screenSaverMinutes(session, s), 20)
        var p = AwakeRule(kind: .onPower); p.reverse = true
        p.also = [AwakeRule(kind: .audioPlaying)]
        XCTAssertEqual(p.summary, "Not: The power adapter is connected and sound is playing")
    }

    func testBluetoothReport() {
        let json = #"{"SPBluetoothDataType":[{"device_connected":[{"Desk Keyboard":{"device_address":"AA"}},{"Studio Headphones":{}}],"device_not_connected":[{"Old Mouse":{}}]}]}"#
        XCTAssertEqual(AwakeDeviceNames.bluetoothConnected(profiler: Data(json.utf8)), ["Desk Keyboard", "Studio Headphones"])
        XCTAssertEqual(AwakeDeviceNames.bluetoothConnected(profiler: Data("x".utf8)), [])
    }
}

final class AwakeRoundASummaryTests: XCTestCase {
    func testReversedJoinedConditionReadsAsOneSentence() {
        var r = AwakeRule(kind: .externalDisplay)
        var vpn = AwakeRule(kind: .vpn); vpn.reverse = true
        r.also = [vpn]
        XCTAssertEqual(r.summary, "An external display is connected and not: a VPN is connected")
    }
}
