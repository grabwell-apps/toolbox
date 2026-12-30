import Foundation

/// Output formats. Which ones can be written depends on the Mac (`ImageCodecs.canWrite`).
public enum ImageFormat: String, Codable, CaseIterable, Sendable {
    case same, jpeg, png, heic, webp, avif, jxl, jpeg2000, tiff, gif, bmp, ico, icns, pdf, dataURI

    public var title: String {
        switch self {
        case .same: return L("Same as the original")
        case .jpeg: return "JPEG"
        case .png: return "PNG"
        case .heic: return "HEIC"
        case .webp: return "WebP"
        case .avif: return "AVIF"
        case .jxl: return "JPEG XL"
        case .jpeg2000: return "JPEG 2000"
        case .tiff: return "TIFF"
        case .gif: return "GIF"
        case .bmp: return "BMP"
        case .ico: return L("ICO (Windows icon)")
        case .icns: return L("ICNS (Mac icon)")
        case .pdf: return "PDF"
        case .dataURI: return L("PNG data URI (text)")
        }
    }

    /// The type identifier ImageIO uses.
    public var uti: String? {
        switch self {
        case .jpeg: return "public.jpeg"
        case .png, .dataURI: return "public.png"
        case .heic: return "public.heic"
        case .webp: return "org.webmproject.webp"
        case .avif: return "public.avif"
        case .jxl: return "public.jpeg-xl"
        case .jpeg2000: return "public.jpeg-2000"
        case .tiff: return "public.tiff"
        case .gif: return "com.compuserve.gif"
        case .bmp: return "com.microsoft.bmp"
        case .ico: return "com.microsoft.ico"
        case .icns: return "com.apple.icns"
        case .same, .pdf: return nil
        }
    }

    /// Extensions this format accepts, the default first.
    public var extensions: [String] {
        switch self {
        case .jpeg: return ["jpg", "jpeg", "jpe", "jfif"]
        case .png: return ["png"]
        case .heic: return ["heic", "heif"]
        case .webp: return ["webp"]
        case .avif: return ["avif"]
        case .jxl: return ["jxl"]
        case .jpeg2000: return ["jp2", "j2k"]
        case .tiff: return ["tiff", "tif"]
        case .gif: return ["gif"]
        case .bmp: return ["bmp"]
        case .ico: return ["ico"]
        case .icns: return ["icns"]
        case .pdf: return ["pdf"]
        case .dataURI: return ["txt"]
        case .same: return []
        }
    }

    public var isLossy: Bool { [.jpeg, .heic, .webp, .avif, .jxl, .jpeg2000].contains(self) }
    public var holdsAlpha: Bool { ![.jpeg, .bmp, .jpeg2000].contains(self) }
    public var holdsFrames: Bool { [.gif, .tiff, .pdf].contains(self) }
    public var defaultQuality: Int {
        switch self { case .jpeg: return 90; case .heic, .webp: return 85; case .avif, .jxl: return 75; default: return 90 }
    }

    /// The format an input file has, from its extension.
    public static func of(extension ext: String) -> ImageFormat? {
        let e = ext.lowercased()
        return allCases.first { $0 != .same && $0 != .dataURI && $0.extensions.contains(e) }
    }
}

public enum FitMode: String, Codable, CaseIterable, Sendable {
    case fill, fit, stretch, letterbox
    public var title: String {
        switch self {
        case .fill: return L("Fill")
        case .fit: return L("Fit")
        case .stretch: return L("Stretch")
        case .letterbox: return L("Fit with bars")
        }
    }
    public var help: String {
        switch self {
        case .fill: return L("Covers the whole size; what sticks out is cut off evenly on both sides.")
        case .fit: return L("Fits inside the size without cutting anything off.")
        case .stretch: return L("Takes exactly the size, even if the picture gets distorted.")
        case .letterbox: return L("Fits inside, then fills the rest of the exact size with a colour.")
        }
    }
}

public enum SizeUnit: String, Codable, CaseIterable, Sendable {
    case pixels, percent, centimeters, inches
    public var title: String {
        switch self { case .pixels: return L("pixels"); case .percent: return L("percent"); case .centimeters: return L("centimetres"); case .inches: return L("inches") }
    }
    public var short: String {
        switch self { case .pixels: return "px"; case .percent: return "%"; case .centimeters: return "cm"; case .inches: return "in" }
    }
}

public enum ImageRotation: String, Codable, CaseIterable, Sendable {
    case none, left, half, right
    public var title: String {
        switch self { case .none: return L("No rotation"); case .left: return L("90° left"); case .half: return L("180°"); case .right: return L("90° right") }
    }
}

