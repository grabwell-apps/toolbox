import CoreGraphics
import CryptoKit
import Darwin
import Foundation
import ImageIO

// MARK: Folders to scan

/// A folder's role, inherited by its sub-folders.
public enum DupRole: String, Codable, CaseIterable, Sendable {
    case normal
    /// Never deletable; its files are always the kept copy.
    case reference
    case excluded
    public var title: String {
        switch self { case .normal: return L("Normal"); case .reference: return L("Reference"); case .excluded: return L("Excluded") }
    }
}

/// The folders chosen for a duplicate scan and the roles set on them or on folders inside them.
public struct DupFolderList: Codable, Equatable, Sendable {
    public var roots: [String] = []
    /// Roles set explicitly (on a root or any folder inside one).
    public var states: [String: DupRole] = [:]
    public init() {}

    /// Adds a folder. A folder inside a listed one is refused; listed folders inside the new one are replaced by it.
    public mutating func add(_ path: String, exists: Bool) -> String? {
        guard exists else { return Lf(L("“%@” doesn't exist."), path) }
        if roots.contains(path) || roots.contains(where: { SpaceTargets.isInside(path, $0) }) { return Lf(L("“%@” is already in the list."), path) }
        let absorbed = roots.filter { SpaceTargets.isInside($0, path) }
        roots.removeAll { absorbed.contains($0) }
        roots.append(path)
        return nil
    }

    public mutating func remove(_ root: String) {
        roots.removeAll { $0 == root }
        states = states.filter { !($0.key == root || SpaceTargets.isInside($0.key, root)) }
    }

    /// Setting a role clears the roles set further down.
    public mutating func setRole(_ role: DupRole, for path: String) {
        states = states.filter { !SpaceTargets.isInside($0.key, path) }
        states[path] = role
    }

    /// "−" on a sub-folder: Excluded ↔ Normal.
    public mutating func toggleExcluded(_ path: String, exclusions: ExclusionList) {
        setRole(role(of: path, exclusions: exclusions) == .excluded ? .normal : .excluded, for: path)
    }

    /// The role that applies: the nearest role set on the folder or above it; otherwise hidden folders and folders
    /// matching a ticked exclusion rule start Excluded, everything else Normal.
    public func role(of path: String, exclusions: ExclusionList) -> DupRole {
        var p = path
        while true {
            if let s = states[p] { return s }
            let name = (p as NSString).lastPathComponent
            let isRoot = roots.contains(p)
            if !isRoot && (name.hasPrefix(".") || exclusions.excludes(name: name, path: p)) { return .excluded }
            if isRoot || p == "/" || p.isEmpty { return .normal }
            p = (p as NSString).deletingLastPathComponent
        }
    }

    /// Loads a saved set: folders that no longer exist are left out and counted (dupeGuru skips them silently).
    public static func load(_ data: Data, exists: (String) -> Bool) throws -> (DupFolderList, skipped: [String]) {
        var l = try JSONDecoder().decode(DupFolderList.self, from: data)
        let gone = l.roots.filter { !exists($0) }
        for g in gone { l.remove(g) }
        return (l, gone)
    }
    public func encoded() -> Data { let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]; return (try? e.encode(self)) ?? Data() }
}

/// Never-scan rules: case-sensitive regular expressions, tested against the name, or the full path when they
/// contain a "/".
public struct ExclusionList: Codable, Equatable, Sendable {
    public struct Rule: Codable, Equatable, Sendable {
        public var pattern: String
        public var enabled: Bool
        public init(_ pattern: String, enabled: Bool = true) { self.pattern = pattern; self.enabled = enabled }
    }
    public var rules: [Rule] = ExclusionList.defaults.map { Rule($0) }
    public init() {}
    public init(rules: [Rule]) { self.rules = rules }

    public static let defaults = [#"^thumbs\.db$"#, #"^desktop\.ini$"#, #"^\.DS_Store$"#, #"^\.Trash-.*"#, #"^\$Recycle\.Bin$"#, #"^\..*"#]

    /// Why a pattern can't be used (nil = fine).
    public static func error(_ p: String) -> String? {
        guard !p.isEmpty else { return L("Type an expression.") }
        guard let r = try? NSRegularExpression(pattern: p) else { return Lf(L("Expression is invalid: %@"), p) }
        let probes = ["", "a", "Zz9", "/x/y z", "file.txt"]
        if probes.allSatisfy({ r.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) != nil }) {
            return L("This expression matches everything, so nothing would be scanned.")
        }
        return nil
    }

