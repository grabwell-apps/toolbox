import CoreServices
import Foundation
import ImageIO
import Security

/// A property read from a file: text, number, date or yes/no.
public enum PropertyValue: Codable, Equatable, Sendable {
    case text(String), number(Double), date(Date), flag(Bool)

    public var text: String? {
        switch self {
        case .text(let s): return s
        case .number(let d): return d == d.rounded() && abs(d) < 1e15 ? String(Int64(d)) : String(format: "%g", d)
        case .date(let d): return ISO8601DateFormatter.string(from: d, timeZone: .current, formatOptions: [.withFullDate, .withTime, .withColonSeparatorInTime, .withDashSeparatorInDate, .withSpaceBetweenDateAndTime])
        case .flag(let b): return b ? L("Yes") : L("No")
        }
    }
    public var number: Double? {
        switch self {
        case .number(let d): return d
        case .text(let s): return Double(s)
        case .flag(let b): return b ? 1 : 0
        case .date(let d): return d.timeIntervalSinceReferenceDate
        }
    }
    public var date: Date? { if case .date(let d) = self { return d }; return nil }
    public var flag: Bool? {
        switch self {
        case .flag(let b): return b
        case .number(let d): return d != 0
        case .text(let s): return !s.isEmpty
        case .date: return true
        }
    }
}

/// Reads properties the index doesn't hold: from the file system, the file's bytes, ImageIO, Spotlight's metadata,
/// the app bundle and its signature. Values for one file are kept while that file is asked about, and hashes and
/// content results are kept per file version for the session (so repeating a slow search is quicker).
public final class PropertyReader {
    /// Paths of running apps (the app fills this in; the core has no AppKit).
    public var runningApps: () -> Set<String> = { [] }
    /// Files larger than this aren't read for content searches.
    public var contentLimit = 32 * 1024 * 1024
    private var currentPath = ""
    private var cache: [String: PropertyValue?] = [:]
    private var data: Data?
    private var decoded: String??
    private var mdItem: MDItem?
    private var imageProps: [CFString: Any]??
    /// Remembered values (Settings › File Search › Index properties); nil = always read the file.
    public var store: PropertyStore?
    private var stamp: (size: Int64, modified: Double)??
    private static var hashCache: [String: String] = [:]
    private static let hashLock = NSLock()

    public init() {}

    public func value(_ name: String, path: String, isFolder: Bool) -> PropertyValue? {
        if path != currentPath {
            currentPath = path; cache = [:]; data = nil; decoded = nil; mdItem = nil; imageProps = nil; stamp = nil
        }
        if let v = cache[name] { return v }
        if let store, let st = version(), let v = store.value(name, path: path, size: st.size, modified: st.modified) {
            cache[name] = v
            return v
        }
        let v = compute(name, path: path, isFolder: isFolder)
        cache[name] = v
        return v
    }

    private var url: URL { URL(fileURLWithPath: currentPath) }

    /// The current file's size and modification time (what remembered values are checked against).
    private func version() -> (size: Int64, modified: Double)? {
        if let s = stamp { return s }
        let e = DirectoryReader.entry(currentPath)
        let v = e.map { (size: $0.size, modified: Double($0.modified)) }
        stamp = .some(v)
        return v
    }

    /// Reads one file's chosen properties (and text) for the property index, bypassing remembered values.
    public func gather(_ path: String, isFolder: Bool, properties: [String], content: Bool) -> (values: [String: PropertyValue?], text: String?) {
        let saved = store
        store = nil
        defer { store = saved }
        var out: [String: PropertyValue?] = [:]
        for p in properties { out[p] = value(p, path: path, isFolder: isFolder) }
        let t = content && !isFolder ? (value("content", path: path, isFolder: false)?.text) : nil
        return (out, t)
    }

