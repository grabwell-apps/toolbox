import Foundation

/// How Keep Awake keeps the Mac awake. `off` lets the normal sleep settings apply.
public enum AwakeModeKind: String, Codable, CaseIterable, Sendable {
    case off, indefinite, duration, until
    /// Session-only kinds (never saved as the chosen mode): while an app runs, a process runs, a file downloads, or a
    /// rule holds.
    case app, process, file, rule

    public var title: String {
        switch self {
        case .off: return L("Off")
        case .indefinite: return L("Indefinitely")
        case .duration: return L("For a time")
        case .until: return L("Until a date and time")
        case .app: return L("While an app runs")
        case .process: return L("While a process runs")
        case .file: return L("While a file downloads")
        case .rule: return L("By a rule")
        }
    }
    /// The kinds the Settings picker offers (the rest start from the menu, the command line or a rule).
    public static let chosen: [AwakeModeKind] = [.off, .indefinite, .duration, .until]
    public var isSavedMode: Bool { AwakeModeKind.chosen.contains(self) }
}

/// The menu bar icon Keep Awake shows when it has its own item.
public enum AwakeIconStyle: String, Codable, CaseIterable, Sendable {
    case cup, eye, bolt, sun
    public var title: String {
        switch self {
        case .cup: return L("Cup")
        case .eye: return L("Eye")
        case .bolt: return L("Bolt")
        case .sun: return L("Sun")
        }
    }
    /// SF Symbols for (keeping awake, not keeping awake).
    public var symbols: (on: String, off: String) {
        switch self {
        case .cup: return ("cup.and.saucer.fill", "cup.and.saucer")
        case .eye: return ("eye.fill", "eye.slash")
        case .bolt: return ("bolt.fill", "bolt.slash")
        case .sun: return ("sun.max.fill", "moon.zzz")
        }
    }
}

/// What a rule watches. Rules start a session while their condition holds and end it when it stops holding.
public enum AwakeRuleKind: String, Codable, CaseIterable, Sendable {
    case externalDisplay, appRunning, appFront, onPower, batteryAbove, driveMounted, schedule
    case usbDevice, bluetoothDevice, ipAddress, vpn, dnsServer, audioOutput, audioPlaying, cpuAbove, idle
    public var title: String {
        switch self {
        case .externalDisplay: return L("An external display is connected")
        case .appRunning: return L("An app is running")
        case .appFront: return L("An app is in front")
        case .onPower: return L("The power adapter is connected")
        case .batteryAbove: return L("The battery is above a level")
        case .driveMounted: return L("A drive is connected")
        case .schedule: return L("On a schedule")
        case .usbDevice: return L("A USB device is connected")
        case .bluetoothDevice: return L("A Bluetooth device is connected")
        case .ipAddress: return L("The Mac has an IP address in a range")
        case .vpn: return L("A VPN is connected")
        case .dnsServer: return L("The DNS servers are")
        case .audioOutput: return L("Sound goes to an output")
        case .audioPlaying: return L("Sound is playing")
        case .cpuAbove: return L("The processor is busier than a level")
        case .idle: return L("Idle time")
        }
    }

    /// Kinds whose state can only be seen by checking now and then (no system notification).
    public var isPolled: Bool { ![.externalDisplay, .appRunning, .appFront, .onPower, .driveMounted].contains(self) }
}