    public func error(at i: Int) -> String? { ExclusionList.error(rules[i].pattern) }

    /// New rules go on top, ticked. Duplicates, invalid and match-everything expressions are refused.
    public mutating func add(_ p: String) -> String? {
        if rules.contains(where: { $0.pattern == p }) { return L("Expression already in the list.") }
        if let e = ExclusionList.error(p) { return e }
        rules.insert(Rule(p), at: 0)
        return nil
    }

    public mutating func edit(_ i: Int, to p: String) -> String? {
        guard rules.indices.contains(i) else { return nil }
        if rules.enumerated().contains(where: { $0.offset != i && $0.element.pattern == p }) { return L("Expression already in the list.") }
        rules[i].pattern = p
        if ExclusionList.error(p) != nil { rules[i].enabled = false }
        return ExclusionList.error(p)
    }

    /// A broken rule can't be ticked.
    public mutating func setEnabled(_ i: Int, _ on: Bool) -> String? {
        guard rules.indices.contains(i) else { return nil }
        if on, let e = ExclusionList.error(rules[i].pattern) { return e }
        rules[i].enabled = on
        return nil
    }

    /// Shipped rules come back ticked; the user's own stay, unticked.
    public mutating func restoreDefaults() {
        for i in rules.indices { rules[i].enabled = false }
        for d in ExclusionList.defaults.reversed() {
            if let i = rules.firstIndex(where: { $0.pattern == d }) { rules[i].enabled = true } else { rules.insert(Rule(d), at: 0) }
        }
    }

    public func excludes(name: String, path: String) -> Bool {
        for r in rules where r.enabled {
            guard let re = try? NSRegularExpression(pattern: r.pattern) else { continue }
            let target = r.pattern.contains("/") ? path : name
            if re.firstMatch(in: target, range: NSRange(target.startIndex..., in: target)) != nil { return true }
        }
        return false
    }

    /// The live test box: which rules match the text (and whether a not-yet-added expression does).
    public func test(_ text: String, typed: String = "") -> (rules: [Bool], typed: Bool) {
        func m(_ p: String) -> Bool {
            guard let re = try? NSRegularExpression(pattern: p) else { return false }
            return re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
        }
        return (rules.map { m($0.pattern) }, typed.isEmpty ? false : m(typed))
    }
}

// MARK: Options

public enum DupMode: String, Codable, CaseIterable, Sendable {
    case standard, music, pictures
    public var title: String { switch self { case .standard: return L("Any file"); case .music: return L("Music"); case .pictures: return L("Pictures") } }
    public var scanTypes: [DupScanType] {
        switch self {
        case .standard: return [.contents, .filename, .folders]
        case .music: return [.tags, .filename, .contents]
        case .pictures: return [.similarPictures, .exifTime, .contents]
        }
    }
    /// File types counted in this mode (empty = every file).
    public var extensions: Set<String> {
        switch self {
        case .standard: return []
        case .music: return ["mp3", "wma", "m4a", "m4p", "ogg", "flac", "aif", "aiff", "aifc", "wav", "alac", "opus", "aac"]
        case .pictures: return ["png", "jpg", "jpeg", "gif", "bmp", "tif", "tiff", "webp", "heic", "heif", "dng", "cr2", "cr3", "nef", "arw", "orf", "rw2", "raf", "avif"]
        }
    }
}

public enum DupScanType: String, Codable, CaseIterable, Sendable {
    case contents, filename, folders, tags, similarPictures, exifTime
    public var title: String {
        switch self {
        case .contents: return L("Same contents")
        case .filename: return L("Similar names")
        case .folders: return L("Folders with the same contents")
        case .tags: return L("Same tags")
        case .similarPictures: return L("Similar-looking pictures")
        case .exifTime: return L("Same time taken")
        }
    }
    /// Byte-for-byte identical matches (the only ones "clean up safe ones" removes).
    public var isExact: Bool { self == .contents || self == .folders }
}

public enum MusicTag: String, Codable, CaseIterable, Sendable {
    case track, artist, album, title, genre, year
    public var title: String {
        switch self { case .track: return L("Track"); case .artist: return L("Artist"); case .album: return L("Album"); case .title: return L("Title"); case .genre: return L("Genre"); case .year: return L("Year") }
    }
}

