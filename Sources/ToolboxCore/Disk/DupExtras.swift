import CoreGraphics
import Foundation
import ImageIO

// Duplicate finder additions: the category sidebar and summary ring, the quick safe clean, how copies differ, the
// preview pane's details and zoom, flawed shots, the duplicate watcher and the one-button overall check.

extension DupResults {
    // MARK: Categories

    /// Categories of one group (a similar-photo group with blurry or noisy shots is also "less preferable").
    public func categories(of g: DupGroup) -> Set<Category> {
        var s: Set<Category> = [category(of: g)]
        if g.members.contains(where: { files[$0].flaw != "" }) { s.insert(.lessPreferable) }
        return s
    }

    /// Rows for a filter, the "duplicates only" switch and a sidebar category (nil = all).
    public func rows(filter: String, regex: Bool, dupesOnly: Bool, category: Category?) -> (rows: [Row], matches: Set<Int>) {
        let all = rows(filter: filter, regex: regex, dupesOnly: dupesOnly)
        guard let category else { return all }
        let keep = Set(groups.indices.filter { categories(of: groups[$0]).contains(category) })
        let rows = all.rows.filter { keep.contains($0.group) }
        if category == .lessPreferable {
            // Only the flawed shots and each group's kept copy for context.
            let shown = rows.filter { $0.isKept || files[$0.file].flaw != "" }
            return (shown, all.matches.intersection(Set(shown.map(\.file))))
        }
        return (rows, all.matches.intersection(Set(rows.map(\.file))))
    }

    /// Segments of the summary ring: share of the duplicate space per category (flawed shots are counted inside
    /// "Similar", so the ring adds up to the total).
    public func ring() -> [(Category, bytes: Int64, fraction: Double)] {
        let parts = summary().filter { $0.0 != .lessPreferable && $0.bytes > 0 }
        let total = parts.reduce(Int64(0)) { $0 + $1.bytes }
        guard total > 0 else { return [] }
        return parts.map { ($0.0, $0.bytes, Double($0.bytes) / Double(total)) }
    }

    /// Marks every certainly safe duplicate (see `safeOnes`) and returns how many and how much.
    @discardableResult
    public mutating func markSafeOnes() -> (count: Int, bytes: Int64) {
        let ids = safeOnes()
        marked.formUnion(ids)
        return (ids.count, ids.reduce(Int64(0)) { $0 + files[$1].allocated })
    }

    /// Marks the blurry and noisy shots (never a kept copy or a Reference file, never the last unmarked copy).
    @discardableResult
    public mutating func markFlawed() -> Int {
        var n = 0
        for g in groups {
            for m in g.dupes where files[m].flaw != "" && !files[m].isReference {
                let others = g.members.filter { $0 != m && !marked.contains($0) }
                if others.isEmpty { continue }
                if marked.insert(m).inserted { n += 1 }
            }
        }
        return n
    }

    // MARK: How copies differ, and the preview pane's details

    public struct Detail: Equatable, Sendable {
        public var label: String
        public var value: String
        public var kept: String
        public var differs: Bool
    }

    /// Detail rows for a file next to its group's kept copy; differing values are flagged (text ignoring case).
    /// `extra` and `keptExtra` are values read on demand (camera, ISO, place, version…).
    public func details(_ f: Int, extra: [String: String] = [:], keptExtra: [String: String] = [:], style: SizeStyle = .decimal) -> [Detail] {
        let x = files[f]
        let k = group(of: f).map { files[groups[$0].keep] } ?? x
        let isKept = k.path == x.path
        var out: [Detail] = []
        func add(_ label: String, _ a: String, _ b: String) {
            guard !a.isEmpty || !b.isEmpty else { return }
            out.append(Detail(label: label, value: a, kept: isKept ? "" : b, differs: !isKept && a.lowercased() != b.lowercased()))
        }
        func date(_ d: Date?) -> String { d.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "" }
        add(L("Name"), x.name, k.name)
        add(L("Folder"), x.folder, k.folder)
        add(L("Size"), SizeText.format(x.size, style: style), SizeText.format(k.size, style: style))
        add(L("Space on disk"), SizeText.format(x.allocated, style: style), SizeText.format(k.allocated, style: style))
        add(L("Modified"), date(x.modified), date(k.modified))
        add(L("Kind"), x.ext.uppercased(), k.ext.uppercased())
        if x.width > 0 || k.width > 0 { add(L("Dimensions"), x.width > 0 ? "\(x.width) × \(x.height)" : "", k.width > 0 ? "\(k.width) × \(k.height)" : "") }
        if x.taken != nil || k.taken != nil { add(L("Taken"), date(x.taken), date(k.taken)) }
        if x.duration > 0 || k.duration > 0 { add(L("Time"), value(.duration, file: f), group(of: f).map { value(.duration, file: groups[$0].keep) } ?? "") }
        if x.bitrate > 0 || k.bitrate > 0 { add(L("Bitrate"), value(.bitrate, file: f), group(of: f).map { value(.bitrate, file: groups[$0].keep) } ?? "") }
        for (tag, label) in [("title", L("Title")), ("artist", L("Artist")), ("album", L("Album"))] { add(label, x.tags[tag] ?? "", k.tags[tag] ?? "") }
        for key in DupFileExtras.keys { add(DupFileExtras.title(key), extra[key] ?? "", keptExtra[key] ?? "") }
        if !x.flaw.isEmpty { out.append(Detail(label: L("Flaw"), value: DupFileExtras.flawTitle(x.flaw), kept: "", differs: true)) }
        return out
    }

