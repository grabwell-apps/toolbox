import CoreGraphics
import Foundation
import ImageIO

// MARK: - Bit depth and colours

public enum BitDepth: String, Codable, CaseIterable, Sendable {
    case asSource, eight, sixteen
    public var title: String {
        switch self { case .asSource: return L("As the original"); case .eight: return L("8 bits per channel"); case .sixteen: return L("16 bits per channel") }
    }
}

public enum ColorHandling: String, Codable, CaseIterable, Sendable {
    case keep, sRGB, displayP3, grey
    public var title: String {
        switch self {
        case .keep: return L("Keep the original's colour profile")
        case .sRGB: return L("Convert to sRGB (best for the web)")
        case .displayP3: return L("Convert to Display P3")
        case .grey: return L("Convert to greyscale")
        }
    }
}

// MARK: - Crop

/// Aspect ratios offered in the crop window.
public enum CropAspect: String, Codable, CaseIterable, Sendable {
    case free, original, square, r4x3, r3x2, r16x9, r5x4, r3x4, r2x3, r9x16
    public var title: String {
        switch self {
        case .free: return L("Free")
        case .original: return L("Original")
        case .square: return L("Square")
        case .r4x3: return "4:3"
        case .r3x2: return "3:2"
        case .r16x9: return "16:9"
        case .r5x4: return "5:4"
        case .r3x4: return "3:4"
        case .r2x3: return "2:3"
        case .r9x16: return "9:16"
        }
    }
    /// Width ÷ height, or nil for free.
    public func ratio(originalW: Double, originalH: Double) -> Double? {
        switch self {
        case .free: return nil
        case .original: return originalH > 0 ? originalW / originalH : nil
        case .square: return 1
        case .r4x3: return 4.0 / 3
        case .r3x2: return 3.0 / 2
        case .r16x9: return 16.0 / 9
        case .r5x4: return 5.0 / 4
        case .r3x4: return 3.0 / 4
        case .r2x3: return 2.0 / 3
        case .r9x16: return 9.0 / 16
        }
    }
}

/// What the pointer grabbed in the crop window.
public enum CropHandle: CaseIterable, Sendable {
    case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left, move
    var movesLeft: Bool { [.topLeft, .left, .bottomLeft].contains(self) }
    var movesRight: Bool { [.topRight, .right, .bottomRight].contains(self) }
    var movesTop: Bool { [.topLeft, .top, .topRight].contains(self) }
    var movesBottom: Bool { [.bottomLeft, .bottom, .bottomRight].contains(self) }
}

/// A crop saved under a name, to use again on other jobs.
public struct NamedCrop: Codable, Equatable, Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var x: Double, y: Double, width: Double, height: Double
    public var aspect: CropAspect
    public init(id: String = UUID().uuidString, name: String, rect: CropRect, aspect: CropAspect) {
        self.id = id; self.name = name; x = rect.x; y = rect.y; width = rect.width; height = rect.height; self.aspect = aspect
    }
    public var rect: CropRect { CropRect(x: x, y: y, width: width, height: height) }
}

/// Crop rectangle maths in picture pixels (top-left origin).
public enum CropMath {
    public static let minimumSide = 1.0

    /// Keeps the rectangle inside the picture and at least one pixel wide; whole pixels.
    public static func clamp(_ r: CropRect, width W: Double, height H: Double) -> CropRect {
        var c = r
        c.width = max(minimumSide, min(c.width.rounded(), W))
        c.height = max(minimumSide, min(c.height.rounded(), H))
        c.x = max(0, min(c.x.rounded(), W - c.width))
        c.y = max(0, min(c.y.rounded(), H - c.height))
        return c
    }

    /// The largest centred rectangle with this ratio that fits inside `r` (used when an aspect is picked).
    public static func fit(_ r: CropRect, ratio: Double?, width W: Double, height H: Double) -> CropRect {
        guard let k = ratio, k > 0 else { return clamp(r, width: W, height: H) }
        var w = r.width, h = r.height
        if w / max(h, 1) > k { w = h * k } else { h = w / k }
        return clamp(CropRect(x: r.x + (r.width - w) / 2, y: r.y + (r.height - h) / 2, width: w, height: h), width: W, height: H)
    }

    /// The whole picture, or the largest centred rectangle of the ratio.
    public static func initial(width W: Double, height H: Double, ratio: Double?) -> CropRect {
        fit(CropRect(x: 0, y: 0, width: W, height: H), ratio: ratio, width: W, height: H)
    }

