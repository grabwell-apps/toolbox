import AppKit
import SwiftUI
import ToolboxCore
import UniformTypeIdentifiers

/// One file in a resize/convert job.
struct ImageItem: Identifiable, Equatable {
    enum State: Equatable { case waiting, working, done, copied, skipped, failed, cancelled
        var title: String {
            switch self {
            case .waiting: return L("Waiting")
            case .working: return L("Converting…")
            case .done: return L("Done")
            case .copied: return L("Copied unchanged")
            case .skipped: return L("Left out")
            case .failed: return L("Failed")
            case .cancelled: return L("Cancelled")
            }
        }
        var finished: Bool { ![.waiting, .working].contains(self) }
    }
    let id = UUID()
    var url: URL
    /// The folder it was found in (to keep the subfolder structure).
    var base: URL?
    var state: State = .waiting
    var message = ""
    var outputs: [URL] = []
    /// The queue group it sits in (its kind, unless moved by hand).
    var kind: ImageGroupKind = .other
    var pixelW = 0, pixelH = 0, frames = 1
    var bytes: Int64 = 0
    var formatName = ""
    var startedAt: Date?

    init(url: URL, base: URL? = nil) {
        self.url = url
        self.base = base
        let ext = url.pathExtension
        bytes = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        formatName = ext.uppercased()
        if ext.lowercased() == "pdf" {
            frames = CGPDFDocument(url as CFURL)?.numberOfPages ?? 1
        } else if let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) {
            frames = max(1, CGImageSourceGetCount(src))
            if let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
                pixelW = p[kCGImagePropertyPixelWidth] as? Int ?? 0; pixelH = p[kCGImagePropertyPixelHeight] as? Int ?? 0
            }
            if let t = CGImageSourceGetType(src) as String?, let f = UTType(t)?.preferredFilenameExtension { formatName = f.uppercased() }
        }
        kind = ImageGroupKind.of(extension: ext, frames: frames)
    }
    var megapixels: Double { pixelW > 0 ? Double(pixelW * pixelH * max(1, frames)) / 1_000_000 : Double(max(1, frames)) * 2 }
    var details: String {
        var parts: [String] = []
        if pixelW > 0 { parts.append("\(pixelW) × \(pixelH)") }
        if frames > 1 { parts.append(String(format: kind == .documents ? L("%d pages") : L("%d frames"), frames)) }
        parts.append(Formatting.bytes(Double(bytes)))
        if !formatName.isEmpty { parts.append(formatName) }
        return parts.joined(separator: " · ")
    }
}

/// Runs resize and convert jobs: from the window, Finder, drop zones, watched folders, links and Services.
final class ImageRunner: ObservableObject {
    enum Page { case input, progress, results }
    unowned let tool: FileToolsTool
    @Published var items: [ImageItem] = []
    @Published var skipped: [(name: String, reason: String)] = []
    @Published var page: Page = .input
    @Published var presetID: String
    @Published var custom: ImagePreset
    @Published var folderOverride: URL?
    @Published var running = false
    @Published var remaining: TimeInterval?
    @Published var status = ""
    @Published var quitCountdown: Int?
    @Published var scheduled: Date?
    /// Waiting files hold while paused (files already converting finish).
    @Published var paused = false
    @Published var collapsed: Set<ImageGroupKind> = []
    @Published var thumbnails: [UUID: NSImage] = [:]
    var estimate = QueueEstimate()
    /// Self-test only: work held back by a pause.
    private var heldSync: (() -> Void)?
    /// The window closes by itself when everything went well.
    var closeWindow: (() -> Void)?
    /// Started from Finder, a drop zone or a watched folder: no window unless something fails.
    var headless = false
    private var stopRequested = false
    private var started = Date()
    private var queue: OperationQueue?
    private var countdownTimer: Timer?
    private var scheduleTimer: Timer?

    init(tool: FileToolsTool) {
        self.tool = tool
        let s = tool.settings.images
        presetID = s.preset(id: s.lastPreset) == nil ? "custom" : s.lastPreset
        custom = s.custom
    }

    var settings: ImageSettings { tool.settings.images }
    var preset: ImagePreset { presetID == "custom" ? custom : (settings.preset(id: presetID) ?? custom) }

    /// Settings changed elsewhere: the chosen preset is kept by identity, or falls back to Custom if it was deleted.
    func settingsReloaded() {
        if presetID != "custom" && settings.preset(id: presetID) == nil { presetID = "custom" }
    }

    // MARK: Adding files

    static let pictureTypes: [UTType] = [.image, .pdf]

    /// Adds files (folders are walked; their structure can be kept). Files macOS can't read are listed with why.
    func add(_ urls: [URL]) {
        let fm = FileManager.default
        var known = Set(items.map { $0.url.standardizedFileURL.path })
        for u in urls {
            var dir: ObjCBool = false
            guard fm.fileExists(atPath: u.path, isDirectory: &dir) else { skipped.append((u.lastPathComponent, L("It no longer exists."))); continue }
            if dir.boolValue && !((try? u.resourceValues(forKeys: [.isPackageKey]).isPackage) ?? false) {
                let e = fm.enumerator(at: u, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles, .skipsPackageDescendants])
                var found = 0
                while let f = e?.nextObject() as? URL {
                    if (try? f.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { continue }
                    if ImageCodecs.isImage(f) || f.pathExtension.lowercased() == "pdf" {
                        if known.insert(f.standardizedFileURL.path).inserted { items.append(ImageItem(url: f, base: u)); found += 1 }
                    }
                }
                if found == 0 { skipped.append((u.lastPathComponent, L("The folder holds no pictures."))) }
                continue
            }
            if let problem = ImageCodecs.readProblem(u) { skipped.append((u.lastPathComponent, problem)); continue }
            if known.insert(u.standardizedFileURL.path).inserted { items.append(ImageItem(url: u)) }
        }
        if page == .results && !running { page = .input }
        loadThumbnails()
    }