public struct DupOptions: Codable, Equatable, Sendable {
    public var mode: DupMode = .standard
    /// The scan type chosen last in each mode.
    public var scanTypes: [String: DupScanType] = [DupMode.standard.rawValue: .contents, DupMode.music.rawValue: .tags, DupMode.pictures.rawValue: .similarPictures]
    /// 1–100 (name and picture matching).
    public var similarity = 95
    public var ignoreSmallerOn = true
    public var ignoreSmallerKB = 10
    public var ignoreLargerOn = false
    public var ignoreLargerMB = 1000
    public var partialHashOn = false
    public var partialHashAboveMB = 100
    public var mixKinds = true
    public var wordWeighting = true
    public var similarWords = false
    public var ignoreHardlinks = false
    public var removeEmptyFolders = false
    public var regexFilter = false
    public var recreateRelativePath = true
    public var musicTags: [MusicTag] = [.artist, .album, .title]
    public var matchDifferentSizes = true
    public var matchRotations = false
    public var dropVanished = true
    public var ignoreChangedDatesInCache = false
    /// Properties every copy in a group must share as well (search terms on top of the scan type).
    public var alsoSame: [DupKey] = []
    public var minCopies = 2
    /// 0 = no limit.
    public var maxCopies = 0
    /// Only groups with a copy in a Reference folder.
    public var requireReference = false
    public init() {}

    public var scanType: DupScanType {
        get { let t = scanTypes[mode.rawValue] ?? mode.scanTypes[0]; return mode.scanTypes.contains(t) ? t : mode.scanTypes[0] }
        set { scanTypes[mode.rawValue] = newValue }
    }

    public enum Option: String, CaseIterable, Sendable { case similarity, wordWeighting, similarWords, mixKinds, musicTags, pictureSizes, rotations, partialHash }
    /// Options that don't apply to the chosen scan type are greyed.
    public func applies(_ o: Option) -> Bool {
        switch o {
        case .similarity: return scanType == .filename || scanType == .similarPictures
        case .wordWeighting, .similarWords: return scanType == .filename
        case .mixKinds: return mode == .standard && scanType != .folders
        case .musicTags: return scanType == .tags
        case .pictureSizes, .rotations: return scanType == .similarPictures
        case .partialHash: return scanType == .contents || scanType == .folders
        }
    }

    public var minSize: Int64 { ignoreSmallerOn ? Int64(ignoreSmallerKB) * 1024 : 0 }
    public var maxSize: Int64 { ignoreLargerOn ? Int64(ignoreLargerMB) * 1024 * 1024 : .max }
}

// MARK: Files

public struct DupFile: Codable, Equatable, Sendable {
    public var path: String
    public var size: Int64
    public var allocated: Int64
    public var modified: Date
    public var device: Int32
    public var inode: UInt64
    public var links: Int
    public var role: DupRole = .normal
    /// Picture size; music duration, bitrate and tags; time a photo was taken.
    public var width = 0
    public var height = 0
    public var duration: Double = 0
    public var bitrate = 0
    public var sampleRate = 0
    public var tags: [String: String] = [:]
    public var taken: Date?
    /// Picture flaws found while comparing (blurry or noisy shots).
    public var flaw = ""
    public init(path: String, size: Int64, allocated: Int64, modified: Date, device: Int32 = 0, inode: UInt64 = 0, links: Int = 1, role: DupRole = .normal) {
        self.path = path; self.size = size; self.allocated = allocated; self.modified = modified; self.device = device; self.inode = inode
        self.links = links; self.role = role
    }
    public var name: String { (path as NSString).lastPathComponent }
    public var folder: String { (path as NSString).deletingLastPathComponent }
    public var ext: String { (path as NSString).pathExtension.lowercased() }
    public var depth: Int { path.split(separator: "/").count }
    public var isReference: Bool { role == .reference }
}