    /// Dragging a handle by (dx, dy) picture pixels from the rectangle the drag started with. Corners keep the ratio
    /// (the opposite corner stays put); edges keep it by growing the other side around the centre.
    public static func drag(_ start: CropRect, handle: CropHandle, dx: Double, dy: Double, ratio: Double?, width W: Double, height H: Double) -> CropRect {
        if handle == .move {
            var r = start
            r.x = max(0, min(start.x + dx, W - start.width)).rounded()
            r.y = max(0, min(start.y + dy, H - start.height)).rounded()
            return r
        }
        var left = start.x, top = start.y, right = start.x + start.width, bottom = start.y + start.height
        if handle.movesLeft { left = max(0, min(left + dx, right - minimumSide)) }
        if handle.movesRight { right = min(W, max(right + dx, left + minimumSide)) }
        if handle.movesTop { top = max(0, min(top + dy, bottom - minimumSide)) }
        if handle.movesBottom { bottom = min(H, max(bottom + dy, top + minimumSide)) }
        guard let k = ratio, k > 0 else { return clamp(CropRect(x: left, y: top, width: right - left, height: bottom - top), width: W, height: H) }
        var w = right - left, h = bottom - top
        let corner = (handle.movesLeft || handle.movesRight) && (handle.movesTop || handle.movesBottom)
        if corner {
            // Follow the side that moved more, within the room left towards the dragged corner.
            if abs(dx) * 1 >= abs(dy) * k { h = w / k } else { w = h * k }
            let roomW = handle.movesLeft ? (start.x + start.width) : W - start.x
            let roomH = handle.movesTop ? (start.y + start.height) : H - start.y
            if w > roomW { w = roomW; h = w / k }
            if h > roomH { h = roomH; w = h * k }
            let x = handle.movesLeft ? start.x + start.width - w : start.x
            let y = handle.movesTop ? start.y + start.height - h : start.y
            return clamp(CropRect(x: x, y: y, width: w, height: h), width: W, height: H)
        }
        if handle.movesLeft || handle.movesRight {
            h = w / k
            if h > H { h = H; w = h * k }
            let cy = start.y + start.height / 2
            let x = handle.movesLeft ? right - w : left
            return clamp(CropRect(x: x, y: cy - h / 2, width: w, height: h), width: W, height: H)
        }
        w = h * k
        if w > W { w = W; h = w / k }
        let cx = start.x + start.width / 2
        let y = handle.movesTop ? bottom - h : top
        return clamp(CropRect(x: cx - w / 2, y: y, width: w, height: h), width: W, height: H)
    }
}

/// Ruler marks: a step of 1, 2 or 5 × 10ⁿ pixels that keeps labels at least `minGap` points apart.
public enum RulerTicks {
    public static func step(pointsPerPixel: Double, minGap: Double = 48) -> Double {
        guard pointsPerPixel > 0 else { return 100 }
        let raw = minGap / pointsPerPixel
        var p = 1.0
        while p * 10 <= raw { p *= 10 }
        for m in [1.0, 2, 5, 10] where p * m >= raw { return p * m }
        return p * 10
    }
    /// Positions of the marks from 0 to `length` pixels.
    public static func marks(length: Double, step: Double) -> [Double] {
        guard step > 0, length > 0 else { return [] }
        return Array(stride(from: 0, through: length, by: step))
    }
}

// MARK: - Looks

/// Ready-made colour looks (Core Image photo effects).
public enum ImageLook: String, Codable, CaseIterable, Sendable {
    case none, chrome, fade, instant, noir, process, tonal, transfer, mono
    public var title: String {
        switch self {
        case .none: return L("No look")
        case .chrome: return L("Chrome")
        case .fade: return L("Fade")
        case .instant: return L("Instant")
        case .noir: return L("Noir")
        case .process: return L("Process")
        case .tonal: return L("Tonal")
        case .transfer: return L("Transfer")
        case .mono: return L("Mono")
        }
    }
    public var filterName: String? {
        switch self {
        case .none: return nil
        case .chrome: return "CIPhotoEffectChrome"
        case .fade: return "CIPhotoEffectFade"
        case .instant: return "CIPhotoEffectInstant"
        case .noir: return "CIPhotoEffectNoir"
        case .process: return "CIPhotoEffectProcess"
        case .tonal: return "CIPhotoEffectTonal"
        case .transfer: return "CIPhotoEffectTransfer"
        case .mono: return "CIPhotoEffectMono"
        }
    }
}