public enum MetadataPolicy: String, Codable, CaseIterable, Sendable {
    case keep, stripPrivate, stripAll
    public var title: String {
        switch self {
        case .keep: return L("Keep all")
        case .stripPrivate: return L("Remove all but orientation and colour")
        case .stripAll: return L("Remove all")
        }
    }
}

public enum PNGInterlace: String, Codable, CaseIterable, Sendable {
    case standard, on, off
    public var title: String { self == .standard ? L("Default") : self == .on ? L("On") : L("Off") }
}

public enum TIFFCompression: String, Codable, CaseIterable, Sendable {
    case standard, none, lzw, packBits, deflate
    public var title: String {
        switch self { case .standard: return L("Default"); case .none: return L("None"); case .lzw: return "LZW"; case .packBits: return "PackBits (RLE)"; case .deflate: return "ZIP (Deflate)" }
    }
}

/// What happens to the original after a successful conversion.
public enum OriginalHandling: String, Codable, CaseIterable, Sendable {
    case keep, archive, moveToFolder, trash, delete
    public var title: String {
        switch self {
        case .keep: return L("Keep it")
        case .archive: return L("Move to a “Conversion Archives” folder next to it")
        case .moveToFolder: return L("Move to a folder")
        case .trash: return L("Move to the Trash")
        case .delete: return L("Delete permanently")
        }
    }
}

public enum Destination: String, Codable, CaseIterable, Sendable {
    case nextToOriginal, folder, ask
    public var title: String {
        switch self { case .nextToOriginal: return L("Next to the original"); case .folder: return L("A folder"); case .ask: return L("Ask each time") }
    }
}

public enum ShrinkSkip: String, Codable, CaseIterable, Sendable {
    case copy, skip
    public var title: String { self == .copy ? L("Copy them unchanged") : L("Leave them out") }
}

public enum TargetStrategy: String, Codable, CaseIterable, Sendable {
    case compression, downscale
    public var title: String { self == .compression ? L("Raise compression, keep the size") : L("Make the picture smaller") }
}

public enum FilterKind: String, Codable, CaseIterable, Sendable {
    case mono, sepia, invert, blur, sharpen, exposure, saturation, vignette, noiseReduction, pixellate, posterize
    case brightness, contrast, gamma, hue, vibrance, temperature, tint, highlights, shadows, bloom
    public var title: String {
        switch self {
        case .mono: return L("Black and white")
        case .sepia: return L("Sepia")
        case .invert: return L("Invert colours")
        case .blur: return L("Blur")
        case .sharpen: return L("Sharpen")
        case .exposure: return L("Exposure")
        case .saturation: return L("Saturation")
        case .vignette: return L("Vignette")
        case .noiseReduction: return L("Reduce noise")
        case .pixellate: return L("Pixellate")
        case .posterize: return L("Posterize")
        case .brightness: return L("Brightness")
        case .contrast: return L("Contrast")
        case .gamma: return L("Gamma")
        case .hue: return L("Hue")
        case .vibrance: return L("Vibrance")
        case .temperature: return L("Temperature")
        case .tint: return L("Tint")
        case .highlights: return L("Highlights")
        case .shadows: return L("Shadows")
        case .bloom: return L("Bloom")
        }
    }
    /// Amount range and default (unused for on/off filters).
    public var range: ClosedRange<Double>? {
        switch self {
        case .blur: return 0...50
        case .sharpen: return 0...2
        case .exposure: return -3...3
        case .saturation: return 0...2
        case .vignette: return 0...2
        case .noiseReduction: return 0...0.1
        case .pixellate: return 1...100
        case .posterize: return 2...30
        case .sepia: return 0...1
        case .brightness: return -0.5...0.5
        case .contrast: return 0.25...2
        case .gamma: return 0.25...3
        case .hue: return -180...180
        case .vibrance: return -1...1
        case .temperature: return 2000...11000
        case .tint: return -100...100
        case .highlights: return 0...1
        case .shadows: return -1...1
        case .bloom: return 0...1
        default: return nil
        }
    }
    public var defaultAmount: Double {
        switch self { case .blur: return 5; case .sharpen: return 0.4; case .exposure: return 0.5; case .saturation: return 1.3
        case .vignette: return 1; case .noiseReduction: return 0.02; case .pixellate: return 8; case .posterize: return 6; case .sepia: return 0.8
        case .brightness: return 0.1; case .contrast: return 1.2; case .gamma: return 1.2; case .hue: return 20; case .vibrance: return 0.4
        case .temperature: return 5500; case .tint: return 10; case .highlights: return 0.7; case .shadows: return 0.4; case .bloom: return 0.5
        default: return 0 }
    }
}