/// Collects the files of the chosen folders: never through symbolic links, each file once (by disk and file
/// number), unreadable folders listed with the reason, size limits and the mode's file types applied.
public final class DupCollector {
    public var allowRoot: (String) -> Bool = { _ in true }
    public var busyCheck: () -> Bool = { SystemLoad.isBusy() }
    public var pauseWhenBusy = true
    public var onProgress: (Int, String) -> Void = { _, _ in }
    private let lock = NSLock()
    private var _cancel = false
    public var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return _cancel }
    public func cancel() { lock.lock(); _cancel = true; lock.unlock() }
    public init() {}

    public struct Collected: Sendable {
        public var files: [DupFile] = []
        public var folders: [String] = []
        public var unreadable: [SpaceProblem] = []
        public var symlinksSkipped = 0
        public var counted: Set<String> = []
    }

    public func collect(_ list: DupFolderList, exclusions: ExclusionList, options: DupOptions) -> Collected {
        var out = Collected()
        var seen = Set<SpaceScanner.FileKey>()
        let exts = options.mode.extensions
        var lastReport = Date.distantPast
        var extended = false
        var visited = 0
        for root in list.roots where allowRoot(root) {
            var stack = [root]
            while let folder = stack.popLast() {
                if isCancelled { return out }
                visited += 1
                if pauseWhenBusy && visited % 200 == 0 { while busyCheck() && !isCancelled { Thread.sleep(forTimeInterval: 1) } }
                let role = list.role(of: folder, exclusions: exclusions)
                if role == .excluded { continue }
                out.folders.append(folder)
                let err = SpaceReader.read(folder, extended: &extended) { e in
                    let p = folder == "/" ? "/" + e.name : folder + "/" + e.name
                    switch e.kind {
                    case .symlink: out.symlinksSkipped += 1
                    case .folder:
                        if !e.isDataless { stack.append(p) }
                    case .file:
                        if e.isDataless { return }
                        if exclusions.excludes(name: e.name, path: p) { return }
                        if e.logical < max(1, options.minSize) || e.logical > options.maxSize { return }
                        if !exts.isEmpty && !exts.contains((e.name as NSString).pathExtension.lowercased()) { return }
                        guard seen.insert(SpaceScanner.FileKey(device: e.device, id: e.fileID)).inserted || e.fileID == 0 else { return }
                        out.files.append(DupFile(path: p, size: e.logical, allocated: e.allocated, modified: Date(timeIntervalSinceReferenceDate: Double(e.modified)),
                                                 device: e.device, inode: e.fileID, links: Int(e.linkCount), role: role))
                    case .other: break
                    }
                }
                if err != 0 { out.unreadable.append(SpaceProblem(path: folder, reason: SpaceProblem.reason(errno: err))) }
                if Date().timeIntervalSince(lastReport) > 0.5 { lastReport = Date(); onProgress(out.files.count, folder) }
            }
        }
        onProgress(out.files.count, "")
        return out
    }
}

// MARK: Fingerprints

/// Content fingerprints kept between scans (path, size and date must still match).
public struct HashCache: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public var size: Int64
        public var modified: Double
        public var partial: String?
        public var full: String?
        public var picture: [UInt64]?
    }
    public var entries: [String: Entry] = [:]
    public init() {}

    public func entry(_ f: DupFile, ignoreDates: Bool) -> Entry? {
        guard let e = entries[f.path], e.size == f.size, ignoreDates || abs(e.modified - f.modified.timeIntervalSinceReferenceDate) < 1 else { return nil }
        return e
    }
    public mutating func store(_ f: DupFile, _ change: (inout Entry) -> Void) {
        var e = entries[f.path].flatMap { $0.size == f.size && abs($0.modified - f.modified.timeIntervalSinceReferenceDate) < 1 ? $0 : nil }
            ?? Entry(size: f.size, modified: f.modified.timeIntervalSinceReferenceDate)
        change(&e)
        entries[f.path] = e
    }
    /// Drops entries of files that are gone (kept small).
    public mutating func prune(exists: (String) -> Bool) { entries = entries.filter { exists($0.key) } }
}

public enum Fingerprint {
    /// SHA-256 of a file, or of its first and last 64 KB (`partial`), read in 1 MB pieces.
    public static func hash(_ path: String, partial: Bool, limit: Int64? = nil) -> String? {
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? h.close() }
        var hasher = SHA256()
        if partial {
            let first = (try? h.read(upToCount: 65_536)) ?? Data()
            hasher.update(data: first)
            if let end = try? h.seekToEnd(), end > 131_072 {
                try? h.seek(toOffset: end - 65_536)
                hasher.update(data: (try? h.read(upToCount: 65_536)) ?? Data())
            }
        } else {
            var read: Int64 = 0
            while true {
                guard let d = try? h.read(upToCount: 1 << 20), !d.isEmpty else { break }
                hasher.update(data: d)
                read += Int64(d.count)
                if let l = limit, read >= l { break }
            }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// A 64-bit picture fingerprint (brightness differences on a 9×8 grid) of the picture as displayed (its rotation
    /// flag applied), plus the three turned versions when asked. nil = not a picture this Mac reads.
    public static func picture(_ path: String, rotations: Bool) -> [UInt64]? {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                     kCGImageSourceThumbnailMaxPixelSize: 64, kCGImageSourceShouldCacheImmediately: true]
        guard let img = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        var out: [UInt64] = []
        for turn in 0..<(rotations ? 4 : 1) {
            guard let g = grey(img, width: 9, height: 8, quarterTurns: turn) else { return nil }
            var bits: UInt64 = 0
            for y in 0..<8 { for x in 0..<8 where g[y * 9 + x] < g[y * 9 + x + 1] { bits |= 1 << UInt64(y * 8 + x) } }
            out.append(bits)
        }
        return out
    }

