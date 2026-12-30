import AppKit
import SwiftUI
import ToolboxCore

/// One workspace launch: apps already open get their window moved, missing apps are opened in turn, and each new
/// window is placed as soon as it appears. Windows are looked for every 0.3 s until 10 s pass without progress (the
/// setting), then 3 s more to finish placing (apps that move their own window right after opening get placed again).
/// Time here is counted in poll steps, so the self-test runs the same sequence without waiting.
final class LaunchSession: ObservableObject {
    enum RowState: Equatable {
        case waiting, launching, arranged, launchedNotConfirmed, failed(String), cancelled, skipped(String)
        var title: String {
            switch self {
            case .waiting: return L("Waiting")
            case .launching: return L("Launching…")
            case .arranged: return L("Launched and placed")
            case .launchedNotConfirmed: return L("Launched, window not found")
            case .failed(let why): return why.isEmpty ? L("Failed") : why
            case .cancelled: return L("Cancelled")
            case .skipped(let why): return why.isEmpty ? L("Skipped") : why
            }
        }
        var symbol: String {
            switch self {
            case .waiting: return "clock"
            case .launching: return "arrow.triangle.2.circlepath"
            case .arranged: return "checkmark.circle.fill"
            case .launchedNotConfirmed: return "questionmark.circle"
            case .failed: return "xmark.octagon.fill"
            case .cancelled: return "minus.circle"
            case .skipped: return "arrow.uturn.right.circle"
            }
        }
        var isFinal: Bool { ![.waiting, .launching].contains(self) }
        var result: AppLaunchResult {
            switch self {
            case .arranged: return .arranged
            case .launchedNotConfirmed, .launching, .waiting: return .launched
            case .failed: return .failed
            case .cancelled: return .cancelled
            case .skipped: return .skipped
            }
        }
    }

    struct Row: Identifiable, Equatable {
        let id: String
        var name: String
        var bundleID: String
        var appPath: String
        var state: RowState
    }

    unowned let tool: WorkspacesTool
    let workspace: Workspace
    let steps: [LaunchStep]
    let missingDisplays: [String]
    @Published private(set) var rows: [Row]
    @Published private(set) var done = false
    @Published private(set) var cancelling = false
    var onFinish: ((LaunchReport) -> Void)?
    private(set) var report: LaunchReport?

    static let poll = 0.3
    static let finishTime = 3.0
    private var elapsed = 0.0
    private var lastProgress = 0.0
    private var finishingSince: Double?
    private let timeout: Double?
    private var timer: Timer?
    /// Windows that were open before the launch (new ones are told apart from them).
    private var known: Set<String> = []
    private var assigned: [String: WindowHandle] = [:]
    private var placedFrames: [String: CGRect] = [:]
    private var reapplied = false
    /// A second or later window of the same app starts only after the one before it is placed (or 3 s passed), plus
    /// 1 s: step index → when its launch was asked for (poll-step time).
    private var launchAsked: [Int: Double] = [:]
    private var placedAt: [Int: Double] = [:]
    static let sameAppWait = 3.0
    static let sameAppGap = 1.0
    /// Apps found at a new place (bundle id → path), saved into the workspace when the launch ends.
    private(set) var movedApps: [String: String] = [:]

    init(tool: WorkspacesTool, workspace: Workspace, set: WindowSet, timeout: Double?, activeDisplay: DisplayInfo?) {
        self.tool = tool
        self.workspace = workspace
        self.timeout = timeout
        let open = System.openWindows().map(\.info)
        let plan = LaunchPlanner.plan(workspace, set: set, open: open, current: tool.displays, activeDisplay: activeDisplay, ignored: tool.isIgnored)
        steps = plan.steps
        missingDisplays = plan.missingDisplays
        rows = plan.steps.map { s in
            Row(id: s.savedID, name: s.appName.isEmpty ? L("Window") : s.appName, bundleID: s.bundleID, appPath: s.appPath,
                state: s.action == .skip ? .skipped(tool.isIgnored(s.bundleID) ? L("Skipped (ignored app)") : L("Skipped (removed)")) : .waiting)
        }
        known = Set(open.map(\.key))
    }

    private func set(_ i: Int, _ s: RowState) { rows[i].state = s }

