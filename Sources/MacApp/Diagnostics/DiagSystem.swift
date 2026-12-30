import AppKit
import Darwin
import IOKit
import IOKit.ps
import IOKit.pwr_mgt
import Security
import ToolboxCore
import CNVMe
import UserNotifications

/// One open file descriptor of a process.
struct OpenFD: Hashable, Identifiable {
    var id: Int32 { fd }
    var fd: Int32
    var type: String
    var name: String
}

/// A file mapped into a process (program, libraries, other mapped files).
struct MappedFile: Hashable, Identifiable {
    var id: String { path }
    var path: String
    var address: UInt64
    var size: UInt64
}

struct ThreadRow: Hashable, Identifiable {
    var id: UInt64
    var cpu: Double
    var state: String
    var priority: Int32
    var name: String
    var cpuSeconds: Double
}

struct MemoryRegion: Hashable, Identifiable {
    var id: UInt64 { start }
    var start: UInt64
    var size: UInt64
    var protection: String
    var path: String
}

/// What the security inspector shows for a program file.
struct SignatureDetails: Equatable {
    var info: SignInfo
    var identifier = ""
    var hardened = false
    var platform = false
    var valid = false
    var validation = ""
    var entitlements: [String] = []
    var certificates: [String] = []
}

/// A read macOS refused ("macOS refused" is shown apart from "empty").
struct Refused: Error { var reason: String }

/// System Diagnostics' outside effects and readings. In the self-test and snapshots every reading comes from a stub
/// and every action (signals, priorities, launchctl, ejecting, admin prompts, web lookups) is only recorded; real
/// processes, launch items, drives, sensors and USB devices are never read or touched there. `realDiagReads` counts
/// real reads so tests can prove none happened.
extension System {
    static var stubProcesses: [ProcEntry] = []
    static var stubHoldings: [Int32: [HeldFile]] = [:]
    static var stubRefusedPIDs: Set<Int32> = []
    static var stubOpenFDs: [Int32: [OpenFD]] = [:]
    static var stubLibraries: [Int32: [MappedFile]] = [:]
    static var stubThreads: [Int32: [ThreadRow]] = [:]
    static var stubEnvironment: [Int32: (args: [String], env: [String])] = [:]
    static var stubEndpoints: [Endpoint] = []
    static var stubDrives: [DriveInfo] = []
    static var stubSensors: [SensorReading] = []
    static var stubBattery = BatteryReading()
    static var stubUSB: [USBDevice] = []
    static var stubHardware = HardwareSummary()
    static var stubHardwareJSON = Data()
    static var stubSigner = SignInfo(kind: .developerID, teamID: "TEST123456", signer: "Example Developer", notarized: true)
    static var stubSigners: [String: SignInfo] = [:]
    static var stubCron = ""
    static var stubDisabledLabels = ""
    static var stubProcessWindows: [(pid: Int32, app: String, title: String)] = []
    static var stubSignalResult: Int32 = 0
    static var stubTaskLog = ""
    static var stubVirusTotal: [String: String] = [:]
    static var stubKeychain: [String: String] = [:]
    static var stubLaunchStatus: [String: String] = [:]
    static var stubCPU = CPULoad(user: 12, system: 6, idle: 82)
    static var stubCores: [CPULoad] = []
    static var stubMemory: MemoryReading = { var m = MemoryReading(); m.total = 16_000_000_000; m.app = 6_000_000_000; m.wired = 2_000_000_000; m.compressed = 1_000_000_000; m.cached = 3_000_000_000; m.free = 4_000_000_000; m.swapUsed = 500_000_000; m.swapTotal = 2_000_000_000; return m }()
    static var stubGPU: Double? = 7
    static private(set) var realDiagReads = 0
    private static func real() { realDiagReads += 1 }
    static func noteRealDiagRead() { real() }

    // MARK: Processes

    private static var timebase: (numer: UInt32, denom: UInt32) = {
        var t = mach_timebase_info_data_t()
        mach_timebase_info(&t)
        return (t.numer, max(1, t.denom))
    }()
    static func machSeconds(_ ticks: UInt64) -> Double { Double(ticks) * Double(timebase.numer) / Double(timebase.denom) / 1e9 }

    private static var userNames: [UInt32: String] = [:]
    private static let userLock = NSLock()
    static func userName(_ uid: UInt32) -> String {
        userLock.lock(); defer { userLock.unlock() }
        if let n = userNames[uid] { return n }
        let n = getpwuid(uid).map { String(cString: $0.pointee.pw_name) } ?? String(uid)
        userNames[uid] = n
        return n
    }