// MARK: - Metadata tags

/// One tag the metadata editor can show, add or remove. `dictionary` + `key` name the ImageIO property.
public struct MetadataTag: Identifiable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var dictionary: String
    public var key: String
    /// Several values separated by commas (keywords).
    public var isList = false

    public static let all: [MetadataTag] = [
        MetadataTag(id: "title", title: L("Title"), dictionary: kCGImagePropertyIPTCDictionary as String, key: kCGImagePropertyIPTCObjectName as String),
        MetadataTag(id: "headline", title: L("Headline"), dictionary: kCGImagePropertyIPTCDictionary as String, key: kCGImagePropertyIPTCHeadline as String),
        MetadataTag(id: "description", title: L("Description"), dictionary: kCGImagePropertyIPTCDictionary as String, key: kCGImagePropertyIPTCCaptionAbstract as String),
        MetadataTag(id: "author", title: L("Author"), dictionary: kCGImagePropertyTIFFDictionary as String, key: kCGImagePropertyTIFFArtist as String),
        MetadataTag(id: "copyright", title: L("Copyright"), dictionary: kCGImagePropertyTIFFDictionary as String, key: kCGImagePropertyTIFFCopyright as String),
        MetadataTag(id: "keywords", title: L("Keywords"), dictionary: kCGImagePropertyIPTCDictionary as String, key: kCGImagePropertyIPTCKeywords as String, isList: true),
        MetadataTag(id: "rating", title: L("Rating (0–5)"), dictionary: kCGImagePropertyIPTCDictionary as String, key: kCGImagePropertyIPTCStarRating as String),
        MetadataTag(id: "credit", title: L("Credit"), dictionary: kCGImagePropertyIPTCDictionary as String, key: kCGImagePropertyIPTCCredit as String),
        MetadataTag(id: "source", title: L("Source"), dictionary: kCGImagePropertyIPTCDictionary as String, key: kCGImagePropertyIPTCSource as String),
        MetadataTag(id: "city", title: L("City"), dictionary: kCGImagePropertyIPTCDictionary as String, key: kCGImagePropertyIPTCCity as String),
        MetadataTag(id: "country", title: L("Country"), dictionary: kCGImagePropertyIPTCDictionary as String, key: kCGImagePropertyIPTCCountryPrimaryLocationName as String),
        MetadataTag(id: "instructions", title: L("Instructions"), dictionary: kCGImagePropertyIPTCDictionary as String, key: kCGImagePropertyIPTCSpecialInstructions as String),
        MetadataTag(id: "dateTaken", title: L("Date taken (YYYY:MM:DD HH:MM:SS)"), dictionary: kCGImagePropertyExifDictionary as String, key: kCGImagePropertyExifDateTimeOriginal as String),
        MetadataTag(id: "comment", title: L("Comment"), dictionary: kCGImagePropertyExifDictionary as String, key: kCGImagePropertyExifUserComment as String),
        MetadataTag(id: "lens", title: L("Lens"), dictionary: kCGImagePropertyExifDictionary as String, key: kCGImagePropertyExifLensModel as String),
        MetadataTag(id: "make", title: L("Camera maker"), dictionary: kCGImagePropertyTIFFDictionary as String, key: kCGImagePropertyTIFFMake as String),
        MetadataTag(id: "model", title: L("Camera model"), dictionary: kCGImagePropertyTIFFDictionary as String, key: kCGImagePropertyTIFFModel as String),
        MetadataTag(id: "software", title: L("Software"), dictionary: kCGImagePropertyTIFFDictionary as String, key: kCGImagePropertyTIFFSoftware as String),
    ]
    public static func tag(_ id: String) -> MetadataTag? { all.first { $0.id == id } }

    /// The tags of the list that the picture's properties hold, as text.
    public static func read(_ props: [CFString: Any]) -> [String: String] {
        var out: [String: String] = [:]
        for t in all {
            guard let dict = props[t.dictionary as CFString] as? [CFString: Any], let v = dict[t.key as CFString] else { continue }
            let text: String
            if let a = v as? [Any] { text = a.map { "\($0)" }.joined(separator: ", ") } else { text = "\(v)" }
            if !text.isEmpty { out[t.id] = text }
        }
        return out
    }

    /// Writes tag values into properties; an empty value removes the tag.
    public static func apply(_ values: [String: String], to props: inout [CFString: Any]) {
        for (id, value) in values {
            guard let t = tag(id) else { continue }
            var dict = (props[t.dictionary as CFString] as? [CFString: Any]) ?? [:]
            let v = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if v.isEmpty { dict.removeValue(forKey: t.key as CFString) }
            else if t.isList { dict[t.key as CFString] = v.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }
            else if t.id == "rating", let n = Int(v) { dict[t.key as CFString] = max(0, min(5, n)) }
            else { dict[t.key as CFString] = v }
            props[t.dictionary as CFString] = dict
        }
    }

    /// Formats that keep few or no tags (said in the editor).
    public static func formatNote(_ ext: String) -> String? {
        switch ext.lowercased() {
        case "png": return L("PNG keeps only some of these tags; other apps may not show them.")
        case "gif", "bmp", "ico", "icns": return L("This format keeps no tags: they are lost when saved.")
        default: return nil
        }
    }
}

