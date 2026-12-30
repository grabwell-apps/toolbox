import Foundation

/// A volume's space as macOS reports it.
public struct VolumeFigures: Codable, Equatable, Sendable {
    public var total: Int64
    /// Truly free right now.
    public var free: Int64
    /// What Finder calls available: free plus what macOS can purge for important use.
    public var availableImportant: Int64
    public init(total: Int64, free: Int64, availableImportant: Int64) {
        self.total = total; self.free = free; self.availableImportant = max(free, availableImportant)
    }
    public var purgeable: Int64 { max(0, availableImportant - free) }
    public var used: Int64 { max(0, total - free) }
    /// Used without purgeable (Finder's figure).
    public var usedFinder: Int64 { max(0, total - availableImportant) }
    public var fractionUsed: Double { total > 0 ? Double(used) / Double(total) : 0 }

    /// Gauge colour: red when nearly full (under 10 % or 10 GB available, whichever is smaller).
    public func isNearlyFull(countPurgeableAsFree: Bool = true) -> Bool {
        let avail = countPurgeableAsFree ? availableImportant : free
        return Double(avail) < min(Double(total) * 0.1, 10e9)
    }
}

/// A mounted volume for the disk list.
public struct SpaceVolume: Codable, Equatable, Sendable, Identifiable {
    public var id: String { path }
    public var path: String
    public var name: String
    public var kinds: [Kind]
    public var figures: VolumeFigures
    public var isSolidState: Bool?
    public var device: String
    public init(path: String, name: String, kinds: [Kind], figures: VolumeFigures, isSolidState: Bool? = nil, device: String = "") {
        self.path = path; self.name = name; self.kinds = kinds; self.figures = figures; self.isSolidState = isSolidState; self.device = device
    }

    public enum Kind: String, Codable, CaseIterable, Sendable {
        case startup, internalDisk, usb, timeMachine, network, diskImage, ntfs, cloud, readOnly, encrypted
        public var title: String {
            switch self {
            case .startup: return L("Startup disk")
            case .internalDisk: return L("Internal")
            case .usb: return L("External")
            case .timeMachine: return L("Time Machine")
            case .network: return L("Network share")
            case .diskImage: return L("Disk image")
            case .ntfs: return L("NTFS")
            case .cloud: return L("Cloud")
            case .readOnly: return L("Read-only")
            case .encrypted: return L("Encrypted")
            }
        }
    }

    public var isTimeMachine: Bool { kinds.contains(.timeMachine) }
    public var isNetwork: Bool { kinds.contains(.network) }

    /// Kind labels from what macOS says about the volume.
    public static func kinds(isRoot: Bool, isInternal: Bool, isLocal: Bool, isReadOnly: Bool, isEncrypted: Bool, format: String,
                             name: String, path: String, hasBackupsFolder: Bool, isDiskImage: Bool) -> [Kind] {
        var k: [Kind] = []
        if isRoot { k.append(.startup) } else if !isLocal { k.append(.network) } else if isDiskImage { k.append(.diskImage) }
        else if isInternal { k.append(.internalDisk) } else { k.append(.usb) }
        if hasBackupsFolder || name.lowercased().contains("time machine") || path.hasPrefix("/Volumes/.timemachine") { k.append(.timeMachine) }
        let f = format.lowercased()
        if f.contains("ntfs") || f.contains("windows nt") { k.append(.ntfs) }
        if f.contains("cloud") || f.contains("fuse") || f.contains("macfuse") { k.append(.cloud) }
        if isReadOnly && !isRoot { k.append(.readOnly) }
        if isEncrypted { k.append(.encrypted) }
        return k
    }
}

/// A Time Machine (or other app's) local snapshot.
public struct LocalSnapshot: Codable, Equatable, Sendable, Identifiable {
    public var id: String { name }
    public var name: String
    public var date: Date?
    /// Made by Time Machine (others are another app's: "use the app that created it").
    public var isTimeMachine: Bool
    /// Estimated size (nil = unknown).
    public var estimatedSize: Int64?
    public init(name: String, date: Date?, isTimeMachine: Bool, estimatedSize: Int64? = nil) {
        self.name = name; self.date = date; self.isTimeMachine = isTimeMachine; self.estimatedSize = estimatedSize
    }

    /// Reads `tmutil listlocalsnapshots /` output: lines such as `com.apple.TimeMachine.2026-12-24-101010.local`.
    public static func parse(_ output: String) -> [LocalSnapshot] {
        var out: [LocalSnapshot] = []
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd-HHmmss"
        for raw in output.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("Snapshots for"), !line.hasSuffix(":") else { continue }
            let isTM = line.hasPrefix("com.apple.TimeMachine.")
            var date: Date?
            if let r = line.range(of: #"\d{4}-\d{2}-\d{2}-\d{6}"#, options: .regularExpression) { date = f.date(from: String(line[r])) }
            out.append(LocalSnapshot(name: line, date: date, isTimeMachine: isTM))
        }
        return out
    }