public struct FilterStep: Codable, Equatable, Hashable, Sendable {
    public var kind: FilterKind
    public var amount: Double
    public init(_ kind: FilterKind, _ amount: Double? = nil) { self.kind = kind; self.amount = amount ?? kind.defaultAmount }
}

/// A crop applied before resizing (pixels of the upright picture).
public struct CropRect: Codable, Equatable, Sendable {
    public var x: Double = 0, y: Double = 0, width: Double = 0, height: Double = 0
    public init(x: Double = 0, y: Double = 0, width: Double = 0, height: Double = 0) { self.x = x; self.y = y; self.width = width; self.height = height }
    public var isEmpty: Bool { width <= 0 || height <= 0 }
}

/// Replace one colour by another (tolerance 0–100; target alpha 0 = transparent).
public struct ColorSwap: Codable, Equatable, Sendable {
    public var from = "#FFFFFFFF"
    public var to = "#FFFFFF00"
    public var tolerance = 10.0
    public init(from: String = "#FFFFFFFF", to: String = "#FFFFFF00", tolerance: Double = 10) { self.from = from; self.to = to; self.tolerance = tolerance }
}

/// Metadata written into results.
public struct MetadataEdit: Codable, Equatable, Sendable {
    public var title = "", author = "", copyright = "", description = "", keywords = ""
    /// Any other tags from `MetadataTag.all` (id → value; an empty value removes the tag from results).
    public var tags: [String: String] = [:]
    public init() {}
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func v(_ k: CodingKeys) -> String { (try? c.decodeIfPresent(String.self, forKey: k)) ?? "" }
        title = v(.title); author = v(.author); copyright = v(.copyright); description = v(.description); keywords = v(.keywords)
        tags = (try? c.decodeIfPresent([String: String].self, forKey: .tags)) ?? [:]
    }
    public var isEmpty: Bool { [title, author, copyright, description, keywords].allSatisfy { $0.isEmpty } && tags.isEmpty }
}

