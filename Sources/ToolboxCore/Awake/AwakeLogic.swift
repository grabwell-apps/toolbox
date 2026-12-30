import Foundation

/// Durations: presets, labels, parsing typed values ("90", "1h30m", "45s", "2:30").
public enum AwakeDuration {
    /// 5, 10, 15, 30 minutes, 1, 2, 5 hours, plus Indefinitely (0).
    public static let defaultPresets = [0, 300, 600, 900, 1800, 3600, 7200, 18000]

    /// "Indefinitely", "5 minutes", "1 hour", "1 h 30 min", "45 seconds".
    public static func label(_ seconds: Int) -> String {
        if seconds <= 0 { return L("Indefinitely") }
        let h = seconds / 3600, m = (seconds % 3600) / 60, s = seconds % 60
        if h > 0 && m == 0 && s == 0 { return h == 1 ? L("1 hour") : Lf(L("%d hours"), h) }
        if h == 0 && m > 0 && s == 0 { return m == 1 ? L("1 minute") : Lf(L("%d minutes"), m) }
        if h == 0 && m == 0 { return s == 1 ? L("1 second") : Lf(L("%d seconds"), s) }
        var parts: [String] = []
        if h > 0 { parts.append(Lf(L("%d h"), h)) }
        if m > 0 { parts.append(Lf(L("%d min"), m)) }
        if s > 0 { parts.append(Lf(L("%d s"), s)) }
        return parts.joined(separator: " ")
    }

    /// "h:mm:ss" (or "m:ss" under an hour) for the countdown.
    public static func clock(_ seconds: Int) -> String {
        let t = max(0, seconds), h = t / 3600, m = (t % 3600) / 60, s = t % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    /// A typed duration in seconds: a plain number is minutes; "1h30m", "90m", "45s", "2h", "1:30" (h:mm) also work.
    public static func parse(_ text: String) -> Int? {
        let t = text.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: " ", with: "")
        guard !t.isEmpty else { return nil }
        if let n = Double(t) { return n > 0 ? Int(n * 60) : nil }
        if t.contains(":") {
            let p = t.split(separator: ":").map { Int($0) }
            guard p.count == 2, let h = p[0], let m = p[1], h >= 0, (0..<60).contains(m), h + m > 0 else { return nil }
            return h * 3600 + m * 60
        }
        var total = 0.0, number = "", any = false
        for c in t {
            if c.isNumber || c == "." { number.append(c); continue }
            guard let n = Double(number) else { return nil }
            switch c {
            case "h": total += n * 3600
            case "m": total += n * 60
            case "s": total += n
            case "d": total += n * 86400
            default: return nil
            }
            number = ""; any = true
        }
        guard number.isEmpty, any, total >= 1 else { return nil }
        return Int(total)
    }

    public enum PresetError: Error, Equatable, LocalizedError {
        case invalid, duplicate
        public var errorDescription: String? {
            self == .invalid ? L("The entered duration is invalid.") : L("This duration has already been added.")
        }
    }

    /// Adds hours/minutes/seconds to the list (sorted, Indefinitely first).
    public static func add(hours: Int, minutes: Int, seconds: Int, to list: [Int]) throws -> [Int] {
        guard hours >= 0, minutes >= 0, seconds >= 0, hours <= 999, minutes < 60, seconds < 60 else { throw PresetError.invalid }
        let total = hours * 3600 + minutes * 60 + seconds
        guard total > 0 else { throw PresetError.invalid }
        guard !list.contains(total) else { throw PresetError.duplicate }
        return (list + [total]).sorted()
    }
}

/// Schedules for rules.
public enum AwakeSchedule {
    /// Day 1 = Monday … 7 = Sunday (Calendar's weekday 1 is Sunday).
    public static func day(_ d: Date, calendar: Calendar = .current) -> Int {
        let w = calendar.component(.weekday, from: d)
        return w == 1 ? 7 : w - 1
    }

    /// Whether `now` falls inside the window. A window ending before it starts runs past midnight (and counts for the
    /// day it started on). Start == end means all day.
    public static func contains(_ now: Date, days: [Int], start: Int, end: Int, calendar: Calendar = .current) -> Bool {
        let minute = calendar.component(.hour, from: now) * 60 + calendar.component(.minute, from: now)
        let today = day(now, calendar: calendar)
        if start == end { return days.contains(today) }
        if start < end { return days.contains(today) && minute >= start && minute < end }
        if minute >= start { return days.contains(today) }
        let yesterday = today == 1 ? 7 : today - 1
        return minute < end && days.contains(yesterday)
    }

