import Foundation

/// Where windows come back from after a display change or wake.
public enum RestoreSource: String, Codable, CaseIterable, Sendable {
    /// The positions remembered automatically while that display setup was last active.
    case lastKnown
    /// The windows stored by hand in the setup's active profile.
    case storedProfile
    public var title: String {
        switch self {
        case .lastKnown: return L("Where they were the last time these displays were connected")
        case .storedProfile: return L("Where you stored them (the active profile)")
        }
    }
}

/// Workspaces and display restore settings (one JSON value; missing keys get these defaults).
public struct WorkspacesSettings: Codable, Equatable, Sendable {
    // Workspaces
    public var sort = WorkspaceSort.lastLaunched
    /// Seconds a launch waits for new windows without progress (then 3 more to finish placing).
    public var windowWait = 10.0
    public var closeStatusWhenDone = true

    // Display restore
    public var restoreOnDisplayChange = true
    public var restoreOnWake = true
    public var restoreOnAppLaunch = true
    public var restoreOnStart = false
    /// Remember window positions for each display setup by itself (every half minute and before sleep).
    public var rememberAutomatically = true
    public var source = RestoreSource.lastKnown
    /// Seconds the displays must stay unchanged before windows are put back.
    public var settleDelay = 1.5
    /// After wake, how long to wait for displays that drop off during sleep to come back.
    public var wakeWait = 10.0
    /// Tries for windows that didn't land in place.
    public var retries = 3
    /// Bring restored windows to the front (off: placed behind the active app).
    public var bringToFront = false
    /// Say which windows couldn't be placed (status line always; a notification when this is on).
    public var notifyUnplaced = true
    public var ignoredApps: [AppRef] = []
    /// Leave known problem apps alone.
    public var skipIncompatible = true
    /// Ask before replacing stored windows.
    public var askBeforeReplacing = true

    public init() {}

    public static let settleRange = 0.5...10.0
    public static let wakeRange = 2.0...60.0
    public static let retryRange = 0...10
    public static let windowWaitRange = 2.0...60.0

    public func isIgnored(_ bundleID: String) -> Bool {
        AppRef.matches(ignoredApps, bundleID: bundleID, name: nil) || (skipIncompatible && IncompatibleApps.contains(bundleID))
    }
}