    func start() {
        let handles = Dictionary(System.openWindows().map { ($0.info.key, $0.handle) }, uniquingKeysWith: { a, _ in a })
        for (i, step) in steps.enumerated() {
            if done { break }
            switch step.action {
            case .skip: continue
            case .arrange:
                guard let k = step.windowKey, let h = handles[k] else { set(i, .failed(L("The window closed"))); continue }
                assigned[step.savedID] = h
                set(i, place(h, step) ? .arranged : .failed(L("The app didn't let its window move")))
            case .launch:
                // Found again by its bundle id when it was updated or moved; the new place is saved afterwards.
                guard let url = System.appURL(bundleID: step.bundleID, path: step.appPath) else {
                    set(i, .failed(L("The app can't be found"))); continue
                }
                if !step.appPath.isEmpty && url.path != step.appPath { movedApps[step.bundleID] = url.path }
                set(i, .launching)
                if earlierSameApp(i) == nil { ask(i) }
            }
        }
        if System.selfTest {
            while !done { tick() }
        } else {
            timer = Timer.scheduledTimer(withTimeInterval: LaunchSession.poll, repeats: true) { [weak self] _ in self?.tick() }
            tick()
        }
    }

    /// The step before `i` that launches the same app, if any.
    private func earlierSameApp(_ i: Int) -> Int? {
        steps.indices.last { j in
            guard j < i, steps[j].action == .launch, steps[j].bundleID == steps[i].bundleID else { return false }
            if case .failed = rows[j].state { return false }
            return true
        }
    }

    /// Asks macOS to open the app for step `i`.
    private func ask(_ i: Int) {
        let step = steps[i]
        launchAsked[i] = elapsed
        System.launchApp(bundleID: step.bundleID, path: step.appPath, arguments: step.arguments, openItem: step.openItem,
                         activate: workspace.bringToFront) { [weak self] err in
            guard let self, let err, !self.rows[i].state.isFinal else { return }
            self.set(i, .failed(err))
        }
    }

    /// Launches waiting second windows whose turn has come.
    private func launchWaiting() {
        for i in steps.indices where steps[i].action == .launch && rows[i].state == .launching && launchAsked[i] == nil {
            guard let j = earlierSameApp(i) else { ask(i); continue }
            guard let asked = launchAsked[j] else { continue }
            let ready = placedAt[j] ?? (rows[j].state.isFinal ? elapsed : (elapsed - asked >= LaunchSession.sameAppWait ? asked + LaunchSession.sameAppWait : nil))
            if let r = ready, elapsed - r >= LaunchSession.sameAppGap {
                ask(i)
                lastProgress = elapsed
            }
        }
    }

    /// Places a window: size and place on the saved display (or the one standing in for it), filled, minimised or in
    /// full screen. False when it can't be moved (the app then counts as failed although it started).
    @discardableResult
    private func place(_ h: WindowHandle, _ step: LaunchStep) -> Bool {
        placedFrames[step.savedID] = step.frame
        if let i = steps.firstIndex(where: { $0.savedID == step.savedID }) { placedAt[i] = elapsed }
        switch step.state {
        case .minimized:
            System.setMinimized(h, true)
            return true
        case .fullScreen:
            if h.isMinimized { System.setMinimized(h, false) }
            if !h.isFullScreen { _ = System.setFrame(h, step.frame); System.setFullScreen(h, true) }
            return true
        case .normal, .maximized:
            if h.isMinimized { System.setMinimized(h, false) }
            return System.setFrame(h, step.frame) || h.canMove
        }
    }

    func tick() {
        guard !done else { return }
        elapsed += LaunchSession.poll
        launchWaiting()
        let waiting = steps.indices.filter { steps[$0].action == .launch && rows[$0].state == .launching && launchAsked[$0] != nil }
        if !waiting.isEmpty {
            let fresh = System.openWindows().filter { !known.contains($0.info.key) }
            var taken = Set(assigned.values.map(\.key))
            for i in waiting {
                guard let w = fresh.first(where: { $0.info.bundleID == steps[i].bundleID && !taken.contains($0.info.key) && $0.info.isStandard }) else { continue }
                taken.insert(w.info.key)
                assigned[steps[i].savedID] = w.handle
                set(i, place(w.handle, steps[i]) ? .arranged : .failed(L("The app didn't let its window move")))
                lastProgress = elapsed
            }
        }
        let still = steps.indices.filter { rows[$0].state == .launching }
        if let t = timeout, elapsed >= t, !still.isEmpty {
            for i in still { set(i, .cancelled) }
            return finish(timedOut: true)
        }
        if still.isEmpty {
            if finishingSince == nil { finishingSince = elapsed }
            // Apps that move their own window right after opening get placed once more.
            if !reapplied && elapsed - finishingSince! >= 1 {
                reapplied = true
                for (id, h) in assigned where h.isAlive {
                    if let f = placedFrames[id], let s = steps.first(where: { $0.savedID == id }), s.state != .minimized,
                       !WindowMatcher.isPlaced(h.frame, f, tolerance: 2) { System.setFrame(h, f) }
                }
            }
            if elapsed - finishingSince! >= LaunchSession.finishTime { finish(timedOut: false) }
            return
        }
        if elapsed - lastProgress >= tool.settings.windowWait {
            // No new window in time (the final pass): windows that were already open count now too, so a
            // single-instance app that reused its window still gets placed. A window that can't be moved marks the
            // app as failed although it started.
            let open = System.openWindows()
            var taken = Set(assigned.values.map(\.key))
            for i in still {
                if let w = open.first(where: { $0.info.bundleID == steps[i].bundleID && !taken.contains($0.info.key) && !$0.info.isFullScreen && $0.info.isStandard }) {
                    taken.insert(w.info.key)
                    assigned[steps[i].savedID] = w.handle
                    set(i, w.info.canMove && place(w.handle, steps[i]) ? .arranged : .failed(L("The app didn't let its window move")))
                } else {
                    set(i, System.isRunning(steps[i].bundleID) ? .launchedNotConfirmed : .failed(L("The app didn't start")))
                }
            }
            finishingSince = elapsed - LaunchSession.finishTime + 1
        }
    }