/// One image preset: a size (or a scale), an output format and its options, transforms. Presets live in folders
/// (shown as submenus); the four size presets sit at the top level.
public struct ImagePreset: Codable, Equatable, Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    /// Folder path, e.g. ["Scale 75 %"]; empty = top level.
    public var folder: [String] = []
    public var enabled = true
    /// Shipped with the app (can be reset).
    public var builtIn = false
    public var resize = true
    public var fit: FitMode = .fit
    public var width: Double = 0
    public var height: Double = 0
    public var unit: SizeUnit = .pixels
    /// Scale in percent used when `resize` is off (100 = unchanged).
    public var scale: Double = 100
    public var format: ImageFormat = .same
    /// 0 = the format's default.
    public var quality = 0
    public var rotation: ImageRotation = .none
    public var flipHorizontal = false
    public var flipVertical = false
    /// Output path template; empty = the general file name format and destination.
    public var outputTemplate = ""
    public var afterSuccess: OriginalHandling? = nil

    public init(id: String = UUID().uuidString, name: String, folder: [String] = [], fit: FitMode = .fit, width: Double = 0,
                height: Double = 0, unit: SizeUnit = .pixels, resize: Bool = true, scale: Double = 100, format: ImageFormat = .same,
                rotation: ImageRotation = .none, builtIn: Bool = false) {
        self.id = id; self.name = name; self.folder = folder; self.fit = fit; self.width = width; self.height = height
        self.unit = unit; self.resize = resize; self.scale = scale; self.format = format; self.rotation = rotation; self.builtIn = builtIn
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func v<T: Decodable>(_ k: CodingKeys, _ def: T) -> T { (try? c.decodeIfPresent(T.self, forKey: k)) ?? def }
        id = v(.id, UUID().uuidString); name = v(.name, L("Preset")); folder = v(.folder, []); enabled = v(.enabled, true)
        builtIn = v(.builtIn, false); resize = v(.resize, true); fit = v(.fit, .fit); width = v(.width, 0); height = v(.height, 0)
        unit = v(.unit, .pixels); scale = v(.scale, 100); format = v(.format, .same); quality = v(.quality, 0)
        rotation = v(.rotation, .none); flipHorizontal = v(.flipHorizontal, false); flipVertical = v(.flipVertical, false)
        outputTemplate = v(.outputTemplate, ""); afterSuccess = try? c.decodeIfPresent(OriginalHandling.self, forKey: .afterSuccess)
    }

    /// "Fit · 1920 × 1080 px" ("auto" for a zero side), or "Scale 75 % · JPEG".
    public var summary: String {
        var parts: [String] = []
        if resize {
            let w = width == 0 ? L("auto") : ImagePreset.num(width), h = height == 0 ? L("auto") : ImagePreset.num(height)
            if unit == .percent && fit != .stretch { parts.append("\(fit.title) · \(w) %") }
            else { parts.append("\(fit.title) · \(w) × \(h) \(unit.short)") }
        } else if scale != 100 { parts.append(Lf(L("Scale %@ %%"), ImagePreset.num(scale))) }
        if rotation != .none { parts.append(rotation.title) }
        if flipHorizontal { parts.append(L("flip horizontally")) }
        if flipVertical { parts.append(L("flip vertically")) }
        if format != .same { parts.append(format.title) }
        return parts.isEmpty ? L("Unchanged") : parts.joined(separator: " · ")
    }

    public static func num(_ d: Double) -> String { d == d.rounded() ? String(Int(d)) : String(format: "%.1f", d) }

    public var path: String { (folder + [name]).joined(separator: " ▸ ") }

    /// The presets a new install starts with.
    public static func defaults(canWrite: (ImageFormat) -> Bool = { _ in true }) -> [ImagePreset] {
        var out = [
            ImagePreset(id: "small", name: L("Small"), fit: .fit, width: 854, height: 480, builtIn: true),
            ImagePreset(id: "medium", name: L("Medium"), fit: .fit, width: 1366, height: 768, builtIn: true),
            ImagePreset(id: "large", name: L("Large"), fit: .fit, width: 1920, height: 1080, builtIn: true),
            ImagePreset(id: "phone", name: L("Phone"), fit: .fit, width: 320, height: 568, builtIn: true),
        ]
        let formats = [ImageFormat.png, .webp, .jpeg].filter(canWrite)
        func group(_ key: String, _ title: String, scale: Double = 100, rotation: ImageRotation = .none) {
            for f in formats {
                out.append(ImagePreset(id: "\(key)-\(f.rawValue)", name: Lf(L("To %@"), f.title), folder: [title],
                                       resize: false, scale: scale, format: f, rotation: rotation, builtIn: true))
            }
        }
        group("scale75", L("Scale 75 %"), scale: 75)
        group("scale25", L("Scale 25 %"), scale: 25)
        group("rotleft", L("Rotate left"), rotation: .left)
        group("rotright", L("Rotate right"), rotation: .right)
        return out
    }

    /// The Custom size a new install starts with.
    public static let customDefault = ImagePreset(id: "custom", name: L("Custom"), fit: .fit, width: 1024, height: 640)

    /// Problems with a preset (empty name, clash in the folder, bad template), shown in the editor; Save stays off.
    public static func problems(_ p: ImagePreset, among all: [ImagePreset]) -> [String] {
        var out: [String] = []
        let name = p.name.trimmingCharacters(in: .whitespaces)
        if name.isEmpty { out.append(L("The preset needs a name.")) }
        if name.contains("/") || name.contains(";") { out.append(L("Preset names can't contain / or ;.")) }
        if all.contains(where: { $0.id != p.id && $0.folder == p.folder && $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            out.append(L("Another preset in this folder has that name."))
        }
        if p.resize && p.width <= 0 && p.height <= 0 { out.append(L("Give a width, a height, or both.")) }
        if p.resize && (p.width > 100_000 || p.height > 100_000) { out.append(L("That size is too large (100,000 at most).")) }
        if !p.resize && (p.scale < 1 || p.scale > 10_000) { out.append(L("The scale must be between 1 and 10,000 %.")) }
        if !p.outputTemplate.isEmpty, let e = OutputTemplate.problem(p.outputTemplate) { out.append(e) }
        return out
    }
}