// MARK: - Groups in the queue

/// Files in the conversion queue are grouped by kind; each group can have its own options.
public enum ImageGroupKind: String, Codable, CaseIterable, Sendable {
    case photos, graphics, animated, documents, other
    public var title: String {
        switch self {
        case .photos: return L("Photos")
        case .graphics: return L("Graphics")
        case .animated: return L("Animations")
        case .documents: return L("PDF documents")
        case .other: return L("Other pictures")
        }
    }
    public var symbol: String {
        switch self {
        case .photos: return "photo"
        case .graphics: return "paintpalette"
        case .animated: return "square.stack.3d.forward.dottedline"
        case .documents: return "doc.richtext"
        case .other: return "photo.on.rectangle"
        }
    }
    public static func of(extension ext: String, frames: Int = 1) -> ImageGroupKind {
        let e = ext.lowercased()
        if e == "pdf" { return .documents }
        if frames > 1 && ["gif", "png", "apng", "webp", "heics", "avif"].contains(e) { return .animated }
        if ["jpg", "jpeg", "jpe", "jfif", "heic", "heif", "dng", "cr2", "cr3", "nef", "arw", "orf", "rw2", "raf", "avif", "jxl"].contains(e) { return .photos }
        if ["png", "gif", "bmp", "tif", "tiff", "svg", "ico", "icns", "webp", "tga", "psd", "qoi"].contains(e) { return .graphics }
        return .other
    }
}

/// The options of one group: a preset (nil = the window's choice) and a folder (empty = the general destination).
public struct GroupOptions: Codable, Equatable, Identifiable, Hashable, Sendable {
    public var id: String
    /// Name when saved as a custom group ("1080p for the web"); empty for a group's own unsaved options.
    public var name: String
    public var presetID: String?
    public var folder: String
    public var sortByName: Bool
    public init(id: String = UUID().uuidString, name: String = "", presetID: String? = nil, folder: String = "", sortByName: Bool = false) {
        self.id = id; self.name = name; self.presetID = presetID; self.folder = folder; self.sortByName = sortByName
    }
    public var isDefault: Bool { presetID == nil && folder.isEmpty && !sortByName }
}

// MARK: - Progress estimates

/// Per-file progress for the queue: a picture's time is guessed from the seconds per megapixel of the ones already
/// done (2 s per megapixel before the first finishes); the bar stops at 95 % until the file is really done.
public struct QueueEstimate: Equatable, Sendable {
    public var secondsPerMegapixel: Double?
    public init(secondsPerMegapixel: Double? = nil) { self.secondsPerMegapixel = secondsPerMegapixel }

    public mutating func learn(seconds: Double, megapixels: Double) {
        guard megapixels > 0, seconds > 0 else { return }
        let rate = seconds / megapixels
        secondsPerMegapixel = secondsPerMegapixel.map { ($0 * 3 + rate) / 4 } ?? rate
    }
    public func expected(megapixels: Double) -> Double { max(0.2, (secondsPerMegapixel ?? 2) * max(megapixels, 0.01)) }
    public func fraction(elapsed: Double, megapixels: Double) -> Double { min(0.95, max(0, elapsed / expected(megapixels: megapixels))) }
    public func remaining(elapsed: Double, megapixels: Double) -> Double { max(0, expected(megapixels: megapixels) - elapsed) }
}

// MARK: - HDR gain maps

/// Keeps a photo's HDR gain map (the extra brightness picture HEIC and JPEG photos carry) when the output shows the
/// whole picture: the map is scaled with it. Crops, turns and filters change what the map lines up with, so then it
/// is left out (and the job says so).
public enum GainMap {
    public static func read(_ src: CGImageSource) -> [CFString: Any]? {
        CGImageSourceCopyAuxiliaryDataInfoAtIndex(src, 0, kCGImageAuxiliaryDataTypeHDRGainMap) as? [CFString: Any]
    }