    private func compute(_ name: String, path: String, isFolder: Bool) -> PropertyValue? {
        let fm = FileManager.default
        switch name {
        case "exists": var st = stat(); return .flag(lstat(path, &st) == 0)
        case "alias": return .flag(((try? url.resourceValues(forKeys: [.isAliasFileKey]))?.isAliasFile) ?? false)
        case "tag": return (try? url.resourceValues(forKeys: [.tagNamesKey]).tagNames).flatMap { $0.map { .text($0.joined(separator: ";")) } }
        case "label":
            let n = (try? url.resourceValues(forKeys: [.labelNumberKey]).labelNumber) ?? 0
            let names = ["", L("Gray"), L("Green"), L("Purple"), L("Blue"), L("Yellow"), L("Red"), L("Orange")]
            let tags = (try? url.resourceValues(forKeys: [.tagNamesKey]).tagNames)??.joined(separator: ";") ?? ""
            return .text([n > 0 && n < names.count ? names[n] : "", tags].filter { !$0.isEmpty }.joined(separator: ";"))
        case "hardlinks": var st = stat(); return lstat(path, &st) == 0 ? .number(Double(st.st_nlink)) : nil
        case "fileid": var st = stat(); return lstat(path, &st) == 0 ? .number(Double(st.st_ino)) : nil
        case "linktarget":
            if let t = try? fm.destinationOfSymbolicLink(atPath: path) { return .text(t) }
            if (try? url.resourceValues(forKeys: [.isAliasFileKey]).isAliasFile) == true,
               let d = try? URL.bookmarkData(withContentsOf: url),
               let r = URL.resourceValues(forKeys: [.pathKey], fromBookmarkData: d)?.path { return .text(r) }
            return nil
        case "xattr", "xattrcount":
            let n = listxattr(path, nil, 0, XATTR_NOFOLLOW)
            guard n > 0 else { return name == "xattr" ? .text("") : .number(0) }
            var buf = [CChar](repeating: 0, count: n)
            _ = listxattr(path, &buf, n, XATTR_NOFOLLOW)
            let names = buf.split(separator: 0).map { String(decoding: $0.map { UInt8(bitPattern: $0) }, as: UTF8.self) }
            return name == "xattr" ? .text(names.joined(separator: ";")) : .number(Double(names.count))
        case "cloud":
            guard let v = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]) else { return nil }
            if v.isUbiquitousItem != true { return .text("local") }
            switch v.ubiquitousItemDownloadingStatus {
            case .current?: return .text("current downloaded")
            case .downloaded?: return .text("downloaded")
            case .notDownloaded?: return .text("notdownloaded")
            default: return .text("cloud")
            }
        case "allocsize": return (try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize).flatMap { $0.map { .number(Double($0)) } }
        case "crc32", "crc64", "md5", "sha1", "sha256": return isFolder ? nil : hash(name, path: path).map { .text($0) }
        case "content", "allcontent": return isFolder ? nil : text().map { .text($0) }
        case "utf8content":
            guard !isFolder, let d = bytes() else { return nil }
            return String(data: d, encoding: .utf8).map { .text($0) }
        case "binarycontent", "hexcontent":
            guard !isFolder, let d = bytes() else { return nil }
            return .text(String(decoding: d, as: UTF8.self))
        case "linecount":
            guard !isFolder, let t = text() else { return nil }
            return .number(Double(t.isEmpty ? 0 : t.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).count))
        case "wordcount":
            guard !isFolder, let t = text() else { return nil }
            return .number(Double(t.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count))
        case "encoding":
            guard !isFolder, let d = bytes() else { return nil }
            if case .text(let r) = TextDecoding.decode(d) { return .text(r.encoding) }
            return .text("binary")
        case "signature": return isFolder ? nil : FileSignature.detect(path).map { .text($0) }
        case "datedeleted": return TrashDates.deleted(path).map { .date($0) }
        case "width", "height", "dimensions", "aspectratio", "bitdepth", "orientation", "dpi":
            return image(name) ?? metadata(name)
        case "version", "productname", "bundleid":
            guard let b = Bundle(path: path), let info = b.infoDictionary else { return nil }
            switch name {
            case "version": return (info["CFBundleShortVersionString"] as? String ?? info["CFBundleVersion"] as? String).map { .text($0) }
            case "productname": return (info["CFBundleDisplayName"] as? String ?? info["CFBundleName"] as? String).map { .text($0) }
            default: return b.bundleIdentifier.map { .text($0) }
            }
        case "signedby", "signedtime": return signature(name, path: path)
        case "running": return .flag(runningApps().contains(path))
        case "zipname", "zipcount":
            guard !isFolder, let names = ZipDirectory.names(path) else { return nil }
            return name == "zipname" ? .text(names.joined(separator: "\n")) : .number(Double(names.count))
        default:
            return metadata(name)
        }
    }

    // MARK: File bytes and text

    private func bytes() -> Data? {
        if let d = data { return d }
        guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? nil, size <= contentLimit else { return nil }
        data = try? Data(contentsOf: url, options: .mappedIfSafe)
        return data
    }

    private func text() -> String? {
        if let d = decoded { return d }
        if let store, let st = version(), let t = store.text(path: currentPath, size: st.size, modified: st.modified) { decoded = .some(t); return t }
        if DocumentText.handles(currentPath) {
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? nil
            guard let size, size <= contentLimit * 4 else { decoded = .some(nil); return nil }
            decoded = .some(DocumentText.text(currentPath, limit: contentLimit))
            return decoded!
        }
        guard let b = bytes() else { decoded = .some(nil); return nil }
        if case .text(let r) = TextDecoding.decode(b) { decoded = .some(r.text) } else { decoded = .some(nil) }
        return decoded!
    }

    private func hash(_ name: String, path: String) -> String? {
        guard let e = DirectoryReader.entry(path) else { return nil }
        let key = "\(name)|\(path)|\(e.size)|\(e.modified)"
        PropertyReader.hashLock.lock()
        if let h = PropertyReader.hashCache[key] { PropertyReader.hashLock.unlock(); return h }
        PropertyReader.hashLock.unlock()
        var out: String?
        if name == "crc64" {
            guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? h.close() }
            var c = CRC64()
            while let chunk = try? h.read(upToCount: 1 << 20), !chunk.isEmpty { c.update(chunk) }
            out = String(format: "%016llx", c.value)
        } else {
            let alg: HashAlgorithm = name == "crc32" ? .crc32 : name == "md5" ? .md5 : name == "sha1" ? .sha1 : .sha256
            if let r = try? MultiHasher.hash(file: url, algorithms: [alg]), let d = r[alg] { out = Hex.string(d) }
        }
        if let out {
            PropertyReader.hashLock.lock()
            if PropertyReader.hashCache.count > 20_000 { PropertyReader.hashCache = [:] }
            PropertyReader.hashCache[key] = out
            PropertyReader.hashLock.unlock()
        }
        return out
    }

    // MARK: Pictures (ImageIO), Spotlight metadata, signatures

    private func image(_ name: String) -> PropertyValue? {
        if imageProps == nil {
            if let s = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
               CGImageSourceGetCount(s) > 0 {
                imageProps = .some(CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any])
            } else { imageProps = .some(nil) }
        }
        guard let p = imageProps ?? nil else { return nil }
        let w = p[kCGImagePropertyPixelWidth] as? Double ?? (p[kCGImagePropertyPixelWidth] as? Int).map(Double.init)
        let h = p[kCGImagePropertyPixelHeight] as? Double ?? (p[kCGImagePropertyPixelHeight] as? Int).map(Double.init)
        switch name {
        case "width": return w.map { .number($0) }
        case "height": return h.map { .number($0) }
        case "dimensions": guard let w, let h else { return nil }; return .text("\(Int(w))x\(Int(h))")
        case "aspectratio": guard let w, let h, h > 0 else { return nil }; return .number((w / h * 1000).rounded() / 1000)
        case "bitdepth": return (p[kCGImagePropertyDepth] as? Int).map { .number(Double($0)) }
        case "orientation":
            guard let o = p[kCGImagePropertyOrientation] as? Int else { return w.flatMap { w in h.map { .text(w >= $0 ? "landscape" : "portrait") } } }
            let rotated = [5, 6, 7, 8].contains(o)
            guard let w, let h else { return nil }
            return .text((rotated ? h >= w : w >= h) ? "landscape" : "portrait")
        case "dpi": return (p[kCGImagePropertyDPIWidth] as? Double).map { .number($0) }
        default: return nil
        }
    }

    private func metadata(_ name: String) -> PropertyValue? {
        guard let key = SearchFunctions.function(name)?.spotlight else { return nil }
        if mdItem == nil { mdItem = MDItemCreate(nil, currentPath as CFString) }
        guard let item = mdItem, let v = MDItemCopyAttribute(item, key as CFString) else { return nil }
        return PropertyReader.convert(v, flag: SearchFunctions.function(name)?.type == .flag)
    }

    static func convert(_ v: CFTypeRef, flag: Bool = false) -> PropertyValue? {
        if let s = v as? String { return .text(s) }
        if let n = v as? NSNumber { return flag ? .flag(n.boolValue) : .number(n.doubleValue) }
        if let d = v as? Date { return .date(d) }
        if let a = v as? [Any] { return .text(a.map { "\($0)" }.joined(separator: ";")) }
        return nil
    }

    private func signature(_ name: String, path: String) -> PropertyValue? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code) == errSecSuccess, let code else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let d = info as? [String: Any] else { return nil }
        if name == "signedtime" {
            if let t = d[kSecCodeInfoTimestamp as String] as? Date ?? d[kSecCodeInfoTime as String] as? Date { return .date(t) }
            return nil
        }
        if let certs = d[kSecCodeInfoCertificates as String] as? [SecCertificate], let first = certs.first,
           let summary = SecCertificateCopySubjectSummary(first) as String? { return .text(summary) }
        if d[kSecCodeInfoIdentifier as String] != nil { return .text(L("Ad hoc")) }
        return nil
    }
}

