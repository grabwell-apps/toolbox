import Foundation

/// Waits that grow for retries nobody is waiting on (a permission that may be granted later): 3 s, 6 s, 12 s … up to
/// `maximum`, so a missing permission costs a wake-up a minute at most instead of one every few seconds.
public struct RetryBackoff: Equatable, Sendable {
    public var first: TimeInterval
    public var factor: Double
    public var maximum: TimeInterval
    public private(set) var tries = 0

    public init(first: TimeInterval = 3, factor: Double = 2, maximum: TimeInterval = 60) {
        self.first = first; self.factor = factor; self.maximum = maximum
    }

    /// The wait before the next try (and counts it).
    public mutating func next() -> TimeInterval {
        let w = min(maximum, first * pow(factor, Double(tries)))
        tries += 1
        return w
    }

    public mutating func reset() { tries = 0 }
}

/// Places the app reads to tell whether Full Disk Access is granted. Only macOS's own privacy database folders: never
/// another app's container, group container or data folder, which macOS answers with a "Data Access Blocked" notice
/// (other apps' data is protected separately from Full Disk Access since macOS 15).
public enum FullDiskAccessProbe {
    public static func paths(home: String) -> [String] {
        [home + "/Library/Application Support/com.apple.TCC/TCC.db", "/Library/Application Support/com.apple.TCC/TCC.db"]
    }

    /// Folders the app never reads without being asked (other apps' private data).
    public static func isOtherAppsData(_ path: String) -> Bool {
        let p = path.hasSuffix("/") ? String(path.dropLast()) : path
        for leaf in ["/Library/Containers", "/Library/Group Containers", "/Library/Daemon Containers"] {
            if p.hasSuffix(leaf) || p.contains(leaf + "/") { return true }
        }
        return false
    }
}

/// When the Full Disk Access check reads macOS's privacy database (fix round 7). Without the permission each read is
/// refused and the system log gets a `deny(1) file-read-data …/TCC.db` line (14 in run 5: at launch, each Settings
/// page, each Check Again). macOS has no call that answers without a read, so the answer is kept: read once per launch
/// (the first time something asks), again when the user asks (Check Again), and once after the user went to grant it
/// (Grant… or Open Full Disk Access) and came back to the app.
public struct FullDiskAccessCheck: Equatable, Sendable {
    public private(set) var known: Bool?
    public private(set) var reads = 0
    public private(set) var readOnReturn = false
    public init() {}

    /// The kept answer, reading it first when there is none.
    public mutating func granted(probe: () -> Bool) -> Bool {
        if let k = known { return k }
        let v = probe()
        known = v
        reads += 1
        return v
    }

    /// The user asked to check again: the next question reads again.
    public mutating func forget() { known = nil }

    /// The user went to grant it in System Settings: read again when they come back (once).
    public mutating func expectChange() { readOnReturn = true }

    /// The app became active. Returns whether the answer was dropped (the caller then refreshes what shows it).
    @discardableResult
    public mutating func appBecameActive() -> Bool {
        guard readOnReturn else { return false }
        readOnReturn = false
        known = nil
        return true
    }
}