    /// Small pictures for the queue's cards, read in the background (at once in the self-test).
    func loadThumbnails() {
        let todo = items.prefix(200).filter { thumbnails[$0.id] == nil }.map { ($0.id, $0.url) }
        guard !todo.isEmpty else { return }
        let work: () -> [(UUID, NSImage)] = {
            todo.compactMap { id, url in
                guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let img = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                                                             kCGImageSourceThumbnailMaxPixelSize: 96] as CFDictionary) else { return nil }
                return (id, NSImage(cgImage: img, size: NSSize(width: img.width, height: img.height)))
            }
        }
        if System.selfTest { for (id, i) in work() { thumbnails[id] = i }; return }
        DispatchQueue.global(qos: .utility).async { let r = work(); DispatchQueue.main.async { for (id, i) in r { self.thumbnails[id] = i } } }
    }

    /// Files on the clipboard (⌘V).
    func paste() {
        let files = System.clipboardFiles()
        if files.isEmpty { status = L("The clipboard holds no files."); return }
        add(files)
    }

    func clearFinished() { items.removeAll { $0.state.finished } }

    // MARK: Groups

    var groupKinds: [ImageGroupKind] { ImageGroupKind.allCases.filter { k in items.contains { $0.kind == k } } }
    func items(of kind: ImageGroupKind) -> [ImageItem] { items.filter { $0.kind == kind } }
    func options(for kind: ImageGroupKind) -> GroupOptions { settings.groupOptions[kind.rawValue] ?? GroupOptions() }
    func setOptions(_ o: GroupOptions, for kind: ImageGroupKind) {
        tool.updateImages { s in if o.isDefault { s.groupOptions.removeValue(forKey: kind.rawValue) } else { s.groupOptions[kind.rawValue] = o } }
    }
    /// The preset a group converts with: its own, or the window's.
    func preset(for kind: ImageGroupKind) -> ImagePreset {
        options(for: kind).presetID.flatMap { settings.preset(id: $0) } ?? preset
    }
    func removeGroup(_ kind: ImageGroupKind) { items.removeAll { $0.kind == kind && !($0.state == .working) } }
    func clearFinished(_ kind: ImageGroupKind) { items.removeAll { $0.kind == kind && $0.state.finished } }
    func move(_ id: UUID, to kind: ImageGroupKind) { if let i = items.firstIndex(where: { $0.id == id }) { items[i].kind = kind } }

    /// Saves a group's options under a name to use with any group later.
    func saveGroup(_ kind: ImageGroupKind, name: String) {
        var o = options(for: kind)
        o.id = UUID().uuidString; o.name = name
        tool.updateImages { s in s.savedGroups.removeAll { $0.name == name }; s.savedGroups.append(o) }
    }
    func useSaved(_ saved: GroupOptions, for kind: ImageGroupKind) {
        var o = saved; o.name = ""
        setOptions(o, for: kind)
    }

    /// Counts for the status bar.
    var counts: (running: Int, waiting: Int, finished: Int) {
        (items.filter { $0.state == .working }.count, items.filter { $0.state == .waiting }.count, items.filter(\.state.finished).count)
    }

    var animatedCount: Int {
        items.filter { u in
            guard u.url.pathExtension.lowercased() == "gif", let s = CGImageSourceCreateWithURL(u.url as CFURL, nil) else { return false }
            return CGImageSourceGetCount(s) > 1
        }.count
    }


    // MARK: Running

    /// Starts the job. Returns false when it couldn't start (and says why in `status`).
    @discardableResult
    func start(preset chosen: ImagePreset? = nil, folder: URL? = nil, retrying: Bool = false) -> Bool {
        guard !running else { return false }
        let p = chosen ?? preset
        if chosen == nil {
            tool.updateImages { s in s.lastPreset = self.presetID; if self.presetID == "custom" { s.custom = self.custom } }
        }
        let problems = ImagePreset.problems(p, among: [])
        if p.resize && (p.width <= 0 && p.height <= 0) || !problems.filter({ !$0.contains(L("name")) }).isEmpty {
            status = problems.first ?? L("Give a width, a height, or both.")
            return false
        }
        var dest = folder ?? folderOverride
        if dest == nil {
            switch settings.destination {
            case .nextToOriginal: break
            case .folder:
                guard !settings.destinationFolder.isEmpty else { status = L("Choose the destination folder in Settings, or another destination."); return false }
                dest = URL(fileURLWithPath: (settings.destinationFolder as NSString).expandingTildeInPath)
            case .ask:
                guard let f = System.chooseFolder(title: L("Where should the results go?")) else { status = L("No folder chosen; nothing was converted."); return false }
                dest = f
            }
        }
        if let d = dest ?? items.first?.url.deletingLastPathComponent(),
           let free = try? d.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage, free < 500_000_000 {
            status = Lf(L("Only %@ left on the destination disk."), Formatting.bytes(Double(free)))
        }
        for i in items.indices where !retrying || !items[i].state.finished { items[i].state = .waiting; items[i].message = ""; items[i].outputs = []; items[i].startedAt = nil }
        // Groups sorted by name when their options ask for it (the list shows the order they run in).
        for k in groupKinds where options(for: k).sortByName {
            let idx = items.indices.filter { items[$0].kind == k }
            let sorted = idx.map { items[$0] }.sorted { $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending }
            for (n, i) in idx.enumerated() { items[i] = sorted[n] }
        }
        let todo = items.indices.filter { items[$0].state == .waiting }
        guard !todo.isEmpty else { status = L("Add some pictures first."); return false }
        running = true
        stopRequested = false
        started = Date()
        remaining = nil
        page = .progress
        System.dockProgress(0)
        var ops = ImageFileOps(trash: { u in try System.onMain { try System.trash(u) } },
                               remove: { u in try System.onMain { System.selfTest && !System.isScratch(u) ? System.record("delete \(u.lastPathComponent)") : try FileManager.default.removeItem(at: u) } })
        if System.selfTest { ops = ImageFileOps(trash: { try System.trash($0) }, remove: { u in if System.isScratch(u) { try FileManager.default.removeItem(at: u) } else { System.record("delete \(u.lastPathComponent)") } }) }
        let job = ImageJob(preset: p, settings: settings, folder: dest, ops: ops)
        // Each group converts with its own options when it has some (a preset, a folder).
        var jobs: [ImageGroupKind: ImageJob] = [:]
        if chosen == nil {
            for k in groupKinds {
                let o = options(for: k)
                guard !o.isDefault else { continue }
                let folder = o.folder.isEmpty ? dest : URL(fileURLWithPath: (o.folder as NSString).expandingTildeInPath)
                jobs[k] = ImageJob(preset: preset(for: k), settings: settings, folder: folder, ops: ops)
            }
        }
        let jobFor: (Int) -> ImageJob = { i in jobs[self.items[i].kind] ?? job }

        // Several files into one: a PDF or a GIF.
        if (p.format == .pdf && settings.stitchPDF) || (p.format == .gif && settings.gifFromImages && todo.count > 1) {
            let urls = todo.map { items[$0].url }
            for i in todo { items[i].state = .working }
            let finish: (ImageResult) -> Void = { r in
                for i in todo { self.items[i].state = r.status == .done ? .done : .failed; self.items[i].message = r.message; self.items[i].outputs = r.outputs }
                self.finished()
            }
            let name = settings.pdfName
            let work = { p.format == .pdf ? ImageProcessor.stitchPDF(urls, job: job, name: name) : ImageProcessor.animatedGIF(urls, job: job, name: name) }
            if System.selfTest { finish(work()) } else { DispatchQueue.global(qos: .userInitiated).async { let r = work(); DispatchQueue.main.async { finish(r) } } }
            return true
        }

        if System.selfTest {
            let work = { for i in todo { self.run(i, job: jobFor(i)) }; self.finished() }
            if paused { heldSync = work } else { work() }
            return true
        }
        let q = OperationQueue()
        q.maxConcurrentOperationCount = settings.jobs(cores: ProcessInfo.processInfo.activeProcessorCount)
        q.qualityOfService = settings.lowPower ? .utility : .userInitiated
        q.isSuspended = paused
        queue = q
        for i in todo {
            q.addOperation { [weak self] in
                guard let self else { return }
                var cancelled = false
                var url = URL(fileURLWithPath: "/"), base: URL?, itemJob = job
                DispatchQueue.main.sync {
                    cancelled = self.stopRequested || i >= self.items.count || self.items[i].state == .cancelled
                    if !cancelled { self.items[i].state = .working; self.items[i].startedAt = Date(); url = self.items[i].url; base = self.items[i].base; itemJob = jobFor(i) }
                }
                if cancelled { return }
                let r = ImageProcessor.process(url, base: base, job: itemJob) { self.stopRequested }
                DispatchQueue.main.async { self.store(i, r) }
            }
        }
        q.addBarrierBlock { [weak self] in DispatchQueue.main.async { self?.finished() } }
        return true
    }

    private func run(_ i: Int, job: ImageJob) {
        guard items[i].state == .waiting else { return }
        items[i].state = .working
        items[i].startedAt = Date()
        store(i, ImageProcessor.process(items[i].url, base: items[i].base, job: job))
    }

    private func store(_ i: Int, _ r: ImageResult) {
        guard i < items.count else { return }
        switch r.status {
        case .done: items[i].state = .done
        case .copied: items[i].state = .copied
        case .skipped: items[i].state = .skipped
        case .failed: items[i].state = .failed
        case .cancelled: items[i].state = .cancelled
        }
        items[i].message = r.message
        items[i].outputs = r.outputs
        if let t = items[i].startedAt, r.status == .done { estimate.learn(seconds: Date().timeIntervalSince(t), megapixels: items[i].megapixels) }
        // Time left: elapsed × remaining ÷ done, after each finished picture (hidden under a second).
        let done = items.filter(\.state.finished).count, total = items.count
        if done > 0 && done < total {
            let est = Date().timeIntervalSince(started) * Double(total - done) / Double(done)
            remaining = est >= 1 ? est : nil
        }
        System.dockProgress(Double(done) / Double(max(1, total)))
    }

    /// Pause all: waiting files hold, the ones converting finish. Resume carries on.
    func pause() {
        paused = true
        queue?.isSuspended = true
        status = L("Paused: files already converting finish; the rest wait.")
    }

    func resume() {
        paused = false
        queue?.isSuspended = false
        status = ""
        if let w = heldSync { heldSync = nil; w() }
    }

    func stop() {
        stopRequested = true
        if paused { paused = false; queue?.isSuspended = false }
        if let _ = heldSync { heldSync = nil; for i in items.indices where items[i].state == .waiting { items[i].state = .cancelled }; finished(); return }
        queue?.cancelAllOperations()
        for i in items.indices where items[i].state == .waiting { items[i].state = .cancelled }
    }

    func cancel(_ id: UUID) {
        guard let i = items.firstIndex(where: { $0.id == id }), items[i].state == .waiting else { return }
        items[i].state = .cancelled
    }

    func retry(_ id: UUID? = nil) {
        for i in items.indices where (id == nil || items[i].id == id) && [.failed, .skipped, .cancelled].contains(items[i].state) { items[i].state = .waiting; items[i].message = "" }
        start(retrying: true)
    }

    var failed: [ImageItem] { items.filter { [.failed, .skipped, .cancelled].contains($0.state) } }
    var outputs: [URL] { items.flatMap { [.done, .copied].contains($0.state) ? $0.outputs : [] } }

    private func finished() {
        running = false
        queue = nil
        remaining = nil
        System.dockProgress(nil)
        let s = settings
        let ok = items.filter { [.done, .copied].contains($0.state) }.count
        let bad = failed.count
        tool.model.recordActivity(.imagesConverted, Double(ok))
        if s.copyResults && !outputs.isEmpty { System.copyFiles(outputs) }
        if s.playSound { System.play("Glass") }
        if s.bounceDock { System.bounceDock() }
        let copied = items.filter { $0.state == .copied }.count
        status = bad == 0 ? Lf(L("%d pictures done."), ok) + (copied > 0 ? " " + Lf(L("%d were already small enough and were copied unchanged."), copied) : "")
            : Lf(L("%d done, %d couldn't be converted."), ok, bad)
        if bad == 0 {
            if headless || closeWindow != nil {
                System.notify(L("Pictures converted"), body: status)
            }
            if s.removeFinished { items.removeAll { $0.state.finished } }
            // With Quit when done, the window stays to show the countdown (and its Don't Quit button).
            if !s.quitWhenDone { closeWindow?() }
            page = .input
            if s.sleepWhenDone { System.sleepMac() }
            if s.quitWhenDone { startQuitCountdown() }
        } else {
            page = .results
            if headless { tool.showImages(self) }
        }
    }

    // MARK: Preview

    struct Preview { var before: NSImage?; var after: NSImage?; var text: String }
    @Published var preview: Preview?
    @Published var previewing = false

    /// Runs the chosen preset on the first readable queued picture into a temporary folder and shows before and
    /// after (the temporary result is deleted at once; originals are never touched).
    func makePreview() {
        guard let first = items.first(where: { ImageCodecs.readProblem($0.url) == nil }) else {
            preview = Preview(before: nil, after: nil, text: L("Add a picture this Mac can read to see a preview.")); return
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("toolbox-preview-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var s = settings
        s.afterSuccess = .keep; s.replaceOriginals = false; s.stitchPDF = false; s.gifFromImages = false; s.keepSubfolders = false
        s.destination = .folder
        var p = preset
        p.outputTemplate = ""; p.afterSuccess = nil
        let job = ImageJob(preset: p, settings: s, folder: dir, ops: ImageFileOps(trash: { _ in }, remove: { _ in }))
        let url = first.url
        func describe(_ u: URL) -> String {
            let size = (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { Formatting.bytes(Double($0)) } ?? "?"
            if let src = CGImageSourceCreateWithURL(u as CFURL, nil), let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
               let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int { return "\(w) × \(h), \(size)" }
            return size
        }
        let work: () -> Preview = {
            let r = ImageProcessor.process(url, job: job)
            defer { try? FileManager.default.removeItem(at: dir) }
            guard [.done, .copied].contains(r.status), let out = r.outputs.first else {
                return Preview(before: NSImage(contentsOf: url), after: nil, text: r.message.isEmpty ? L("The preview couldn't be made.") : r.message)
            }
            let after = NSImage(contentsOf: out)
            let text = Lf(L("%@: %@ → %@"), url.lastPathComponent, describe(url), describe(out)) + (r.message.isEmpty ? "" : " " + r.message)
            return Preview(before: NSImage(contentsOf: url), after: after, text: text)
        }
        previewing = true
        if System.selfTest { preview = work(); previewing = false; return }
        DispatchQueue.global(qos: .userInitiated).async {
            let p = work()
            DispatchQueue.main.async { self.preview = p; self.previewing = false }
        }
    }

    // MARK: Quitting when done

    func startQuitCountdown() {
        let n = Int(settings.quitDelay.rounded())
        if n <= 0 { return System.quitApp() }
        quitCountdown = n
        if headless { System.notify(AppInfo.name, body: Lf(L("Pictures converted. Quits in %d seconds; open Settings to stay."), n)) }
        if System.selfTest { return }
        countdownTimer?.invalidate()
        countdownTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] t in
            guard let self, let c = self.quitCountdown else { t.invalidate(); return }
            if c <= 1 { t.invalidate(); self.quitCountdown = 0; System.quitApp() } else { self.quitCountdown = c - 1 }
        }
    }

    func cancelQuit() { countdownTimer?.invalidate(); quitCountdown = nil }

    // MARK: Scheduled start

    func schedule(at date: Date) {
        scheduled = date
        scheduleTimer?.invalidate()
        if System.selfTest { return }
        let t = Timer(fire: date, interval: 0, repeats: false) { [weak self] _ in self?.scheduled = nil; self?.start() }
        RunLoop.main.add(t, forMode: .common)
        scheduleTimer = t
    }

    func unschedule() { scheduleTimer?.invalidate(); scheduled = nil }
    /// Self-test: the scheduled time has come.
    func fireScheduleForTest() { guard System.selfTest, scheduled != nil else { return }; scheduled = nil; start() }
    func fireScheduleNow() { scheduled = nil; scheduleTimer?.invalidate(); start() }
}