/// One automatic rule (flat, so missing keys always get their defaults).
public struct AwakeRule: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var enabled = true
    public var kind: AwakeRuleKind
    /// appRunning / appFront.
    public var app: AppRef?
    /// batteryAbove: percent.
    public var level = 50
    /// driveMounted: the volume's name.
    public var volume = ""
    /// schedule: days 1 (Monday) … 7 (Sunday), minutes after midnight; an end before the start runs past midnight.
    public var days: [Int] = [1, 2, 3, 4, 5]
    public var startMinute = 9 * 60
    public var endMinute = 17 * 60
    /// Extra condition: only while the power adapter is connected.
    public var onlyOnPower = false
    /// externalDisplay: the built-in display doesn't count (it never does); mirrored displays count.
    public var keepScreenOn = false
    /// After the user ends a rule's session by hand, the rule waits this long before it may start again.
    public var rearmMinutes = 30
    /// usbDevice / bluetoothDevice / audioOutput: part of the device's name (any case).
    public var device = ""
    /// ipAddress / dnsServer: addresses, ranges (a.b.c.d-e or a.b.c.d-a.b.c.e), blocks (a.b.c.d/n) or wildcards
    /// (a.b.*), separated by commas or spaces.
    public var addresses = ""
    /// idle: minutes; idleMore true = idle for longer than this, false = used within this time.
    public var idleMinutes = 5
    public var idleMore = true
    /// The condition counts when it does NOT hold (power adapter disconnected, no external display…).
    public var reverse = false
    /// More conditions joined to this one (each one's own `also` is ignored); `matchAny` joins them with "or".
    public var also: [AwakeRule] = []
    public var matchAny = false
    /// Start the screen saver after this many idle minutes while this rule keeps the Mac awake: -1 = as in Extras,
    /// 0 = never.
    public var screenSaverMinutes = -1

    public init(id: String = UUID().uuidString, kind: AwakeRuleKind) { self.id = id; self.kind = kind }

    public var summary: String {
        var s = condition
        if !also.isEmpty {
            let join = matchAny ? L(" or ") : L(" and ")
            s += join + also.map { $0.condition.lowercasedFirst }.joined(separator: join)
        }
        if onlyOnPower && kind != .onPower { s += " " + L("(on power only)") }
        return s
    }

    /// This condition alone, in words (with "not" when reversed).
    public var condition: String {
        var s: String
        switch kind {
        case .externalDisplay: s = kind.title
        case .appRunning: s = Lf(L("%@ is running"), app?.name ?? L("(choose an app)"))
        case .appFront: s = Lf(L("%@ is in front"), app?.name ?? L("(choose an app)"))
        case .onPower: s = kind.title
        case .batteryAbove: s = Lf(L("The battery is above %d %%"), level)
        case .driveMounted: s = Lf(L("The drive “%@” is connected"), volume.isEmpty ? "?" : volume)
        case .schedule: s = AwakeSchedule.text(days: days, start: startMinute, end: endMinute)
        case .usbDevice: s = Lf(L("The USB device “%@” is connected"), device.isEmpty ? "?" : device)
        case .bluetoothDevice: s = Lf(L("The Bluetooth device “%@” is connected"), device.isEmpty ? "?" : device)
        case .ipAddress: s = Lf(L("The Mac has an address in %@"), addresses.isEmpty ? "?" : addresses)
        case .vpn: s = kind.title
        case .dnsServer: s = Lf(L("The DNS servers include %@"), addresses.isEmpty ? "?" : addresses)
        case .audioOutput: s = Lf(L("Sound goes to “%@”"), device.isEmpty ? "?" : device)
        case .audioPlaying: s = kind.title
        case .cpuAbove: s = Lf(L("The processor is above %d %%"), level)
        case .idle: s = String(format: idleMore ? L("Idle for more than %d min") : L("Used within the last %d min"), idleMinutes)
        }
        return reverse ? L("Not: ") + s : s
    }
}