    /// The date stamp `tmutil deletelocalsnapshots` wants for a Time Machine snapshot.
    public var dateStamp: String? {
        guard let r = name.range(of: #"\d{4}-\d{2}-\d{2}-\d{6}"#, options: .regularExpression) else { return nil }
        return String(name[r])
    }
}

/// A volume sharing the same APFS container (its space counts against the same free space).
public struct ContainerVolume: Codable, Equatable, Sendable {
    public var name: String
    public var roles: [String]
    public var used: Int64
    public var mountPoint: String
    public init(name: String, roles: [String], used: Int64, mountPoint: String = "") {
        self.name = name; self.roles = roles; self.used = used; self.mountPoint = mountPoint
    }

    /// Reads `diskutil apfs list -plist` and returns the volumes in the container holding `deviceOfScanned`
    /// (a BSD name like disk3s5), other than that one.
    public static func parse(plist data: Data, sameContainerAs device: String) -> [ContainerVolume] {
        guard let root = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let containers = root["Containers"] as? [[String: Any]] else { return [] }
        for c in containers {
            let vols = c["Volumes"] as? [[String: Any]] ?? []
            guard vols.contains(where: { ($0["DeviceIdentifier"] as? String) == device }) else { continue }
            return vols.compactMap { v in
                guard (v["DeviceIdentifier"] as? String) != device else { return nil }
                let used = (v["CapacityInUse"] as? NSNumber)?.int64Value ?? 0
                return ContainerVolume(name: v["Name"] as? String ?? "?", roles: v["Roles"] as? [String] ?? [], used: used,
                                       mountPoint: v["MountPoint"] as? String ?? "")
            }
        }
        return []
    }
}

/// "Where did my space go?": used space the scanned files don't explain, split into parts with a reason each.
public struct HiddenSpace: Equatable, Sendable {
    public struct Part: Equatable, Sendable, Identifiable {
        public enum Kind: String, Sendable { case purgeable, otherVolumes, snapshots, restricted, otherUsers, stillHidden }
        public var id: String { kind.rawValue }
        public var kind: Kind
        public var bytes: Int64
        public var reason: String
        /// The kind of fix offered.
        public var fix: Fix
        public enum Fix: String, Sendable { case none, howToReveal, rescanAsAdmin, fullDiskAccess, deleteSnapshots, purge }
    }
    public var parts: [Part]
    public var total: Int64 { parts.reduce(0) { $0 + $1.bytes } }

    /// - scanned: space on disk of what the scan counted (whole volume scans only make sense here)
    /// - restrictedFolders: folders the scan couldn't read
    public static func compute(volume v: VolumeFigures, scanned: Int64, otherVolumes: [ContainerVolume], snapshots: [LocalSnapshot],
                               restrictedFolders: Int, otherUserHomes: Int, hasFullDiskAccess: Bool, runningAsAdmin: Bool) -> HiddenSpace {
        var left = max(0, v.used - scanned)
        var parts: [Part] = []
        func take(_ kind: Part.Kind, _ bytes: Int64, _ reason: String, _ fix: Part.Fix) {
            let b = min(left, max(0, bytes))
            // Snapshots are listed even when macOS doesn't tell their size (their part of the rest is unknown).
            guard b > 0 || kind == .stillHidden || kind == .snapshots else { return }
            left -= b
            parts.append(Part(kind: kind, bytes: b, reason: reason, fix: fix))
        }
        take(.purgeable, v.purgeable, L("Space macOS can free by itself when needed (caches, iCloud copies, snapshots). Finder counts it as available."), .purge)
        let ov = otherVolumes.reduce(Int64(0)) { $0 + $1.used }
        take(.otherVolumes, ov, Lf(L("Other volumes in the same container share its free space: %@."),
                                       otherVolumes.map(\.name).joined(separator: ", ")), .none)
        let snapSize = snapshots.compactMap(\.estimatedSize).reduce(0, +)
        if !snapshots.isEmpty {
            // Without a measured size, snapshots get what remains after restricted folders are explained below.
            take(.snapshots, snapSize > 0 ? snapSize : 0, Lf(L("%d local snapshots keep deleted files until they expire (usually within 24 hours)."), snapshots.count), .deleteSnapshots)
        }
        if restrictedFolders > 0 && !runningAsAdmin {
            parts.append(Part(kind: .restricted, bytes: 0, reason: Lf(L("%d folders couldn't be read; their size is unknown. %@"), restrictedFolders,
                                                                           hasFullDiskAccess ? L("Scanning as administrator reveals them.") : L("Full Disk Access, or scanning as administrator, reveals them.")),
                              fix: hasFullDiskAccess ? .rescanAsAdmin : .fullDiskAccess))
        }
        if otherUserHomes > 0 && !runningAsAdmin {
            parts.append(Part(kind: .otherUsers, bytes: 0, reason: Lf(L("Files of %d other users on this Mac can only be measured as administrator."), otherUserHomes), fix: .rescanAsAdmin))
        }
        // Whatever is left: system files macOS hides from everyone, plus the parts above whose size is unknown.
        let unknownSnap = !snapshots.isEmpty && snapSize == 0
        parts.append(Part(kind: .stillHidden, bytes: left,
                          reason: unknownSnap || restrictedFolders > 0 ? L("Not explained yet: system files, unreadable folders and snapshots whose size macOS doesn't tell. Scanning as administrator explains more.")
                                  : L("System files macOS keeps hidden from every app (the sealed system, swap and sleep files)."),
                          fix: runningAsAdmin ? .howToReveal : .rescanAsAdmin))
        return HiddenSpace(parts: parts)
    }
}