// MARK: - The window

struct ImageView: View {
    @ObservedObject var runner: ImageRunner
    @ObservedObject var tool: FileToolsTool
    var close: () -> Void
    @State private var showOptions = false
    @State private var scheduleDate = Date().addingTimeInterval(3600)
    @State private var scheduling = false

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let n = runner.quitCountdown {
                        HStack {
                            Label(n > 0 ? Lf(L("Quits in %d seconds"), n) : L("Quitting"), systemImage: "power").font(.callout.bold())
                            Spacer()
                            Button(L("Don't Quit")) { runner.cancelQuit() }
                        }
                        .padding(10).background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.15)))
                    }
                    switch runner.page {
                    case .input: input
                    case .progress: progress
                    case .results: results
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            buttons.padding(12)
        }
        .onDrop(of: [.fileURL], isTargeted: nil) { p in FileDrops.load(p) { runner.add($0) }; return true }
        .background(Button("") { if runner.page == .progress { runner.stop() } else { close() } }.keyboardShortcut(.cancelAction).opacity(0).frame(width: 0, height: 0))
        .background(Button("") { runner.paste() }.keyboardShortcut("v").opacity(0).frame(width: 0, height: 0).disabled(runner.running))
        .background(Button("") { addFiles() }.keyboardShortcut("o").opacity(0).frame(width: 0, height: 0).disabled(runner.running))
    }

    // MARK: Input page

    var input: some View {
        VStack(alignment: .leading, spacing: 12) {
            if runner.items.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "photo.on.rectangle.angled").font(.system(size: 34)).foregroundStyle(.secondary)
                    Text(L("Drop pictures or folders here")).foregroundStyle(.secondary)
                    HStack {
                        Button(L("Open…")) { addFiles() }
                        Button(L("Paste")) { runner.paste() }.help(L("Add the files copied in Finder (⌘V)"))
                    }
                }
                .frame(maxWidth: .infinity).padding(24)
                .background(RoundedRectangle(cornerRadius: 10).strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [6])).foregroundStyle(.secondary))
            } else {
                HStack {
                    Text(Lf(L("%d pictures"), runner.items.count)).font(.headline)
                    Spacer()
                    Button { addFiles() } label: { Label(L("Add…"), systemImage: "plus") }
                    Button(L("Clear")) { runner.items = []; runner.skipped = [] }
                }
                groupedList
                if runner.animatedCount > 0 {
                    Label(Lf(L("%d animated GIFs: every frame is resized."), runner.animatedCount), systemImage: "info.circle").font(.caption)
                }
            }
            skippedList
            sizePicker
            if runner.presetID == "custom" { customSize }
            DisclosureGroup(L("Options"), isExpanded: $showOptions) { ImageOptionsForm(tool: tool).padding(.top, 6) }
            if !runner.status.isEmpty { Text(runner.status).font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            if let d = runner.scheduled {
                HStack {
                    Label(Lf(L("Will start at %@"), d.formatted(date: .abbreviated, time: .shortened)), systemImage: "clock")
                    Button(L("Start Now")) { runner.fireScheduleNow() }
                    Button(L("Change…")) { scheduleDate = d; scheduling = true }
                    Button(L("Cancel")) { runner.unschedule() }
                }.font(.callout)
            }
        }
    }

    var sizePicker: some View {
        VStack(alignment: .leading, spacing: 4) {
            Picker(L("Size"), selection: $runner.presetID) {
                ForEach(groups, id: \.0) { g in
                    Section(g.0.isEmpty ? L("Sizes") : g.0) {
                        ForEach(g.1) { p in Text("\(p.name) — \(p.summary)").tag(p.id) }
                    }
                }
                Divider()
                Text(L("Custom")).tag("custom")
            }
            .anchor("filetools.size")
            HStack {
                Text(runner.preset.summary).font(.caption).foregroundStyle(.secondary)
                Spacer()
                if runner.previewing { ProgressView().controlSize(.small) }
                Button(L("Preview")) { runner.makePreview() }.disabled(runner.items.isEmpty || runner.previewing)
                    .help(L("Try the preset on the first picture without changing anything"))
            }
            if let p = runner.preview {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .top, spacing: 10) {
                        if let b = p.before { thumb(b, L("Before")) }
                        if let a = p.after { thumb(a, L("After")) }
                    }
                    HStack(alignment: .top) {
                        Text(p.text).font(.caption).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button(L("Hide")) { runner.preview = nil }.buttonStyle(.link).font(.caption)
                    }
                }
                .padding(8).background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))
            }
        }
    }

    func thumb(_ image: NSImage, _ label: String) -> some View {
        VStack(spacing: 2) {
            Image(nsImage: image).resizable().aspectRatio(contentMode: .fit).frame(maxWidth: 200, maxHeight: 140)
            Text(label).font(.caption2).foregroundStyle(.secondary)
        }
    }

    var groups: [(String, [ImagePreset])] {
        var order: [String] = []
        var map: [String: [ImagePreset]] = [:]
        for p in tool.settings.images.presets where p.enabled {
            let k = p.folder.joined(separator: " ▸ ")
            if map[k] == nil { order.append(k) }
            map[k, default: []].append(p)
        }
        return order.map { ($0, map[$0]!) }
    }

    var customSize: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker(L("Fit"), selection: $runner.custom.fit) { ForEach(FitMode.allCases, id: \.self) { Text($0.title).tag($0) } }
            Text(runner.custom.fit.help).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                NumberBox(title: runner.custom.unit == .percent && runner.custom.fit != .stretch ? L("Percent") : L("Width"), value: $runner.custom.width)
                if !(runner.custom.unit == .percent && runner.custom.fit != .stretch) {
                    Text("×")
                    NumberBox(title: L("Height"), value: $runner.custom.height)
                }
                Picker(L("Unit"), selection: $runner.custom.unit) { ForEach(SizeUnit.allCases, id: \.self) { Text($0.title).tag($0) } }.labelsHidden().fixedSize()
            }
            Text(L("Leave a side blank (0) to keep the proportions.")).font(.caption).foregroundStyle(.secondary)
            Picker(L("Format"), selection: $runner.custom.format) { ForEach(ImageCodecs.outputFormats, id: \.self) { Text($0.title).tag($0) } }
            FormatOptions(tool: tool, format: runner.custom.format, quality: $runner.custom.quality)
        }
    }

    @ViewBuilder var skippedList: some View {
        if !runner.skipped.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                Text(Lf(L("Left out (%d)"), runner.skipped.count)).font(.caption.bold())
                ForEach(Array(runner.skipped.prefix(8).enumerated()), id: \.offset) { _, s in Text("\(s.name): \(s.reason)").font(.caption).foregroundStyle(.secondary) }
            }
        }
    }

    // MARK: Groups and cards

    var groupedList: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(runner.groupKinds, id: \.self) { kind in
                VStack(alignment: .leading, spacing: 4) {
                    GroupHeader(runner: runner, tool: tool, kind: kind, add: { addFiles() })
                    if !runner.collapsed.contains(kind) {
                        let list = runner.items(of: kind)
                        ForEach(list.prefix(200)) { item in card(item) }
                        if list.count > 200 { Text(Lf(L("and %d more"), list.count - 200)).font(.caption).foregroundStyle(.secondary) }
                    }
                }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.06)))
            }
        }
    }

    func card(_ item: ImageItem) -> some View {
        HStack(spacing: 8) {
            Group {
                if let t = runner.thumbnails[item.id] { Image(nsImage: t).resizable().aspectRatio(contentMode: .fit) }
                else { Image(systemName: item.kind.symbol).foregroundStyle(.secondary) }
            }
            .frame(width: 34, height: 34)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                Text(item.details).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if item.state == .working, let t = item.startedAt {
                    TimelineView(.periodic(from: t, by: 0.5)) { ctx in
                        let el = ctx.date.timeIntervalSince(t)
                        HStack(spacing: 6) {
                            ProgressView(value: runner.estimate.fraction(elapsed: el, megapixels: item.megapixels)).controlSize(.small)
                            Text(Lf(L("about %@ left"), Self.duration(max(1, runner.estimate.remaining(elapsed: el, megapixels: item.megapixels)))))
                                .font(.caption2).foregroundStyle(.secondary).fixedSize()
                        }
                    }
                } else if !item.message.isEmpty && item.state.finished {
                    Text(item.message).font(.caption2).foregroundStyle(item.state == .failed ? .red : .secondary).lineLimit(2)
                }
            }
            Spacer(minLength: 4)
            Image(systemName: icon(item.state)).foregroundStyle(color(item.state)).accessibilityLabel(item.state.title)
                .help(item.state.title)
            if item.state == .waiting && runner.running {
                Button { runner.cancel(item.id) } label: { Image(systemName: "xmark.circle") }.buttonStyle(.borderless)
                    .help(L("Cancel this file")).accessibilityLabel(Lf(L("Cancel %@"), item.url.lastPathComponent))
            } else if !runner.running && runner.page == .input {
                Button { runner.items.removeAll { $0.id == item.id } } label: { Image(systemName: "minus.circle") }.buttonStyle(.borderless)
                    .help(L("Remove from the list")).accessibilityLabel(Lf(L("Remove %@"), item.url.lastPathComponent))
            }
        }
        .font(.callout)
        .contextMenu { cardMenu(item) }
    }

    @ViewBuilder func cardMenu(_ item: ImageItem) -> some View {
        followUps(item)
        Divider()
        Button(L("Crop…")) { tool.openCrop(item.url) }.disabled(item.kind == .documents)
        Button(L("Edit Metadata…")) { tool.openMetadata(item.url) }.disabled(item.kind == .documents)
        Button(L("Adjust Colours…")) { tool.openAdjust(preview: item.url) }.disabled(item.kind == .documents)
        Menu(L("Move to Group")) {
            ForEach(ImageGroupKind.allCases.filter { $0 != item.kind }, id: \.self) { k in Button(k.title) { runner.move(item.id, to: k) } }
        }.disabled(runner.running)
        Button(L("Details…")) { tool.showImageDetails(item.url) }
    }

    func fileList(maxRows: Int) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(runner.items.prefix(200)) { item in
                HStack(spacing: 6) {
                    Image(systemName: icon(item.state)).foregroundStyle(color(item.state)).frame(width: 14)
                    Text(item.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text(item.state.title).font(.caption).foregroundStyle(.secondary)
                    if item.state == .waiting && runner.running {
                        Button { runner.cancel(item.id) } label: { Image(systemName: "xmark.circle") }.buttonStyle(.borderless)
                            .help(L("Cancel this file")).accessibilityLabel(Lf(L("Cancel %@"), item.url.lastPathComponent))
                    } else if !runner.running && runner.page == .input {
                        Button { runner.items.removeAll { $0.id == item.id } } label: { Image(systemName: "minus.circle") }.buttonStyle(.borderless)
                            .accessibilityLabel(Lf(L("Remove %@"), item.url.lastPathComponent))
                    }
                }
                .font(.callout)
                .contextMenu { followUps(item) }
                .help(item.message)
            }
            if runner.items.count > 200 { Text(Lf(L("and %d more"), runner.items.count - 200)).font(.caption).foregroundStyle(.secondary) }
        }
    }

    @ViewBuilder func followUps(_ item: ImageItem) -> some View {
        if let out = item.outputs.first {
            Button(L("Open")) { System.open(out) }
            Button(L("Open With…")) { System.openWith(out) }
            Button(L("Show in Finder")) { System.revealAll(item.outputs) }
        }
        Menu(L("Convert Again With")) {
            ForEach(tool.settings.images.presets.filter(\.enabled)) { p in
                Button(p.path) { tool.convert([item.url], presetID: p.id) }
            }
        }
    }

    func icon(_ s: ImageItem.State) -> String {
        switch s { case .waiting: return "circle"; case .working: return "arrow.triangle.2.circlepath"; case .done: return "checkmark.circle.fill"
        case .copied: return "doc.on.doc"; case .skipped: return "minus.circle"; case .failed: return "xmark.octagon.fill"; case .cancelled: return "slash.circle" }
    }
    func color(_ s: ImageItem.State) -> Color {
        switch s { case .done, .copied: return .green; case .failed: return .red; case .skipped, .cancelled: return .orange; default: return .secondary }
    }

    // MARK: Progress and results

    var progress: some View {
        let done = runner.items.filter(\.state.finished).count
        return VStack(alignment: .leading, spacing: 10) {
            Text(runner.paused ? L("Paused") : L("Resizing your pictures…")).font(.headline)
            ProgressView(value: Double(done), total: Double(max(1, runner.items.count)))
                .accessibilityValue(Lf(L("%d of %d"), done, runner.items.count))
            HStack {
                Text(Lf(L("%d of %d"), done, runner.items.count)).font(.callout.monospacedDigit())
                Spacer()
                if let r = runner.remaining { Text(Lf(L("About %@ remaining"), Self.duration(r))).font(.callout) }
            }
            groupedList
        }
    }

    static func duration(_ t: TimeInterval) -> String {
        let f = DateComponentsFormatter()
        f.allowedUnits = t >= 3600 ? [.hour, .minute] : t >= 60 ? [.minute, .second] : [.second]
        f.unitsStyle = .full
        return f.string(from: t) ?? ""
    }

    var results: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(runner.status).font(.headline).fixedSize(horizontal: false, vertical: true)
            if !runner.failed.isEmpty {
                Text(L("Can't resize the following pictures:")).font(.subheadline.bold())
                ForEach(runner.failed) { f in
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(f.url.lastPathComponent).font(.callout)
                            Text(f.message.isEmpty ? f.state.title : f.message).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                        if f.state != .skipped { Button(L("Retry")) { runner.retry(f.id) } }
                    }
                }
            }
            let outs = runner.outputs
            if !outs.isEmpty {
                HStack {
                    Button(L("Show Results in Finder")) { System.revealAll(outs) }
                    Button(L("Copy Results")) { System.copyFiles(outs) }
                }
            }
            if let c = runner.quitCountdown {
                HStack { Text(c > 0 ? Lf(L("Quits in %d seconds"), c) : L("Quitting")); Button(L("Don't Quit")) { runner.cancelQuit() } }
            }
        }
    }

    // MARK: Buttons

    var buttons: some View {
        HStack {
            Button { tool.controller?.openSettings("filetools") } label: { Image(systemName: "gearshape") }
                .help(L("Settings for resizing and converting")).accessibilityLabel(L("Settings"))
            if runner.page == .input {
                Menu(L("Later")) {
                    Button(L("Schedule…")) { scheduling = true }
                }.fixedSize().disabled(runner.items.isEmpty)
                .popover(isPresented: $scheduling) {
                    VStack(alignment: .leading) {
                        DatePicker(L("Start at"), selection: $scheduleDate, in: Date()..., displayedComponents: [.date, .hourAndMinute])
                        HStack { Spacer(); Button(L("Schedule")) { runner.schedule(at: scheduleDate); scheduling = false } }
                    }.padding(14).frame(width: 320)
                }
            }
            Spacer()
            switch runner.page {
            case .input:
                Button(L("Cancel")) { close() }
                Button(L("Resize")) { runner.start() }.keyboardShortcut(.defaultAction).disabled(runner.items.isEmpty)
            case .progress:
                let c = runner.counts
                Text(Lf(L("%d converting · %d waiting · %d finished"), c.running, c.waiting, c.finished)).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).minimumScaleFactor(0.8)
                if runner.paused { Button(L("Resume")) { runner.resume() } } else { Button(L("Pause All")) { runner.pause() } }
                Button(L("Cancel All")) { runner.stop() }
            case .results:
                if runner.failed.contains(where: { $0.state != .skipped }) { Button(L("Retry All")) { runner.retry() } }
                Button(L("Back")) { runner.page = .input }
                Button(L("Close")) { close() }.keyboardShortcut(.defaultAction)
            }
        }
    }

    func addFiles() { runner.add(System.chooseFiles(title: L("Choose pictures or folders"), types: ImageRunner.pictureTypes + [.folder])) }
}