/// Folders macOS keeps private: other apps' containers, macOS's own app and service data (Mail, Messages, Safari,
/// Photos, Siri, Biome…) and protected system stores. Reading them without Full Disk Access is refused, and since
/// macOS 15 such reads can bring up "Data Access Blocked". The list comes from the reads macOS refused on a test
/// Mac; folders not on it are still read at most once (see `IndexWalker.retryUnread`).
public enum PrivateData {
    /// Relative to a home folder (any user's).
    public static let inHome: Set<String> = [
        "Library/Containers", "Library/Group Containers", "Library/Daemon Containers", "Library/ContainerManager",
        "Library/Mail", "Library/Messages", "Library/Safari", "Library/Photos", "Library/HomeKit", "Library/Weather",
        "Library/Shortcuts", "Library/Biome", "Library/DuetExpertCenter", "Library/AppleMediaServices", "Library/Trial",
        "Library/IdentityServices", "Library/DoNotDisturb", "Library/IntelligencePlatform", "Library/com.apple.aiml.instrumentation",
        "Library/Assistant/SiriVocabulary", "Library/StatusKit", "Library/PersonalizationPortrait", "Library/Suggestions",
        "Library/Sharing", "Library/CoreFollowUp", "Library/Accounts", "Library/Calendars", "Library/Reminders", "Library/Cookies",
        "Library/Metadata/CoreSpotlight", "Library/Application Support/AddressBook", "Library/Application Support/CallHistoryDB",
        "Library/Application Support/CallHistoryTransactions", "Library/Application Support/DifferentialPrivacy",
        "Library/Application Support/FaceTime", "Library/Application Support/FileProvider", "Library/Application Support/Knowledge",
        "Library/Application Support/com.apple.sharedfilelist", "Library/Application Support/com.apple.TCC",
        "Library/Application Support/MobileSync", "Library/Caches/CloudKit", "Library/Caches/com.apple.HomeKit",
        "Library/Caches/com.apple.Safari", "Library/Caches/com.apple.Safari.SafeBrowsing", "Library/Caches/com.apple.containermanagerd",
        "Library/Caches/com.apple.homed", "Library/Caches/com.apple.textunderstandingd", "Library/Caches/familycircled",
        "Pictures/Photos Library.photoslibrary", "Music/Music", ".Trash",
    ]
    /// Whole-Mac stores (full paths).
    public static let system: Set<String> = [
        "/private/var/protected", "/private/var/containers", "/private/var/networkd", "/private/var/OOPJit", "/private/var/db",
        "/Library/Trial", "/Library/Bluetooth", "/Library/Application Support/com.apple.TCC", "/Library/Containers", "/Library/Group Containers",
    ]

    /// The part of `path` below a home folder (`/Users/<name>/…` or `home`), or nil.
    static func belowHome(_ path: String, home: String) -> Substring? {
        if path.hasPrefix(home + "/") { return path.dropFirst(home.count + 1) }
        guard path.hasPrefix("/Users/") else { return nil }
        let rest = path.dropFirst(7)
        guard let slash = rest.firstIndex(of: "/") else { return nil }
        return rest[rest.index(after: slash)...]
    }

    /// The folder itself is one of the private places (checked as a walk enters each folder).
    public static func isPrivateFolder(_ path: String, home: String = NSHomeDirectory()) -> Bool {
        let p = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
        if system.contains(p) { return true }
        if p.hasPrefix("/System/Library/AssetsV2/com_apple_MobileAsset_UAF_") { return true }
        if let rel = belowHome(p, home: home), inHome.contains(String(rel)) { return true }
        return FullDiskAccessProbe.isOtherAppsData(p) && (p.hasSuffix("Containers"))
    }

    /// Places macOS doesn't guard with privacy prompts (BUG 25). A folder left unread there is tried again by
    /// automatic work (change events, catching up) when its permissions let us read it now: reading it can't bring up
    /// "Data Access Blocked". Everywhere else only a rescan the user asks for tries again.
    public static let unguardedPlaces = ["/Users/Shared", "/Applications", "/opt", "/usr/local"]

    public static func mayRetryUnread(_ path: String, readable: (String) -> Bool = { access($0, R_OK | X_OK) == 0 }) -> Bool {
        guard unguardedPlaces.contains(where: { path == $0 || path.hasPrefix($0 + "/") }), !isPrivate(path) else { return false }
        return readable(path)
    }

    /// The path is a private place or inside one.
    public static func isPrivate(_ path: String, home: String = NSHomeDirectory()) -> Bool {
        if FullDiskAccessProbe.isOtherAppsData(path) { return true }
        var p = path
        while p.count > 1 {
            if isPrivateFolder(p, home: home) { return true }
            p = (p as NSString).deletingLastPathComponent
        }
        return false
    }
}

/// Closed-lid mode at start: macOS reports sleep as disabled, but only the app's own record says whether the app did
/// it (other tools and `pmset` set the same switch).
public enum LidModeRecord {
    public enum Start: Equatable, Sendable {
        /// Our record says closed-lid mode is still on and sleep is off: offer to turn sleep back on.
        case offerRestore
        /// Our record says on but sleep is back to normal (turned on elsewhere): forget the record.
        case forgetRecord
        case nothing
    }

    public static func atStart(recordSaysOn: Bool, sleepDisabled: Bool) -> Start {
        guard recordSaysOn else { return .nothing }
        return sleepDisabled ? .offerRestore : .forgetRecord
    }
}