extension AwakeRule {
    /// Missing keys (rules saved by an older version) get their defaults.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString, kind: try c.decode(AwakeRuleKind.self, forKey: .kind))
        func get<T: Decodable>(_ k: CodingKeys, _ v: inout T) throws { if let x = try c.decodeIfPresent(T.self, forKey: k) { v = x } }
        try get(.enabled, &enabled); app = try c.decodeIfPresent(AppRef.self, forKey: .app)
        try get(.level, &level); try get(.volume, &volume); try get(.days, &days)
        try get(.startMinute, &startMinute); try get(.endMinute, &endMinute); try get(.onlyOnPower, &onlyOnPower)
        try get(.keepScreenOn, &keepScreenOn); try get(.rearmMinutes, &rearmMinutes); try get(.device, &device)
        try get(.addresses, &addresses); try get(.idleMinutes, &idleMinutes); try get(.idleMore, &idleMore)
        try get(.reverse, &reverse); try get(.also, &also); try get(.matchAny, &matchAny)
        try get(.screenSaverMinutes, &screenSaverMinutes)
    }
    enum CodingKeys: String, CodingKey {
        case id, enabled, kind, app, level, volume, days, startMinute, endMinute, onlyOnPower, keepScreenOn, rearmMinutes
        case device, addresses, idleMinutes, idleMore, reverse, also, matchAny, screenSaverMinutes
    }
}

extension String {
    /// "The power…" → "the power…" (for joining conditions into one sentence).
    var lowercasedFirst: String {
        let not = L("Not: ")
        if hasPrefix(not) { return not.lowercased() + String(dropFirst(not.count)).lowercasedFirst }
        guard let f = first, ["The ", "A ", "Sound ", "Idle ", "Used ", "On "].contains(where: { hasPrefix($0) }) else { return self }
        return f.lowercased() + dropFirst()
    }
}

/// Keep Awake's settings (one JSON value; missing keys get these defaults).
public struct AwakeSettings: Codable, Equatable, Sendable {
    // Mode (the menu and Settings share these; the chosen mode survives quitting).
    public var mode = AwakeModeKind.off
    public var hours = 1
    public var minutes = 0
    public var seconds = 0
    /// Seconds since 1970; 0 = not set yet.
    public var deadline = 0.0
    public var keepScreenOn = false
    public var allowScreenOffWhileLocked = true

    // Presets (seconds; 0 = indefinitely).
    public var presets = AwakeDuration.defaultPresets
    /// Used when the menu bar icon is clicked.
    public var defaultPreset = 0
    public var extendMinutes = 30

    // Menu bar
    public var ownIcon = true
    public var iconStyle = AwakeIconStyle.cup
    public var showTimeLeft = true
    /// Highlight the icon while keeping awake (off: only the symbol changes).
    public var highlightIcon = true

    // Starting and ending
    public var startAtLaunch = false
    public var endOnSleep = false
    public var endOnUserSwitch = false
    public var stopBelowBattery = false
    public var batteryLevel = 50
    public var stopOnLowPower = false
    /// A file counts as downloaded once its size stays the same for this long (seconds).
    public var downloadQuiet = 30

    // Rules
    public var rulesOn = true
    public var rules: [AwakeRule] = []

    // Notifications
    public var notify = true
    /// A system sound name played when keeping awake starts or ends; empty = none.
    public var sound = ""
    /// Minutes before a timed session ends to remind; 0 = off.
    public var reminderMinutes = 0

    // Extras
    public var keepDrivesAwake = false
    public var drives: [String] = []
    public var driveInterval = 60
    public var moveCursor = false
    /// true: only after the Mac has been idle for the interval; false: every interval.
    public var moveCursorWhenIdle = true
    public var moveCursorSeconds = 120
    /// Start the screen saver after this many idle minutes while keeping awake; 0 = off.
    public var screenSaverMinutes = 0
    public var screenSaverSkipRemote = true
    /// Closed-lid mode: sleep is turned off system-wide while a session runs (asks for an administrator password).
    public var closedLid = false
    public var statistics = true

    public init() {}

    public static let batteryRange = 10...90
    public static let downloadQuietRange = 5...600
    public static let driveIntervalRange = 10...600
    public static let moveCursorRange = 10...3600
    public static let extendRange = 1...600

