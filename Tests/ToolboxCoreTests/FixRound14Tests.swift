import XCTest
@testable import ToolboxCore

final class FixRound14Tests: XCTestCase {
    /// BUG 56 (run 13): System Information showed system_profiler's internal names.
    func testHardwareNamesAreReadable() {
        XCTAssertEqual(HardwareNode.readable("spdisplays_metal4"), "Metal 4")
        XCTAssertEqual(HardwareNode.readable("sppci_vendor_Apple"), "Apple")
        XCTAssertEqual(HardwareNode.readable("spdisplays_builtin"), "Built-in")
        XCTAssertEqual(HardwareNode.readable("spdisplays_gpu"), "GPU")
        XCTAssertEqual(HardwareNode.readable("spdisplays_display"), "Display")
        XCTAssertEqual(HardwareNode.readable("coreaudio_device"), "Audio device")
        XCTAssertEqual(HardwareNode.readable("Apple M3 Pro"), "Apple M3 Pro", "plain text stays as it is")
        XCTAssertEqual(HardwareNode.readable("1512 x 982 @ 120.00Hz"), "1512 x 982 @ 120.00Hz")
        XCTAssertEqual(HardwareNode.readable("Mac15,3"), "Mac15,3")
        XCTAssertEqual(HardwareNode.readable("LPDDR5"), "LPDDR5")
        XCTAssertEqual(HardwareNode.readable("/dev/disk3s1"), "/dev/disk3s1")
        XCTAssertEqual(HardwareNode.pretty("spdisplays_mtlgpufamilysupport"), "Metal support")
        XCTAssertEqual(HardwareNode.pretty("spdisplays_ndrvs"), "Displays")

        let json = #"""
        {"SPAudioDataType":[{"_name":"coreaudio_device","_items":[{"_name":"MacBook Pro Speakers","coreaudio_device_transport":"coreaudio_device_type_builtin"}]}],
         "SPDisplaysDataType":[{"_name":"Apple M3 Pro","spdisplays_mtlgpufamilysupport":"spdisplays_metal4","spdisplays_vendor":"sppci_vendor_Apple"}]}
        """#
        let tree = HardwareNode.tree(Data(json.utf8))
        let audio = tree.first { $0.id == "SPAudioDataType" }?.children.first
        XCTAssertEqual(audio?.title, "MacBook Pro Speakers", "the devices are Audio's rows, not under one \"Audio device\" item")
        XCTAssertTrue(audio?.children.contains { $0.title == "Transport" && $0.value == "Built-in" } ?? false, "\(audio?.children.map { "\($0.title)=\($0.value)" } ?? [])")
        let gpu = tree.first { $0.id == "SPDisplaysDataType" }?.children.first?.children ?? []
        XCTAssertTrue(gpu.contains { $0.title == "Metal support" && $0.value == "Metal 4" }, "\(gpu.map { "\($0.title)=\($0.value)" })")
        XCTAssertTrue(gpu.contains { $0.title == "Vendor" && $0.value == "Apple" })
    }

    /// BUG 56 still (run 14): the display item, Computer, Memory and NVMe rows.
    func testRemainingHardwareNames() {
        XCTAssertEqual(HardwareNode.pretty("_spdisplays_display-product-id"), "Display product ID")
        XCTAssertEqual(HardwareNode.pretty("_spdisplays_resolution"), "Resolution")
        XCTAssertEqual(HardwareNode.pretty("SPMemoryDataType"), "Size")
        XCTAssertEqual(HardwareNode.readable("proc 11:0:5:6"), "11 (5 performance, 6 efficiency)")
        XCTAssertEqual(HardwareNode.readable("guid_partition_map_type"), "GUID partition map")
        let json = #"""
        {"SPHardwareDataType":[{"_name":"hardware_overview","number_processors":"proc 11:0:5:6"}],
         "SPMemoryDataType":[{"SPMemoryDataType":"18 GB","dimm_type":"LPDDR5"}],
         "SPDisplaysDataType":[{"_name":"Apple M3 Pro","spdisplays_ndrvs":[{"_name":"spdisplays_display","_spdisplays_pixels":"3024 x 1964",
           "spdisplays_pixelresolution":"3024 x 1964","_spdisplays_resolution":"1512 x 982 @ 120.00Hz","spdisplays_resolution":"1512 x 982 @ 120.00Hz"}]}]}
        """#
        let tree = HardwareNode.tree(Data(json.utf8))
        let computer = tree.first { $0.id == "SPHardwareDataType" }?.children ?? []
        XCTAssertEqual(computer.map(\.title), ["Processors"])
        XCTAssertEqual(computer.first?.value, "11 (5 performance, 6 efficiency)")
        let memory = tree.first { $0.id == "SPMemoryDataType" }?.children ?? []
        XCTAssertTrue(memory.contains { $0.title == "Size" && $0.value == "18 GB" }, "\(memory.map(\.title))")
        let display = tree.first { $0.id == "SPDisplaysDataType" }?.children.first?.children.first { $0.title == "Displays" }?.children.first
        XCTAssertEqual(display?.title, "Display")
        XCTAssertEqual(display?.children.filter { $0.title == "Pixels" }.count, 1, "the same fact under two keys shows once")
        XCTAssertEqual(display?.children.filter { $0.title == "Resolution" }.count, 1)
    }
}