/// Every setting of the resize and convert tool.
public struct ImageSettings: Codable, Equatable, Sendable {
    /// Built-in presets only for formats this Mac can write.
    public var presets: [ImagePreset] = ImagePreset.defaults(canWrite: ImageCodecs.canWrite)
    public var custom = ImagePreset.customDefault
    /// Last size chosen in the window ("custom" for Custom); saved when Resize is pressed.
    public var lastPreset = "medium"
    public var shrinkOnly = false
    public var shrinkSkip: ShrinkSkip = .copy
    public var ignoreOrientation = true
    public var powerOfTwo = false
    public var maxLongSide = 0
    public var fallbackFormat: ImageFormat = .jpeg
    public var jpegExtension = "jpg"
    public var heicExtension = "heic"
    public var qualities: [String: Int] = [:]
    public var pngInterlace: PNGInterlace = .standard
    public var tiffCompression: TIFFCompression = .standard
    public var sixteenBit = false
    public var bitDepth: BitDepth = .asSource
    public var colorHandling: ColorHandling = .keep
    public var look: ImageLook = .none
    /// Crops saved under a name in the crop window.
    public var savedCrops: [NamedCrop] = []
    /// Group options saved under a name ("custom groups"), usable for any group.
    public var savedGroups: [GroupOptions] = []
    /// Each kind of file's own options in the queue (kind → options).
    public var groupOptions: [String: GroupOptions] = [:]
    public var cropAspect: CropAspect = .free
    public var metadata: MetadataPolicy = .keep
    public var keepLocation = true
    public var metadataEdit = MetadataEdit()
    public var keepDates = false
    public var namePattern = "%1 (%2)"
    public var addPresetName = false
    public var destination: Destination = .nextToOriginal
    public var destinationFolder = ""
    public var keepSubfolders = true
    public var includeTopFolder = false
    public var replaceOriginals = false
    public var afterSuccess: OriginalHandling = .keep
    public var afterSuccessFolder = ""
    public var background = "#FFFFFF"
    public var letterboxColor = "#000000"
    public var crop = CropRect()
    public var removeBackground = false
    public var colorSwap: ColorSwap? = nil
    public var filters: [FilterStep] = []
    public var targetKB = 0
    public var targetStrategy: TargetStrategy = .compression
    public var stitchPDF = false
    public var pdfName = ""
    public var pdfPassword = ""
    public var pdfPages = ""
    public var pdfScale = 2.0
    public var gifFromImages = false
    public var gifFPS = 10.0
    public var gifLoops = 0
    /// 0 = automatic (half the cores).
    public var parallel = 0
    public var lowPower = false
    public var playSound = false
    public var bounceDock = false
    public var quitWhenDone = false
    public var quitDelay = 3.0
    public var sleepWhenDone = false
    public var removeFinished = false
    public var copyResults = false
    public var startAutomatically = true
    /// Drop zones and watched folders.
    public var tiles: [DropTile] = []
    public var tilesLayout: TileLayout = .grid
    public var watches: [WatchFolder] = []

    public init() {}

    public init(from decoder: Decoder) throws {
        let d = ImageSettings()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func v<T: Decodable>(_ k: CodingKeys, _ def: T) -> T { (try? c.decodeIfPresent(T.self, forKey: k)) ?? def }
        presets = v(.presets, d.presets); custom = v(.custom, d.custom); lastPreset = v(.lastPreset, d.lastPreset)
        shrinkOnly = v(.shrinkOnly, d.shrinkOnly); shrinkSkip = v(.shrinkSkip, d.shrinkSkip); ignoreOrientation = v(.ignoreOrientation, d.ignoreOrientation)
        powerOfTwo = v(.powerOfTwo, d.powerOfTwo); maxLongSide = v(.maxLongSide, d.maxLongSide); fallbackFormat = v(.fallbackFormat, d.fallbackFormat)
        jpegExtension = v(.jpegExtension, d.jpegExtension); heicExtension = v(.heicExtension, d.heicExtension); qualities = v(.qualities, d.qualities)
        pngInterlace = v(.pngInterlace, d.pngInterlace); tiffCompression = v(.tiffCompression, d.tiffCompression); sixteenBit = v(.sixteenBit, d.sixteenBit)
        bitDepth = v(.bitDepth, sixteenBit ? .sixteen : .asSource); colorHandling = v(.colorHandling, d.colorHandling); look = v(.look, d.look)
        savedCrops = v(.savedCrops, d.savedCrops); savedGroups = v(.savedGroups, d.savedGroups); groupOptions = v(.groupOptions, d.groupOptions)
        cropAspect = v(.cropAspect, d.cropAspect)
        metadata = v(.metadata, d.metadata); keepLocation = v(.keepLocation, d.keepLocation); metadataEdit = v(.metadataEdit, d.metadataEdit)
        keepDates = v(.keepDates, d.keepDates); namePattern = v(.namePattern, d.namePattern); addPresetName = v(.addPresetName, d.addPresetName)
        destination = v(.destination, d.destination); destinationFolder = v(.destinationFolder, d.destinationFolder)
        keepSubfolders = v(.keepSubfolders, d.keepSubfolders); includeTopFolder = v(.includeTopFolder, d.includeTopFolder)
        replaceOriginals = v(.replaceOriginals, d.replaceOriginals); afterSuccess = v(.afterSuccess, d.afterSuccess)
        afterSuccessFolder = v(.afterSuccessFolder, d.afterSuccessFolder); background = v(.background, d.background)
        letterboxColor = v(.letterboxColor, d.letterboxColor); crop = v(.crop, d.crop); removeBackground = v(.removeBackground, d.removeBackground)
        colorSwap = try? c.decodeIfPresent(ColorSwap.self, forKey: .colorSwap); filters = v(.filters, d.filters)
        targetKB = v(.targetKB, d.targetKB); targetStrategy = v(.targetStrategy, d.targetStrategy); stitchPDF = v(.stitchPDF, d.stitchPDF)
        pdfName = v(.pdfName, d.pdfName); pdfPassword = v(.pdfPassword, d.pdfPassword); pdfPages = v(.pdfPages, d.pdfPages)
        pdfScale = v(.pdfScale, d.pdfScale); gifFromImages = v(.gifFromImages, d.gifFromImages); gifFPS = v(.gifFPS, d.gifFPS)
        gifLoops = v(.gifLoops, d.gifLoops); parallel = v(.parallel, d.parallel); lowPower = v(.lowPower, d.lowPower)
        playSound = v(.playSound, d.playSound); bounceDock = v(.bounceDock, d.bounceDock); quitWhenDone = v(.quitWhenDone, d.quitWhenDone)
        quitDelay = v(.quitDelay, d.quitDelay); sleepWhenDone = v(.sleepWhenDone, d.sleepWhenDone); removeFinished = v(.removeFinished, d.removeFinished)
        copyResults = v(.copyResults, d.copyResults); startAutomatically = v(.startAutomatically, d.startAutomatically)
        tiles = v(.tiles, d.tiles); tilesLayout = v(.tilesLayout, d.tilesLayout); watches = v(.watches, d.watches)
    }