    public static func time(_ m: Int) -> String { String(format: "%02d:%02d", m / 60, m % 60) }

    public static func dayNames() -> [String] {
        var c = Calendar.current
        c.locale = Locale.current
        let s = c.shortWeekdaySymbols
        return Array(s[1...]) + [s[0]]
    }

    public static func text(days: [Int], start: Int, end: Int) -> String {
        let names = dayNames()
        let d: String
        if Set(days) == Set(1...7) { d = L("Every day") }
        else if Set(days) == Set(1...5) { d = L("Weekdays") }
        else if Set(days) == Set([6, 7]) { d = L("Weekends") }
        else { d = days.sorted().compactMap { (1...7).contains($0) ? names[$0 - 1] : nil }.joined(separator: ", ") }
        return start == end ? d : "\(d) \(time(start))–\(time(end))"
    }
}

/// What the Mac looks like right now (filled by the app from its watchers; the self-test fills it by hand).
public struct AwakeConditions: Equatable, Sendable {
    public var now: Date
    public var locked = false
    public var hasBattery = true
    /// Percent, nil when unknown.
    public var batteryLevel: Int?
    public var onPower = true
    public var lowPower = false
    /// Low Power Mode has just been switched on (off before this check). Only that change stops a session, so a
    /// session started while it was already on keeps running.
    public var lowPowerTurnedOn = false
    public var externalDisplays = 0
    public var runningApps: Set<String> = []
    public var frontApp: String?
    public var volumes: Set<String> = []
    /// Read only while a rule needs them (see `AwakeEngine.neededKinds`).
    public var usbDevices: [String] = []
    public var bluetoothDevices: [String] = []
    /// IPv4 addresses of the interfaces that are up.
    public var addresses: [String] = []
    public var vpn = false
    public var dnsServers: [String] = []
    public var audioOutput = ""
    public var audioPlaying = false
    /// Percent of the processor in use, nil when not measured yet.
    public var cpu: Double?
    public var idleSeconds: Double = 0
    public init(now: Date) { self.now = now }
}

/// Address patterns for rules: exact addresses, ranges, blocks and wildcards (IPv4); other text matches exactly.
public enum AwakeAddressMatch {
    public static func items(_ text: String) -> [String] {
        text.split(whereSeparator: { $0 == "," || $0 == ";" || $0 == " " || $0 == "\n" }).map(String.init).filter { !$0.isEmpty }
    }

    /// Whether `address` matches one pattern.
    public static func matches(_ pattern: String, _ address: String) -> Bool {
        let p = pattern.trimmingCharacters(in: .whitespaces)
        if p.caseInsensitiveCompare(address) == .orderedSame { return true }
        guard let a = IPText.v4(address) else { return false }
        if p.contains("*") {
            let parts = p.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
            let have = address.split(separator: ".").map(String.init)
            guard parts.count <= 4, have.count == 4 else { return false }
            for (i, part) in parts.enumerated() where part != "*" { if part != have[i] { return false } }
            return parts.count == 4 || parts.last == "*"
        }
        if let slash = p.firstIndex(of: "/") {
            guard let base = IPText.v4(String(p[..<slash])), let n = AddressRanges.prefix(String(p[p.index(after: slash)...])) else { return false }
            return AddressRanges.block(base, prefix: n).contains(a)
        }
        if let dash = p.firstIndex(of: "-") {
            let left = String(p[..<dash]), right = String(p[p.index(after: dash)...])
            guard let lo = IPText.v4(left) else { return false }
            let hi: UInt32?
            if let full = IPText.v4(right) { hi = full }
            else if let last = UInt32(right), last < 256 { hi = (lo & 0xFFFF_FF00) | last }
            else { hi = nil }
            guard let hi, lo <= hi else { return false }
            return (lo...hi).contains(a)
        }
        return false
    }

    /// Whether any of `addresses` matches any pattern in `text`.
    public static func any(_ text: String, _ addresses: [String]) -> Bool {
        let ps = items(text)
        return addresses.contains { a in ps.contains { matches($0, a) } }
    }
}

