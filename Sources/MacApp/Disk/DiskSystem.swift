import AppKit
import ToolboxCore

/// Disk Space's outside effects. In the self-test and snapshots every call here only records, or acts inside the
/// scratch folder; disks, snapshots, running apps and the admin prompt come from stubs.
extension System {
    static var stubDiskVolumes: [SpaceVolume] = []
    static var stubSnapshots: [LocalSnapshot] = []
    static var stubContainerVolumes: [ContainerVolume] = []
    static var stubFullDiskAccess = true
    static var stubInstalledApps: [RemovableItem] = []

    /// Disks for the start window, with their figures and kinds.
    static func diskVolumes() -> [SpaceVolume] {
        if selfTest { return stubDiskVolumes }
        return VolumeInfo.mounted().map { v in
            let u = URL(fileURLWithPath: v.path)
            let keys: Set<URLResourceKey> = [.volumeIsReadOnlyKey, .volumeIsEncryptedKey]
            let r = try? u.resourceValues(forKeys: keys)
            let hasBackups = FileManager.default.fileExists(atPath: v.path + "/Backups.backupdb")
            let kinds = SpaceVolume.kinds(isRoot: v.isRoot, isInternal: v.isInternal, isLocal: v.isLocal, isReadOnly: r?.volumeIsReadOnly ?? false,
                                          isEncrypted: r?.volumeIsEncrypted ?? false, format: v.format, name: v.name, path: v.path,
                                          hasBackupsFolder: hasBackups, isDiskImage: v.isRemovable && !v.isInternal && v.format.lowercased().contains("image"))
            return SpaceVolume(path: v.path, name: v.name, kinds: kinds, figures: volumeFigures(v.path) ?? VolumeFigures(total: 0, free: 0, availableImportant: 0),
                               device: v.uuid)
        }
    }

    /// Total, free and Finder's "available" for the disk holding `path`.
    static func volumeFigures(_ path: String) -> VolumeFigures? {
        if selfTest { return stubDiskVolumes.first { path == $0.path || path.hasPrefix($0.path == "/" ? "/" : $0.path + "/") }?.figures }
        let keys: Set<URLResourceKey> = [.volumeTotalCapacityKey, .volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey]
        guard let r = try? URL(fileURLWithPath: path).resourceValues(forKeys: keys), let total = r.volumeTotalCapacity else { return nil }
        let free = Int64(r.volumeAvailableCapacity ?? 0)
        return VolumeFigures(total: Int64(total), free: free, availableImportant: r.volumeAvailableCapacityForImportantUsage ?? free)
    }

    /// Local snapshots on a disk (Time Machine and others), read with tmutil.
    static func localSnapshots(_ volume: String) -> [LocalSnapshot] {
        if selfTest { record("list snapshots \(volume)"); return stubSnapshots }
        return LocalSnapshot.parse(output("/usr/bin/tmutil", ["listlocalsnapshots", volume]))
    }

    /// Other volumes sharing the disk's space (APFS container), read with diskutil.
    static func containerVolumes(of volume: String) -> [ContainerVolume] {
        if selfTest { record("list container \(volume)"); return stubContainerVolumes }
        let info = output("/usr/sbin/diskutil", ["info", "-plist", volume])
        guard let d = info.data(using: .utf8),
              let p = try? PropertyListSerialization.propertyList(from: d, format: nil) as? [String: Any],
              let device = p["DeviceIdentifier"] as? String else { return [] }
        let list = output("/usr/sbin/diskutil", ["apfs", "list", "-plist"])
        return ContainerVolume.parse(plist: Data(list.utf8), sameContainerAs: device).filter { $0.mountPoint != volume }
    }

    /// Whether the app can read protected folders (tested by reading a folder only Full Disk Access opens).
    static var hasFullDiskAccess: Bool {
        if selfTest { return stubFullDiskAccess }
        return Permissions.fullDiskAccessGranted()
    }