    /// Greyscale pixels of a picture drawn into a small grid (turned by quarter turns).
    static func grey(_ img: CGImage, width: Int, height: Int, quarterTurns: Int = 0) -> [UInt8]? {
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        if quarterTurns > 0 {
            ctx.translateBy(x: CGFloat(width) / 2, y: CGFloat(height) / 2)
            ctx.rotate(by: CGFloat(quarterTurns) * .pi / 2)
            let swap = quarterTurns % 2 == 1
            let w = CGFloat(swap ? height : width), h = CGFloat(swap ? width : height)
            ctx.draw(img, in: CGRect(x: -w / 2, y: -h / 2, width: w, height: h))
        } else {
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        guard let data = ctx.data else { return nil }
        return Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: width * height))
    }

    public static func distance(_ a: UInt64, _ b: UInt64) -> Int { (a ^ b).nonzeroBitCount }

    /// Similarity 1–100 → the largest fingerprint difference still counted as similar.
    public static func maxDistance(similarity: Int) -> Int { max(0, min(20, (100 - max(1, min(100, similarity))) * 20 / 50)) }

    /// Picture size, time taken and a sharpness check (blurry shots have little fine detail).
    public static func pictureInfo(_ path: String) -> (width: Int, height: Int, taken: Date?, flaw: String)? {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return nil }
        var w = props[kCGImagePropertyPixelWidth] as? Int ?? 0
        var h = props[kCGImagePropertyPixelHeight] as? Int ?? 0
        if let o = props[kCGImagePropertyOrientation] as? Int, o >= 5 { swap(&w, &h) }
        var taken: Date?
        if let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any], let s = exif[kCGImagePropertyExifDateTimeOriginal] as? String {
            let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy:MM:dd HH:mm:ss"
            taken = f.date(from: s)
        }
        var flaw = ""
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 256]
        if let t = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary), let g = grey(t, width: 128, height: 128) {
            flaw = Fingerprint.flaw(g, width: 128, height: 128)
        }
        return (w, h, taken, flaw)
    }

    /// Variance of a simple edge filter: low = little fine detail (blurry).
    public static func sharpness(_ g: [UInt8], width w: Int, height h: Int) -> Double {
        guard w > 2, h > 2 else { return 0 }
        var sum = 0.0, sq = 0.0, n = 0.0
        for y in 1..<(h - 1) {
            for x in 1..<(w - 1) {
                let c = Double(g[y * w + x]) * 4 - Double(g[y * w + x - 1]) - Double(g[y * w + x + 1]) - Double(g[(y - 1) * w + x]) - Double(g[(y + 1) * w + x])
                sum += c; sq += c * c; n += 1
            }
        }
        let mean = sum / n
        return sq / n - mean * mean
    }
}

// MARK: Matching

/// Name similarity: words in common, longer words weighing more when asked; with "similar words", words one letter
/// apart count as the same.
public enum NameMatch {
    public static func words(_ name: String) -> [String] {
        let base = (name as NSString).deletingPathExtension.lowercased()
        return base.split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { !$0.isEmpty }
    }

    public static func score(_ a: [String], _ b: [String], weighted: Bool, similarWords: Bool) -> Int {
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        func same(_ x: String, _ y: String) -> Bool { x == y || (similarWords && x.count >= 4 && y.count >= 4 && editDistanceAtMostOne(x, y)) }
        func weight(_ w: String) -> Int { weighted ? w.count : 1 }
        var common = 0
        var used = Set<Int>()
        for w in a {
            if let j = b.indices.first(where: { !used.contains($0) && same(w, b[$0]) }) { used.insert(j); common += weight(w) + weight(b[j]) }
        }
        let total = a.map(weight).reduce(0, +) + b.map(weight).reduce(0, +)
        return total > 0 ? min(100, common * 100 / total) : 0
    }