    public func quality(for f: ImageFormat, preset: ImagePreset?) -> Int {
        if let p = preset, p.quality > 0 { return p.quality }
        return qualities[f.rawValue] ?? f.defaultQuality
    }

    /// The preset the window starts with (falls back to Custom when the saved one was deleted).
    public func preset(id: String) -> ImagePreset? {
        id == "custom" ? custom : presets.first { $0.id == id }
    }

    /// Parallel jobs in effect.
    public func jobs(cores: Int) -> Int {
        if lowPower { return 1 }
        return parallel > 0 ? min(16, parallel) : max(1, cores / 2)
    }
}

public enum TileLayout: String, Codable, CaseIterable, Sendable {
    case row, column, grid
    public var title: String { self == .row ? L("Row") : self == .column ? L("Column") : L("Grid") }
}

/// A drop zone: dropping files on it converts them at once with its presets.
public struct DropTile: Codable, Equatable, Identifiable, Hashable, Sendable {
    public var id = UUID().uuidString
    public var name: String
    public var presets: [String]
    public var color = "#3B82F6"
    public init(name: String, presets: [String], color: String = "#3B82F6") { self.name = name; self.presets = presets; self.color = color }

    public static func problems(_ t: DropTile, among all: [DropTile]) -> [String] {
        var out: [String] = []
        if t.name.trimmingCharacters(in: .whitespaces).isEmpty { out.append(L("The drop zone needs a name.")) }
        if all.contains(where: { $0.id != t.id && $0.name.caseInsensitiveCompare(t.name) == .orderedSame }) { out.append(L("Another drop zone has that name.")) }
        if t.presets.isEmpty { out.append(L("Choose at least one preset.")) }
        return out
    }
}

/// A folder whose new pictures are converted with a preset.
public struct WatchFolder: Codable, Equatable, Identifiable, Hashable, Sendable {
    public var id = UUID().uuidString
    public var path: String
    public var preset: String
    public var enabled = true
    public init(path: String, preset: String) { self.path = path; self.preset = preset }
}

/// Size maths: what size the output gets, and how the picture is drawn into it.
public struct SizePlan: Equatable, Sendable {
    /// Output canvas in pixels.
    public var width: Int
    public var height: Int
    /// Where the (cropped, upright) picture is drawn in the canvas; may stick out for Fill.
    public var drawX: Double, drawY: Double, drawW: Double, drawH: Double
    /// Shrink only and the picture is already smaller.
    public var alreadySmaller = false
    /// Nothing changes size.
    public var unchanged: Bool
}

public enum ImageSizing {
    /// Pixels for a value in a unit (percent of the side, cm and inches by the picture's resolution).
    public static func pixels(_ v: Double, unit: SizeUnit, side: Double, dpi: Double) -> Double {
        switch unit {
        case .pixels: return v
        case .percent: return side * v / 100
        case .centimeters: return v / 2.54 * dpi
        case .inches: return v * dpi
        }
    }

