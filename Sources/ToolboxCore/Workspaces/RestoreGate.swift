import Foundation

/// Decides when display changes, sleep and wake put windows back, so one plug-in, one wake or one dock that drops off
/// during sleep restores once, at the right moment (unit-tested).
public struct RestoreGate: Equatable, Sendable {
    public enum Decision: Equatable, Sendable {
        case restore
        /// Wait (the screen is locked; the unlock decides).
        case wait
        case skip(String)
    }

    /// The display setup at the last settled change (or at start).
    public private(set) var settledKey: String?
    /// The setup windows were last put back for.
    public private(set) var restoredKey: String?
    /// Between going to sleep (or locking) and the wake being handled.
    public private(set) var asleep = false
    public private(set) var setupAtSleep: String?
    /// Displays changed while asleep (a dock or monitor dropped off and maybe came back).
    public private(set) var changedWhileAsleep = false
    public var locked = false
    /// Seconds after start-up during which display changes are only noted.
    public static let startUpQuiet: TimeInterval = 3
    private var startedAt: Date?

    public init() {}

    public mutating func started(key: String, at now: Date) {
        settledKey = key
        startedAt = now
        asleep = false
        changedWhileAsleep = false
    }

    /// A display change began (the settle timer started).
    public mutating func changeBegan() { if asleep { changedWhileAsleep = true } }

    /// The displays settled. `autoRestore`: the setting; `hasAutoLayouts`: some workspace applies by itself.
    public mutating func displaysSettled(key: String, autoRestore: Bool, hasAutoLayouts: Bool, now: Date) -> Decision {
        let before = settledKey
        settledKey = key
        if asleep { changedWhileAsleep = true; return .skip(L("asleep: the wake restores")) }
        if let s = startedAt, now.timeIntervalSince(s) < RestoreGate.startUpQuiet { return .skip(L("still starting")) }
        if before == key { return .skip(L("the displays didn't really change")) }
        if !autoRestore && !hasAutoLayouts { return .skip(L("putting windows back automatically is off")) }
        restoredKey = key
        return .restore
    }

    /// Going to sleep or locking: the running snapshot stops being refreshed.
    public mutating func willSleep(key: String) {
        guard !asleep else { return }
        asleep = true
        setupAtSleep = key
        changedWhileAsleep = false
    }

    /// Awake (or unlocked) with these displays, after waiting for the extra ones. Locked → wait for the unlock.
    public mutating func woke(key: String, restoreOnWake: Bool) -> Decision {
        guard asleep else { return .skip(L("wasn't asleep")) }
        if locked { return .wait }
        asleep = false
        settledKey = key
        defer { changedWhileAsleep = false }
        guard restoreOnWake else { return .skip(L("putting windows back after wake is off")) }
        if key == setupAtSleep && !changedWhileAsleep { return .skip(L("the displays didn't change during sleep")) }
        restoredKey = key
        return .restore
    }
}
