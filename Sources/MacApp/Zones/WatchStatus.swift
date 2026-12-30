import Foundation
import ToolboxCore

/// The event watchers that are running (or refused), for the Permissions card: Window Zones' mouse tap and Pointer
/// Tools' listener. Each runs only while a part that needs it is on, and is switched back on when macOS pauses it.
final class WatchStatus: ObservableObject {
    static let shared = WatchStatus()
    @Published private(set) var states: [String: EventWatchState] = [:]

    func set(_ id: String, _ s: EventWatchState?) {
        let apply = { if self.states[id] != s { self.states[id] = s } }
        if Thread.isMainThread { apply() } else { DispatchQueue.main.async(execute: apply) }
    }

    /// macOS switched a watcher off (too slow, or user input) and it was switched back on.
    func reenabled(_ id: String) {
        DispatchQueue.main.async {
            guard var s = self.states[id] else { return }
            s.reenabled += 1
            self.states[id] = s
        }
    }

    var sorted: [EventWatchState] { states.values.sorted { $0.tool < $1.tool } }
}