    static func cString<T>(_ t: T) -> String {
        withUnsafeBytes(of: t) { raw in String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self) }
    }

    static func allPIDs() -> [Int32] {
        if selfTest { return stubProcesses.map(\.pid) }
        let n = proc_listpids(UInt32(PROC_ALL_PIDS), 0, nil, 0)
        guard n > 0 else { return [] }
        var buf = [Int32](repeating: 0, count: Int(n) / MemoryLayout<Int32>.size + 64)
        let got = proc_listpids(UInt32(PROC_ALL_PIDS), 0, &buf, Int32(buf.count * MemoryLayout<Int32>.size))
        return Array(Set(buf.prefix(max(0, Int(got)) / MemoryLayout<Int32>.size).filter { $0 >= 0 })).sorted()
    }

    static func programPath(_ pid: Int32) -> String {
        if selfTest { return stubProcesses.first { $0.pid == pid }?.path ?? "" }
        var buf = [CChar](repeating: 0, count: 4096)
        return proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 ? String(cString: buf) : ""
    }

    /// Apps that macOS knows (bundle ids, regular apps), read on the main thread.
    static func runningApps() -> [Int32: (bundleID: String, isApp: Bool, name: String)] {
        if selfTest { return [:] }
        return onMain {
            var out: [Int32: (String, Bool, String)] = [:]
            for a in NSWorkspace.shared.runningApplications { out[a.processIdentifier] = (a.bundleIdentifier ?? "", a.activationPolicy == .regular, a.localizedName ?? "") }
            return out.mapValues { (bundleID: $0.0, isApp: $0.1, name: $0.2) }
        }
    }

    /// Processes holding a power assertion that keeps the Mac awake.
    static func sleepPreventers() -> Set<Int32> {
        var dict: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&dict) == kIOReturnSuccess, let d = dict?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return [] }
        let kinds: Set<String> = ["PreventUserIdleSystemSleep", "PreventSystemSleep", "NoIdleSleepAssertion", "PreventUserIdleDisplaySleep"]
        return Set(d.compactMap { pid, list in list.contains { kinds.contains($0["AssertType"] as? String ?? "") } ? pid.int32Value : nil })
    }

    /// Every process macOS lists, with what it lets us read. Blank figures = macOS refused.
    static func processList(apps: [Int32: (bundleID: String, isApp: Bool, name: String)]) -> [ProcEntry] {
        if selfTest { record("read processes"); return stubProcesses }
        real()
        let preventers = sleepPreventers()
        let translatedOK = isAppleSilicon
        var out: [ProcEntry] = []
        for pid in allPIDs() {
            var bi = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            var e: ProcEntry
            var status: Int32
            if proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bi, size) == size {
                var name = cString(bi.pbi_name)
                if name.isEmpty { name = cString(bi.pbi_comm) }
                e = ProcEntry(pid: pid, ppid: Int32(bi.pbi_ppid), name: name, path: programPath(pid), uid: bi.pbi_uid, user: userName(bi.pbi_uid))
                e.start = Date(timeIntervalSince1970: Double(bi.pbi_start_tvsec) + Double(bi.pbi_start_tvusec) / 1e6)
                e.nice = bi.pbi_nice
                status = Int32(bi.pbi_status)
            } else {
                // Other users' and system processes: macOS gives a standard user only the basics (name, parent, owner,
                // start); their figures stay blank until the administrator snapshot fills them in.
                var kp = kinfo_proc(); var ksize = MemoryLayout<kinfo_proc>.size
                var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
                guard sysctl(&mib, 4, &kp, &ksize, nil, 0) == 0, ksize > 0 else { continue }
                let uid = kp.kp_eproc.e_ucred.cr_uid
                e = ProcEntry(pid: pid, ppid: kp.kp_eproc.e_ppid, name: cString(kp.kp_proc.p_comm), path: programPath(pid), uid: uid, user: userName(uid))
                let st = kp.kp_proc.p_un.__p_starttime
                if st.tv_sec > 0 { e.start = Date(timeIntervalSince1970: Double(st.tv_sec) + Double(st.tv_usec) / 1e6) }
                e.nice = Int32(kp.kp_proc.p_nice)
                status = Int32(kp.kp_proc.p_stat)
            }
            if pid == 0 { e.name = "kernel_task" }
            switch status { case 2: e.state = .running; case 3: e.state = .sleeping; case 4: e.state = .stopped; case 5: e.state = .zombie; default: e.state = .unknown }
            var ti = proc_taskinfo()
            let tsize = Int32(MemoryLayout<proc_taskinfo>.size)
            if proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &ti, tsize) == tsize {
                e.resident = Int64(ti.pti_resident_size)
                e.threads = ti.pti_threadnum
            }
            var ri = rusage_info_v4()
            let ok = withUnsafeMutablePointer(to: &ri) { p in p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) } } == 0
            if ok {
                e.cpuSeconds = machSeconds(ri.ri_user_time + ri.ri_system_time)
                e.footprint = Int64(ri.ri_phys_footprint)
                e.diskRead = Int64(ri.ri_diskio_bytesread)
                e.diskWrite = Int64(ri.ri_diskio_byteswritten)
                e.energyNJ = Double(ri.ri_billed_energy)
                e.wakeups = Int64(ri.ri_pkg_idle_wkups + ri.ri_interrupt_wkups)
            }
            if let a = apps[pid] { e.bundleID = a.bundleID; e.isApp = a.isApp; if a.isApp && !a.name.isEmpty { e.name = a.name } }
            e.preventingSleep = preventers.contains(pid)
            if translatedOK { e.arch = isTranslated(pid) ? "Intel" : "Apple" } else { e.arch = "Intel" }
            var prio = getpriority(PRIO_DARWIN_PROCESS, id_t(pid))
            if prio == -1 { prio = 0 }
            e.background = prio & 0x1000 != 0
            out.append(e)
        }
        return out
    }

    static let isAppleSilicon: Bool = {
        var v: Int32 = 0; var s = MemoryLayout<Int32>.size
        return sysctlbyname("hw.optional.arm64", &v, &s, nil, 0) == 0 && v == 1
    }()

    private static var translated: [Int32: Bool] = [:]
    static func isTranslated(_ pid: Int32) -> Bool {
        if let t = translated[pid] { return t }
        var kp = kinfo_proc(); var size = MemoryLayout<kinfo_proc>.size
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        let t = sysctl(&mib, 4, &kp, &size, nil, 0) == 0 && (kp.kp_proc.p_flag & 0x20000) != 0
        translated[pid] = t
        return t
    }

    /// Arguments and environment (KERN_PROCARGS2); nil = macOS refused.
    static func arguments(_ pid: Int32) -> (args: [String], env: [String])? {
        if selfTest { return stubEnvironment[pid] }
        real()
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0 else { return nil }
        return ProcArgs.parse(Data(buf.prefix(size))).map { ($0.args, $0.env) }
    }

    static func openFiles(_ pid: Int32) -> Result<[OpenFD], Refused> {
        if selfTest { return stubRefusedPIDs.contains(pid) ? .failure(Refused(reason: L("macOS refused"))) : .success(stubOpenFDs[pid] ?? []) }
        real()
        let stride = MemoryLayout<proc_fdinfo>.stride
        let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard size > 0 else { return .failure(Refused(reason: String(cString: strerror(errno)))) }
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(size) / stride + 16)
        let got = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, Int32(fds.count * stride))
        guard got > 0 else { return .failure(Refused(reason: String(cString: strerror(errno)))) }
        var out: [OpenFD] = []
        for f in fds.prefix(Int(got) / stride) {
            switch Int32(f.proc_fdtype) {
            case PROX_FDTYPE_VNODE:
                var vi = vnode_fdinfowithpath()
                let s = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
                let path = proc_pidfdinfo(pid, f.proc_fd, PROC_PIDFDVNODEPATHINFO, &vi, s) == s ? cString(vi.pvip.vip_path) : ""
                out.append(OpenFD(fd: f.proc_fd, type: L("File"), name: path))
            case PROX_FDTYPE_SOCKET:
                out.append(OpenFD(fd: f.proc_fd, type: L("Socket"), name: socketText(pid, f.proc_fd)))
            case PROX_FDTYPE_PIPE: out.append(OpenFD(fd: f.proc_fd, type: L("Pipe"), name: ""))
            case PROX_FDTYPE_KQUEUE: out.append(OpenFD(fd: f.proc_fd, type: L("Kernel queue"), name: ""))
            default: out.append(OpenFD(fd: f.proc_fd, type: L("Other"), name: ""))
            }
        }
        return .success(out)
    }

    private static func socketText(_ pid: Int32, _ fd: Int32) -> String {
        guard let e = endpoint(pid, fd, name: "") else { return L("Local socket") }
        return e.isUnconnected ? "\(e.proto.title) \(e.localAddress):\(e.localPort) (\(e.state.isEmpty ? L("idle") : e.state))" : "\(e.proto.title) \(e.localAddress):\(e.localPort) → \(e.remoteAddress):\(e.remotePort) (\(e.state))"
    }

    private static func address(_ ini: in_sockinfo, local: Bool) -> String {
        var buf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        if ini.insi_vflag & 0x2 != 0 {
            var a = local ? ini.insi_laddr.ina_6 : ini.insi_faddr.ina_6
            inet_ntop(AF_INET6, &a, &buf, socklen_t(buf.count))
        } else {
            var a = local ? ini.insi_laddr.ina_46.i46a_addr4 : ini.insi_faddr.ina_46.i46a_addr4
            inet_ntop(AF_INET, &a, &buf, socklen_t(buf.count))
        }
        return String(cString: buf)
    }

    private static func endpoint(_ pid: Int32, _ fd: Int32, name: String) -> Endpoint? {
        var si = socket_fdinfo()
        let s = Int32(MemoryLayout<socket_fdinfo>.size)
        guard proc_pidfdinfo(pid, fd, PROC_PIDFDSOCKETINFO, &si, s) == s else { return nil }
        let kind = si.psi.soi_kind
        let v6 = si.psi.soi_family == AF_INET6
        let ini: in_sockinfo
        var state = ""
        let tcp: Bool
        if kind == 2 { ini = si.psi.soi_proto.pri_tcp.tcpsi_ini; state = Endpoint.tcpState(si.psi.soi_proto.pri_tcp.tcpsi_state); tcp = true }
        else if kind == 1 { ini = si.psi.soi_proto.pri_in; tcp = si.psi.soi_protocol == IPPROTO_TCP }
        else { return nil }
        let lport = Int(UInt16(bigEndian: UInt16(truncatingIfNeeded: ini.insi_lport)))
        let fport = Int(UInt16(bigEndian: UInt16(truncatingIfNeeded: ini.insi_fport)))
        let proto: Endpoint.Proto = tcp ? (v6 ? .tcp6 : .tcp4) : (v6 ? .udp6 : .udp4)
        var remote = fport == 0 ? "" : address(ini, local: false)
        if remote == "0.0.0.0" || remote == "::" { remote = "" }
        return Endpoint(proto: proto, localAddress: address(ini, local: true), localPort: lport, remoteAddress: remote, remotePort: fport, state: state, pid: pid, process: name)
    }

    /// Every TCP and UDP endpoint of the processes macOS lets us read.
    static func endpoints() -> [Endpoint] {
        if selfTest { record("read endpoints"); return stubEndpoints }
        real()
        var out: [Endpoint] = []
        let stride = MemoryLayout<proc_fdinfo>.stride
        for pid in allPIDs() {
            let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
            guard size > 0 else { continue }
            var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(size) / stride + 16)
            let got = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, Int32(fds.count * stride))
            guard got > 0 else { continue }
            var name = ""
            for f in fds.prefix(Int(got) / stride) where Int32(f.proc_fdtype) == PROX_FDTYPE_SOCKET {
                if name.isEmpty { var b = [CChar](repeating: 0, count: 256); proc_name(pid, &b, 256); name = String(cString: b) }
                if let e = endpoint(pid, f.proc_fd, name: name) { out.append(e) }
            }
        }
        return out
    }

    /// Files a process holds: open files, its current folder, its program and mapped libraries.
    static func holdings(_ list: [ProcEntry], libraries withLibraries: Bool) -> [ProcessHoldings] {
        if selfTest {
            record("read holdings")
            return list.map { e in ProcessHoldings(pid: e.pid, name: e.name, uid: e.uid, user: e.user, program: e.path, held: stubHoldings[e.pid] ?? [], refused: stubRefusedPIDs.contains(e.pid)) }
        }
        real()
        return list.map { e in
            var held: [HeldFile] = []
            var refused = false
            if !e.path.isEmpty { held.append(HeldFile(.program, e.path)) }
            switch openFiles(e.pid) {
            case .success(let fds): held += fds.filter { $0.type == L("File") && !$0.name.isEmpty }.map { HeldFile(.open, $0.name) }
            case .failure: refused = true
            }
            var vp = proc_vnodepathinfo()
            let s = Int32(MemoryLayout<proc_vnodepathinfo>.size)
            if proc_pidinfo(e.pid, PROC_PIDVNODEPATHINFO, 0, &vp, s) == s { let c = cString(vp.pvi_cdir.vip_path); if !c.isEmpty { held.append(HeldFile(.folder, c)) } }
            if withLibraries, case .success(let libs) = libraries(e.pid, cap: 3000) { held += libs.map { HeldFile(.library, $0.path) } }
            return ProcessHoldings(pid: e.pid, name: e.name, uid: e.uid, user: e.user, program: e.path, held: held, refused: refused)
        }
    }

    static func libraries(_ pid: Int32, cap: Int = 20000) -> Result<[MappedFile], Refused> {
        if selfTest { return stubRefusedPIDs.contains(pid) ? .failure(Refused(reason: L("macOS refused"))) : .success(stubLibraries[pid] ?? []) }
        real()
        var addr: UInt64 = 0
        var info = proc_regionwithpathinfo()
        let s = Int32(MemoryLayout<proc_regionwithpathinfo>.size)
        var seen: [String: MappedFile] = [:]
        var n = 0
        while n < cap {
            let r = proc_pidinfo(pid, PROC_PIDREGIONPATHINFO, addr, &info, s)
            if r <= 0 { if n == 0 { return .failure(Refused(reason: String(cString: strerror(errno)))) }; break }
            let start = info.prp_prinfo.pri_address, size = info.prp_prinfo.pri_size
            let path = cString(info.prp_vip.vip_path)
            if !path.isEmpty {
                if var m = seen[path] { m.size += size; seen[path] = m } else { seen[path] = MappedFile(path: path, address: start, size: size) }
            }
            guard size > 0, start &+ size > addr else { break }
            addr = start &+ size
            n += 1
        }
        return .success(seen.values.sorted { $0.address < $1.address })
    }

    static func memoryRegions(_ pid: Int32, cap: Int = 5000) -> Result<[MemoryRegion], Refused> {
        if selfTest { return .success((stubLibraries[pid] ?? []).map { MemoryRegion(start: $0.address, size: $0.size, protection: "r-x", path: $0.path) }) }
        real()
        var addr: UInt64 = 0
        var info = proc_regionwithpathinfo()
        let s = Int32(MemoryLayout<proc_regionwithpathinfo>.size)
        var out: [MemoryRegion] = []
        while out.count < cap {
            let r = proc_pidinfo(pid, PROC_PIDREGIONPATHINFO, addr, &info, s)
            if r <= 0 { if out.isEmpty { return .failure(Refused(reason: String(cString: strerror(errno)))) }; break }
            let p = info.prp_prinfo
            let prot = (p.pri_protection & 1 != 0 ? "r" : "-") + (p.pri_protection & 2 != 0 ? "w" : "-") + (p.pri_protection & 4 != 0 ? "x" : "-")
            out.append(MemoryRegion(start: p.pri_address, size: p.pri_size, protection: prot, path: cString(info.prp_vip.vip_path)))
            guard p.pri_size > 0 else { break }
            addr = p.pri_address &+ p.pri_size
        }
        return .success(out)
    }

    static func threads(_ pid: Int32) -> Result<[ThreadRow], Refused> {
        if selfTest { return stubRefusedPIDs.contains(pid) ? .failure(Refused(reason: L("macOS refused"))) : .success(stubThreads[pid] ?? []) }
        real()
        let size = proc_pidinfo(pid, PROC_PIDLISTTHREADS, 0, nil, 0)
        guard size > 0 else { return .failure(Refused(reason: String(cString: strerror(errno)))) }
        var ids = [UInt64](repeating: 0, count: Int(size) / 8 + 8)
        let got = proc_pidinfo(pid, PROC_PIDLISTTHREADS, 0, &ids, Int32(ids.count * 8))
        guard got > 0 else { return .failure(Refused(reason: String(cString: strerror(errno)))) }
        var out: [ThreadRow] = []
        for tid in ids.prefix(Int(got) / 8) {
            var ti = proc_threadinfo()
            let s = Int32(MemoryLayout<proc_threadinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTHREADINFO, tid, &ti, s) == s else { continue }
            let states = [1: L("Running"), 2: L("Stopped"), 3: L("Waiting"), 4: L("Uninterruptible"), 5: L("Halted")]
            out.append(ThreadRow(id: tid, cpu: Double(ti.pth_cpu_usage) / 10, state: states[Int(ti.pth_run_state)] ?? "", priority: ti.pth_priority,
                                 name: cString(ti.pth_name), cpuSeconds: machSeconds(ti.pth_user_time + ti.pth_system_time)))
        }
        return .success(out)
    }

    /// Windows on screen with the process that owns each (titles need Screen Recording; names don't).
    static func screenWindows() -> [(pid: Int32, app: String, title: String)] {
        if selfTest { return stubProcessWindows }
        real()
        let list = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
        return list.compactMap { w in
            guard let pid = w[kCGWindowOwnerPID as String] as? Int32, (w[kCGWindowLayer as String] as? Int) == 0 else { return nil }
            return (pid, w[kCGWindowOwnerName as String] as? String ?? "", w[kCGWindowName as String] as? String ?? "")
        }
    }

    // MARK: Process actions (recorded only in tests: no real process is ever signalled)

    /// Sends a signal; returns 0 or the error number.
    @discardableResult
    static func sendSignal(_ pid: Int32, _ sig: Int32) -> Int32 {
        if selfTest { record("signal \(sig) \(pid)"); return stubSignalResult }
        return kill(pid, sig) == 0 ? 0 : errno
    }

    /// Asks an app to quit the normal way (it may ask to save); false when it isn't an app.
    @discardableResult
    static func quitApp(pid: Int32) -> Bool {
        if selfTest { record("quit app \(pid)"); return stubSignalResult == 0 }
        return onMain { NSRunningApplication(processIdentifier: pid)?.terminate() ?? false }
    }

    static func setNice(_ pid: Int32, _ nice: Int32) -> Int32 {
        if selfTest { record("renice \(nice) \(pid)"); return stubSignalResult }
        return setpriority(PRIO_PROCESS, id_t(pid), nice) == 0 ? 0 : errno
    }

    static func setBackground(_ pid: Int32, _ on: Bool) -> Int32 {
        if selfTest { record("background \(on) \(pid)"); return stubSignalResult }
        return setpriority(PRIO_DARWIN_PROCESS, id_t(pid), on ? 0x1000 : 0) == 0 ? 0 : errno
    }

    static func startProgram(_ path: String, _ args: [String]) throws {
        if selfTest { return record("start \((path as NSString).lastPathComponent)") }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try p.run()
    }

    static func appAction(_ pid: Int32, _ action: String) {
        if selfTest { return record("app \(action) \(pid)") }
        onMain {
            guard let a = NSRunningApplication(processIdentifier: pid) else { return }
            switch action {
            case "front": a.activate()
            case "hide": a.hide()
            case "show": a.unhide()
            default: break
            }
        }
    }

    /// `sample` of a process for some seconds into a file (the report Activity Monitor's Sample Process makes).
    static func sampleProcess(_ pid: Int32, seconds: Int, to url: URL) -> Bool {
        if selfTest, !isScratch(url) { record("sample \(pid)"); return true }
        if selfTest { record("sample \(pid)"); return (try? Data("Sample of \(pid)\n".utf8).write(to: url)) != nil }
        return run("/usr/bin/sample", [String(pid), String(seconds), "-file", url.path], writesTo: url) == 0
    }

    enum SessionEvent: String { case lock, logOut, restart, sleep, shutDown }
    static func sessionEvent(_ e: SessionEvent) {
        if selfTest { return record("session \(e.rawValue)") }
        let code: String
        switch e {
        case .lock: _ = run("/usr/bin/pmset", ["displaysleepnow"], writesTo: URL(fileURLWithPath: NSTemporaryDirectory())); return
        case .logOut: code = "rlgo"
        case .restart: code = "rrst"
        case .sleep: code = "slep"
        case .shutDown: code = "rsdn"
        }
        var err: NSDictionary?
        NSAppleScript(source: "tell application \"loginwindow\" to «event aevt\(code)»")?.executeAndReturnError(&err)
    }

    // MARK: Code signatures and file details

    private static var signatureCache: [String: SignatureDetails] = [:]
    static func signature(_ path: String) -> SignatureDetails {
        if selfTest { let i = stubSigners[path] ?? stubSigner; return SignatureDetails(info: i, identifier: "com.example.test", hardened: true, valid: i.kind != .invalid, validation: L("Valid"), entitlements: ["com.apple.security.app-sandbox"], certificates: [i.signer]) }
        if let c = signatureCache[path] { return c }
        real()
        var d = SignatureDetails(info: SignInfo(kind: .unknown))
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code) == errSecSuccess, let code else { return d }
        let status = SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: 0), nil)
        var info: CFDictionary?
        SecCodeCopySigningInformation(code, SecCSFlags(rawValue: UInt32(kSecCSSigningInformation) | UInt32(kSecCSRequirementInformation)), &info)
        let dict = info as? [String: Any] ?? [:]
        d.identifier = dict[kSecCodeInfoIdentifier as String] as? String ?? ""
        let flags = (dict[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
        d.hardened = flags & 0x10000 != 0
        d.platform = (dict["platform-identifier"] as? NSNumber) != nil
        if let ents = dict[kSecCodeInfoEntitlementsDict as String] as? [String: Any] { d.entitlements = ents.keys.sorted() }
        let certs = dict[kSecCodeInfoCertificates as String] as? [SecCertificate] ?? []
        d.certificates = certs.compactMap { SecCertificateCopySubjectSummary($0) as String? }
        func meets(_ r: String) -> Bool {
            var req: SecRequirement?
            guard SecRequirementCreateWithString(r as CFString, [], &req) == errSecSuccess, let req else { return false }
            return SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: 0), req) == errSecSuccess
        }
        let team = dict[kSecCodeInfoTeamIdentifier as String] as? String ?? ""
        let signer = d.certificates.first ?? ""
        if status == errSecCSUnsigned || dict[kSecCodeInfoIdentifier as String] == nil { d.info = SignInfo(kind: .unsigned) }
        else if status != errSecSuccess { d.info = SignInfo(kind: .invalid, teamID: team, signer: signer) }
        else if flags & 0x2 != 0 { d.info = SignInfo(kind: .adHoc) }
        else if meets("anchor apple") { d.info = SignInfo(kind: .apple, signer: "Apple") }
        else if meets("anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.9]") { d.info = SignInfo(kind: .appStore, teamID: team, signer: signer) }
        else if meets("anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] and certificate leaf[field.1.2.840.113635.100.6.1.13]") {
            d.info = SignInfo(kind: .developerID, teamID: team, signer: signer, notarized: meets("notarized"))
        } else { d.info = SignInfo(kind: .otherSigned, teamID: team, signer: signer) }
        d.valid = status == errSecSuccess
        d.validation = status == errSecSuccess ? L("Valid") : (SecCopyErrorMessageString(status, nil) as String? ?? String(status))
        signatureCache[path] = d
        return d
    }

    static func fileHashes(_ path: String) -> [String: String] {
        if selfTest && !isScratch(URL(fileURLWithPath: path)) { return ["MD5": "00", "SHA-1": "11", "SHA-256": "stubsha256" + String(path.count)] }
        guard let r = try? MultiHasher.hash(file: URL(fileURLWithPath: path), algorithms: [.md5, .sha1, .sha256]) else { return [:] }
        return Dictionary(uniqueKeysWithValues: r.map { ($0.key.title, Hex.string($0.value)) })
    }

    /// The file a bundle runs (its main executable), or the file itself.
    static func executable(of path: String) -> String {
        if selfTest && !isScratch(URL(fileURLWithPath: path)) { return path }
        if let b = Bundle(path: path), let e = b.executablePath { return e }
        return path
    }

    static var stubQuarantined: Set<String> = []
    static func isQuarantined(_ path: String) -> Bool {
        if selfTest && !isScratch(URL(fileURLWithPath: path)) { return stubQuarantined.contains(path) }
        return getxattr(path, "com.apple.quarantine", nil, 0, 0, 0) > 0 }
    static func removeQuarantine(_ path: String) -> Bool {
        if selfTest, !isScratch(URL(fileURLWithPath: path)) { record("unquarantine \(path)"); return true }
        if selfTest { record("unquarantine \((path as NSString).lastPathComponent)") }
        return removexattr(path, "com.apple.quarantine", 0) == 0
    }

    // MARK: Launch items

    /// Where launch items are read: the real home and startup disk, or scratch folders in the self-test.
    static var launchRoots: (home: String, system: String) {
        if selfTest, let r = scratchRoot { return (r.appendingPathComponent("LaunchHome").path, r.appendingPathComponent("LaunchSystem").path) }
        return (NSHomeDirectory(), "")
    }

    static func cronTable() -> String {
        if selfTest { return stubCron }
        real()
        return diagOutput("/usr/bin/crontab", ["-l"])
    }

    static func disabledLabelsText() -> String {
        if selfTest { return stubDisabledLabels }
        real()
        return diagOutput("/bin/launchctl", ["print-disabled", "gui/\(getuid())"]) + "\n" + diagOutput("/bin/launchctl", ["print-disabled", "system"])
    }

    static func safariExtensions() -> [String] {
        if selfTest { return [] }
        real()
        return diagOutput("/usr/bin/pluginkit", ["-mA", "-p", "com.apple.Safari.web-extension"]).split(separator: "\n").compactMap { line in
            let t = line.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "+-!= "))
            return t.isEmpty ? nil : t
        }
    }

    /// launchctl status of a label: running PID, last exit, or "not loaded".
    static func launchStatus(_ label: String) -> String {
        if selfTest { return stubLaunchStatus[label] ?? L("Not loaded") }
        let out = diagOutput("/bin/launchctl", ["list", label])
        if out.isEmpty { return L("Not loaded") }
        var pid = "", exit = ""
        for line in out.split(separator: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("\"PID\"") { pid = t.components(separatedBy: "=").last?.trimmingCharacters(in: CharacterSet(charactersIn: " ;")) ?? "" }
            if t.hasPrefix("\"LastExitStatus\"") { exit = t.components(separatedBy: "=").last?.trimmingCharacters(in: CharacterSet(charactersIn: " ;")) ?? "" }
        }
        if !pid.isEmpty { return Lf(L("Running (PID %@)"), pid) }
        return exit.isEmpty ? L("Idle") : Lf(L("Idle (last exit %@)"), exit)
    }

    /// Loads, unloads, enables, disables or runs a task now. Recorded only in tests (no real launch item changes).
    @discardableResult
    static func launchctl(_ args: [String], admin: Bool = false) -> (ok: Bool, output: String) {
        if selfTest { record("launchctl \(args.joined(separator: " "))"); return (true, "") }
        if admin {
            let cmd = (["/bin/launchctl"] + args).map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " ")
            switch runAsAdmin(cmd, reason: L("Grabwell Toolbox wants to change a system launch item.")) { case .success(let o): return (true, o); case .failure(let e): return (false, e.message) }
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe; p.standardError = pipe
        do { try p.run() } catch { return (false, error.localizedDescription) }
        let d = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus == 0, String(decoding: d, as: UTF8.self))
    }

    /// Writes a task file: the user's own folder directly, system folders after an admin prompt. Scratch only in tests.
    static func writeLaunchFile(_ data: Data, to url: URL) throws {
        if selfTest, !isScratch(url) { return record("write launch file \(url.lastPathComponent)") }
        if url.path.hasPrefix("/Library/") && !selfTest {
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".plist")
            try data.write(to: tmp)
            defer { try? FileManager.default.removeItem(at: tmp) }
            func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
            if case .failure(let e) = runAsAdmin("/bin/cp \(q(tmp.path)) \(q(url.path)) && /usr/sbin/chown root:wheel \(q(url.path)) && /bin/chmod 644 \(q(url.path))", reason: L("Grabwell Toolbox wants to save a system task.")) {
                throw ToolError(message: e.message)
            }
            return
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        if selfTest { record("write launch file \(url.lastPathComponent)") }
    }

    static func taskLog(_ program: String, minutes: Int) -> String {
        if selfTest { record("log show"); return stubTaskLog }
        let name = (program as NSString).lastPathComponent.replacingOccurrences(of: "'", with: "")
        return diagOutput("/usr/bin/log", ["show", "--style", "compact", "--last", "\(minutes)m", "--predicate", "process == '\(name)'"])
    }

    /// Runs a command now and returns what it printed (Test). Recorded only in tests.
    static func runNow(_ args: [String], timeout: TimeInterval = 20) -> (code: Int32, output: String) {
        if selfTest { record("run now \(args.first.map { ($0 as NSString).lastPathComponent } ?? "")"); return (0, "ok\n") }
        guard let exe = args.first else { return (1, "") }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: (exe as NSString).expandingTildeInPath)
        p.arguments = Array(args.dropFirst())
        let pipe = Pipe()
        p.standardOutput = pipe; p.standardError = pipe
        do { try p.run() } catch { return (1, error.localizedDescription) }
        let deadline = Date().addingTimeInterval(timeout)
        while p.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        if p.isRunning { p.terminate() }
        let d = pipe.fileHandleForReading.readDataToEndOfFile()
        return (p.terminationStatus, String(decoding: d, as: UTF8.self))
    }

    // MARK: VirusTotal (only with the user's key and switch; hashes only, files only on Submit)

    static func keychainKey(_ account: String) -> String? {
        if selfTest { return stubKeychain[account] }
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: AppInfo.bundleID, kSecAttrAccount as String: account, kSecReturnData as String: true]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    static func setKeychainKey(_ account: String, _ value: String?) {
        if selfTest { record("keychain \(account)"); stubKeychain[account] = value; return }
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: AppInfo.bundleID, kSecAttrAccount as String: account]
        SecItemDelete(base as CFDictionary)
        guard let value, !value.isEmpty else { return }
        var add = base; add[kSecValueData as String] = Data(value.utf8)
        SecItemAdd(add as CFDictionary, nil)
    }

    enum VTResult: Equatable { case found(String, flagged: Bool), unknown, rateLimited, failed(String) }
    static func virusTotal(sha256: String, key: String) async -> VTResult {
        if selfTest {
            record("virustotal \(sha256.prefix(8))")
            guard let s = stubVirusTotal[sha256] else { return .unknown }
            return s == "limit" ? .rateLimited : .found(s, flagged: !s.hasPrefix("0/"))
        }
        guard let url = URL(string: "https://www.virustotal.com/api/v3/files/\(sha256)") else { return .failed("") }
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.setValue(key, forHTTPHeaderField: "x-apikey")
        do {
            let (d, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if code == 404 { return .unknown }
            if code == 429 { return .rateLimited }
            guard code == 200, let o = try JSONSerialization.jsonObject(with: d) as? [String: Any],
                  let stats = ((o["data"] as? [String: Any])?["attributes"] as? [String: Any])?["last_analysis_stats"] as? [String: Int] else { return .failed(String(code)) }
            let bad = (stats["malicious"] ?? 0) + (stats["suspicious"] ?? 0)
            let total = stats.values.reduce(0, +)
            return .found("\(bad)/\(total)", flagged: bad > 0)
        } catch { return .failed(error.localizedDescription) }
    }

    // MARK: Whole-Mac readings

    private static var lastCPUTicks: CPUTicks?
    private static var lastCoreTicks: [CPUTicks] = []
    /// CPU use since the last call (whole processor and per core).
    static func cpuLoad() -> (total: CPULoad, cores: [CPULoad]) {
        if selfTest { return (stubCPU, stubCores) }
        real()
        var count: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &count, &info, &infoCount) == KERN_SUCCESS, let info else { return (CPULoad(user: 0, system: 0, idle: 100), []) }
        defer { vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride)) }
        var ticks: [CPUTicks] = []
        for i in 0..<Int(count) {
            let b = i * Int(CPU_STATE_MAX)
            ticks.append(CPUTicks(user: UInt64(UInt32(bitPattern: info[b + Int(CPU_STATE_USER)])), system: UInt64(UInt32(bitPattern: info[b + Int(CPU_STATE_SYSTEM)])),
                                  idle: UInt64(UInt32(bitPattern: info[b + Int(CPU_STATE_IDLE)])), nice: UInt64(UInt32(bitPattern: info[b + Int(CPU_STATE_NICE)]))))
        }
        let total = CPUTicks(user: ticks.reduce(0) { $0 + $1.user }, system: ticks.reduce(0) { $0 + $1.system }, idle: ticks.reduce(0) { $0 + $1.idle }, nice: ticks.reduce(0) { $0 + $1.nice })
        defer { lastCPUTicks = total; lastCoreTicks = ticks }
        guard let last = lastCPUTicks, lastCoreTicks.count == ticks.count else { return (CPULoad(user: 0, system: 0, idle: 100), ticks.map { _ in CPULoad(user: 0, system: 0, idle: 100) }) }
        return (CPUTicks.load(last, total), zip(lastCoreTicks, ticks).map { CPUTicks.load($0.0, $0.1) })
    }

    static func sysctlInt(_ name: String) -> Int64? {
        var v: Int64 = 0; var s = MemoryLayout<Int64>.size
        if sysctlbyname(name, &v, &s, nil, 0) == 0 { return s == 4 ? Int64(Int32(truncatingIfNeeded: v)) : v }
        return nil
    }
    static func sysctlString(_ name: String) -> String {
        var s = 0
        guard sysctlbyname(name, nil, &s, nil, 0) == 0, s > 0 else { return "" }
        var b = [CChar](repeating: 0, count: s)
        return sysctlbyname(name, &b, &s, nil, 0) == 0 ? String(cString: b) : ""
    }

    static func memory() -> MemoryReading {
        if selfTest { return stubMemory }
        real()
        var m = MemoryReading()
        m.total = Int64(ProcessInfo.processInfo.physicalMemory)
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let r = withUnsafeMutablePointer(to: &stats) { p in p.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) } }
        if r == KERN_SUCCESS {
            let page = Int64(vm_kernel_page_size)
            m.app = (Int64(stats.internal_page_count) - Int64(stats.purgeable_count)) * page
            m.wired = Int64(stats.wire_count) * page
            m.compressed = Int64(stats.compressor_page_count) * page
            m.cached = (Int64(stats.external_page_count) + Int64(stats.purgeable_count)) * page
            m.free = (Int64(stats.free_count) - Int64(stats.speculative_count)) * page
            m.pageIns = Int64(stats.pageins); m.pageOuts = Int64(stats.pageouts)
        }
        var swap = xsw_usage(); var s = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &swap, &s, nil, 0) == 0 { m.swapUsed = Int64(swap.xsu_used); m.swapTotal = Int64(swap.xsu_total) }
        m.pressureLevel = Int(sysctlInt("kern.memorystatus_vm_pressure_level") ?? 1)
        return m
    }

    static func loadAverage() -> [Double] {
        if selfTest { return [1.5, 1.2, 1.0] }
        var l = [Double](repeating: 0, count: 3)
        return getloadavg(&l, 3) == 3 ? l : [0, 0, 0]
    }

    static var bootTime: Date? {
        var tv = timeval(); var s = MemoryLayout<timeval>.size
        var mib: [Int32] = [CTL_KERN, KERN_BOOTTIME]
        guard sysctl(&mib, 2, &tv, &s, nil, 0) == 0 else { return nil }
        return Date(timeIntervalSince1970: Double(tv.tv_sec))
    }

    static func registryValues(_ className: String) -> [[String: Any]] {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(className), &it) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(it) }
        var out: [[String: Any]] = []
        var e = IOIteratorNext(it)
        while e != 0 {
            var props: Unmanaged<CFMutableDictionary>?
            if IORegistryEntryCreateCFProperties(e, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS, let d = props?.takeRetainedValue() as? [String: Any] { out.append(d) }
            IOObjectRelease(e)
            e = IOIteratorNext(it)
        }
        return out
    }

    static func diskCounters() -> DiskCounters {
        if selfTest { return DiskCounters() }
        real()
        var c = DiskCounters()
        for d in registryValues("IOBlockStorageDriver") {
            guard let s = d["Statistics"] as? [String: Any] else { continue }
            c.bytesRead += (s["Bytes (Read)"] as? NSNumber)?.uint64Value ?? 0
            c.bytesWritten += (s["Bytes (Write)"] as? NSNumber)?.uint64Value ?? 0
            c.reads += (s["Operations (Read)"] as? NSNumber)?.uint64Value ?? 0
            c.writes += (s["Operations (Write)"] as? NSNumber)?.uint64Value ?? 0
        }
        return c
    }

    /// Totals of the physical interfaces (en*), plus the first IPv4 address.
    static func netCounters() -> (NetCounters, String) {
        if selfTest { return (NetCounters(), "192.0.2.10") }
        real()
        var c = NetCounters(), ip = ""
        var ifa: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifa) == 0, let first = ifa else { return (c, ip) }
        defer { freeifaddrs(ifa) }
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = p {
            let name = String(cString: cur.pointee.ifa_name)
            if let addr = cur.pointee.ifa_addr, name.hasPrefix("en") {
                if addr.pointee.sa_family == UInt8(AF_LINK), let data = cur.pointee.ifa_data?.assumingMemoryBound(to: if_data.self) {
                    c.bytesIn += UInt64(data.pointee.ifi_ibytes); c.bytesOut += UInt64(data.pointee.ifi_obytes)
                    c.packetsIn += UInt64(data.pointee.ifi_ipackets); c.packetsOut += UInt64(data.pointee.ifi_opackets)
                } else if addr.pointee.sa_family == UInt8(AF_INET), ip.isEmpty {
                    var b = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                    var sin = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                    inet_ntop(AF_INET, &sin, &b, socklen_t(b.count))
                    ip = String(cString: b)
                }
            }
            p = cur.pointee.ifa_next
        }
        return (c, ip)
    }

    static func gpuUsage() -> (percent: Double?, model: String) {
        if selfTest { return (stubGPU, "Test GPU") }
        real()
        for d in registryValues("IOAccelerator") {
            if let s = d["PerformanceStatistics"] as? [String: Any] {
                let u = (s["Device Utilization %"] as? NSNumber) ?? (s["GPU Activity(%)"] as? NSNumber)
                return (u?.doubleValue, d["model"] as? String ?? (d["IOClass"] as? String ?? ""))
            }
        }
        return (nil, "")
    }

    static func battery() -> BatteryReading {
        if selfTest { return stubBattery }
        real()
        var b = BatteryReading()
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(), let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return b }
        for ps in list {
            guard let d = IOPSGetPowerSourceDescription(blob, ps)?.takeUnretainedValue() as? [String: Any], (d[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType else { continue }
            b.present = true
            let cur = d[kIOPSCurrentCapacityKey] as? Int ?? 0, mx = max(1, d[kIOPSMaxCapacityKey] as? Int ?? 100)
            b.level = cur * 100 / mx
            b.onAC = (d[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue
            let charging = d[kIOPSIsChargingKey] as? Bool ?? false
            let charged = d[kIOPSIsChargedKey] as? Bool ?? false
            b.state = charged ? .charged : charging ? .charging : b.onAC ? .notCharging : .draining
            if let t = d[kIOPSTimeToEmptyKey] as? Int, t > 0 { b.minutesToEmpty = t }
            if let t = d[kIOPSTimeToFullChargeKey] as? Int, t > 0 { b.minutesToFull = t }
            b.condition = d["BatteryHealth"] as? String ?? ""
        }
        if let s = registryValues("AppleSmartBattery").first {
            b.cycles = s["CycleCount"] as? Int
            if let t = s["Temperature"] as? Int { b.temperature = Double(t) / 100 }
            if let v = s["Voltage"] as? Int { b.voltage = Double(v) / 1000 }
            if let a = s["Amperage"] as? Int { b.amperage = Double(Int16(truncatingIfNeeded: a)) / 1000 }
            let design = s["DesignCapacity"] as? Int ?? 0
            let raw = (s["AppleRawMaxCapacity"] as? Int) ?? (s["NominalChargeCapacity"] as? Int) ?? 0
            if design > 0 && raw > 0 { b.maxCapacityPercent = min(100, raw * 100 / design) }
        }
        return b
    }

    // MARK: Sensors (Apple silicon temperatures through the system's HID event service, as well-known free Mac
    // monitors do (decision D4); fan speeds from the SMC. Hidden when macOS stops answering.)

    private typealias HIDClientCreate = @convention(c) (CFAllocator?) -> Unmanaged<AnyObject>?
    private typealias HIDSetMatching = @convention(c) (AnyObject, CFDictionary) -> Int32
    private typealias HIDCopyServices = @convention(c) (AnyObject) -> Unmanaged<CFArray>?
    private typealias HIDServiceCopyProperty = @convention(c) (AnyObject, CFString) -> Unmanaged<AnyObject>?
    private typealias HIDServiceCopyEvent = @convention(c) (AnyObject, Int64, Int32, Int64) -> Unmanaged<AnyObject>?
    private typealias HIDEventGetFloat = @convention(c) (AnyObject, Int32) -> Double

    private static let hidClient: AnyObject? = {
        guard let h = dlopen(nil, RTLD_NOW), let c = dlsym(h, "IOHIDEventSystemClientCreate"), let m = dlsym(h, "IOHIDEventSystemClientSetMatching") else { return nil }
        let create = unsafeBitCast(c, to: HIDClientCreate.self)
        guard let client = create(kCFAllocatorDefault)?.takeRetainedValue() else { return nil }
        let match = ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5] as CFDictionary
        _ = unsafeBitCast(m, to: HIDSetMatching.self)(client, match)
        return client
    }()

    static func sensors() -> [SensorReading] {
        if selfTest { return stubSensors }
        real()
        var out: [SensorReading] = []
        if let client = hidClient, let h = dlopen(nil, RTLD_NOW), let cs = dlsym(h, "IOHIDEventSystemClientCopyServices"), let cp = dlsym(h, "IOHIDServiceClientCopyProperty"),
           let ce = dlsym(h, "IOHIDServiceClientCopyEvent"), let gf = dlsym(h, "IOHIDEventGetFloatValue") {
            let copyServices = unsafeBitCast(cs, to: HIDCopyServices.self), copyProp = unsafeBitCast(cp, to: HIDServiceCopyProperty.self)
            let copyEvent = unsafeBitCast(ce, to: HIDServiceCopyEvent.self), getFloat = unsafeBitCast(gf, to: HIDEventGetFloat.self)
            if let services = copyServices(client)?.takeRetainedValue() as? [AnyObject] {
                var seen: [String: Int] = [:]
                for s in services {
                    guard let name = copyProp(s, "Product" as CFString)?.takeRetainedValue() as? String,
                          let ev = copyEvent(s, 15, 0, 0)?.takeRetainedValue() else { continue }
                    let v = getFloat(ev, 15 << 16)
                    guard v > -40 && v < 150 else { continue }
                    let n = seen[name, default: 0]; seen[name] = n + 1
                    out.append(SensorReading(id: "hid.\(name).\(n)", name: SensorNames.friendly(name, duplicate: n), kind: .temperature, value: v,
                                             group: SensorReading.group(for: name)))
                }
            }
        }
        out += SMC.fans()
        let b = battery()
        if b.present {
            if let t = b.temperature { out.append(SensorReading(id: "battery.temp", name: L("Battery"), kind: .temperature, value: t, group: L("Battery"))) }
            if let v = b.voltage { out.append(SensorReading(id: "battery.voltage", name: L("Battery"), kind: .voltage, value: v, group: L("Battery"))) }
            if let a = b.amperage { out.append(SensorReading(id: "battery.current", name: L("Battery"), kind: .current, value: a, group: L("Battery"))) }
            if let w = b.watts { out.append(SensorReading(id: "battery.power", name: L("Battery"), kind: .power, value: w, group: L("Battery"))) }
        }
        return out
    }

    // MARK: Drives

    static func drives() -> [DriveInfo] {
        if selfTest {
            record("read drives")
            var l = stubDrives
            for i in l.indices where l[i].healthLog == nil { if let r = nvmeHealth(l[i].id) { l[i].apply(log: r.log, identify: r.identify) } }
            return l
        }
        real()
        let whole = DriveParse.wholeDisks(Data(diagOutput("/usr/sbin/diskutil", ["list", "-plist", "physical"]).utf8))
        var list: [DriveInfo] = whole.compactMap { DriveParse.diskutilInfo(Data(diagOutput("/usr/sbin/diskutil", ["info", "-plist", $0]).utf8)) }
        DriveParse.profiler(Data(diagOutput("/usr/sbin/system_profiler", ["SPNVMeDataType", "SPSerialATADataType", "-json"]).utf8), into: &list)
        // Volumes: each mounted volume's physical disk (APFS volumes sit on a container whose store is a partition).
        for v in FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) ?? [] {
            var st = statfs()
            guard statfs(v.path, &st) == 0 else { continue }
            let dev = cString(st.f_mntfromname).replacingOccurrences(of: "/dev/", with: "")
            guard dev.hasPrefix("disk") else { continue }
            let info = (try? PropertyListSerialization.propertyList(from: Data(diagOutput("/usr/sbin/diskutil", ["info", "-plist", dev]).utf8), format: nil)) as? [String: Any] ?? [:]
            var parent = info["ParentWholeDisk"] as? String ?? ""
            if let stores = info["APFSPhysicalStores"] as? [[String: Any]], let s = stores.first?["APFSPhysicalStore"] as? String {
                parent = s.replacingOccurrences(of: #"s\d+$"#, with: "", options: .regularExpression)
            } else if let container = info["APFSContainerReference"] as? String, container != parent {
                let c = (try? PropertyListSerialization.propertyList(from: Data(diagOutput("/usr/sbin/diskutil", ["info", "-plist", container]).utf8), format: nil)) as? [String: Any] ?? [:]
                if let stores = c["APFSPhysicalStores"] as? [[String: Any]], let s = stores.first?["APFSPhysicalStore"] as? String { parent = s.replacingOccurrences(of: #"s\d+$"#, with: "", options: .regularExpression) }
            }
            guard let i = list.firstIndex(where: { $0.id == parent }) else { continue }
            let r = try? v.resourceValues(forKeys: [.volumeNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey])
            list[i].volumes.append(DriveVolume(name: r?.volumeName ?? v.lastPathComponent, mountPoint: v.path, device: dev, total: Int64(r?.volumeTotalCapacity ?? 0), free: Int64(r?.volumeAvailableCapacity ?? 0)))
        }
        let s = sensors()
        for i in list.indices { list[i].temperature = DriveParse.temperature(for: list[i], sensors: s) }
        // NVMe drives: the health log through IOKit's NVMe SMART interface (drives without it answer "not capable").
        for i in list.indices { if let r = nvmeHealth(list[i].id) { list[i].apply(log: r.log, identify: r.identify) } }
        return list
    }

    // MARK: USB

    static func usbDevices() -> [USBDevice] {
        if selfTest { record("read usb"); return stubUSB }
        real()
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &it) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(it) }
        var mounts: [(dev: String, path: String)] = []
        for v in FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: []) ?? [] {
            var st = statfs()
            if statfs(v.path, &st) == 0 { mounts.append((cString(st.f_mntfromname).replacingOccurrences(of: "/dev/", with: ""), v.path)) }
        }
        var out: [USBDevice] = []
        var e = IOIteratorNext(it)
        while e != 0 {
            defer { IOObjectRelease(e); e = IOIteratorNext(it) }
            var props: Unmanaged<CFMutableDictionary>?
            guard IORegistryEntryCreateCFProperties(e, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS, let d = props?.takeRetainedValue() as? [String: Any] else { continue }
            func i(_ k: String) -> Int { (d[k] as? NSNumber)?.intValue ?? 0 }
            let vid = i("idVendor"), pid = i("idProduct"), loc = UInt32(truncatingIfNeeded: i("locationID"))
            let serial = (d["USB Serial Number"] as? String ?? d["kUSBSerialNumberString"] as? String ?? "").trimmingCharacters(in: .whitespaces)
            var dev = USBDevice(key: USBDevice.makeKey(vendor: vid, product: pid, serial: serial, location: loc),
                                name: d["USB Product Name"] as? String ?? d["kUSBProductString"] as? String ?? String(format: "%04x:%04x", vid, pid))
            dev.vendorName = d["USB Vendor Name"] as? String ?? d["kUSBVendorString"] as? String ?? ""
            dev.vendorID = vid; dev.productID = pid; dev.serial = serial; dev.locationID = loc
            dev.deviceClass = i("bDeviceClass"); dev.subclass = i("bDeviceSubClass"); dev.proto = i("bDeviceProtocol")
            dev.isHub = dev.deviceClass == 9
            let speeds = [0: "1.5 Mb/s", 1: "12 Mb/s", 2: "480 Mb/s", 3: "5 Gb/s", 4: "10 Gb/s", 5: "20 Gb/s"]
            if let sp = (d["Device Speed"] as? NSNumber)?.intValue ?? (d["USBSpeed"] as? NSNumber)?.intValue { dev.speed = speeds[sp] ?? "" }
            if let bsd = IORegistryEntrySearchCFProperty(e, kIOServicePlane, "BSD Name" as CFString, kCFAllocatorDefault, IOOptionBits(kIORegistryIterateRecursively)) as? String {
                dev.volumes = mounts.filter { $0.dev == bsd || $0.dev.hasPrefix(bsd + "s") }.map(\.path)
            }
            if let port = IORegistryEntrySearchCFProperty(e, kIOServicePlane, "IOCalloutDevice" as CFString, kCFAllocatorDefault, IOOptionBits(kIORegistryIterateRecursively)) as? String { dev.serialPort = port }
            var kids: io_iterator_t = 0
            var classes: [Int] = []
            var hasChild = false
            if IORegistryEntryGetChildIterator(e, kIOServicePlane, &kids) == KERN_SUCCESS {
                var k = IOIteratorNext(kids)
                while k != 0 {
                    hasChild = true
                    if let c = IORegistryEntryCreateCFProperty(k, "bInterfaceClass" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber { classes.append(c.intValue) }
                    IOObjectRelease(k); k = IOIteratorNext(kids)
                }
                IOObjectRelease(kids)
            }
            dev.interfaceClasses = classes
            dev.hasDriver = hasChild
            out.append(dev)
        }
        return out
    }

    /// Writes and reads a test file on a volume. Only inside the scratch folder in tests.
    static func speedTest(folder: URL, bytes: Int, progress: (Double) -> Void, stop: () -> Bool) throws -> SpeedResult {
        if selfTest && !isScratch(folder.appendingPathComponent("x")) { record("speed test \(folder.lastPathComponent)"); return SpeedResult(writeMBps: 30, readMBps: 90) }
        let file = folder.appendingPathComponent(".grabwell-speed-\(UUID().uuidString).tmp")
        defer { unlink(file.path) }
        let chunk = 4 * 1024 * 1024
        let buf = [UInt8](repeating: 0xA5, count: chunk)
        var wSamples: [Double] = [], rSamples: [Double] = []
        let fd = Darwin.open(file.path, O_CREAT | O_WRONLY | O_TRUNC, 0o600)
        guard fd >= 0 else { throw ToolError(message: String(cString: strerror(errno))) }
        _ = fcntl(fd, F_NOCACHE, 1)
        var written = 0
        let w0 = Date()
        while written < bytes {
            if stop() { close(fd); throw ToolError(message: L("Stopped.")) }
            let t = Date()
            let n = buf.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, min(chunk, bytes - written)) }
            guard n > 0 else { close(fd); throw ToolError(message: L("The speed test failed while writing.")) }
            written += n
            wSamples.append(Double(n) / max(0.0001, Date().timeIntervalSince(t)) / 1e6)
            progress(Double(written) / Double(bytes) / 2)
        }
        fsync(fd); close(fd)
        let wTime = max(0.0001, Date().timeIntervalSince(w0))
        let rfd = Darwin.open(file.path, O_RDONLY)
        guard rfd >= 0 else { throw ToolError(message: String(cString: strerror(errno))) }
        _ = fcntl(rfd, F_NOCACHE, 1)
        var rbuf = [UInt8](repeating: 0, count: chunk)
        var read = 0
        let r0 = Date()
        while read < bytes {
            if stop() { close(rfd); throw ToolError(message: L("Stopped.")) }
            let t = Date()
            let n = rbuf.withUnsafeMutableBytes { Darwin.read(rfd, $0.baseAddress, chunk) }
            if n <= 0 { break }
            read += n
            rSamples.append(Double(n) / max(0.0001, Date().timeIntervalSince(t)) / 1e6)
            progress(0.5 + Double(read) / Double(bytes) / 2)
        }
        close(rfd)
        let rTime = max(0.0001, Date().timeIntervalSince(r0))
        return SpeedResult(writeMBps: Double(written) / wTime / 1e6, readMBps: Double(read) / rTime / 1e6, writeSamples: wSamples, readSamples: rSamples)
    }

    // MARK: Hardware

    static func hardwareSummary() -> HardwareSummary {
        if selfTest { return stubHardware }
        real()
        var h = HardwareSummary()
        h.modelIdentifier = sysctlString("hw.model")
        h.chip = sysctlString("machdep.cpu.brand_string")
        h.logicalCores = Int(sysctlInt("hw.logicalcpu") ?? 0)
        h.performanceCores = Int(sysctlInt("hw.perflevel0.logicalcpu") ?? 0)
        h.efficiencyCores = Int(sysctlInt("hw.perflevel1.logicalcpu") ?? 0)
        h.memory = Int64(ProcessInfo.processInfo.physicalMemory)
        h.osVersion = ProcessInfo.processInfo.operatingSystemVersionString
        h.uptime = bootTime.map { Date().timeIntervalSince($0) } ?? 0
        let json = diagOutput("/usr/sbin/system_profiler", ["SPHardwareDataType", "SPDisplaysDataType", "-json"])
        if let root = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] {
            if let hw = (root["SPHardwareDataType"] as? [[String: Any]])?.first {
                h.modelName = hw["machine_name"] as? String ?? ""
                h.serial = hw["serial_number"] as? String ?? ""
                if let chip = hw["chip_type"] as? String { h.chip = chip }
                h.memoryType = hw["memory_type"] as? String ?? ""
                h.firmware = hw["boot_rom_version"] as? String ?? ""
            }
            for g in (root["SPDisplaysDataType"] as? [[String: Any]]) ?? [] {
                if let c = g["sppci_cores"] as? String { h.gpuCores = Int(c) }
                for d in (g["spdisplays_ndrvs"] as? [[String: Any]]) ?? [] {
                    h.displays.append([HardwareNode.readable(d["_name"] as? String ?? ""), d["_spdisplays_resolution"] as? String ?? ""].filter { !$0.isEmpty }.joined(separator: " — "))
                }
            }
        }
        h.storage = drives().map { "\($0.model) (\(SizeText.format($0.capacity)))" }
        return h
    }

    static func hardwareTreeJSON() -> Data {
        if selfTest { return stubHardwareJSON }
        real()
        return Data(diagOutput("/usr/sbin/system_profiler", ["-json", "-detailLevel", "mini"] + HardwareNode.sections.map(\.0)).utf8)
    }

    /// Runs a read-only tool and returns what it printed (never used in the self-test).
    static func diagOutput(_ tool: String, _ args: [String]) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        p.qualityOfService = .utility
        do { try p.run() } catch { return "" }
        let d = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: d, as: UTF8.self)
    }

    /// Per-process network totals from `nettop` (one sample; only while the Network tab is shown).
    static func networkPerProcess() -> [Int32: (bytesIn: Int64, bytesOut: Int64)] {
        if selfTest { return [:] }
        real()
        return NettopParse.perProcess(diagOutput("/usr/bin/nettop", ["-P", "-L", "1", "-x", "-J", "bytes_in,bytes_out"]))
    }

    /// Opens Activity Monitor, Disk Utility or System Information.
    static func openSystemApp(_ bundleID: String) {
        if selfTest { return record("open app \(bundleID)") }
        if let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) { NSWorkspace.shared.openApplication(at: u, configuration: NSWorkspace.OpenConfiguration()) }
    }

    static func openSettingsPane(_ id: String) {
        if selfTest { return record("open pane \(id)") }
        if let u = URL(string: "x-apple.systempreferences:\(id)") { NSWorkspace.shared.open(u) }
    }
}