    static func editDistanceAtMostOne(_ a: String, _ b: String) -> Bool {
        let x = Array(a), y = Array(b)
        if abs(x.count - y.count) > 1 { return false }
        var i = 0, j = 0, edits = 0
        while i < x.count && j < y.count {
            if x[i] == y[j] { i += 1; j += 1; continue }
            edits += 1
            if edits > 1 { return false }
            if x.count > y.count { i += 1 } else if x.count < y.count { j += 1 } else { i += 1; j += 1 }
        }
        return edits + (x.count - i) + (y.count - j) <= 1
    }

    /// "Report copy 2", "Photo (1)", "file-3": names a person usually doesn't keep.
    public static func looksLikeCopy(_ name: String) -> Bool {
        let base = (name as NSString).deletingPathExtension.lowercased()
        if base.contains(" copy") || base.hasSuffix("copy") || base.contains(" kopie") { return true }
        return base.range(of: #"(\(\d+\)|[ _-]\d{1,3})$"#, options: .regularExpression) != nil
    }
}

/// Groups files: by contents (sizes first, then a fingerprint of the start and end, then the whole file), names,
/// folders with identical contents, tags, similar-looking pictures or the time a photo was taken.
public final class DupMatcher {
    public var cache: HashCache
    public var options: DupOptions
    public var onStage: (String, Double?) -> Void = { _, _ in }
    public var isCancelled: () -> Bool = { false }
    /// Reads music details (the app fills it from AVFoundation; tests leave it out).
    public var musicReader: ((String) -> (duration: Double, bitrate: Int, sampleRate: Int, tags: [String: String]))?
    public init(cache: HashCache = HashCache(), options: DupOptions) { self.cache = cache; self.options = options }

    public struct Raw: Equatable, Sendable {
        public var members: [Int]
        /// Match % per member (100 for exact matches).
        public var percent: [Int: Int]
        public init(members: [Int], percent: [Int: Int]) { self.members = members; self.percent = percent }
    }

    public func match(_ files: inout [DupFile]) -> [Raw] {
        switch options.scanType {
        case .contents: return contents(files)
        case .filename: return names(files)
        case .folders: return []   // whole folders: see `folders`
        case .tags: return tags(&files)
        case .similarPictures: return pictures(&files)
        case .exifTime: return takenTime(&files)
        }
    }

    func fingerprint(_ f: DupFile, partial: Bool) -> String? {
        if let e = cache.entry(f, ignoreDates: options.ignoreChangedDatesInCache), let v = partial ? e.partial : e.full { return v }
        let limit: Int64? = !partial && options.partialHashOn && f.size > Int64(options.partialHashAboveMB) * 1_048_576 ? Int64(options.partialHashAboveMB) * 1_048_576 : nil
        guard let h = Fingerprint.hash(f.path, partial: partial, limit: limit) else { return nil }
        cache.store(f) { if partial { $0.partial = h } else { $0.full = h } }
        return h
    }

    public func contents(_ files: [DupFile]) -> [Raw] {
        var bySize: [Int64: [Int]] = [:]
        for (i, f) in files.enumerated() where !(options.ignoreHardlinks && f.links > 1) { bySize[f.size, default: []].append(i) }
        let candidates = bySize.values.filter { $0.count > 1 }
        var out: [Raw] = []
        var done = 0
        let total = candidates.reduce(0) { $0 + $1.count }
        for group in candidates {
            if isCancelled() { break }
            // Start-and-end fingerprints first (cheap), then the whole file for those that still agree.
            var byPartial: [String: [Int]] = [:]
            for i in group { if let h = fingerprint(files[i], partial: true) { byPartial[h, default: []].append(i) } }
            for sub in byPartial.values where sub.count > 1 {
                var byFull: [String: [Int]] = [:]
                if files[sub[0]].size <= 131_072 { byFull["small"] = sub } else {
                    for i in sub { if let h = fingerprint(files[i], partial: false) { byFull[h, default: []].append(i) } }
                }
                for m in byFull.values where m.count > 1 {
                    // A group of hard links to one file is one file, not duplicates.
                    let distinct = Set(m.map { "\(files[$0].device):\(files[$0].inode)" })
                    if distinct.count > 1 { out.append(Raw(members: m, percent: Dictionary(uniqueKeysWithValues: m.map { ($0, 100) }))) }
                }
            }
            done += group.count
            onStage(L("Comparing contents"), total > 0 ? Double(done) / Double(total) : nil)
        }
        return out
    }