/// A number field that commits on Return without pressing the window's default button.
struct NumberBox: View {
    let title: String
    @Binding var value: Double
    var body: some View {
        TextField(title, value: $value, format: .number.precision(.fractionLength(0...2)))
            .textFieldStyle(.roundedBorder).frame(width: 80).accessibilityLabel(title)
    }
}

/// Options shared by the window and the settings page (encoding, metadata, names, destination, transforms).
struct ImageOptionsForm: View {
    @ObservedObject var tool: FileToolsTool
    func bind<T>(_ kp: WritableKeyPath<ImageSettings, T>) -> Binding<T> {
        Binding(get: { tool.settings.images[keyPath: kp] }, set: { v in tool.updateImages { $0[keyPath: kp] = v } })
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(L("Shrink only (never make pictures bigger)"), isOn: bind(\.shrinkOnly))
            if tool.settings.images.shrinkOnly {
                Picker(L("Pictures already smaller"), selection: bind(\.shrinkSkip)) { ForEach(ShrinkSkip.allCases, id: \.self) { Text($0.title).tag($0) } }.padding(.leading, 18)
            }
            Toggle(L("Ignore orientation (portrait pictures get the same size turned)"), isOn: bind(\.ignoreOrientation))
            Toggle(L("Replace the originals (they go to the Trash)"), isOn: bind(\.replaceOriginals))
            Picker(L("Metadata"), selection: bind(\.metadata)) { ForEach(MetadataPolicy.allCases, id: \.self) { Text($0.title).tag($0) } }
            Toggle(L("Keep the location"), isOn: bind(\.keepLocation)).disabled(tool.settings.images.metadata == .stripAll)
            Toggle(L("Keep the original's dates"), isOn: bind(\.keepDates))
            HStack {
                Text(L("File name")).font(.callout)
                TextField(L("File name"), text: bind(\.namePattern)).textFieldStyle(.roundedBorder).labelsHidden()
                NameTokensButton()
            }
            Picker(L("Save to"), selection: bind(\.destination)) { ForEach(Destination.allCases, id: \.self) { Text($0.title).tag($0) } }
            if tool.settings.images.destination == .folder {
                FolderRow(path: bind(\.destinationFolder), title: L("Destination folder"))
            }
        }
    }
}