    /// Short names and symbols for the difference marks on result rows.
    public static func differenceTitle(_ id: String) -> (title: String, symbol: String) {
        switch id {
        case "size": return (L("Different size on disk"), "externaldrive")
        case "extension": return (L("Different extension"), "doc.badge.ellipsis")
        case "modified": return (L("Different date modified"), "clock")
        case "location": return (L("In another folder"), "folder")
        case "dimensions": return (L("Different picture size"), "aspectratio")
        case "bitrate": return (L("Different bitrate"), "waveform")
        case "artist": return (L("Different artist"), "person")
        case "album": return (L("Different album"), "square.stack")
        default: return (id, "questionmark")
        }
    }
}

/// Values read from a file when the preview pane shows it: camera, ISO, place, app version, creation date.
public enum DupFileExtras {
    public static let keys = ["camera", "iso", "location", "version", "created"]
    public static func title(_ key: String) -> String {
        switch key {
        case "camera": return L("Camera")
        case "iso": return L("ISO")
        case "location": return L("Location")
        case "version": return L("Version")
        case "created": return L("Created")
        default: return key
        }
    }
    public static func flawTitle(_ f: String) -> String { f == "blurry" ? L("Looks blurry") : f == "noisy" ? L("Looks noisy") : f }

    public static func read(_ path: String) -> [String: String] {
        var out: [String: String] = [:]
        if let a = try? FileManager.default.attributesOfItem(atPath: path), let c = a[.creationDate] as? Date {
            out["created"] = c.formatted(date: .abbreviated, time: .shortened)
        }
        if path.lowercased().hasSuffix(".app"), let b = Bundle(path: path) {
            out["version"] = (b.infoDictionary?["CFBundleShortVersionString"] as? String) ?? ""
        }
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return out }
        if let tiff = p[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            let make = (tiff[kCGImagePropertyTIFFMake] as? String) ?? "", model = (tiff[kCGImagePropertyTIFFModel] as? String) ?? ""
            let cam = model.lowercased().hasPrefix(make.lowercased()) ? model : [make, model].filter { !$0.isEmpty }.joined(separator: " ")
            if !cam.isEmpty { out["camera"] = cam }
        }
        if let exif = p[kCGImagePropertyExifDictionary] as? [CFString: Any], let iso = (exif[kCGImagePropertyExifISOSpeedRatings] as? [Int])?.first { out["iso"] = "\(iso)" }
        if let gps = p[kCGImagePropertyGPSDictionary] as? [CFString: Any], let lat = gps[kCGImagePropertyGPSLatitude] as? Double, let lon = gps[kCGImagePropertyGPSLongitude] as? Double {
            let ns = (gps[kCGImagePropertyGPSLatitudeRef] as? String) ?? "N", ew = (gps[kCGImagePropertyGPSLongitudeRef] as? String) ?? "E"
            out["location"] = String(format: "%.4f° %@, %.4f° %@", lat, ns, lon, ew)
        }
        return out
    }
}