    public func names(_ files: [DupFile]) -> [Raw] {
        let words = files.map { NameMatch.words($0.name) }
        let threshold = max(1, min(100, options.similarity))
        // Exact names (fast path), then similar ones within the remaining files sharing a word.
        var byWord: [String: [Int]] = [:]
        for (i, w) in words.enumerated() { for x in Set(w) { byWord[x, default: []].append(i) } }
        var parent = Array(files.indices)
        func find(_ i: Int) -> Int { var i = i; while parent[i] != i { parent[i] = parent[parent[i]]; i = parent[i] }; return i }
        var best: [Int: Int] = [:]
        var compared = Set<Int>()
        for (_, list) in byWord where list.count > 1 && list.count < 2000 {
            if isCancelled() { break }
            for a in 0..<list.count {
                for b in (a + 1)..<list.count {
                    let i = list[a], j = list[b]
                    let key = min(i, j) * files.count + max(i, j)
                    if !compared.insert(key).inserted { continue }
                    if !options.mixKinds && FileKind.of(name: files[i].name) != FileKind.of(name: files[j].name) { continue }
                    let s = NameMatch.score(words[i], words[j], weighted: options.wordWeighting, similarWords: options.similarWords)
                    if s >= threshold {
                        parent[find(i)] = find(j)
                        best[i] = max(best[i] ?? 0, s); best[j] = max(best[j] ?? 0, s)
                    }
                }
            }
        }
        var groups: [Int: [Int]] = [:]
        for i in files.indices where best[i] != nil { groups[find(i), default: []].append(i) }
        return groups.values.filter { $0.count > 1 }.map { m in Raw(members: m, percent: Dictionary(uniqueKeysWithValues: m.map { ($0, best[$0] ?? 100) })) }
    }

    public func tags(_ files: inout [DupFile]) -> [Raw] {
        guard let reader = musicReader else { return [] }
        var byKey: [String: [Int]] = [:]
        for i in files.indices {
            if isCancelled() { break }
            let info = reader(files[i].path)
            files[i].duration = info.duration; files[i].bitrate = info.bitrate; files[i].sampleRate = info.sampleRate; files[i].tags = info.tags
            let parts = options.musicTags.map { (info.tags[$0.rawValue] ?? "").lowercased().trimmingCharacters(in: .whitespaces) }
            guard parts.contains(where: { !$0.isEmpty }) else { continue }
            byKey[parts.joined(separator: "\u{1f}"), default: []].append(i)
        }
        return byKey.values.filter { $0.count > 1 }.map { Raw(members: $0, percent: Dictionary(uniqueKeysWithValues: $0.map { ($0, 100) })) }
    }

    public func pictures(_ files: inout [DupFile]) -> [Raw] {
        let maxD = Fingerprint.maxDistance(similarity: options.similarity)
        var prints: [Int: [UInt64]] = [:]
        for i in files.indices {
            if isCancelled() { break }
            let f = files[i]
            if let e = cache.entry(f, ignoreDates: options.ignoreChangedDatesInCache), let p = e.picture, p.count == (options.matchRotations ? 4 : 1) { prints[i] = p }
            else if let p = Fingerprint.picture(f.path, rotations: options.matchRotations) { prints[i] = p; cache.store(f) { $0.picture = p } }
            if let info = Fingerprint.pictureInfo(f.path) {
                files[i].width = info.width; files[i].height = info.height; files[i].taken = info.taken
                files[i].flaw = info.flaw
            }
            if i % 20 == 0 { onStage(L("Analysing pictures"), Double(i) / Double(max(1, files.count))) }
        }
        let keys = prints.keys.sorted()
        var parent = [Int: Int]()
        func find(_ i: Int) -> Int { var i = i; while let p = parent[i], p != i { i = p }; return i }
        for k in keys { parent[k] = k }
        var best: [Int: Int] = [:]
        for (a, i) in keys.enumerated() {
            if isCancelled() { break }
            for j in keys[(a + 1)...] {
                if !options.matchDifferentSizes && (files[i].width != files[j].width || files[i].height != files[j].height) { continue }
                let pi = prints[i]![0]
                let d = prints[j]!.map { Fingerprint.distance(pi, $0) }.min() ?? 64
                if d <= maxD {
                    parent[find(i)] = find(j)
                    let pct = 100 - d * 100 / 64
                    best[i] = max(best[i] ?? 0, pct); best[j] = max(best[j] ?? 0, pct)
                }
            }
        }
        var groups: [Int: [Int]] = [:]
        for i in keys where best[i] != nil { groups[find(i), default: []].append(i) }
        return groups.values.filter { $0.count > 1 }.map { m in Raw(members: m, percent: Dictionary(uniqueKeysWithValues: m.map { ($0, best[$0] ?? 100) })) }
    }