/// File types told apart by their first bytes.
public enum FileSignature {
    public static func detect(_ path: String) -> String? {
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? h.close() }
        let d = [UInt8](h.readData(ofLength: 16))
        func starts(_ b: [UInt8], at o: Int = 0) -> Bool { d.count >= o + b.count && Array(d[o..<(o + b.count)]) == b }
        if starts([0x89, 0x50, 0x4E, 0x47]) { return "png" }
        if starts([0xFF, 0xD8, 0xFF]) { return "jpeg" }
        if starts(Array("GIF8".utf8)) { return "gif" }
        if starts(Array("%PDF".utf8)) { return "pdf" }
        if starts([0x50, 0x4B, 0x03, 0x04]) || starts([0x50, 0x4B, 0x05, 0x06]) { return "zip" }
        if starts([0x1F, 0x8B]) { return "gzip" }
        if starts(Array("BZh".utf8)) { return "bzip2" }
        if starts([0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00]) { return "xz" }
        if starts([0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C]) { return "7z" }
        if starts(Array("Rar!".utf8)) { return "rar" }
        if starts([0xCF, 0xFA, 0xED, 0xFE]) || starts([0xCE, 0xFA, 0xED, 0xFE]) || starts([0xCA, 0xFE, 0xBA, 0xBE]) { return "mach-o" }
        if starts([0x7F, 0x45, 0x4C, 0x46]) { return "elf" }
        if starts(Array("ID3".utf8)) || starts([0xFF, 0xFB]) { return "mp3" }
        if starts(Array("ftyp".utf8), at: 4) { return "mp4" }
        if starts(Array("RIFF".utf8)) { return starts(Array("WEBP".utf8), at: 8) ? "webp" : (starts(Array("WAVE".utf8), at: 8) ? "wav" : "riff") }
        if starts(Array("SQLite format 3".utf8)) { return "sqlite" }
        if starts(Array("bplist".utf8)) { return "bplist" }
        if starts(Array("<?xml".utf8)) { return "xml" }
        if starts(Array("{\\rtf".utf8)) { return "rtf" }
        if starts(Array("#!".utf8)) { return "script" }
        if starts(Array("8BPS".utf8)) { return "psd" }
        if starts([0x49, 0x49, 0x2A, 0x00]) || starts([0x4D, 0x4D, 0x00, 0x2A]) { return "tiff" }
        if starts(Array("qoif".utf8)) { return "qoi" }
        if starts(Array("OggS".utf8)) { return "ogg" }
        if starts(Array("fLaC".utf8)) { return "flac" }
        return d.isEmpty ? "empty" : nil
    }
}

