import AppKit
import CoreGraphics
import IOKit
import IOKit.ps
import IOKit.pwr_mgt
import ToolboxCore

/// A keep-awake request held with macOS (public power assertions; released when the session ends or the app quits).
final class AwakeHold {
    fileprivate var ids: [IOPMAssertionID] = []
    let system: Bool
    let display: Bool
    init(system: Bool, display: Bool) { self.system = system; self.display = display }
}

/// Power source as Keep Awake sees it.
struct PowerState: Equatable {
    var hasBattery = true
    var level: Int? = 80
    var onPower = true
    var lowPower = false
}

/// Keep Awake's part of the gateway: power assertions, power source, displays, processes, files, the pointer nudge,
/// the screen saver and closed-lid mode. In the self-test everything is recorded and answered from stubs.
extension System {
    static var stubPower = PowerState()
    static var stubExternalDisplays = 0
    static var stubRefuseAssertion = false
    static var stubAlivePIDs: Set<Int32> = []
    static var stubFileSizes: [String: Int64] = [:]
    static var stubRunningApps: Set<String> = []
    static var stubVolumes: Set<String> = []
    static var stubIdleSeconds: Double = 0
    static var stubRemoteSession = false
    /// Assertions the self-test would have held right now ("system" / "display").
    static private(set) var stubHeld: Set<String> = []