    /// Cancel launch: the rest stops; apps already started stay where they are.
    func cancel() {
        guard !done else { return }
        cancelling = true
        for i in rows.indices where !rows[i].state.isFinal { set(i, .cancelled) }
        finish(timedOut: false, cancelled: true)
    }

    private func finish(timedOut: Bool, cancelled: Bool = false) {
        guard !done else { return }
        timer?.invalidate(); timer = nil
        if !cancelled {
            let keep = Set(steps.map(\.bundleID)).subtracting([""])
            switch workspace.others {
            case .leave: break
            case .hide: System.hideApps(except: keep)
            case .minimize:
                for w in System.appWindows() where !keep.contains(w.bundleID ?? "") && !w.isMinimized && w.canMove { System.setMinimized(w, true) }
            }
            if workspace.bringToFront {
                for (i, s) in steps.enumerated().reversed() where rows[i].state == .arranged && s.state != .minimized {
                    if let h = assigned[s.savedID] { System.raise(h) }
                }
            }
        }
        let r = LaunchReport(workspaceID: workspace.id, workspace: workspace.name,
                             apps: rows.map { LaunchReport.App(name: $0.name, bundleID: $0.bundleID, result: $0.state.result,
                                                                detail: [.arranged, .cancelled].contains($0.state) ? "" : $0.state.title) },
                             timedOut: timedOut, cancelled: cancelled)
        report = r
        done = true
        onFinish?(r)
        if tool.settings.closeStatusWhenDone {
            tool.after(1.5) { [weak self] in
                guard let self, self.tool.session === self else { return }
                LaunchStatusWindow.close(tool: self.tool)
            }
        }
    }
}

/// "Your workspace is launching": one row per app, Dismiss (the launch goes on) and Cancel launch. Fixed 360×340,
/// floating, the list scrolls.
enum LaunchStatusWindow {
    static let name = "workspaces-launch"
    static let size = CGSize(width: 360, height: 340)

    static func show(_ s: LaunchSession, tool: WorkspacesTool) {
        guard let c = tool.controller else { return }
        c.windows.close(name)
        let w = c.windows.show(name, title: L("Workspace Launch"), size: size, min: size, resizable: false) {
            LaunchStatusView(session: s, dismiss: { close(tool: tool) })
        }
        w.level = .floating
    }

    static func close(tool: WorkspacesTool) { tool.controller?.windows.close(name) }
}

struct LaunchStatusView: View {
    @ObservedObject var session: LaunchSession
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(session.done ? Lf(L("“%@” is ready"), session.workspace.name) : L("Your workspace is launching"))
                .font(.headline)
            if !session.missingDisplays.isEmpty {
                Label(L("A saved display isn't connected: its windows go to another display, scaled."), systemImage: "display.trianglebadge.exclamationmark")
                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(session.rows) { r in
                        HStack(spacing: 8) {
                            Image(nsImage: System.appIcon(bundleID: r.bundleID, path: r.appPath)).resizable().frame(width: 20, height: 20)
                            Text(r.name).lineLimit(1)
                            Spacer()
                            Label(r.state.title, systemImage: r.state.symbol).labelStyle(.titleAndIcon).font(.caption)
                                .foregroundStyle(color(r.state)).lineLimit(1)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            HStack {
                Spacer()
                Button(L("Dismiss"), action: dismiss).disabled(session.cancelling)
                Button(L("Cancel Launch"), role: .destructive) { session.cancel() }.disabled(session.cancelling || session.done)
            }
        }
        .padding(16)
        .frame(width: LaunchStatusWindow.size.width, height: LaunchStatusWindow.size.height)
    }

    func color(_ s: LaunchSession.RowState) -> Color {
        switch s {
        case .arranged: return .green
        case .failed: return .red
        case .launchedNotConfirmed: return .orange
        default: return .secondary
        }
    }
}
