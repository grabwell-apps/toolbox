import Foundation
import ToolboxCore

/// Everything that runs by itself while nobody uses the app: repeating timers, pollers, retries and event watchers.
/// Each one says here when it starts and stops, so the self-test can open Settings with the first-launch defaults and
/// check that nothing unexpected keeps running (the app should cost next to nothing while idle).
final class IdleWork {
    static let shared = IdleWork()

    struct Item: Equatable {
        var name: String
        /// Seconds between wake-ups; nil = woken only by events (a tap, a file watcher, an index's file events).
        var interval: TimeInterval?
        var count: Int
    }

    private(set) var items: [String: Item] = [:]

    func begin(_ name: String, every interval: TimeInterval? = nil) {
        if var i = items[name] { i.count += 1; i.interval = interval; items[name] = i } else { items[name] = Item(name: name, interval: interval, count: 1) }
    }

    func end(_ name: String) {
        guard var i = items[name] else { return }
        i.count -= 1
        items[name] = i.count > 0 ? i : nil
    }

    var names: Set<String> { Set(items.keys) }
    /// Work that wakes the app on a clock (not only on events).
    var periodic: [Item] { items.values.filter { $0.interval != nil }.sorted { $0.name < $1.name } }
    func reset() { items = [:] }
}

/// A repeating timer with tolerance (so macOS can bundle wake-ups) that reports itself to `IdleWork` while it runs. In
/// the self-test it never fires (checks call the work themselves) but still counts, so the idle check sees it.
final class Repeater {
    let name: String
    let interval: TimeInterval
    private var timer: Timer?
    private var counted = false

    /// `tolerance` is a fraction of the interval (at least 10 ms).
    init(_ name: String, every interval: TimeInterval, tolerance: Double = 0.1, _ block: @escaping () -> Void) {
        self.name = name
        self.interval = interval
        IdleWork.shared.begin(name, every: interval)
        counted = true
        guard !System.selfTest else { return }
        let t = Timer(timeInterval: interval, repeats: true) { _ in block() }
        t.tolerance = max(0.01, interval * tolerance)
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    var isValid: Bool { counted }

    func invalidate() {
        timer?.invalidate(); timer = nil
        if counted { IdleWork.shared.end(name); counted = false }
    }

    deinit { invalidate() }
}

/// A one-shot retry whose wait grows each time (3 s, 6 s, 12 s … at most a minute), for checks that wait for a
/// permission. Reports itself to `IdleWork` while one is pending; never fires in the self-test (`fireForTest`).
final class BackoffRetry {
    let name: String
    private(set) var backoff: RetryBackoff
    private var timer: Timer?
    private var action: (() -> Void)?
    private(set) var pending = false
    /// The wait of the retry that is pending (for the self-test).
    private(set) var currentWait: TimeInterval = 0

    init(_ name: String, backoff: RetryBackoff = RetryBackoff()) {
        self.name = name
        self.backoff = backoff
    }

    /// Schedules `action` after the next wait (does nothing while one is pending).
    func schedule(_ action: @escaping () -> Void) {
        guard !pending else { return }
        pending = true
        self.action = action
        currentWait = backoff.next()
        IdleWork.shared.begin(name, every: currentWait)
        guard !System.selfTest else { return }
        let t = Timer(timeInterval: currentWait, repeats: false) { [weak self] _ in self?.fire() }
        t.tolerance = max(0.5, currentWait * 0.2)
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func fire() {
        let a = action
        clearPending()
        a?()
    }

    func fireForTest() { fire() }

    private func clearPending() {
        timer?.invalidate(); timer = nil
        action = nil
        if pending { IdleWork.shared.end(name); pending = false }
    }

    /// Stops the pending retry; `resetWait` starts the next one at the shortest wait again.
    func cancel(resetWait: Bool = true) {
        clearPending()
        if resetWait { backoff.reset() }
    }

    deinit { timer?.invalidate(); if pending { IdleWork.shared.end(name) } }
}