    public static func plan(sourceW sw: Double, sourceH sh: Double, dpi: Double, preset p: ImagePreset, settings s: ImageSettings) -> SizePlan {
        let dpi = dpi > 0 ? dpi : 72
        var tw: Double, th: Double
        var fit = p.fit
        var smaller = false
        if !p.resize {
            tw = sw * p.scale / 100; th = sh * p.scale / 100; fit = .stretch
        } else if p.unit == .percent && fit != .stretch {
            // One value is used: the width box (or the height box when the width is blank).
            let pct = p.width > 0 ? p.width : p.height
            tw = sw * pct / 100; th = sh * pct / 100; fit = .stretch
        } else {
            tw = pixels(p.width, unit: p.unit, side: sw, dpi: dpi)
            th = pixels(p.height, unit: p.unit, side: sh, dpi: dpi)
            if tw <= 0 && th <= 0 { tw = sw; th = sh }
            else if tw <= 0 { tw = sw * th / sh; if fit == .letterbox || fit == .fill { fit = .stretch } }
            else if th <= 0 { th = sh * tw / sw; if fit == .letterbox || fit == .fill { fit = .stretch } }
            else if s.ignoreOrientation && (sw < sh) != (tw < th) && sw != sh { swap(&tw, &th) }
            if s.shrinkOnly {
                let grows: Bool
                switch fit {
                case .fit, .letterbox: grows = min(tw / sw, th / sh) > 1
                case .fill: grows = max(tw / sw, th / sh) > 1
                case .stretch: grows = tw > sw || th > sh
                }
                if grows { smaller = true }
            }
        }
        var w: Double, h: Double, dx = 0.0, dy = 0.0, dw: Double, dh: Double
        switch fit {
        case .fit:
            let k = min(tw / sw, th / sh); w = sw * k; h = sh * k; dw = w; dh = h
        case .fill:
            let k = max(tw / sw, th / sh); w = tw; h = th; dw = sw * k; dh = sh * k; dx = (w - dw) / 2; dy = (h - dh) / 2
        case .stretch:
            w = tw; h = th; dw = w; dh = h
        case .letterbox:
            let k = min(tw / sw, th / sh); w = tw; h = th; dw = sw * k; dh = sh * k; dx = (w - dw) / 2; dy = (h - dh) / 2
        }
        if smaller { w = sw; h = sh; dx = 0; dy = 0; dw = sw; dh = sh }
        if s.maxLongSide > 0, max(w, h) > Double(s.maxLongSide) {
            let k = Double(s.maxLongSide) / max(w, h)
            w *= k; h *= k; dx *= k; dy *= k; dw *= k; dh *= k
        }
        if s.powerOfTwo {
            var side = 1.0
            while side * 2 <= max(w, h) { side *= 2 }
            let kx = side / w, ky = side / h
            w = side; h = side; dx *= kx; dy *= ky; dw *= kx; dh *= ky
        }
        let W = max(1, Int(w.rounded())), H = max(1, Int(h.rounded()))
        return SizePlan(width: W, height: H, drawX: dx, drawY: dy, drawW: dw, drawH: dh, alreadySmaller: smaller,
                        unchanged: W == Int(sw.rounded()) && H == Int(sh.rounded()) && dx == 0 && dy == 0)
    }

    /// Steps of the scale slider.
    public static let scaleSteps: [Double] = [7.5, 12.5, 25, 50, 75, 100, 125, 150, 175, 200, 300, 400, 600, 800, 1200, 1600]
    public static func snap(_ v: Double) -> Double { scaleSteps.min { abs($0 - v) < abs($1 - v) } ?? 100 }

    /// Standard icon sizes for ICNS (square, at most 1024).
    public static func icnsSide(_ side: Int) -> Int { [16, 32, 64, 128, 256, 512, 1024].last { $0 <= max(16, side) } ?? 16 }
}

/// The output file name: `%1` original name, `%2` size name, `%3`/`%4` chosen width and height, `%5`/`%6` actual
/// width and height. A `/` makes subfolders; characters names can't hold become `_`.
public enum NameFormat {
    public static let tokens: [(token: String, meaning: String)] = [
        ("%1", L("Original name")), ("%2", L("Size name (preset)")), ("%3", L("Chosen width")), ("%4", L("Chosen height")),
        ("%5", L("Actual width")), ("%6", L("Actual height")),
    ]

    public static func make(_ pattern: String, original: String, sizeName: String, chosenW: String, chosenH: String, actualW: Int, actualH: Int) -> String {
        var out = ""
        let a = Array(pattern.isEmpty ? "%1" : pattern)
        var i = 0
        while i < a.count {
            if a[i] == "%", i + 1 < a.count, let n = a[i + 1].wholeNumberValue, (1...6).contains(n) {
                switch n {
                case 1: out += original
                case 2: out += sizeName
                case 3: out += chosenW
                case 4: out += chosenH
                case 5: out += String(actualW)
                default: out += String(actualH)
                }
                i += 2
            } else { out.append(a[i]); i += 1 }
        }
        // Each folder part: forbidden characters become _, no empty parts, no leading dots.
        let parts = out.split(separator: "/", omittingEmptySubsequences: true).map { part -> String in
            var p = String(part).replacingOccurrences(of: ":", with: "_").trimmingCharacters(in: .whitespaces)
            while p.hasPrefix(".") { p.removeFirst() }
            return p
        }.filter { !$0.isEmpty }
        return parts.isEmpty ? original : parts.joined(separator: "/")
    }
}