    public func takenTime(_ files: inout [DupFile]) -> [Raw] {
        var byTime: [Date: [Int]] = [:]
        for i in files.indices {
            if let info = Fingerprint.pictureInfo(files[i].path) {
                files[i].width = info.width; files[i].height = info.height; files[i].taken = info.taken
                if let t = info.taken { byTime[t, default: []].append(i) }
            }
        }
        return byTime.values.filter { $0.count > 1 }.map { Raw(members: $0, percent: Dictionary(uniqueKeysWithValues: $0.map { ($0, 100) })) }
    }

    /// Folders whose contents are identical (same names, sizes and fingerprints inside). Folders nested inside a
    /// matching folder aren't listed again. Returns folders as files (size = total).
    public func folders(_ files: [DupFile], roots: [String]) -> (folders: [DupFile], groups: [Raw]) {
        var byFolder: [String: [Int]] = [:]
        for (i, f) in files.enumerated() {
            // Count each file in every folder above it, up to the scanned root.
            var p = f.folder
            while true {
                byFolder[p, default: []].append(i)
                if roots.contains(p) || p == "/" || p.isEmpty { break }
                p = (p as NSString).deletingLastPathComponent
            }
        }
        var signatures: [String: [String]] = [:]
        var folderFiles: [DupFile] = []
        for (folder, list) in byFolder where list.count > 0 && !roots.contains(folder) {
            if isCancelled() { break }
            var parts: [String] = []
            var total: Int64 = 0, alloc: Int64 = 0
            var newest = Date.distantPast
            for i in list {
                let f = files[i]
                guard let h = fingerprint(f, partial: f.size > 131_072) else { parts = []; break }
                parts.append(String(f.path.dropFirst(folder.count + 1)) + "|\(f.size)|" + h)
                total += f.size; alloc += f.allocated; newest = max(newest, f.modified)
            }
            guard !parts.isEmpty else { continue }
            let sig = parts.sorted().joined(separator: "\n")
            signatures[sig, default: []].append(folder)
            var df = DupFile(path: folder, size: total, allocated: alloc, modified: newest, role: files[list[0]].role)
            df.tags["isFolder"] = "1"
            folderFiles.append(df)
        }
        let index = Dictionary(uniqueKeysWithValues: folderFiles.enumerated().map { ($0.element.path, $0.offset) })
        var groups: [[String]] = signatures.values.filter { $0.count > 1 }.map { $0.sorted() }
        // Drop groups whose folders all sit inside folders of another group.
        let matched = Set(groups.flatMap { $0 })
        groups = groups.filter { g in !g.allSatisfy { f in matched.contains { SpaceTargets.isInside(f, $0) } } }
        return (folderFiles, groups.map { g in let m = g.compactMap { index[$0] }; return Raw(members: m, percent: Dictionary(uniqueKeysWithValues: m.map { ($0, 100) })) })
    }
}

/// Folders left empty after files were removed (a folder holding only .DS_Store counts as empty), going up through
/// the parents but never above the scanned folders.
public enum EmptyFolders {
    public static func toRemove(after removed: [String], roots: [String], contents: (String) -> [String]?) -> [String] {
        var out: [String] = []
        var checked = Set<String>()
        var queue = Set(removed.map { ($0 as NSString).deletingLastPathComponent })
        while !queue.isEmpty {
            let f = queue.removeFirst()
            guard checked.insert(f).inserted, !roots.contains(f), roots.contains(where: { SpaceTargets.isInside(f, $0) }) else { continue }
            guard let items = contents(f) else { continue }
            let left = items.filter { $0 != ".DS_Store" && !out.contains(f + "/" + $0) }
            if left.isEmpty {
                out.append(f)
                let up = (f as NSString).deletingLastPathComponent
                checked.remove(up)
                queue.insert(up)
            }
        }
        return out
    }
}
