import CoreAudio
import Foundation
import IOKit
import SystemConfiguration
import ToolboxCore

/// What the newer rule kinds look at: USB and Bluetooth devices, addresses, VPN, DNS, sound output, processor and idle
/// time. Each is read only while an enabled rule needs it; in the self-test every answer comes from a stub.
extension System {
    static var stubAwakeUSB: [String] = []
    static var stubAwakeBluetooth: [String] = []
    static var stubAwakeAddresses: [String] = []
    static var stubAwakeVPN = false
    static var stubAwakeDNS: [String] = []
    static var stubAwakeAudioOutput = ""
    static var stubAwakeAudioPlaying = false
    static var stubAwakeCPU: Double?
    /// How many times the Bluetooth list was asked for (the self-test checks it is only read when needed).
    static private(set) var awakeBluetoothReads = 0

    /// Names of the connected USB devices.
    static func awakeUSBNames() -> [String] {
        if selfTest { return stubAwakeUSB }
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &it) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(it) }
        var out: [String] = []
        var e = IOIteratorNext(it)
        while e != 0 {
            for key in ["USB Product Name", "kUSBProductString"] {
                if let n = IORegistryEntryCreateCFProperty(e, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String { out.append(n); break }
            }
            IOObjectRelease(e)
            e = IOIteratorNext(it)
        }
        return out
    }

    /// Names of the connected Bluetooth devices (the system profiler's report: slow, so the tool reads it off the main
    /// thread at most every 30 seconds).
    static func awakeBluetoothNames() -> [String] {
        awakeBluetoothReads += 1
        if selfTest { return stubAwakeBluetooth }
        return AwakeDeviceNames.bluetoothConnected(profiler: Data(diagOutput("/usr/sbin/system_profiler", ["SPBluetoothDataType", "-json"]).utf8))
    }

    /// IPv4 addresses of the interfaces that are up (not the loopback), and whether one of them is a VPN tunnel.
    static func awakeAddresses() -> (addresses: [String], vpn: Bool) {
        if selfTest { return (stubAwakeAddresses, stubAwakeVPN) }
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return ([], false) }
        defer { freeifaddrs(list) }
        var out: [String] = []
        var vpn = false
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let i = p {
            defer { p = i.pointee.ifa_next }
            let flags = Int32(i.pointee.ifa_flags)
            guard let a = i.pointee.ifa_addr, a.pointee.sa_family == UInt8(AF_INET), flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0 else { continue }
            let v = a.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            out.append(IPText.v4String(v))
            let name = String(cString: i.pointee.ifa_name)
            if ["utun", "ipsec", "ppp", "tun", "tap", "wg"].contains(where: { name.hasPrefix($0) }) { vpn = true }
        }
        return (out, vpn)
    }

    /// The DNS servers in use.
    static func awakeDNSServers() -> [String] {
        if selfTest { return stubAwakeDNS }
        guard let store = SCDynamicStoreCreate(nil, "toolbox-awake" as CFString, nil, nil) else { return [] }
        let dns = SCDynamicStoreCopyValue(store, "State:/Network/Global/DNS" as CFString) as? [String: Any]
        return dns?["ServerAddresses"] as? [String] ?? []
    }

    /// The default sound output's name, and whether an app is using it.
    static func awakeAudio() -> (output: String, playing: Bool) {
        if selfTest { return (stubAwakeAudioOutput, stubAwakeAudioPlaying) }
        var dev = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &dev) == noErr, dev != 0 else { return ("", false) }
        var name: Unmanaged<CFString>?
        size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        addr.mSelector = kAudioObjectPropertyName
        let text = withUnsafeMutablePointer(to: &name) { ptr -> String in
            guard AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, ptr) == noErr, let n = ptr.pointee else { return "" }
            return n.takeRetainedValue() as String
        }
        var running: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        addr.mSelector = kAudioDevicePropertyDeviceIsRunningSomewhere
        _ = AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &running)
        return (text, running != 0)
    }

    private static var awakeLastTicks: (busy: UInt64, total: UInt64, at: Date)?
    private static var awakeLastCPU: Double?
    /// Processor use since the previous reading (readings closer than 4 seconds return the last value).
    static func awakeCPUPercent(now: Date) -> Double? {
        if selfTest { return stubAwakeCPU }
        if let last = awakeLastTicks, now.timeIntervalSince(last.at) < 4 { return awakeLastCPU }
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let r = withUnsafeMutablePointer(to: &info) { p in p.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count) } }
        guard r == KERN_SUCCESS else { return nil }
        let t = info.cpu_ticks
        let busy = UInt64(t.0) + UInt64(t.1) + UInt64(t.3), total = busy + UInt64(t.2)
        defer { awakeLastTicks = (busy, total, now) }
        guard let last = awakeLastTicks, total > last.total else { return awakeLastCPU }
        awakeLastCPU = Double(busy &- last.busy) * 100 / Double(total - last.total)
        return awakeLastCPU
    }
}
