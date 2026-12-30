import XCTest
@testable import ToolboxCore

final class FixupDiagTests: XCTestCase {
    let profiler = """
    {"SPBluetoothDataType":[{"device_connected":[{"Pods":{"device_address":"AA:01","device_batteryLevelLeft":"80%","device_batteryLevelRight":"15 %","device_minorType":"Headphones"}},
      {"Speaker":{"device_address":"AA:02"}}],"device_not_connected":[{"Mouse":{"device_address":"AA:03","device_batteryLevelMain":"40%"}}]}]}
    """

    func testBluetoothParseMergeAndWarnings() {
        let list = BluetoothBatteries.parse(profiler: Data(profiler.utf8))
        XCTAssertEqual(list.map(\.name), ["Mouse", "Pods"])
        XCTAssertEqual(list[1].levels, ["Left": 80, "Right": 15])
        XCTAssertEqual(list[1].lowest, 15)
        XCTAssertFalse(list[0].connected)
        XCTAssertEqual(list[0].text, "40%")
        XCTAssertTrue(list[1].text.contains("80%"))
        let reg = BluetoothBatteries.fromRegistry([["Product": "Magic Trackpad", "BatteryPercent": 70, "DeviceAddress": "aa-03"], ["Product": "No battery"]])
        XCTAssertEqual(reg.count, 1)
        XCTAssertEqual(BluetoothBatteries.merge(list, reg).count, 2, "the same address isn't listed twice")
        var warned = Set<String>()
        XCTAssertEqual(BluetoothBatteries.lowOnes(list, threshold: 20, warned: &warned).map(\.name), ["Pods"])
        XCTAssertTrue(BluetoothBatteries.lowOnes(list, threshold: 20, warned: &warned).isEmpty)
        var charged = list; charged[1].levels = ["Left": 90, "Right": 90]
        _ = BluetoothBatteries.lowOnes(charged, threshold: 20, warned: &warned)
        XCTAssertEqual(BluetoothBatteries.lowOnes(list, threshold: 20, warned: &warned).count, 1, "warned again after charging")
        XCTAssertTrue(BluetoothBatteries.lowOnes(list, threshold: 0, warned: &warned).isEmpty)
        XCTAssertTrue(BluetoothBatteries.parse(profiler: Data("nope".utf8)).isEmpty)
    }

    func testPowerSchedule() {
        let s = PowerSchedule.parse("Repeating power events:\n  wakepoweron at 8:00AM weekdays only\n  shutdown at 11:30PM every day\nScheduled power events:\n [0]  wake at 12/26/2026 08:00:00 by 'x'\n")
        XCTAssertEqual(s.start, .init(kind: "wakeorpoweron", minutes: 480, days: "MTWRF"))
        XCTAssertEqual(s.stop, .init(kind: "shutdown", minutes: 1410, days: "MTWRFSU"))
        XCTAssertEqual(s.arguments, ["repeat", "wakeorpoweron", "MTWRF", "08:00:00", "shutdown", "MTWRFSU", "23:30:00"])
        XCTAssertEqual(PowerSchedule().arguments, ["repeat", "cancel"])
        XCTAssertEqual(PowerSchedule.parse("Repeating power events:\n  sleep at 12:00AM MWF\n").stop, .init(kind: "sleep", minutes: 0, days: "MWF"))
        XCTAssertEqual(PowerSchedule.minutes("23:05"), 1385)
        XCTAssertNil(PowerSchedule.minutes("25:00"))
        XCTAssertEqual(PowerSchedule.daysTitle("MTWRF"), "Weekdays")
        XCTAssertEqual(PowerSchedule.parse("No schedule").start, nil)
    }

    func testMeterPieces() {
        var t = MeterTotals(since: Date())
        t.add(inRate: 1000, outRate: 100, seconds: 2)
        t.add(inRate: 1000, outRate: 100, seconds: 10_000)   // a long gap (sleep) isn't counted
        XCTAssertEqual(t.bytesIn, 2000); XCTAssertEqual(t.bytesOut, 200)
        let c = Connectivity.summary([10, 20, nil, 10])
        XCTAssertEqual(c.average, 40.0 / 3, accuracy: 0.001)
        XCTAssertEqual(c.jitter, 10)
        XCTAssertEqual(c.lost, 1)
        XCTAssertEqual(Connectivity.summary([nil]).average, 0)
        XCTAssertEqual(PublicAddress.parse(Data(#"{"ip":"203.0.113.7","country":"NL"}"#.utf8))?.country, "NL")
        XCTAssertNil(PublicAddress.parse(Data("{}".utf8)))
        let a = MeterState(addresses: ["192.168.1.2"], connected: true, wifi: "Home", vpn: false)
        XCTAssertTrue(MeterState.notices(a, a).isEmpty)
        var b = a; b.wifi = "Cafe"; b.addresses = ["10.0.0.5"]; b.vpn = true
        XCTAssertEqual(MeterState.notices(a, b).count, 3)
        var off = a; off.connected = false; off.addresses = []
        XCTAssertEqual(MeterState.notices(a, off).count, 1)
    }

    func testSnapshotShortcutAndOffline() {
        let snap = ReadingsSnapshot(date: Date(timeIntervalSince1970: 1_000_000), cpuPercent: 12, corePercents: [10, 14], memoryUsedBytes: 5, memoryTotalBytes: 10,
                                    memoryPressurePercent: 20, gpuPercent: nil, networkInBytesPerSecond: 1, networkOutBytesPerSecond: 2, diskReadBytesPerSecond: 3,
                                    diskWriteBytesPerSecond: 4, batteryPercent: 80, sensors: [.init(id: "t", name: "CPU", kind: "temperature", value: 50, text: "50 °C")], bluetooth: [])
        XCTAssertEqual(ReadingsSnapshot.decode(snap.encoded()), snap)
        let url = DeviceShortcut.ejectURL(scheme: "toolbox", volume: "/Volumes/My Disk")!
        XCTAssertEqual(url.absoluteString, "toolbox://run/system/eject?arg00=/Volumes/My%20Disk")
        let plist = try? PropertyListSerialization.propertyList(from: DeviceShortcut.webloc(url: url), format: nil) as? [String: String]
        XCTAssertEqual(plist?["URL"], url.absoluteString)
        XCTAssertEqual(DeviceShortcut.fileName(volume: "/Volumes/My Disk"), "Eject My Disk.webloc")
        XCTAssertEqual(OfflineSystem.homes(volume: "/Volumes/X") { _ in ["Shared", "sam", ".localized", "ann"] }, ["/Volumes/X/Users/ann", "/Volumes/X/Users/sam"])
        let cmd = OfflineSystem.copyCommand(into: "/tmp/a b", me: "me", uid: 501)
        XCTAssertTrue(cmd.contains("'/tmp/a b'") && cmd.contains("chown -R 501") && cmd.contains("!= 'me'"))
        XCTAssertEqual(OverlayItem.title("cpu") { _ in nil }, "CPU")
        XCTAssertEqual(OverlayItem.title("s1") { _ in "Fan" }, "Fan")
    }
}