/// Reading fan speeds from the System Management Controller (read only).
enum SMC {
    private static var connection: io_connect_t = {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return 0 }
        defer { IOObjectRelease(service) }
        var c: io_connect_t = 0
        return IOServiceOpen(service, mach_task_self_, 0, &c) == KERN_SUCCESS ? c : 0
    }()

    private static func fourCC(_ s: String) -> UInt32 { s.utf8.reduce(0) { $0 << 8 | UInt32($1) } }

    /// One 80-byte request: key at 0, data size at 28, type at 32, command at 42, bytes from 48.
    private static func call(_ input: [UInt8]) -> [UInt8]? {
        guard connection != 0 else { return nil }
        var out = [UInt8](repeating: 0, count: 80)
        var size = 80
        let r = input.withUnsafeBytes { i in out.withUnsafeMutableBytes { o in IOConnectCallStructMethod(connection, 2, i.baseAddress, 80, o.baseAddress, &size) } }
        return r == KERN_SUCCESS ? out : nil
    }

    private static func read(_ key: String) -> (type: String, bytes: [UInt8])? {
        var req = [UInt8](repeating: 0, count: 80)
        withUnsafeBytes(of: fourCC(key)) { for (i, b) in $0.enumerated() { req[i] = b } }
        req[42] = 9
        guard let info = call(req) else { return nil }
        let size = info[28...31].withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
        let type = info[32...35].withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
        guard size > 0, size <= 32 else { return nil }
        withUnsafeBytes(of: size) { for (i, b) in $0.enumerated() { req[28 + i] = b } }
        req[42] = 5
        guard let data = call(req) else { return nil }
        let t = String(bytes: withUnsafeBytes(of: type.bigEndian) { Array($0) }, encoding: .ascii) ?? ""
        return (t, Array(data[48..<(48 + Int(size))]))
    }

    private static func number(_ key: String) -> Double? {
        guard let r = read(key) else { return nil }
        switch r.type {
        case "flt " where r.bytes.count >= 4: return Double(r.bytes.withUnsafeBytes { $0.loadUnaligned(as: Float32.self) })
        case "fpe2" where r.bytes.count >= 2: return Double((UInt16(r.bytes[0]) << 8 | UInt16(r.bytes[1])) >> 2)
        case "ui8 ": return Double(r.bytes.first ?? 0)
        case "ui16" where r.bytes.count >= 2: return Double(UInt16(r.bytes[0]) << 8 | UInt16(r.bytes[1]))
        default: return nil
        }
    }

    static func fans() -> [SensorReading] {
        guard let n = number("FNum"), n > 0, n < 10 else { return [] }
        return (0..<Int(n)).compactMap { i in
            guard let rpm = number("F\(i)Ac"), rpm >= 0, rpm < 20000 else { return nil }
            return SensorReading(id: "smc.fan\(i)", name: Lf(L("Fan %d"), i + 1), kind: .fan, value: rpm, group: L("Fans"))
        }
    }
}