/// Zoom steps of the preview pane's picture viewer: about 25 % apart from 10 % to 1200 %.
public enum PreviewZoom {
    public static let steps: [Double] = {
        var s: [Double] = []
        var v = 0.10
        while v < 12.0 { s.append((v * 100).rounded() / 100); v *= 1.25 }
        s.append(12.0)
        return s
    }()
    public static func zoomIn(_ z: Double) -> Double { steps.first { $0 > z + 0.001 } ?? steps.last! }
    public static func zoomOut(_ z: Double) -> Double { steps.last { $0 < z - 0.001 } ?? steps.first! }
    /// The scale that fits a picture into a box (never above 100 %).
    public static func fit(_ picture: CGSize, in box: CGSize) -> Double {
        guard picture.width > 0, picture.height > 0 else { return 1 }
        return min(1, min(Double(box.width / picture.width), Double(box.height / picture.height)))
    }
    /// Zooming both pictures together only makes sense when they are the same size.
    public static func canZoomTogether(_ a: CGSize, _ b: CGSize) -> Bool { a == b }
}

extension Fingerprint {
    /// Noise estimate of a greyscale picture: average response of a filter that cancels smooth areas and edges
    /// alike (the classic quick noise estimate; higher = noisier).
    public static func noise(_ g: [UInt8], width w: Int, height h: Int) -> Double {
        guard w > 2, h > 2 else { return 0 }
        var sum = 0.0
        for y in 1..<(h - 1) {
            for x in 1..<(w - 1) {
                func p(_ dx: Int, _ dy: Int) -> Double { Double(g[(y + dy) * w + x + dx]) }
                let v = p(-1, -1) - 2 * p(0, -1) + p(1, -1) - 2 * p(-1, 0) + 4 * p(0, 0) - 2 * p(1, 0) + p(-1, 1) - 2 * p(0, 1) + p(1, 1)
                sum += abs(v)
            }
        }
        return sum * (Double.pi / 2).squareRoot() / (6 * Double(w - 2) * Double(h - 2))
    }

    /// Above this estimate a shot counts as noisy.
    public static let noisyAbove = 9.0
    /// Below this sharpness a shot counts as blurry.
    public static let blurryBelow = 60.0

    /// "blurry", "noisy" or "" for a greyscale picture.
    public static func flaw(_ g: [UInt8], width: Int, height: Int) -> String {
        if sharpness(g, width: width, height: height) < blurryBelow { return "blurry" }
        if noise(g, width: width, height: height) > noisyAbove { return "noisy" }
        return ""
    }
}

// MARK: Duplicate watcher

/// What the duplicate watcher remembers: files of the watched folders by size, and the duplicates it found. Only
/// byte-for-byte copies are reported (similar files and folders are skipped to save energy). A damaged file makes
/// it start afresh.
public struct DupWatchIndex: Codable, Equatable, Sendable {
    public struct Finding: Codable, Equatable, Sendable, Identifiable {
        public var id: String { path }
        public var path: String
        public var copyOf: String
        public var size: Int64
        public var found: Date
        public init(path: String, copyOf: String, size: Int64, found: Date) { self.path = path; self.copyOf = copyOf; self.size = size; self.found = found }
    }
    public var bySize: [String: [String]] = [:]
    public var findings: [Finding] = []
    /// Findings of the previous session (shown as "last session").
    public var lastSession: [Finding] = []
    public var hashes: [String: String] = [:]
    public static let minimumSize: Int64 = 1024
    public static let keepFindings = 200
    public init() {}

    public var fileCount: Int { bySize.values.reduce(0) { $0 + $1.count } }

    /// Remembers a file without reporting it (the first look at a folder).
    public mutating func seed(_ path: String, size: Int64) {
        guard size >= DupWatchIndex.minimumSize else { return }
        let k = String(size)
        if !(bySize[k]?.contains(path) ?? false) { bySize[k, default: []].append(path) }
    }

    /// A new or changed file: if a file of the same size has the same contents, it is reported as a duplicate.
    public mutating func consider(_ path: String, size: Int64, now: Date = Date(), exists: (String) -> Bool, hash: (String) -> String?) -> Finding? {
        guard size >= DupWatchIndex.minimumSize else { return nil }
        let k = String(size)
        var others = (bySize[k] ?? []).filter { $0 != path }
        others = others.filter(exists)
        bySize[k] = others + [path]
        hashes[path] = nil
        guard !others.isEmpty, let mine = hash(path) else { return nil }
        hashes[path] = mine
        for o in others {
            let theirs = hashes[o] ?? hash(o)
            hashes[o] = theirs
            if theirs == mine {
                let f = Finding(path: path, copyOf: o, size: size, found: now)
                findings.removeAll { $0.path == path }
                findings.insert(f, at: 0)
                if findings.count > DupWatchIndex.keepFindings { findings.removeLast(findings.count - DupWatchIndex.keepFindings) }
                return f
            }
        }
        return nil
    }

