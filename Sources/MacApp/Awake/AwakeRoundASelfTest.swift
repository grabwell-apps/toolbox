import Foundation
import ToolboxCore

extension SelfTest {
    /// Round A rules: devices, addresses, VPN, DNS, sound, processor, idle time, reversed and joined conditions, and a
    /// rule's own screen-saver delay. Everything is answered by stubs; nothing is read from this Mac.
    static func awakeRoundAChecks(_ tool: AwakeTool) {
        let diagBefore = System.realDiagReads, netBefore = System.realNetReads
        func applies(_ r: AwakeRule, _ setUp: () -> Void, _ msg: String) {
            tool.stop()
            tool.update { $0.rules = [r] }
            setUp()
            tool.refreshBluetooth(force: true)
            tool.refresh()
            check(tool.session?.kind == .rule && tool.session?.target == r.id, msg)
        }
        func stays(_ msg: String) {
            tool.refreshBluetooth(force: true)
            tool.refresh()
            check(tool.session == nil, msg)
        }

        var usb = AwakeRule(id: "usb", kind: .usbDevice); usb.device = "dock"
        applies(usb, { System.stubAwakeUSB = ["USB3.1 Hub", "CalDigit Dock"] }, "a USB device rule applies while a device with that name is connected")
        System.stubAwakeUSB = ["USB3.1 Hub"]
        stays("and stops when it is gone")

        var bt = AwakeRule(id: "bt", kind: .bluetoothDevice); bt.device = "headphones"
        let readsBefore = System.awakeBluetoothReads
        applies(bt, { System.stubAwakeBluetooth = ["Studio Headphones"] }, "a Bluetooth rule applies while the named device is connected")
        check(System.awakeBluetoothReads > readsBefore, "the Bluetooth list is read while a Bluetooth rule exists")
        System.stubAwakeBluetooth = []
        stays("and stops when it disconnects")
        tool.update { $0.rules = [] }
        let idleReads = System.awakeBluetoothReads
        tool.refreshBluetooth(force: true); tool.refresh()
        check(System.awakeBluetoothReads == idleReads, "without a Bluetooth rule the slow Bluetooth report is never read")

        var ip = AwakeRule(id: "ip", kind: .ipAddress); ip.addresses = "10.0.0.5-20, 192.168.7.0/24"
        applies(ip, { System.stubAwakeAddresses = ["192.168.7.44"] }, "an address rule applies inside a block")
        System.stubAwakeAddresses = ["192.168.8.1"]
        stays("and not outside it")

        applies(AwakeRule(id: "vpn", kind: .vpn), { System.stubAwakeVPN = true }, "a VPN rule applies while a tunnel is up")
        System.stubAwakeVPN = false
        stays("and stops when it closes")

        var dns = AwakeRule(id: "dns", kind: .dnsServer); dns.addresses = "1.1.1.1"
        applies(dns, { System.stubAwakeDNS = ["1.1.1.1", "1.0.0.1"] }, "a DNS rule applies while that server is in use")
        System.stubAwakeDNS = ["8.8.8.8"]
        stays("and stops when the servers change")

        var out = AwakeRule(id: "out", kind: .audioOutput); out.device = "AirPods"
        applies(out, { System.stubAwakeAudioOutput = "Someone's AirPods Pro" }, "a sound output rule applies while sound goes to that device")
        System.stubAwakeAudioOutput = "MacBook Pro Speakers"
        stays("and stops on another output")

        applies(AwakeRule(id: "play", kind: .audioPlaying), { System.stubAwakeAudioPlaying = true }, "a sound rule applies while sound plays")
        System.stubAwakeAudioPlaying = false
        stays("and stops when it is quiet")

        var cpu = AwakeRule(id: "cpu", kind: .cpuAbove); cpu.level = 60
        applies(cpu, { System.stubAwakeCPU = 85 }, "a processor rule applies above its level")
        System.stubAwakeCPU = 20
        stays("and stops below it")

        var idle = AwakeRule(id: "idle", kind: .idle); idle.idleMore = false; idle.idleMinutes = 10
        applies(idle, { System.stubIdleSeconds = 30 }, "an idle-time rule \"used within 10 min\" applies while the Mac is in use")
        System.stubIdleSeconds = 900
        stays("and stops after 10 idle minutes")
        System.stubIdleSeconds = 0

        var unplugged = AwakeRule(id: "unplugged", kind: .onPower); unplugged.reverse = true
        let power = System.stubPower
        applies(unplugged, { System.stubPower.onPower = false }, "a reversed rule applies when its condition is not so (adapter disconnected)")
        System.stubPower = power
        stays("and stops when the adapter is back")

        var both = AwakeRule(id: "both", kind: .externalDisplay)
        both.also = [AwakeRule(kind: .vpn)]
        tool.stop(); tool.update { $0.rules = [both] }
        System.stubExternalDisplays = 1; tool.refresh()
        check(tool.session == nil, "joined with \"and\": one condition alone isn't enough")
        System.stubAwakeVPN = true; tool.refresh()
        check(tool.session?.target == "both", "joined with \"and\": both together start it")
        System.stubExternalDisplays = 0; System.stubAwakeVPN = false; tool.refresh()
        both.matchAny = true
        applies(both, { System.stubAwakeVPN = true }, "joined with \"or\": either one starts it")
        System.stubAwakeVPN = false
        stays("joined with \"or\": neither, it stops")
        check(both.summary.contains(" or "), "the summary reads as one sentence with \"or\"")

        // A rule's own screen-saver delay wins over Extras' while it keeps the Mac awake.
        var saver = AwakeRule(id: "saver", kind: .vpn); saver.screenSaverMinutes = 2
        tool.update { $0.screenSaverMinutes = 30 }
        applies(saver, { System.stubAwakeVPN = true }, "a rule with its own screen-saver delay keeps awake")
        System.resetRecorded()
        System.stubIdleSeconds = 150; tool.slowTick()
        check(System.didRecord("screen saver"), "its own 2-minute screen-saver delay is used instead of Extras' 30 minutes")
        System.stubIdleSeconds = 0; tool.slowTick()
        System.stubAwakeVPN = false
        tool.update { $0.rules = []; $0.screenSaverMinutes = 0 }
        tool.stop()
        System.stubAwakeUSB = []; System.stubAwakeAddresses = []; System.stubAwakeDNS = []; System.stubAwakeAudioOutput = ""; System.stubAwakeCPU = nil
        check(System.realDiagReads == diagBefore && System.realNetReads == netBefore, "the new rule kinds read nothing from this Mac in the self-test")
    }
}