/// Why a session ended (for the notification and the log).
public enum AwakeEndReason: String, Equatable, Sendable {
    case byHand, timeUp, deadline, appQuit, processEnded, downloadDone, battery, lowPower, sleep, userSwitch, ruleEnded, replaced
    public var text: String {
        switch self {
        case .byHand: return L("Turned off.")
        case .timeUp: return L("The time is up.")
        case .deadline: return L("The end time has come.")
        case .appQuit: return L("The app quit.")
        case .processEnded: return L("The process ended.")
        case .downloadDone: return L("The download finished.")
        case .battery: return L("The battery went below your limit.")
        case .lowPower: return L("Low Power Mode turned on.")
        case .sleep: return L("You put the Mac to sleep.")
        case .userSwitch: return L("You switched to another user.")
        case .ruleEnded: return L("The rule no longer applies.")
        case .replaced: return L("A new session replaced it.")
        }
    }
}

/// The rules that decide what Keep Awake asks of the system, without any system calls (unit-tested).
public enum AwakeEngine {
    /// What to hold: the system awake, and the display on.
    public struct Hold: Equatable, Sendable {
        public var system: Bool
        public var display: Bool
        public static let none = Hold(system: false, display: false)
        public init(system: Bool, display: Bool) { self.system = system; self.display = display }
    }

    /// "Keep screen on" only while keeping awake; locking pauses it when the screen may turn off while locked.
    public static func hold(_ session: AwakeSession?, _ c: AwakeConditions, _ s: AwakeSettings) -> Hold {
        guard let session else { return .none }
        let display = session.screenOn && !(c.locked && s.allowScreenOffWhileLocked)
        return Hold(system: true, display: display)
    }

    /// Whether the session ends now, and why. Events (sleep, user switch, an app quitting) are handled by the app.
    public static func shouldEnd(_ session: AwakeSession, _ c: AwakeConditions, _ s: AwakeSettings) -> AwakeEndReason? {
        if let end = session.end, c.now.timeIntervalSince1970 >= end { return session.kind == .until ? .deadline : .timeUp }
        if belowBatteryLimit(c, s) && !session.startedBelowBattery { return .battery }
        if s.stopOnLowPower && c.lowPowerTurnedOn { return .lowPower }
        if session.kind == .app && !session.target.isEmpty && !c.runningApps.contains(session.target) { return .appQuit }
        return nil
    }

    /// The battery limit in use: never below 10 % (or above 90 %), whatever the settings file says.
    public static func batteryLimit(_ s: AwakeSettings) -> Int {
        min(max(s.batteryLevel, AwakeSettings.batteryRange.lowerBound), AwakeSettings.batteryRange.upperBound)
    }

    /// On battery and below the limit (with the limit switched on).
    public static func belowBatteryLimit(_ c: AwakeConditions, _ s: AwakeSettings) -> Bool {
        guard s.stopBelowBattery, c.hasBattery, !c.onPower, let level = c.batteryLevel else { return false }
        return level < batteryLimit(s)
    }

    /// Whether a session starting now is at or below the battery limit: that limit then doesn't end it (the user asked
    /// for it knowing the battery level). Re-checked when the battery settings change.
    public static func startsBelowBattery(_ c: AwakeConditions, _ s: AwakeSettings) -> Bool {
        s.stopBelowBattery && c.hasBattery && !c.onPower && (c.batteryLevel ?? 100) <= batteryLimit(s)
    }

    /// Whether a rule's condition holds (with its extra conditions joined by "and" or "or").
    public static func holds(_ r: AwakeRule, _ c: AwakeConditions, calendar: Calendar = .current) -> Bool {
        guard r.enabled else { return false }
        if r.onlyOnPower && !c.onPower { return false }
        let first = test(r, c, calendar: calendar)
        guard !r.also.isEmpty else { return first }
        let others = r.also.map { test($0, c, calendar: calendar) }
        return r.matchAny ? first || others.contains(true) : first && !others.contains(false)
    }

    /// The kinds the enabled rules look at (so only those are read).
    public static func neededKinds(_ s: AwakeSettings) -> Set<AwakeRuleKind> {
        guard s.rulesOn else { return [] }
        return Set(s.rules.filter(\.enabled).flatMap { [$0.kind] + $0.also.map(\.kind) })
    }

