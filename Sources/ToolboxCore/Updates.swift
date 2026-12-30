import Foundation

/// A version like "1.2.3", "v0.4.0" or "1.0.0-beta.2".
public struct AppVersion: Comparable, Hashable, Sendable, CustomStringConvertible {
    public var numbers: [Int]
    /// Text after "-", empty for a final release.
    public var prerelease: String

    public init?(_ text: String) {
        var t = text.trimmingCharacters(in: .whitespaces)
        if t.first == "v" || t.first == "V" { t.removeFirst() }
        let parts = t.split(separator: "-", maxSplits: 1)
        guard let head = parts.first else { return nil }
        let nums = head.split(separator: ".").map { Int($0) }
        guard !nums.isEmpty, nums.allSatisfy({ $0 != nil }) else { return nil }
        numbers = nums.map { $0! }
        prerelease = parts.count > 1 ? String(parts[1]) : ""
    }

    public var isPrerelease: Bool { !prerelease.isEmpty }
    public var description: String { numbers.map(String.init).joined(separator: ".") + (prerelease.isEmpty ? "" : "-" + prerelease) }

    public static func < (a: AppVersion, b: AppVersion) -> Bool {
        let n = max(a.numbers.count, b.numbers.count)
        for i in 0..<n {
            let x = i < a.numbers.count ? a.numbers[i] : 0, y = i < b.numbers.count ? b.numbers[i] : 0
            if x != y { return x < y }
        }
        // 1.0.0-beta < 1.0.0; between pre-releases compare their text with numbers in order.
        if a.prerelease.isEmpty != b.prerelease.isEmpty { return !a.prerelease.isEmpty }
        return a.prerelease.compare(b.prerelease, options: .numeric) == .orderedAscending
    }

    public static func == (a: AppVersion, b: AppVersion) -> Bool { !(a < b) && !(b < a) }
    public func hash(into h: inout Hasher) {
        var n = numbers
        while n.last == 0 { n.removeLast() }
        h.combine(n); h.combine(prerelease)
    }
}

/// One release from the update feed.
public struct Release: Equatable, Sendable, Identifiable {
    public var version: AppVersion
    public var name: String
    public var notes: String
    public var publishedAt: Date?
    public var pageURL: URL?
    /// The disk image, when the release has one.
    public var downloadURL: URL?
    public var isPrerelease: Bool
    public var id: String { version.description }
    public init(version: AppVersion, name: String, notes: String, publishedAt: Date?, pageURL: URL?, downloadURL: URL?, isPrerelease: Bool) {
        self.version = version; self.name = name; self.notes = notes; self.publishedAt = publishedAt
        self.pageURL = pageURL; self.downloadURL = downloadURL; self.isPrerelease = isPrerelease
    }
}

public enum ReleaseFeed {
    public struct FeedError: Error, LocalizedError {
        public var errorDescription: String? { L("The update information couldn't be read.") }
    }