struct NameTokensButton: View {
    @State private var shown = false
    var body: some View {
        Button { shown.toggle() } label: { Image(systemName: "questionmark.circle") }.buttonStyle(.borderless)
            .accessibilityLabel(L("File name placeholders"))
            .popover(isPresented: $shown) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(NameFormat.tokens, id: \.token) { t in HStack { Text(t.token).font(.system(.callout, design: .monospaced)); Text(t.meaning).font(.callout) } }
                    Text(L("A / makes subfolders, e.g. %2/%1. Characters names can't hold become _.")).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }.padding(12).frame(width: 300)
            }
    }
}

struct FolderRow: View {
    @Binding var path: String
    let title: String
    var body: some View {
        HStack {
            Image(systemName: "folder")
            Text(path.isEmpty ? L("None chosen") : (path as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle).foregroundStyle(path.isEmpty ? .secondary : .primary)
            Spacer()
            Button(L("Choose…")) { if let u = System.chooseFolder(title: title) { path = u.path } }
        }.font(.callout)
    }
}

/// Options that only matter for the chosen output format (shown under the format).
struct FormatOptions: View {
    @ObservedObject var tool: FileToolsTool
    let format: ImageFormat
    @Binding var quality: Int
    @State private var more = false
    func img<T>(_ kp: WritableKeyPath<ImageSettings, T>) -> Binding<T> {
        Binding(get: { tool.settings.images[keyPath: kp] }, set: { v in tool.updateImages { $0[keyPath: kp] = v } })
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if format.isLossy {
                LabeledSlider(title: L("Quality (0 = the format's setting)"), value: Binding(get: { Double(quality) }, set: { quality = Int($0) }), range: 0...100, step: 1)
            }
            if format == .png { Picker(L("PNG interlacing"), selection: img(\.pngInterlace)) { ForEach(PNGInterlace.allCases, id: \.self) { Text($0.title).tag($0) } } }
            if format == .tiff { Picker(L("TIFF compression"), selection: img(\.tiffCompression)) { ForEach(ImageCodecs.tiffCompressions, id: \.self) { Text($0.title).tag($0) } } }
            if ![.gif, .bmp, .ico, .dataURI, .pdf].contains(format) {
                DisclosureGroup(L("Advanced"), isExpanded: $more) {
                    VStack(alignment: .leading, spacing: 6) {
                        if [.same, .png, .tiff, .heic, .jpeg2000, .avif, .jxl].contains(format) {
                            Picker(L("Bits per channel"), selection: img(\.bitDepth)) { ForEach(BitDepth.allCases, id: \.self) { Text($0.title).tag($0) } }
                        }
                        Picker(L("Colours"), selection: img(\.colorHandling)) { ForEach(ColorHandling.allCases, id: \.self) { Text($0.title).tag($0) } }
                    }.padding(.top, 4)
                }.font(.callout)
            }
        }
    }
}