// MARK: Small actions used across System Diagnostics

extension System {
    static var stubEjectError: String?
    static var stubLivePIDs: Set<Int32>?
    static var stubVolumeSpace: (total: Int64, free: Int64)? = (500_000_000_000, 120_000_000_000)

    /// Ejects a volume and says why when macOS refuses (recorded only in tests).
    static func ejectChecked(_ path: String) -> Result<Void, Refused> {
        if selfTest {
            record("eject \(path)")
            if let e = stubEjectError { return .failure(Refused(reason: e)) }
            return .success(())
        }
        do { try NSWorkspace.shared.unmountAndEjectDevice(at: URL(fileURLWithPath: path)); return .success(()) }
        catch {
            let busy = (error as NSError).code == Int(EBUSY) || (error as NSError).localizedDescription.lowercased().contains("in use")
            return .failure(Refused(reason: busy ? L("It's in use by another app.") : error.localizedDescription))
        }
    }

    /// Is the process still running? (Stub list in tests.)
    static func isAlive(_ pid: Int32) -> Bool {
        if selfTest { return stubLivePIDs?.contains(pid) ?? stubProcesses.contains { $0.pid == pid } }
        return kill(pid, 0) == 0 || errno == EPERM
    }

    static func volumeSpace(_ path: String) -> (total: Int64, free: Int64)? {
        if selfTest { return stubVolumeSpace }
        guard let r = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]),
              let t = r.volumeTotalCapacity else { return nil }
        return (Int64(t), r.volumeAvailableCapacityForImportantUsage ?? 0)
    }

    static func playAlertSound() {
        if selfTest { return record("sound alert") }
        NSSound.beep()
    }

    /// Runs a command the user typed for an alert or a USB plug event (never in tests).
    static func runUserCommand(_ command: String, environment: [String: String] = [:]) {
        if selfTest { return record("user command \(command.prefix(30))") }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", command]
        p.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        p.qualityOfService = .utility
        try? p.run()
    }

    static func withdrawNotification(_ id: String) {
        if selfTest { return record("withdraw \(id)") }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [id])
    }

    /// Adds a line to a log file the user chose (with a header when the file is new). Scratch only in tests.
    static func appendLine(_ line: String, header: String, to url: URL) {
        if selfTest && !isScratch(url) { return record("log line \(url.lastPathComponent)") }
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            fm.createFile(atPath: url.path, contents: Data((header + "\n").utf8))
        }
        guard let h = try? FileHandle(forWritingTo: url) else { return }
        defer { try? h.close() }
        _ = try? h.seekToEnd()
        try? h.write(contentsOf: Data((line + "\n").utf8))
    }
}