/// Sounds-like matching (soundex) and Chinese names by pinyin (full and initials).
public enum SoundsLike {
    public static func soundex(_ s: String) -> String {
        let letters = Array(FileIndex.fold(s).filter { $0.isLetter && $0.isASCII })
        guard let first = letters.first else { return "" }
        func code(_ c: Character) -> Character? {
            switch c {
            case "b", "f", "p", "v": return "1"
            case "c", "g", "j", "k", "q", "s", "x", "z": return "2"
            case "d", "t": return "3"
            case "l": return "4"
            case "m", "n": return "5"
            case "r": return "6"
            default: return nil
            }
        }
        var out = String(first).uppercased()
        var last = code(first)
        for c in letters.dropFirst() {
            let k = code(c)
            if let k, k != last { out.append(k) }
            if c != "h" && c != "w" { last = k }
            if out.count == 4 { break }
        }
        return out.padding(toLength: 4, withPad: "0", startingAt: 0)
    }

    public static func pinyin(_ s: String) -> (full: String, initials: String) {
        let m = NSMutableString(string: s)
        CFStringTransform(m, nil, kCFStringTransformMandarinLatin, false)
        CFStringTransform(m, nil, kCFStringTransformStripCombiningMarks, false)
        let syllables = (m as String).lowercased().split(whereSeparator: { $0 == " " })
        return (syllables.joined(), String(syllables.compactMap(\.first)))
    }
}

