import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// RGBA pixels (premultiplied, 8 bits per channel) made by our own decoders and renderer.
public struct PixelImage: Equatable, Sendable {
    public var width: Int
    public var height: Int
    public var rgba: [UInt8]

    public init(width: Int, height: Int, rgba: [UInt8]) { self.width = width; self.height = height; self.rgba = rgba }

    public func cgImage() -> CGImage? {
        guard width > 0, height > 0, rgba.count == width * height * 4,
              let provider = CGDataProvider(data: Data(rgba) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    public func pngData() -> Data? {
        guard let img = cgImage() else { return nil }
        let out = NSMutableData()
        guard let d = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(d, img, nil)
        return CGImageDestinationFinalize(d) ? out as Data : nil
    }

    public func pixel(_ x: Int, _ y: Int) -> (UInt8, UInt8, UInt8, UInt8) {
        let o = (y * width + x) * 4
        return (rgba[o], rgba[o + 1], rgba[o + 2], rgba[o + 3])
    }
}

/// QOI pictures (the "Quite OK Image" format, from its public specification).
public enum QOI {
    public enum Failure: Error, Equatable { case notQOI, tooBig, damaged }

    public static func decode(_ data: Data, maxPixels: Int = 100_000_000) throws -> PixelImage {
        let b = [UInt8](data)
        guard b.count >= 22, b[0] == 0x71, b[1] == 0x6F, b[2] == 0x69, b[3] == 0x66 else { throw Failure.notQOI }
        func u32(_ o: Int) -> Int { Int(b[o]) << 24 | Int(b[o + 1]) << 16 | Int(b[o + 2]) << 8 | Int(b[o + 3]) }
        let w = u32(4), h = u32(8)
        guard w > 0, h > 0, w * h <= maxPixels else { throw w == 0 || h == 0 ? Failure.damaged : Failure.tooBig }
        let total = w * h
        var out = [UInt8](repeating: 0, count: total * 4)
        var index = [UInt8](repeating: 0, count: 64 * 4)
        var r: UInt8 = 0, g: UInt8 = 0, bl: UInt8 = 0, a: UInt8 = 255
        var p = 14, px = 0, run = 0
        let end = b.count - 8
        while px < total {
            if run > 0 { run -= 1 } else {
                guard p < end else { throw Failure.damaged }
                let op = b[p]; p += 1
                if op == 0xFE { guard p + 3 <= end else { throw Failure.damaged }; r = b[p]; g = b[p + 1]; bl = b[p + 2]; p += 3 }
                else if op == 0xFF { guard p + 4 <= end else { throw Failure.damaged }; r = b[p]; g = b[p + 1]; bl = b[p + 2]; a = b[p + 3]; p += 4 }
                else {
                    switch op >> 6 {
                    case 0: let k = Int(op & 0x3F) * 4; r = index[k]; g = index[k + 1]; bl = index[k + 2]; a = index[k + 3]
                    case 1:
                        r = r &+ ((op >> 4) & 3) &- 2; g = g &+ ((op >> 2) & 3) &- 2; bl = bl &+ (op & 3) &- 2
                    case 2:
                        guard p < end else { throw Failure.damaged }
                        let b2 = b[p]; p += 1
                        let dg = (op & 0x3F) &- 32
                        r = r &+ dg &- 8 &+ ((b2 >> 4) & 0x0F); g = g &+ dg; bl = bl &+ dg &- 8 &+ (b2 & 0x0F)
                    default: run = Int(op & 0x3F)
                    }
                }
                let k = (Int(r) * 3 + Int(g) * 5 + Int(bl) * 7 + Int(a) * 11) % 64 * 4
                index[k] = r; index[k + 1] = g; index[k + 2] = bl; index[k + 3] = a
            }
            let o = px * 4
            // Premultiply for drawing.
            out[o] = UInt8(Int(r) * Int(a) / 255); out[o + 1] = UInt8(Int(g) * Int(a) / 255); out[o + 2] = UInt8(Int(bl) * Int(a) / 255); out[o + 3] = a
            px += 1
        }
        return PixelImage(width: w, height: h, rgba: out)
    }
}

/// What an SVG file asks for, and a copy that is safe to draw: no scripts, no event handlers, nothing from outside
/// the file (pictures written into the file itself stay), and a viewBox when it had only a width and height so it
/// scales cleanly.
public struct SVGInfo: Equatable, Sendable {
    /// Declared size in CSS pixels (nil when not given or in %).
    public var width: Double?
    public var height: Double?
    public var hadViewBox = false
    public var viewBoxSize: (Double, Double)?
    public var hasScript = false
    public var hasExternal = false
    public var hasForeignObject = false
    public var hasEmbeddedPictures = false
    public var safe = ""
    /// Why it can't be drawn (not SVG, broken XML).
    public var error: String?

    public static func == (a: SVGInfo, b: SVGInfo) -> Bool { a.width == b.width && a.height == b.height && a.safe == b.safe && a.error == b.error }

    /// The notice for the preview, or nil.
    public var notice: String? {
        if hasScript || hasExternal || hasForeignObject {
            return L("Some parts of this drawing were left out: previews never run scripts or load anything from outside the file.")
        }
        return nil
    }

    /// Size to draw at: the declared size, else the viewBox's, else nil (fit the window).
    public var displaySize: (Double, Double)? {
        if let w = width, let h = height { return (w, h) }
        if let v = viewBoxSize {
            if let w = width { return (w, w * v.1 / max(v.0, 0.0001)) }
            if let h = height { return (h * v.0 / max(v.1, 0.0001), h) }
            return v
        }
        return nil
    }

    static func length(_ s: String?) -> Double? {
        guard var t = s?.trimmingCharacters(in: .whitespaces).lowercased(), !t.isEmpty else { return nil }
        if t.hasSuffix("%") { return nil }
        let units: [(String, Double)] = [("px", 1), ("pt", 4.0 / 3.0), ("pc", 16), ("mm", 96 / 25.4), ("cm", 96 / 2.54), ("in", 96), ("em", 16), ("ex", 8)]
        var f = 1.0
        for (u, m) in units where t.hasSuffix(u) { f = m; t = String(t.dropLast(u.count)); break }
        guard let v = Double(t.trimmingCharacters(in: .whitespaces)), v > 0 else { return nil }
        return v * f
    }

    static func attributes(_ tag: String) -> [String: String] {
        var out: [String: String] = [:]
        guard let re = try? NSRegularExpression(pattern: #"([A-Za-z_:][-A-Za-z0-9_:.]*)\s*=\s*("([^"]*)"|'([^']*)')"#) else { return out }
        let ns = tag as NSString
        for m in re.matches(in: tag, range: NSRange(location: 0, length: ns.length)) {
            let name = ns.substring(with: m.range(at: 1))
            let v = m.range(at: 3).location != NSNotFound ? ns.substring(with: m.range(at: 3)) : ns.substring(with: m.range(at: 4))
            out[name] = v
        }
        return out
    }

    public static func inspect(_ text: String) -> SVGInfo {
        var info = SVGInfo()
        guard let rootRange = text.range(of: #"<svg[\s>]"#, options: .regularExpression),
              let close = text.range(of: ">", range: rootRange.lowerBound..<text.endIndex) else {
            info.error = L("This file doesn't contain an SVG drawing.")
            return info
        }
        // Well-formed XML?
        let parser = XMLParser(data: Data(text.utf8))
        parser.shouldResolveExternalEntities = false
        if !parser.parse() {
            info.error = Lf(L("This drawing can't be read: the file has an error on line %d."), max(1, parser.lineNumber))
            return info
        }
        let rootTag = String(text[rootRange.lowerBound..<close.upperBound])
        let attrs = attributes(rootTag)
        info.width = length(attrs["width"])
        info.height = length(attrs["height"])
        if let vb = attrs["viewBox"] {
            let nums = vb.split(whereSeparator: { $0 == " " || $0 == "," }).compactMap { Double($0) }
            if nums.count == 4, nums[2] > 0, nums[3] > 0 { info.viewBoxSize = (nums[2], nums[3]); info.hadViewBox = true }
        }
        let lower = text.lowercased()
        info.hasScript = lower.contains("<script") || lower.range(of: #"\son[a-z]+\s*="#, options: .regularExpression) != nil || lower.contains("javascript:")
        info.hasForeignObject = lower.contains("<foreignobject")
        info.hasEmbeddedPictures = lower.contains("data:image/")

        var safe = text
        func strip(_ pattern: String, _ with: String = "") { safe = safe.replacingOccurrences(of: pattern, with: with, options: [.regularExpression, .caseInsensitive]) }
        strip(#"<script\b[\s\S]*?</script\s*>"#)
        strip(#"<script\b[^>]*/>"#)
        strip(#"<foreignObject\b[\s\S]*?</foreignObject\s*>"#)
        strip(#"\son[a-zA-Z]+\s*=\s*("[^"]*"|'[^']*')"#)
        // References to anything outside the file go; in-file (#id) and embedded pictures (data:image) stay.
        let before = safe
        strip(#"\s(xlink:href|href)\s*=\s*"(?!#|data:image/)[^"]*""#)
        strip(#"\s(xlink:href|href)\s*=\s*'(?!#|data:image/)[^']*'"#)
        strip(#"url\(\s*['"]?(?!#|data:)[^)'"]*['"]?\s*\)"#, "none")
        strip(#"@import[^;]*;"#)
        if safe != before { info.hasExternal = true }
        // A viewBox from width and height, so the drawing scales instead of being cut.
        if !info.hadViewBox, let w = info.width, let h = info.height,
           let r = safe.range(of: #"<svg[\s>]"#, options: .regularExpression) {
            let insert = "<svg viewBox=\"0 0 \(fmt(w)) \(fmt(h))\""
            let nextChar = safe[safe.index(before: r.upperBound)]
            safe.replaceSubrange(r, with: insert + (nextChar == ">" ? ">" : " "))
            info.viewBoxSize = (w, h)
        }
        info.safe = safe
        return info
    }

    static func fmt(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(format: "%.3f", v) }
}

/// Picture kinds the Markdown preview accepts, checked by content (not by name).
public enum PictureSniffer {
    public static func mime(_ data: Data) -> String? {
        let b = [UInt8](data.prefix(64))
        func starts(_ p: [UInt8], at o: Int = 0) -> Bool { b.count >= o + p.count && Array(b[o..<(o + p.count)]) == p }
        if starts([0x89, 0x50, 0x4E, 0x47]) { return "image/png" }
        if starts([0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
        if starts(Array("GIF8".utf8)) { return "image/gif" }
        if starts(Array("BM".utf8)) && b.count > 14 { return "image/bmp" }
        if starts(Array("RIFF".utf8)) && starts(Array("WEBP".utf8), at: 8) { return "image/webp" }
        if starts([0, 0, 1, 0]) { return "image/x-icon" }
        if starts([0x49, 0x49, 0x2A, 0]) || starts([0x4D, 0x4D, 0, 0x2A]) { return "image/tiff" }
        if starts(Array("ftyp".utf8), at: 4) {
            let brand = String(bytes: b[8..<min(12, b.count)], encoding: .ascii) ?? ""
            if brand.hasPrefix("avif") || brand.hasPrefix("avis") { return "image/avif" }
            if ["heic", "heix", "mif1", "msf1", "hevc"].contains(brand) { return "image/heic" }
        }
        let head = String(decoding: data.prefix(1024), as: UTF8.self).lowercased()
        if head.contains("<svg") { return "image/svg+xml" }
        return nil
    }
}