    /// Reads GitHub's releases answer: a list (…/releases) or one release (…/releases/latest). Drafts and tags that
    /// aren't versions are skipped. Newest first.
    public static func parse(_ data: Data) throws -> [Release] {
        let any = try? JSONSerialization.jsonObject(with: data)
        let list: [[String: Any]]
        if let a = any as? [[String: Any]] { list = a } else if let o = any as? [String: Any], o["tag_name"] != nil { list = [o] } else { throw FeedError() }
        let iso = ISO8601DateFormatter()
        var out: [Release] = []
        for r in list {
            if r["draft"] as? Bool == true { continue }
            guard let tag = r["tag_name"] as? String, let v = AppVersion(tag) else { continue }
            let assets = r["assets"] as? [[String: Any]] ?? []
            let dmg = assets.first { ($0["name"] as? String)?.lowercased().hasSuffix(".dmg") == true }
            out.append(Release(version: v, name: (r["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? tag,
                               notes: r["body"] as? String ?? "",
                               publishedAt: (r["published_at"] as? String).flatMap(iso.date(from:)),
                               pageURL: (r["html_url"] as? String).flatMap(URL.init(string:)),
                               downloadURL: (dmg?["browser_download_url"] as? String).flatMap(URL.init(string:)),
                               isPrerelease: r["prerelease"] as? Bool == true || v.isPrerelease))
        }
        return out.sorted { $1.version < $0.version }
    }
}

public enum UpdateSchedule: String, Codable, CaseIterable, Sendable {
    case atStart, daily, weekly, monthly, never
    public var title: String {
        switch self {
        case .atStart: return L("At start")
        case .daily: return L("Daily")
        case .weekly: return L("Weekly")
        case .monthly: return L("Monthly")
        case .never: return L("Never")
        }
    }
    public var interval: TimeInterval? {
        switch self {
        case .atStart: return nil
        case .daily: return 86_400
        case .weekly: return 7 * 86_400
        case .monthly: return 30 * 86_400
        case .never: return nil
        }
    }
}

public enum UpdateChannel: String, Codable, CaseIterable, Sendable {
    case stable, prerelease
    public var title: String { self == .stable ? L("Stable (recommended)") : L("Pre-release") }
}

public enum UpdatePolicy {
    /// After a failed check, try again this much later instead of waiting the full interval.
    public static let retryAfterFailure: TimeInterval = 2 * 3600
    /// A check started by hand gives up after this long.
    public static let manualTimeout: TimeInterval = 120

    /// The newest release newer than `current` in the chosen channel. Pre-release users also get final releases;
    /// switching back to Stable never offers an older version (it waits for a newer final release).
    public static func newest(_ releases: [Release], current: AppVersion, channel: UpdateChannel) -> Release? {
        releases.filter { (channel == .prerelease || !$0.isPrerelease) && current < $0.version }
            .max { $0.version < $1.version }
    }

    /// Whether an automatic check is due now.
    public static func isDue(now: Date, lastCheck: Date?, lastFailed: Bool, schedule: UpdateSchedule, atLaunch: Bool) -> Bool {
        switch schedule {
        case .never: return false
        case .atStart: return atLaunch
        default:
            guard let last = lastCheck else { return true }
            let wait = lastFailed ? min(retryAfterFailure, schedule.interval!) : schedule.interval!
            return now.timeIntervalSince(last) >= wait
        }
    }

    /// When the next automatic check is due (nil: none planned).
    public static func nextCheck(lastCheck: Date?, lastFailed: Bool, schedule: UpdateSchedule, now: Date) -> Date? {
        guard let interval = schedule.interval else { return nil }
        guard let last = lastCheck else { return now }
        return last.addingTimeInterval(lastFailed ? min(retryAfterFailure, interval) : interval)
    }
}

/// Tries an operation a few times, waiting between tries (release notes: 3 tries, waiting 1 s then 2 s).
public enum Retrying {
    public static func run<T>(waits: [TimeInterval] = [1, 2], sleep: (TimeInterval) async -> Void = { s in
        try? await Task.sleep(nanoseconds: UInt64(s * 1e9))
    }, _ op: () async throws -> T) async throws -> T {
        var lastError: Error?
        for attempt in 0...waits.count {
            do { return try await op() } catch {
                lastError = error
                if attempt < waits.count { await sleep(waits[attempt]) }
            }
        }
        throw lastError!
    }
}

/// Release notes bundled with the app (shown when the feed is off or can't be reached).
public enum BundledReleaseNotes {
    public static let all: [Release] = [
        Release(version: AppVersion("0.1.0")!, name: "0.1.0",
                notes: L("""
                First version of the app shell: a menu bar app with one Settings window, a switch for every tool, \
                quick access from the menu bar, first-run setup, a permission checker, backups of all settings, \
                update checks, a command-line tool and a URL scheme. The tools themselves arrive in the next versions.
                """),
                publishedAt: nil, pageURL: nil, downloadURL: nil, isPrerelease: false),
    ]
}