    /// The custom duration; 0 h 0 min counts as 1 minute.
    public var durationSeconds: Int {
        let t = hours * 3600 + minutes * 60 + seconds
        return t > 0 ? t : 60
    }
    public mutating func setDuration(_ total: Int) {
        hours = total / 3600; minutes = (total % 3600) / 60; seconds = total % 60
    }
    public var deadlineDate: Date? { deadline > 0 ? Date(timeIntervalSince1970: deadline) : nil }
}

/// Bookkeeping that isn't a setting (not backed up): the running session and the statistics.
public struct AwakeState: Codable, Equatable, Sendable {
    public static let key = "state.tool.awake"
    public var session: AwakeSession?
    public var stats = AwakeStats()
    /// The app turned closed-lid mode on (sleep off for the whole Mac) and hasn't turned it off yet. Only this record
    /// makes the app offer to turn sleep back on at start: other tools set the same switch.
    public var lidModeOn = false
    public init() {}

    enum CodingKeys: String, CodingKey { case session, stats, lidModeOn }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        session = try c.decodeIfPresent(AwakeSession.self, forKey: .session)
        stats = try c.decodeIfPresent(AwakeStats.self, forKey: .stats) ?? AwakeStats()
        lidModeOn = try c.decodeIfPresent(Bool.self, forKey: .lidModeOn) ?? false
    }
    /// "No session" is written as null: the settings store keeps keys a value leaves out, so a missing key would
    /// bring the last session back.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(session, forKey: .session)
        try c.encode(stats, forKey: .stats)
        try c.encode(lidModeOn, forKey: .lidModeOn)
    }
}

/// A running session.
public struct AwakeSession: Codable, Equatable, Sendable {
    public var kind: AwakeModeKind
    public var started: Double
    /// When it ends by itself (duration, until); nil = no end time.
    public var end: Double?
    public var screenOn: Bool
    /// App bundle id, process id, file path or rule id.
    public var target = ""
    public var targetName = ""
    /// Started by the user (menu, Settings, shortcut, command line) rather than by a rule.
    public var byHand = true
    /// Started by hand below the battery threshold (that rule then doesn't end it).
    public var startedBelowBattery = false
    /// Length of a timed session (for "extend" and a restart after quitting).
    public var length = 0

    public init(kind: AwakeModeKind, started: Date, end: Date? = nil, screenOn: Bool, target: String = "", targetName: String = "",
                byHand: Bool = true, length: Int = 0) {
        self.kind = kind; self.started = started.timeIntervalSince1970; self.end = end?.timeIntervalSince1970
        self.screenOn = screenOn; self.target = target; self.targetName = targetName; self.byHand = byHand; self.length = length
    }
    enum CodingKeys: String, CodingKey { case kind, started, end, screenOn, target, targetName, byHand, startedBelowBattery, length }
    /// No end time is written as null (see `AwakeState`).
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(kind, forKey: .kind)
        try c.encode(started, forKey: .started)
        try c.encode(end, forKey: .end)
        try c.encode(screenOn, forKey: .screenOn)
        try c.encode(target, forKey: .target)
        try c.encode(targetName, forKey: .targetName)
        try c.encode(byHand, forKey: .byHand)
        try c.encode(startedBelowBattery, forKey: .startedBelowBattery)
        try c.encode(length, forKey: .length)
    }

    public var startDate: Date { Date(timeIntervalSince1970: started) }
    public var endDate: Date? { end.map { Date(timeIntervalSince1970: $0) } }
    public func remaining(at now: Date) -> Int? { end.map { max(0, Int(($0 - now.timeIntervalSince1970).rounded(.up))) } }
}

/// Local statistics only (never sent anywhere).
public struct AwakeStats: Codable, Equatable, Sendable {
    public var sessions = 0
    public var totalSeconds = 0.0
    public var longestSeconds = 0.0
    public var since = 0.0
    public init() {}
    public mutating func record(_ seconds: Double, now: Date) {
        if since == 0 { since = now.timeIntervalSince1970 }
        sessions += 1
        totalSeconds += max(0, seconds)
        longestSeconds = max(longestSeconds, seconds)
    }
}