    /// A file went away: forgotten, and findings about it dropped.
    public mutating func forget(_ path: String) {
        for (k, v) in bySize { let n = v.filter { $0 != path }; bySize[k] = n.isEmpty ? nil : n }
        hashes[path] = nil
        findings.removeAll { $0.path == path || $0.copyOf == path }
    }

    /// Starting a new session: this session's findings become "last session".
    public mutating func startSession() {
        if !findings.isEmpty { lastSession = findings }
        findings = []
    }

    public func encoded() -> Data { let e = JSONEncoder(); e.dateEncodingStrategy = .secondsSince1970; return (try? e.encode(self)) ?? Data() }

    /// The saved index, or a fresh one with `damaged` set when the file can't be read.
    public static func decode(_ data: Data?) -> (index: DupWatchIndex, damaged: Bool) {
        guard let data, !data.isEmpty else { return (DupWatchIndex(), false) }
        let d = JSONDecoder(); d.dateDecodingStrategy = .secondsSince1970
        if let i = try? d.decode(DupWatchIndex.self, from: data) { return (i, false) }
        return (DupWatchIndex(), true)
    }

    /// "3 new duplicates found" for a batch.
    public static func notice(_ n: Int) -> String { n == 1 ? L("1 new duplicate found") : Lf(L("%d new duplicates found"), n) }
}

// MARK: One-button overall check

/// The overall check: every chosen module looks once, each shows a tile with what it found; Review opens that
/// module, Run All cleans what is certainly safe (junk and exact duplicates, to the Trash).
public enum OverallCheck {
    public enum Module: String, Codable, CaseIterable, Sendable { case junk, large, duplicates, apps, leftovers
        public var title: String {
            switch self {
            case .junk: return L("Junk to clean")
            case .large: return L("Large and old files")
            case .duplicates: return L("Duplicates")
            case .apps: return L("Apps")
            case .leftovers: return L("Leftovers of removed apps")
            }
        }
        public var symbol: String {
            switch self {
            case .junk: return "sparkles"; case .large: return "externaldrive"; case .duplicates: return "doc.on.doc"; case .apps: return "app.badge"; case .leftovers: return "trash.slash"
            }
        }
        /// Run All cleans only what is certainly safe; the others are for review.
        public var cleanedByRunAll: Bool { self == .junk || self == .duplicates }
    }

    public struct Tile: Equatable, Sendable, Identifiable {
        public enum State: Equatable, Sendable { case waiting, running, done, failed(String), cleaned(Int) }
        public var id: Module { module }
        public var module: Module
        public var state: State = .waiting
        public var items = 0
        public var bytes: Int64 = 0
        public var note = ""
        public init(module: Module) { self.module = module }

        public func summary(style: SizeStyle = .decimal) -> String {
            switch state {
            case .waiting: return L("Waiting")
            case .running: return L("Looking…")
            case .failed(let m): return m
            case .cleaned(let n): return Lf(L("Cleaned %d items"), n)
            case .done:
                if items == 0 { return L("Nothing found") }
                let what = module == .apps ? Lf(L("%d apps"), items) : Lf(L("%d items"), items)
                return bytes > 0 ? "\(what) · \(SizeText.format(bytes, style: style))" : what
            }
        }
    }

    /// Modules from the setting, in a fixed order (unknown names ignored).
    public static func modules(_ ids: [String]) -> [Module] { Module.allCases.filter { ids.contains($0.rawValue) } }

    /// The plain-text log of a check (copied to the clipboard on request).
    public static func log(_ tiles: [Tile], started: Date, style: SizeStyle = .decimal) -> String {
        var s = Lf(L("Overall check, %@"), started.formatted(date: .abbreviated, time: .shortened)) + "\n"
        for t in tiles { s += "- \(t.module.title): \(t.summary(style: style))" + (t.note.isEmpty ? "" : " (\(t.note))") + "\n" }
        return s
    }
}

/// Resetting the app's privacy permissions (Full Disk Access, folders, Automation…) to "never asked".
public enum PrivacyReset {
    public static func arguments(bundleID: String) -> [String] { ["reset", "All", bundleID] }
    /// The same as a line to paste into Terminal (the fallback when it can't be run from the app).
    public static func terminalLine(bundleID: String) -> String { "tccutil reset All \(bundleID)" }
}
