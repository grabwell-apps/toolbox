import XCTest
@testable import ToolboxCore

final class FixRound16Tests: XCTestCase {
    /// BUG 62 (run 15): Thunderbolt, Network, Power and Bluetooth names.
    func testMoreHardwareNames() {
        XCTAssertEqual(HardwareNode.pretty("current_speed_key"), "Current speed")
        XCTAssertEqual(HardwareNode.pretty("spnetwork_service_order"), "Service order")
        XCTAssertEqual(HardwareNode.pretty("controller_firmwareVersion"), "Controller firmware version")
        XCTAssertEqual(HardwareNode.pretty("controller_productID"), "Controller product ID")
        XCTAssertEqual(HardwareNode.pretty("LowPowerMode"), "Low power mode")
        XCTAssertEqual(HardwareNode.pretty("PrioritizeNetworkReachabilityOverSleep"), "Prioritize network reachability over sleep")
        XCTAssertEqual(HardwareNode.pretty("sppower_battery_cycle_count"), "Battery cycle count")
        XCTAssertEqual(HardwareNode.readable("attrib_on"), "On")
        // BUG 64 (run 16).
        XCTAssertEqual(HardwareNode.pretty("os_loader"), "OS loader")
        XCTAssertEqual(HardwareNode.pretty("bsd_name"), "BSD name")
        XCTAssertEqual(HardwareNode.pretty("sppower_ac_charger_watts"), "AC charger watts")
        XCTAssertEqual(HardwareNode.pretty("domain_uuid_key"), "Domain UUID")
        XCTAssertEqual(HardwareNode.readable("TRUE"), "Yes")
        XCTAssertEqual(HardwareNode.pretty("receptacle_1_tag"), "Receptacle 1")
        XCTAssertEqual(HardwareNode.readable("receptacle_1_tag"), "Receptacle 1")
        XCTAssertEqual(HardwareNode.readable("receptacle_no_devices_connected"), "No devices connected")
        XCTAssertEqual(HardwareNode.readable("thunderboltusb4_bus_2"), "Thunderbolt/USB4 bus 2")
        XCTAssertEqual(HardwareNode.readable("spbattery_information"), "Battery")
        XCTAssertEqual(HardwareNode.readable("sppower_information"), "Power settings")
        let json = #"""
        {"SPBluetoothDataType":[{"device_not_connected":[{"Keyboard K1":{"device_minorType":"Keyboard"}},{"Mouse M2":{"device_minorType":"Mouse"}}]}],
         "SPPowerDataType":[{"_name":"spbattery_information"},{"_name":"sppower_information","AC Power":{"Wake On LAN":"Yes"}}]}
        """#
        let tree = HardwareNode.tree(Data(json.utf8))
        let bt = tree.first { $0.id == "SPBluetoothDataType" }?.children.first { $0.title == "Not connected" }?.children ?? []
        XCTAssertEqual(bt.map(\.title), ["Keyboard K1", "Mouse M2"], "devices keyed by name are named, not numbered")
        XCTAssertEqual(tree.first { $0.id == "SPPowerDataType" }?.children.map(\.title), ["Battery", "Power settings"])
    }
}