    /// The map scaled by the same factor as the picture (only one-channel 8-bit maps; others are kept unscaled when
    /// the size didn't change, or left out).
    public static func scaled(_ info: [CFString: Any], fromW: Int, fromH: Int, toW: Int, toH: Int) -> [CFString: Any]? {
        if fromW == toW && fromH == toH { return info }
        guard let data = info[kCGImageAuxiliaryDataInfoData] as? Data,
              var desc = info[kCGImageAuxiliaryDataInfoDataDescription] as? [CFString: Any],
              let w = (desc["Width" as CFString] as? NSNumber)?.intValue, let h = (desc["Height" as CFString] as? NSNumber)?.intValue,
              let row = (desc["BytesPerRow" as CFString] as? NSNumber)?.intValue, w > 0, h > 0, row >= w, data.count >= row * h,
              let provider = CGDataProvider(data: data as CFData),
              let img = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: row, space: CGColorSpaceCreateDeviceGray(),
                                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: provider, decode: nil,
                                shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        let nw = max(1, Int((Double(w) * Double(toW) / Double(max(fromW, 1))).rounded()))
        let nh = max(1, Int((Double(h) * Double(toH) / Double(max(fromH, 1))).rounded()))
        guard let ctx = CGContext(data: nil, width: nw, height: nh, bitsPerComponent: 8, bytesPerRow: nw, space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: nw, height: nh))
        guard let p = ctx.data else { return nil }
        let out = Data(bytes: p, count: nw * nh)
        desc["Width" as CFString] = nw; desc["Height" as CFString] = nh; desc["BytesPerRow" as CFString] = nw
        var copy = info
        copy[kCGImageAuxiliaryDataInfoData] = out
        copy[kCGImageAuxiliaryDataInfoDataDescription] = desc
        return copy
    }
}

// MARK: - Writing tags into an original

/// Writes tag values into a copy of a picture without re-encoding its pixels (ImageIO copies the image data as it
/// is). Formats that can't take tags that way throw with a plain reason.
public enum MetadataWriter {
    public static func write(_ values: [String: String], from input: URL, to output: URL) throws {
        guard let src = CGImageSourceCreateWithURL(input as CFURL, nil), let type = CGImageSourceGetType(src) else {
            throw ImageError(L("macOS can't read this kind of file as a picture."))
        }
        let meta: CGMutableImageMetadata = CGImageSourceCopyMetadataAtIndex(src, 0, nil).flatMap { CGImageMetadataCreateMutableCopy($0) } ?? CGImageMetadataCreateMutable()
        for (id, value) in values {
            guard let t = MetadataTag.tag(id) else { continue }
            let v = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if v.isEmpty {
                if let tag = CGImageMetadataCopyTagMatchingImageProperty(meta, t.dictionary as CFString, t.key as CFString),
                   let prefix = CGImageMetadataTagCopyPrefix(tag), let name = CGImageMetadataTagCopyName(tag) {
                    CGImageMetadataRemoveTagWithPath(meta, nil, "\(prefix):\(name)" as CFString)
                }
                continue
            }
            let cf: CFTypeRef
            if t.isList { cf = v.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } as CFArray }
            else if t.id == "rating", let n = Int(v) { cf = NSNumber(value: max(0, min(5, n))) }
            else { cf = v as CFString }
            guard CGImageMetadataSetValueMatchingImageProperty(meta, t.dictionary as CFString, t.key as CFString, cf) else {
                throw ImageError(Lf(L("“%@” can't be written into this picture."), t.title))
            }
        }
        guard let dest = CGImageDestinationCreateWithURL(output as CFURL, type, 1, nil) else {
            throw ImageError(L("The picture couldn't be written."))
        }
        let opts: [CFString: Any] = [kCGImageDestinationMetadata: meta, kCGImageDestinationMergeMetadata: false]
        var err: Unmanaged<CFError>?
        guard CGImageDestinationCopyImageSource(dest, src, opts as CFDictionary, &err) else {
            err?.release()
            throw ImageError(L("This format can't take new tags without being saved again; convert it with the tags instead."))
        }
    }

    /// The tags as they are now (reads the file again).
    public static func read(_ url: URL) -> [String: String] {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return [:] }
        return MetadataTag.read(p)
    }
}