/// Output path templates for presets: `{folder}`, `{name}`, `{ext}`, `{outext}`, `{parent1}`…`{parent9}`,
/// `{documents}`, `{pictures}`, `{music}`, `{movies}`, `{desktop}`, `{page}`, `{pages}`, `{date:yyyy-MM-dd}`. A token
/// written in capitals gives the value in capitals. Missing folders are created.
public enum OutputTemplate {
    public static let tokens: [(token: String, meaning: String)] = [
        ("{folder}", L("The original's folder")), ("{name}", L("The original's name without extension")),
        ("{ext}", L("The original's extension")), ("{outext}", L("The new extension")),
        ("{parent1}", L("Name of the folder holding the original ({parent2}: the one above…)")),
        ("{documents}", L("Your Documents folder")), ("{pictures}", L("Your Pictures folder")), ("{desktop}", L("Your Desktop")),
        ("{music}", L("Your Music folder")), ("{movies}", L("Your Movies folder")),
        ("{page}", L("Page or frame number")), ("{pages}", L("Number of pages")), ("{date:yyyy-MM-dd}", L("Today, in the format you give")),
        ("{preset}", L("The preset's name")),
    ]

    public struct Values {
        public var input: URL
        public var outExt: String
        public var page = 0, pages = 0
        public var preset = ""
        public var date = Date()
        public var home = NSHomeDirectory()
        public init(input: URL, outExt: String, page: Int = 0, pages: Int = 0, preset: String = "", date: Date = Date(), home: String = NSHomeDirectory()) {
            self.input = input; self.outExt = outExt; self.page = page; self.pages = pages; self.preset = preset; self.date = date; self.home = home
        }
    }

    /// The full output path, or nil when the template can't be used.
    public static func resolve(_ t: String, _ v: Values) -> String? {
        var out = ""
        var rest = t[...]
        while let open = rest.firstIndex(of: "{") {
            out += rest[..<open]
            guard let close = rest[open...].firstIndex(of: "}") else { return nil }
            let token = String(rest[rest.index(after: open)..<close])
            guard let value = value(token, v) else { return nil }
            out += value
            rest = rest[rest.index(after: close)...]
        }
        out += rest
        let parts = out.split(separator: "/", omittingEmptySubsequences: true).map { $0.replacingOccurrences(of: ":", with: "_") }
        guard !parts.isEmpty, let last = parts.last, !last.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        let joined = parts.joined(separator: "/")
        return out.hasPrefix("/") ? "/" + joined : (v.input.deletingLastPathComponent().path + "/" + joined)
    }

    static func value(_ token: String, _ v: Values) -> String? {
        let upper = token == token.uppercased() && token.lowercased() != token
        let t = token.lowercased()
        var s: String?
        let input = v.input
        switch t {
        case "folder": s = input.deletingLastPathComponent().path
        case "name": s = input.deletingPathExtension().lastPathComponent
        case "ext": s = input.pathExtension
        case "outext": s = v.outExt
        case "documents": s = v.home + "/Documents"
        case "pictures": s = v.home + "/Pictures"
        case "music": s = v.home + "/Music"
        case "movies": s = v.home + "/Movies"
        case "desktop": s = v.home + "/Desktop"
        case "page": s = String(v.page)
        case "pages": s = String(v.pages)
        case "preset": s = v.preset
        default:
            if t.hasPrefix("parent"), let n = Int(t.dropFirst(6)), (1...9).contains(n) {
                var u = input.deletingLastPathComponent()
                for _ in 1..<n { u = u.deletingLastPathComponent() }
                s = u.lastPathComponent
            } else if t.hasPrefix("date:") {
                let f = DateFormatter()
                f.dateFormat = String(token.dropFirst(5))
                s = f.string(from: v.date).replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: ".")
            }
        }
        guard let value = s else { return nil }
        return upper ? value.uppercased() : value
    }

    /// Why a template can't be used, or nil.
    public static func problem(_ t: String) -> String? {
        let sample = Values(input: URL(fileURLWithPath: "/Users/me/Pictures/Trip/photo.heic"), outExt: "jpg")
        guard let r = resolve(t, sample) else {
            return L("The output template has an unknown {token} or a missing }.")
        }
        if !t.lowercased().contains("{name}") && !t.lowercased().contains("{page}") {
            return L("The output template needs {name}, or every file would get the same name.")
        }
        if r.hasSuffix("/") { return L("The output template must end in a file name.") }
        return nil
    }
}