    /// Asks an open app to quit (it may ask to save first).
    static func quitApp(bundleID: String) {
        if selfTest { return record("quit \(bundleID)") }
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).forEach { $0.terminate() }
    }

    /// Stops a launch agent of this user before its file goes to the Trash.
    static func stopAgent(label: String, path: String) {
        if selfTest { return record("stop agent \(label)") }
        _ = output("/bin/launchctl", ["bootout", "gui/\(getuid())", path])
    }

    /// Makes an APFS clone, a hard link or a symbolic link in place of a duplicate. Scratch only in the self-test.
    static func link(_ dupe: URL, to kept: URL, kind: DupSettings.LinkKind) throws {
        if selfTest, !isScratch(dupe) { return record("link \(dupe.lastPathComponent)") }
        let tmp = dupe.deletingLastPathComponent().appendingPathComponent(".\(dupe.lastPathComponent).gw-link")
        try? FileManager.default.removeItem(at: tmp)
        switch kind {
        case .clone:
            guard clonefile(kept.path, tmp.path, 0) == 0 else { throw ToolError(message: L("This disk can't make clones (APFS only).")) }
        case .hardLink: try FileManager.default.linkItem(at: kept, to: tmp)
        case .symlink: try FileManager.default.createSymbolicLink(at: tmp, withDestinationURL: kept)
        }
        // The link replaces the duplicate only once it exists, so a failure leaves the file as it was.
        _ = try FileManager.default.replaceItemAt(dupe, withItemAt: tmp)
        if selfTest { record("link \(dupe.lastPathComponent)") }
    }

    /// Opens Disk Utility, Terminal at a folder, or Finder's Get Info.
    static func openDiskUtility() {
        if selfTest { return record("open Disk Utility") }
        if let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.DiskUtility") { NSWorkspace.shared.openApplication(at: u, configuration: NSWorkspace.OpenConfiguration()) }
    }
    static func openTerminal(at folder: URL) {
        if selfTest { return record("terminal \(folder.lastPathComponent)") }
        if let t = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") {
            NSWorkspace.shared.open([folder], withApplicationAt: t, configuration: NSWorkspace.OpenConfiguration())
        }
    }
    static func getInfo(_ url: URL) {
        if selfTest { return record("get info \(url.lastPathComponent)") }
        let script = NSAppleScript(source: "tell application \"Finder\" to open information window of (POSIX file \"\(url.path.replacingOccurrences(of: "\"", with: "\\\""))\" as alias)")
        var err: NSDictionary?
        script?.executeAndReturnError(&err)
    }
    static func eject(_ path: String) {
        if selfTest { return record("eject \(path)") }
        try? NSWorkspace.shared.unmountAndEjectDevice(at: URL(fileURLWithPath: path))
    }

    /// Asks macOS to free purgeable space by asking for it (a temporary file it removes at once is not used: the
    /// admin `purge` and snapshot thinning go through `runAsAdmin` / tmutil after the user asked).
    static func thinSnapshots(_ volume: String, bytes: Int64) -> Bool {
        if selfTest { record("thin snapshots \(volume)"); return true }
        return run("/usr/bin/tmutil", ["thinlocalsnapshots", volume, String(bytes), "4"], writesTo: URL(fileURLWithPath: NSTemporaryDirectory())) == 0
    }
    static func deleteSnapshot(_ s: LocalSnapshot, volume: String) -> Bool {
        if selfTest { record("delete snapshot \(s.name)"); return true }
        guard let d = s.dateStamp else { return false }
        return run("/usr/bin/tmutil", ["deletelocalsnapshots", d], writesTo: URL(fileURLWithPath: NSTemporaryDirectory())) == 0
    }

    /// Installed apps and plug-ins for the uninstaller's list (the self-test uses its own list).
    static func installedItems(roots: [String]) -> [RemovableItem] {
        // The self-test and snapshots never read the real Applications folders.
        if selfTest { return stubInstalledApps }
        var out: [RemovableItem] = []
        let fm = FileManager.default
        for root in roots {
            guard let names = try? fm.contentsOfDirectory(atPath: root) else { continue }
            for n in names where !n.hasPrefix(".") {
                let p = root + "/" + n
                if case .success(let item) = RemovableItem.read(p) { out.append(item) }
                else if n.hasSuffix(".app") == false, (try? fm.attributesOfItem(atPath: p)[.type] as? FileAttributeType) == .typeDirectory, root.hasSuffix("Applications") {
                    // App folders such as "Utilities" or a vendor's folder: one level deeper.
                    for m in (try? fm.contentsOfDirectory(atPath: p)) ?? [] where m.hasSuffix(".app") {
                        if case .success(let item) = RemovableItem.read(p + "/" + m) { out.append(item) }
                    }
                }
            }
        }
        return out
    }

    /// Runs a read-only tool and returns what it printed (never used in the self-test).
    private static func output(_ tool: String, _ args: [String]) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return "" }
        let d = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: d, as: UTF8.self)
    }
}
