import CoreServices
import Foundation

/// Folder-level FSEvents for the index: the system reports which folders changed (about a second later), and keeps
/// a history per volume so changes made while the app was closed can be caught up on start.
public final class IndexWatcher {
    public struct Event: Equatable, Sendable {
        public var path: String
        public var flags: UInt32
        public var id: UInt64
        public var mustScanSubfolders: Bool {
            flags & UInt32(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagUserDropped) != 0
        }
        public var rootChanged: Bool { flags & UInt32(kFSEventStreamEventFlagRootChanged) != 0 }
        public var historyDone: Bool { flags & UInt32(kFSEventStreamEventFlagHistoryDone) != 0 }
        public var idsWrapped: Bool { flags & UInt32(kFSEventStreamEventFlagEventIdsWrapped) != 0 }
        public var mountChange: Bool { flags & UInt32(kFSEventStreamEventFlagMount | kFSEventStreamEventFlagUnmount) != 0 }
    }

    public let paths: [String]
    private var stream: FSEventStreamRef?
    private let handler: ([Event]) -> Void
    private let queue: DispatchQueue
    private let since: UInt64
    private let latency: Double

    /// `since` = nil watches from now; an event id catches up from there first (then `historyDone` arrives).
    public init(paths: [String], since: UInt64?, latency: Double = 1.0, queue: DispatchQueue, handler: @escaping ([Event]) -> Void) {
        self.paths = paths; self.handler = handler; self.queue = queue
        self.since = since ?? UInt64(kFSEventStreamEventIdSinceNow); self.latency = latency
    }

    deinit { stop() }

    @discardableResult
    public func start() -> Bool {
        guard stream == nil, !paths.isEmpty else { return stream != nil }
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, ids in
            guard let info else { return }
            let me = Unmanaged<IndexWatcher>.fromOpaque(info).takeUnretainedValue()
            let list = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            var events: [Event] = []
            for k in 0..<min(count, list.count) { events.append(Event(path: list[k], flags: flags[k], id: ids[k])) }
            me.handler(events)
        }
        let flags = UInt32(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagWatchRoot)
        guard let s = FSEventStreamCreate(kCFAllocatorDefault, callback, &ctx, paths as CFArray, since, latency, flags) else { return false }
        FSEventStreamSetDispatchQueue(s, queue)
        guard FSEventStreamStart(s) else { FSEventStreamInvalidate(s); FSEventStreamRelease(s); return false }
        stream = s
        return true
    }

    public func stop() {
        guard let s = stream else { return }
        FSEventStreamStop(s)
        FSEventStreamInvalidate(s)
        FSEventStreamRelease(s)
        stream = nil
    }

    /// Delivers what the system has gathered now instead of after the latency.
    public func flush() { if let s = stream { FSEventStreamFlushSync(s) } }

    public static var currentEventID: UInt64 { FSEventsGetCurrentEventId() }

    /// The volume's FSEvents history id: when it changes, saved event ids mean nothing (rescan instead).
    public static func volumeUUID(for path: String) -> String {
        var st = stat()
        guard stat(path, &st) == 0, let u = FSEventsCopyUUIDForDevice(st.st_dev) else { return "" }
        return (CFUUIDCreateString(nil, u) as String?) ?? ""
    }
}