    /// Asks macOS to keep the Mac (and optionally the display) awake. nil when macOS refuses.
    static func holdAwake(system: Bool, display: Bool, reason: String) -> AwakeHold? {
        let hold = AwakeHold(system: system, display: display)
        if selfTest {
            record("awake hold system=\(system) display=\(display)")
            if stubRefuseAssertion { return nil }
            if system { stubHeld.insert("system") }
            if display { stubHeld.insert("display") }
            return hold
        }
        var types: [String] = []
        if system { types.append(kIOPMAssertionTypePreventUserIdleSystemSleep as String) }
        if display { types.append(kIOPMAssertionTypePreventUserIdleDisplaySleep as String) }
        for t in types {
            var id: IOPMAssertionID = 0
            let r = IOPMAssertionCreateWithName(t as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), reason as CFString, &id)
            guard r == kIOReturnSuccess else { release(hold); return nil }
            hold.ids.append(id)
        }
        return hold
    }

    static func release(_ hold: AwakeHold?) {
        guard let hold else { return }
        if selfTest {
            record("awake release")
            stubHeld = []
            return
        }
        for id in hold.ids { IOPMAssertionRelease(id) }
        hold.ids = []
    }

    /// Battery level, power adapter, Low Power Mode.
    static func powerState() -> PowerState {
        if selfTest { return stubPower }
        var p = PowerState(hasBattery: false, level: nil, onPower: true, lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled)
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return p }
        for src in list {
            guard let d = IOPSGetPowerSourceDescription(info, src)?.takeUnretainedValue() as? [String: Any],
                  d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else { continue }
            p.hasBattery = true
            if let cur = d[kIOPSCurrentCapacityKey] as? Int, let max = d[kIOPSMaxCapacityKey] as? Int, max > 0 { p.level = cur * 100 / max }
            p.onPower = (d[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue
        }
        return p
    }

    /// Displays other than the built-in one (mirrored ones count).
    static func externalDisplayCount() -> Int {
        if selfTest { return stubExternalDisplays }
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var n: UInt32 = 0
        guard CGGetOnlineDisplayList(16, &ids, &n) == .success else { return 0 }
        return ids.prefix(Int(n)).filter { CGDisplayIsBuiltin($0) == 0 }.count
    }

    static var runningAppIDs: Set<String> {
        if selfTest { return stubRunningApps }
        return Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
    }

    static var mountedVolumeNames: Set<String> {
        if selfTest { return stubVolumes }
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeNameKey], options: [.skipHiddenVolumes]) ?? []
        return Set(urls.compactMap { try? $0.resourceValues(forKeys: [.volumeNameKey]).volumeName })
    }

    static func isProcessAlive(_ pid: Int32) -> Bool {
        if selfTest { return stubAlivePIDs.contains(pid) }
        return kill(pid, 0) == 0 || errno == EPERM
    }

    static func processName(_ pid: Int32) -> String {
        if selfTest { return "test-process" }
        if let app = NSRunningApplication(processIdentifier: pid), let n = app.localizedName { return n }
        var buf = [CChar](repeating: 0, count: 1024)
        return proc_name(pid, &buf, 1024) > 0 ? String(cString: buf) : ""
    }

    /// Size of a file (nil when it's gone).
    static func fileSize(_ path: String) -> Int64? {
        if selfTest { return stubFileSizes[path] }
        guard let a = try? FileManager.default.attributesOfItem(atPath: path) else { return nil }
        if (a[.type] as? FileAttributeType) == .typeDirectory {
            // Safari's .download is a folder: add up what's in it.
            let e = FileManager.default.enumerator(at: URL(fileURLWithPath: path), includingPropertiesForKeys: [.fileSizeKey])
            var total: Int64 = 0
            while let u = e?.nextObject() as? URL { total += Int64((try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
            return total
        }
        return (a[.size] as? NSNumber)?.int64Value
    }

    /// Seconds since the last key press or mouse movement anywhere.
    static var idleSeconds: Double {
        if selfTest { return stubIdleSeconds }
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }

    /// Screen Sharing or a remote session is in use (the screen saver then isn't started).
    static var isRemoteSession: Bool {
        if selfTest { return stubRemoteSession }
        var pids = [pid_t](repeating: 0, count: 4096)
        let n = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard n > 0 else { return false }
        var buf = [CChar](repeating: 0, count: 256)
        for pid in pids.prefix(Int(n)) where pid > 0 {
            if proc_name(pid, &buf, 256) > 0, ["screensharingd", "AppleVNCServer"].contains(String(cString: buf)) { return true }
        }
        return false
    }

    /// Tells macOS the user is active (keeps chat apps from showing "away") and moves the pointer by one point and back.
    static func nudgePointer() {
        if selfTest { return record("nudge pointer") }
        var id: IOPMAssertionID = 0
        IOPMAssertionDeclareUserActivity("Keep Awake" as CFString, kIOPMUserActiveLocal, &id)
        guard AXIsProcessTrusted() else { return }
        let p = Displays.flip(NSEvent.mouseLocation, mainHeight: mainHeight)
        let src = CGEventSource(stateID: .hidSystemState)
        for q in [CGPoint(x: p.x + 1, y: p.y), p] {
            CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: q, mouseButton: .left)?.post(tap: .cghidEventTap)
        }
    }

    static func startScreenSaver() {
        if selfTest { return record("screen saver") }
        let url = URL(fileURLWithPath: "/System/Library/CoreServices/ScreenSaverEngine.app")
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    /// Keeps a drive spinning: rewrites a tiny hidden file at its top level.
    static func touchDrive(_ path: String) -> Bool {
        if selfTest { record("touch drive \((path as NSString).lastPathComponent)"); return true }
        let f = URL(fileURLWithPath: path).appendingPathComponent(".grabwell-keep-awake")
        return (try? Data("\(Date().timeIntervalSince1970)".utf8).write(to: f)) != nil
    }

    static func removeDriveMarker(_ path: String) {
        if selfTest { return }
        try? FileManager.default.removeItem(at: URL(fileURLWithPath: path).appendingPathComponent(".grabwell-keep-awake"))
    }

    /// Closed-lid mode: `pmset disablesleep` (system-wide, needs an administrator password each time).
    static func setSleepDisabled(_ on: Bool) -> Result<String, AdminError> {
        runAsAdmin("/usr/bin/pmset -a disablesleep \(on ? 1 : 0)",
                   reason: on ? L("Keep Awake wants to keep your Mac awake with the lid closed.")
                              : L("Keep Awake wants to let your Mac sleep with the lid closed again."))
    }

    /// Whether sleep is turned off system-wide (closed-lid mode left on).
    static var stubSleepDisabled = false
    static var isSleepDisabled: Bool {
        if selfTest { record("read sleep setting"); return stubSleepDisabled }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        p.arguments = ["-g"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return false }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self)
        return text.split(separator: "\n").contains { $0.contains("SleepDisabled") && $0.trimmingCharacters(in: .whitespaces).hasSuffix("1") }
    }
}