    /// Whether a name list has one containing `part` (any case); an empty part matches nothing.
    public static func hasName(_ part: String, in names: [String]) -> Bool {
        let p = part.trimmingCharacters(in: .whitespaces)
        return !p.isEmpty && names.contains { $0.range(of: p, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }

    /// One condition on its own (reversed when asked).
    public static func test(_ r: AwakeRule, _ c: AwakeConditions, calendar: Calendar = .current) -> Bool {
        let v = rawTest(r, c, calendar: calendar)
        return r.reverse ? !v : v
    }

    static func rawTest(_ r: AwakeRule, _ c: AwakeConditions, calendar: Calendar) -> Bool {
        switch r.kind {
        case .externalDisplay: return c.externalDisplays > 0
        case .appRunning: return r.app.map { c.runningApps.contains($0.bundleID) } ?? false
        case .appFront: return r.app.map { $0.bundleID == c.frontApp } ?? false
        case .onPower: return c.onPower && c.hasBattery
        case .batteryAbove: return c.hasBattery && (c.batteryLevel ?? 0) > r.level
        case .driveMounted: return !r.volume.isEmpty && c.volumes.contains(r.volume)
        case .schedule: return AwakeSchedule.contains(c.now, days: r.days, start: r.startMinute, end: r.endMinute, calendar: calendar)
        case .usbDevice: return hasName(r.device, in: c.usbDevices)
        case .bluetoothDevice: return hasName(r.device, in: c.bluetoothDevices)
        case .ipAddress: return AwakeAddressMatch.any(r.addresses, c.addresses)
        case .vpn: return c.vpn
        case .dnsServer: return AwakeAddressMatch.any(r.addresses, c.dnsServers)
        case .audioOutput: return hasName(r.device, in: [c.audioOutput])
        case .audioPlaying: return c.audioPlaying
        case .cpuAbove: return (c.cpu ?? 0) > Double(r.level)
        case .idle:
            let limit = Double(max(1, r.idleMinutes) * 60)
            return r.idleMore ? c.idleSeconds >= limit : c.idleSeconds < limit
        }
    }

    /// The screen-saver delay in use (minutes; 0 = none): the rule's own while it keeps the Mac awake, else Extras'.
    public static func screenSaverMinutes(_ session: AwakeSession?, _ s: AwakeSettings) -> Int {
        if let session, session.kind == .rule, let r = s.rules.first(where: { $0.id == session.target }), r.screenSaverMinutes >= 0 {
            return r.screenSaverMinutes
        }
        return s.screenSaverMinutes
    }

    /// The first rule (in list order = priority) that holds and isn't waiting to re-arm.
    public static func activeRule(_ s: AwakeSettings, _ c: AwakeConditions, suppressedUntil: [String: Date], calendar: Calendar = .current) -> AwakeRule? {
        guard s.rulesOn else { return nil }
        return s.rules.first { r in
            if let until = suppressedUntil[r.id], until > c.now { return false }
            return holds(r, c, calendar: calendar)
        }
    }

    /// The session the chosen mode stands for (at start, or when the mode changes). A deadline already past becomes
    /// five minutes from now (the caller saves it); a duration starts its full length.
    public static func session(for s: AwakeSettings, now: Date) -> (session: AwakeSession?, movedDeadline: Double?) {
        switch s.mode {
        case .indefinite:
            return (AwakeSession(kind: .indefinite, started: now, screenOn: s.keepScreenOn), nil)
        case .duration:
            let len = s.durationSeconds
            return (AwakeSession(kind: .duration, started: now, end: now.addingTimeInterval(Double(len)), screenOn: s.keepScreenOn, length: len), nil)
        case .until:
            var d = s.deadline
            var moved: Double?
            if d <= now.timeIntervalSince1970 { d = now.addingTimeInterval(300).timeIntervalSince1970; moved = d }
            return (AwakeSession(kind: .until, started: now, end: Date(timeIntervalSince1970: d), screenOn: s.keepScreenOn), moved)
        default:
            return (nil, nil)
        }
    }

    /// Adds time to a timed session (an indefinite one gets an end time from now).
    public static func extend(_ session: AwakeSession, by seconds: Int, now: Date) -> AwakeSession {
        var s = session
        let base = max(now.timeIntervalSince1970, session.end ?? now.timeIntervalSince1970)
        s.end = base + Double(seconds)
        if s.kind == .indefinite { s.kind = .duration }
        s.length += seconds
        return s
    }

    /// Whether a reminder is due: `minutes` before the end, once.
    public static func reminderDue(_ session: AwakeSession, minutes: Int, now: Date) -> Bool {
        guard minutes > 0, let r = session.remaining(at: now) else { return false }
        return r <= minutes * 60 && r > 0
    }
}

/// Texts shared by the menu, the icon's tooltip and the command line.
public enum AwakeText {
    public static func state(_ session: AwakeSession?, now: Date) -> String {
        guard let s = session else { return L("Off: the Mac sleeps as usual") }
        var t: String
        switch s.kind {
        case .duration: t = Lf(L("%@ remaining"), AwakeDuration.clock(s.remaining(at: now) ?? 0))
        case .until: t = Lf(L("Until %@"), dateText(s.endDate ?? now, now: now))
        case .indefinite: t = s.end == nil ? L("Keeping awake indefinitely") : Lf(L("%@ remaining"), AwakeDuration.clock(s.remaining(at: now) ?? 0))
        case .app: t = Lf(L("While %@ runs"), s.targetName)
        case .process: t = Lf(L("While process %@ runs"), s.targetName.isEmpty ? s.target : s.targetName) + " (PID: \(s.target))"
        case .file: t = Lf(L("While “%@” downloads"), s.targetName)
        case .rule: t = Lf(L("Rule: %@"), s.targetName)
        case .off: t = L("Off")
        }
        t += s.screenOn ? " · " + L("screen kept on") : " · " + L("screen may sleep")
        return t
    }

    public static func dateText(_ d: Date, now: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale.current
        f.timeStyle = .short
        f.dateStyle = Calendar.current.isDate(d, inSameDayAs: now) ? .none : .medium
        return f.string(from: d)
    }

    /// Short text next to the menu bar icon: time left, or nil.
    public static func short(_ session: AwakeSession?, now: Date) -> String? {
        guard let s = session, let r = s.remaining(at: now) else { return nil }
        return AwakeDuration.clock(r)
    }

    public static func tooltip(_ session: AwakeSession?, appName: String, now: Date) -> String {
        guard session != nil else { return "\(appName): \(L("Off"))\n" + L("Click to prevent sleep — right click to show the menu") }
        return "\(appName): \(state(session, now: now))\n" + L("Click to allow sleep — right click to show the menu")
    }

    /// Notification title and body for a change.
    public static func started(_ s: AwakeSession, now: Date) -> (title: String, body: String) {
        if let r = s.remaining(at: now), s.kind != .until {
            return (Lf(L("Preventing sleep for %@"), AwakeDuration.label(r)), L("Your Mac stays awake until the time is up."))
        }
        if s.kind == .until, let e = s.endDate {
            return (Lf(L("Preventing sleep until %@"), dateText(e, now: now)), L("Your Mac stays awake until then."))
        }
        return (L("Preventing sleep"), state(s, now: now))
    }

    public static func ended(_ reason: AwakeEndReason) -> (title: String, body: String) {
        (L("Allowing sleep"), reason.text + " " + L("Your Mac follows its normal sleep settings again."))
    }
}

/// A file being downloaded: it's done once it disappears (browsers rename the partial file when finished) or its size
/// stays the same for the quiet time.
public struct DownloadWatch: Equatable, Sendable {
    public var path: String
    public var quiet: TimeInterval
    public private(set) var lastSize: Int64 = -1
    public private(set) var lastChange: Date
    public init(path: String, quiet: TimeInterval, now: Date) { self.path = path; self.quiet = quiet; lastChange = now }

    /// Partial-download names that browsers rename when finished.
    public static func isPartial(_ path: String) -> Bool {
        ["download", "crdownload", "part", "partial", "opdownload"].contains((path as NSString).pathExtension.lowercased())
    }

    /// Feeds the current size (nil = the file is gone); returns true when the download counts as finished.
    public mutating func update(size: Int64?, now: Date) -> Bool {
        guard let size else { return true }
        if size != lastSize { lastSize = size; lastChange = now; return false }
        return now.timeIntervalSince(lastChange) >= quiet
    }
}

/// Device names for rules.
public enum AwakeDeviceNames {
    /// Connected devices in the system profiler's Bluetooth report (JSON form).
    public static func bluetoothConnected(profiler data: Data) -> [String] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sections = root["SPBluetoothDataType"] as? [[String: Any]] else { return [] }
        var out: [String] = []
        for s in sections {
            for entry in (s["device_connected"] as? [[String: Any]]) ?? [] { out.append(contentsOf: entry.keys) }
        }
        return out.sorted()
    }
}