/// Names inside a ZIP file, from its central directory (own reader; no decompression).
public enum ZipDirectory {
    public static func names(_ path: String, limit: Int = 100_000) -> [String]? {
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? h.close() }
        guard let size = try? h.seekToEnd(), size >= 22 else { return nil }
        let tail = min(size, 65_557)
        try? h.seek(toOffset: size - tail)
        let end = [UInt8](h.readData(ofLength: Int(tail)))
        var eocd = -1
        var k = end.count - 22
        while k >= 0 { if end[k] == 0x50 && end[k + 1] == 0x4B && end[k + 2] == 0x05 && end[k + 3] == 0x06 { eocd = k; break }; k -= 1 }
        guard eocd >= 0 else { return nil }
        func u16(_ a: [UInt8], _ o: Int) -> Int { Int(a[o]) | Int(a[o + 1]) << 8 }
        func u32(_ a: [UInt8], _ o: Int) -> Int { u16(a, o) | u16(a, o + 2) << 16 }
        let count = u16(end, eocd + 10)
        let cdSize = u32(end, eocd + 12), cdOffset = u32(end, eocd + 16)
        guard cdOffset + cdSize <= Int(size), cdSize < 64 * 1024 * 1024 else { return nil }
        try? h.seek(toOffset: UInt64(cdOffset))
        let cd = [UInt8](h.readData(ofLength: cdSize))
        var out: [String] = []
        var p = 0
        while p + 46 <= cd.count && out.count < min(limit, max(count, 1) * 2) {
            guard cd[p] == 0x50, cd[p + 1] == 0x4B, cd[p + 2] == 0x01, cd[p + 3] == 0x02 else { break }
            let nameLen = u16(cd, p + 28), extra = u16(cd, p + 30), comment = u16(cd, p + 32)
            guard p + 46 + nameLen <= cd.count else { break }
            out.append(String(decoding: cd[(p + 46)..<(p + 46 + nameLen)], as: UTF8.self))
            p += 46 + nameLen + extra + comment
        }
        return out
    }
}

/// CRC-64 (ECMA-182 polynomial, reflected, as in xz).
public struct CRC64 {
    public private(set) var state: UInt64 = ~0
    static let table: [UInt64] = (0..<256).map { i -> UInt64 in
        var c = UInt64(i)
        for _ in 0..<8 { c = c & 1 == 1 ? (c >> 1) ^ 0xC96C_5795_D787_0F42 : c >> 1 }
        return c
    }
    public init() {}
    public mutating func update(_ d: Data) {
        var s = state
        d.withUnsafeBytes { raw in for b in raw { s = CRC64.table[Int((s ^ UInt64(b)) & 0xFF)] ^ (s >> 8) } }
        state = s
    }
    public var value: UInt64 { ~state }
}
