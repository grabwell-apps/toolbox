import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

/// What macOS can read and write on this Mac.
public enum ImageCodecs {
    public static let writable: Set<String> = Set((CGImageDestinationCopyTypeIdentifiers() as? [String]) ?? [])
    public static let readable: Set<String> = Set((CGImageSourceCopyTypeIdentifiers() as? [String]) ?? [])

    public static func canWrite(_ f: ImageFormat) -> Bool {
        switch f {
        case .same, .pdf, .dataURI: return true
        default: return f.uti.map { writable.contains($0) } ?? false
        }
    }

    /// Does ImageIO write ZIP (Deflate) TIFF on this Mac? Tried once on a tiny picture in memory.
    public static let tiffDeflateWorks: Bool = {
        guard let ctx = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), let img = ctx.makeImage() else { return false }
        let d = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(d, "public.tiff" as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(dest, img, [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFCompression: 8]] as CFDictionary)
        guard CGImageDestinationFinalize(dest), let src = CGImageSourceCreateWithData(d, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let t = p[kCGImagePropertyTIFFDictionary] as? [CFString: Any] else { return false }
        return (t[kCGImagePropertyTIFFCompression] as? Int) == 8
    }()

    /// TIFF compressions offered: CCITT fax codes only fit 1-bit pictures, which conversion never makes.
    public static var tiffCompressions: [TIFFCompression] { TIFFCompression.allCases.filter { $0 != .deflate || tiffDeflateWorks } }

    /// Formats offered in menus: what this Mac writes.
    public static var outputFormats: [ImageFormat] { ImageFormat.allCases.filter(canWrite) }

    /// Can macOS decode this file as a picture (or is it a PDF we render)? Nil = yes, else the reason.
    public static func readProblem(_ url: URL) -> String? {
        var dir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &dir) else { return L("The file isn't there any more. Add it again.") }
        if dir.boolValue { return L("It is a folder.") }
        if url.pathExtension.lowercased() == "pdf" { return nil }
        // The contents decide, not the extension (a renamed or damaged file is caught here, before the job).
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(src) > 0,
              let type = CGImageSourceGetType(src) as String?, readable.contains(type) else {
            return L("macOS can't read this kind of file as a picture.")
        }
        return nil
    }

    public static func isImage(_ url: URL) -> Bool {
        if url.pathExtension.lowercased() == "pdf" { return false }
        guard let t = UTType(filenameExtension: url.pathExtension) else { return false }
        return t.conforms(to: .image)
    }
}

/// File operations a job needs on originals (the app sends them through its gateway).
public struct ImageFileOps: Sendable {
    public var trash: @Sendable (URL) throws -> Void
    public var remove: @Sendable (URL) throws -> Void
    public init(trash: @escaping @Sendable (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) },
                remove: @escaping @Sendable (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) }) {
        self.trash = trash; self.remove = remove
    }
}

/// One run of the resize and convert tool.
public struct ImageJob: Sendable {
    public var preset: ImagePreset
    public var settings: ImageSettings
    /// Where results go when the destination is a folder (or was asked); nil = next to each original.
    public var folder: URL?
    public var ops = ImageFileOps()
    public var now = Date()
    public init(preset: ImagePreset, settings: ImageSettings, folder: URL? = nil, ops: ImageFileOps = ImageFileOps(), now: Date = Date()) {
        self.preset = preset; self.settings = settings; self.folder = folder; self.ops = ops; self.now = now
    }
}

public struct ImageResult: Sendable, Equatable {
    public enum Status: Sendable, Equatable { case done, copied, skipped, failed, cancelled }
    public var input: URL
    public var outputs: [URL] = []
    public var status: Status
    /// The reason for skipped and failed files, or a note (written as JPEG because…).
    public var message = ""
    public init(input: URL, outputs: [URL] = [], status: Status, message: String = "") {
        self.input = input; self.outputs = outputs; self.status = status; self.message = message
    }
}

public struct ImageError: Error, LocalizedError, Sendable {
    public var message: String
    public init(_ m: String) { message = m }
    public var errorDescription: String? { message }

    static func from(_ error: Error) -> ImageError {
        if let e = error as? ImageError { return e }
        let ns = error as NSError
        let posix = (ns.userInfo[NSUnderlyingErrorKey] as? NSError)?.code ?? (ns.domain == NSPOSIXErrorDomain ? ns.code : 0)
        if ns.code == NSFileWriteOutOfSpaceError || posix == Int(ENOSPC) { return ImageError(L("There is no space left on the destination disk.")) }
        if ns.code == NSFileWriteNoPermissionError || posix == Int(EACCES) || posix == Int(EPERM) { return ImageError(L("You don't have permission to write in the destination folder.")) }
        if ns.code == NSFileWriteVolumeReadOnlyError || posix == Int(EROFS) { return ImageError(L("The destination disk is read-only.")) }
        if ns.code == NSFileNoSuchFileError || ns.code == NSFileReadNoSuchFileError || posix == Int(ENOENT) { return ImageError(L("The file isn't there any more. Add it again.")) }
        return ImageError(Lf(L("Something unexpected went wrong: %@"), ns.localizedDescription))
    }
}

public enum ImageProcessor {
    /// The format a result is written in, and a note when it isn't the one asked for.
    public static func outputFormat(for input: URL, preset: ImagePreset, settings: ImageSettings) -> (ImageFormat, String?) {
        let inFormat = ImageFormat.of(extension: input.pathExtension)
        if input.pathExtension.lowercased() == "pdf" {
            let f = preset.format == .same || preset.format == .pdf ? ImageFormat.png : preset.format
            return (f, nil)
        }
        let wanted = preset.format == .same ? (inFormat ?? .png) : preset.format
        if ImageCodecs.canWrite(wanted) { return (wanted, nil) }
        let fb = ImageCodecs.canWrite(settings.fallbackFormat) && settings.fallbackFormat != .same ? settings.fallbackFormat : .png
        return (fb, Lf(L("Written as %@ because this Mac can't write %@."), fb.title, wanted.title))
    }

    /// The extension for a result: the original's when the format accepts it, otherwise the format's default.
    public static func outputExtension(_ f: ImageFormat, input: URL, settings: ImageSettings) -> String {
        let inExt = input.pathExtension.lowercased()
        if f.extensions.contains(inExt) { return input.pathExtension }
        switch f {
        case .jpeg: return settings.jpegExtension == "jpeg" ? "jpeg" : "jpg"
        case .heic: return settings.heicExtension == "heif" ? "heif" : "heic"
        default: return f.extensions.first ?? "png"
        }
    }

    /// Where a result goes (before making the name unique).
    public static func outputURL(input: URL, base: URL?, job: ImageJob, ext: String, actualW: Int, actualH: Int, page: Int = 0, pages: Int = 0) throws -> URL {
        let s = job.settings, p = job.preset
        if !p.outputTemplate.isEmpty {
            guard let path = OutputTemplate.resolve(p.outputTemplate, .init(input: input, outExt: ext, page: page, pages: pages, preset: p.name, date: job.now)) else {
                throw ImageError(L("The preset's output template can't be used for this file."))
            }
            return URL(fileURLWithPath: path + (path.lowercased().hasSuffix("." + ext.lowercased()) ? "" : "." + ext))
        }
        var folder = job.folder ?? input.deletingLastPathComponent()
        if let base, job.folder != nil, s.keepSubfolders {
            // Keep the structure below the folder that was added (optionally with that folder itself).
            let root = s.includeTopFolder ? base.deletingLastPathComponent() : base
            let rel = input.deletingLastPathComponent().path.dropFirst(root.path.count).split(separator: "/")
            for part in rel { folder.appendPathComponent(String(part)) }
        }
        let original = input.deletingPathExtension().lastPathComponent
        var name: String
        if s.replaceOriginals {
            name = original
        } else {
            let sizeName = p.resize ? p.name : (p.folder.last ?? p.name)
            let cw = p.width == 0 ? L("auto") : ImagePreset.num(p.width), ch = p.height == 0 ? L("auto") : ImagePreset.num(p.height)
            name = NameFormat.make(s.namePattern, original: original, sizeName: sizeName, chosenW: cw, chosenH: ch, actualW: actualW, actualH: actualH)
            if s.addPresetName && !s.namePattern.contains("%2") { name += " (\(p.name))" }
        }
        if pages > 1 { name += " " + Lf(L("%d of %d"), page, pages) }
        return folder.appendingPathComponent(name + "." + ext)
    }

    // MARK: One file

    public static func process(_ input: URL, base: URL? = nil, job: ImageJob, cancelled: () -> Bool = { false }) -> ImageResult {
        if let problem = ImageCodecs.readProblem(input) { return ImageResult(input: input, status: .skipped, message: problem) }
        do {
            if input.pathExtension.lowercased() == "pdf" { return try pdfToImages(input, base: base, job: job, cancelled: cancelled) }
            return try processImage(input, base: base, job: job, cancelled: cancelled)
        } catch {
            return ImageResult(input: input, status: cancelled() ? .cancelled : .failed, message: ImageError.from(error).message)
        }
    }

    static func needsPixels(_ job: ImageJob) -> Bool {
        let s = job.settings, p = job.preset
        return p.rotation != .none || p.flipHorizontal || p.flipVertical || !s.crop.isEmpty || s.removeBackground || !s.filters.isEmpty
            || s.colorSwap != nil || s.metadata != .keep || !s.metadataEdit.isEmpty || s.targetKB > 0 || s.powerOfTwo
            || s.look != .none || s.bitDepth != .asSource || s.colorHandling != .keep
    }

    static func processImage(_ input: URL, base: URL?, job: ImageJob, cancelled: () -> Bool) throws -> ImageResult {
        guard let src = CGImageSourceCreateWithURL(input as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            throw ImageError(L("macOS can't read this kind of file as a picture."))
        }
        let count = CGImageSourceGetCount(src)
        guard count > 0 else { throw ImageError(L("The file holds no picture.")) }
        let props = (CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]) ?? [:]
        let (format, note) = outputFormat(for: input, preset: job.preset, settings: job.settings)
        let ext = outputExtension(format, input: input, settings: job.settings)
        let (w, h) = uprightSize(props)
        let dpi = (props[kCGImagePropertyDPIWidth] as? Double) ?? 72
        var plan = ImageSizing.plan(sourceW: Double(w), sourceH: Double(h), dpi: dpi, preset: job.preset, settings: job.settings)
        var outW = plan.width, outH = plan.height
        if [.ico, .icns].contains(format) {
            let side = format == .ico ? min(256, max(outW, outH)) : ImageSizing.icnsSide(max(outW, outH))
            let k = Double(side) / Double(max(outW, outH))
            plan.drawW = plan.drawW * k; plan.drawH = plan.drawH * k
            plan.drawX = (Double(side) - plan.drawW) / 2; plan.drawY = (Double(side) - plan.drawH) / 2
            outW = side; outH = side; plan.unchanged = false
        }
        plan.width = outW; plan.height = outH
        let inFormat = ImageFormat.of(extension: input.pathExtension)
        // Shrink only: the picture is already smaller.
        if plan.alreadySmaller && job.preset.resize && job.settings.shrinkSkip == .skip {
            return ImageResult(input: input, status: .skipped, message: L("Already smaller than the chosen size (shrink only)."))
        }
        let target = try outputURL(input: input, base: base, job: job, ext: ext, actualW: outW, actualH: outH)
        let copyOnly = plan.unchanged && inFormat == format && !needsPixels(job) && count == 1
        let (gain, gainNote) = copyOnly ? (nil, nil) : gainMapPlan(src, props: props, plan: plan, format: format, job: job)
        let first = plan.alreadySmaller ? L("Already smaller than the chosen size: copied unchanged.") : note
        let joined = [first, gainNote].compactMap { $0 }.joined(separator: " ")
        return try write(input: input, target: target, job: job, note: joined.isEmpty ? nil : joined) { tmp in
            if copyOnly {
                try FileManager.default.copyItem(at: input, to: tmp)
                return
            }
            try encode(src: src, count: count, plan: plan, format: format, props: props, job: job, to: tmp, cancelled: cancelled, gain: gain)
        }
    }

    /// HDR photos keep their gain map when the result shows the whole picture upright and unchanged in colour (and no
    /// 8-bit depth is forced); otherwise the job says it was left out.
    static func gainMapPlan(_ src: CGImageSource, props: [CFString: Any], plan: SizePlan, format: ImageFormat, job: ImageJob) -> ([CFString: Any]?, String?) {
        guard [.heic, .jpeg].contains(format), let info = GainMap.read(src) else { return (nil, nil) }
        let s = job.settings, p = job.preset
        let w = props[kCGImagePropertyPixelWidth] as? Int ?? 0, h = props[kCGImagePropertyPixelHeight] as? Int ?? 0
        let whole = s.crop.isEmpty && p.rotation == .none && !p.flipHorizontal && !p.flipVertical && !s.removeBackground && s.colorSwap == nil
            && s.filters.isEmpty && s.look == .none && s.colorHandling != .grey && s.bitDepth != .eight
            && (props[kCGImagePropertyOrientation] as? Int ?? 1) == 1
            && plan.drawX.magnitude < 0.5 && plan.drawY.magnitude < 0.5
            && abs(plan.drawW - Double(plan.width)) < 0.5 && abs(plan.drawH - Double(plan.height)) < 0.5
        if whole, let g = GainMap.scaled(info, fromW: w, fromH: h, toW: plan.width, toH: plan.height) { return (g, nil) }
        return (nil, L("The HDR brightness map was left out (the picture was cropped, turned, recoloured or forced to 8 bits)."))
    }

    /// Writes through a hidden temporary file in the destination, then moves it into place; handles the original
    /// (replace, archive, Trash) and the dates. A failure leaves no partial file.
    static func write(input: URL, target: URL, job: ImageJob, note: String?, make: (URL) throws -> Void) throws -> ImageResult {
        let fm = FileManager.default
        let folder = target.deletingLastPathComponent()
        do { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
        catch { throw ImageError(Lf(L("The folder %@ can't be created."), folder.lastPathComponent)) }
        let tmp = folder.appendingPathComponent(".\(UUID().uuidString).partial")
        defer { try? fm.removeItem(at: tmp) }
        try make(tmp)
        if let fat = try? folder.resourceValues(forKeys: [.volumeLocalizedFormatDescriptionKey]).volumeLocalizedFormatDescription,
           fat.contains("FAT") || fat.contains("MS-DOS"),
           let size = try? tmp.resourceValues(forKeys: [.fileSizeKey]).fileSize, size >= 4_294_967_295 {
            throw ImageError(L("The result is 4 GB or larger, which the destination disk (FAT) can't hold."))
        }
        let s = job.settings
        let handling = job.preset.afterSuccess ?? (s.replaceOriginals ? .trash : s.afterSuccess)
        var final = target
        var message = note ?? ""
        let samePath = target.standardizedFileURL.path == input.standardizedFileURL.path
        if s.replaceOriginals {
            if target.pathExtension.lowercased() != input.pathExtension.lowercased() {
                message = [message, Lf(L("Saved as %@ (the real extension of its format)."), target.lastPathComponent)].filter { !$0.isEmpty }.joined(separator: " ")
            }
        }
        // The original is set aside first when the result takes its place (same name and format).
        if samePath && handling != .keep {
            try handleOriginal(input, handling, job: job)
        } else if fm.fileExists(atPath: target.path) {
            final = UniqueName.file(target.lastPathComponent, in: folder)
        }
        try fm.moveItem(at: tmp, to: final)
        if s.keepDates, let a = try? fm.attributesOfItem(atPath: input.path) {
            var set: [FileAttributeKey: Any] = [:]
            if let m = a[.modificationDate] { set[.modificationDate] = m }
            if let c = a[.creationDate] { set[.creationDate] = c }
            try? fm.setAttributes(set, ofItemAtPath: final.path)
        } else if samePath == false {
            try? fm.setAttributes([.modificationDate: job.now, .creationDate: job.now], ofItemAtPath: final.path)
        }
        if !(samePath && handling != .keep) && handling != .keep {
            do { try handleOriginal(input, handling, job: job) }
            catch { message = [message, Lf(L("The original couldn't be moved: %@"), ImageError.from(error).message)].filter { !$0.isEmpty }.joined(separator: " ") }
        }
        let copied = note?.contains(L("copied unchanged")) == true
        return ImageResult(input: input, outputs: [final], status: copied ? .copied : .done, message: message)
    }

    static func handleOriginal(_ input: URL, _ h: OriginalHandling, job: ImageJob) throws {
        let fm = FileManager.default
        switch h {
        case .keep: return
        case .trash: try job.ops.trash(input)
        case .delete: try job.ops.remove(input)
        case .archive, .moveToFolder:
            let folder = h == .archive ? input.deletingLastPathComponent().appendingPathComponent(L("Conversion Archives"))
                : URL(fileURLWithPath: (job.settings.afterSuccessFolder as NSString).expandingTildeInPath)
            guard h == .archive || !job.settings.afterSuccessFolder.isEmpty else { throw ImageError(L("No folder is chosen for originals.")) }
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try fm.moveItem(at: input, to: UniqueName.file(input.lastPathComponent, in: folder))
        }
    }

    /// Width and height as the picture is shown (orientations 5–8 swap them).
    static func uprightSize(_ props: [CFString: Any]) -> (Int, Int) {
        let w = props[kCGImagePropertyPixelWidth] as? Int ?? 0, h = props[kCGImagePropertyPixelHeight] as? Int ?? 0
        let o = props[kCGImagePropertyOrientation] as? Int ?? 1
        return o >= 5 && o <= 8 ? (h, w) : (w, h)
    }

    // MARK: Pixels

    /// The upright picture of one frame.
    static func uprightImage(_ src: CGImageSource, _ i: Int, props: [CFString: Any]) -> CGImage? {
        let o = props[kCGImagePropertyOrientation] as? Int ?? 1
        if o == 1, let img = CGImageSourceCreateImageAtIndex(src, i, nil) { return img }
        let (w, h) = uprightSize(props)
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                     kCGImageSourceThumbnailMaxPixelSize: max(w, h, 1), kCGImageSourceShouldCacheImmediately: true]
        return CGImageSourceCreateThumbnailAtIndex(src, i, opts as CFDictionary)
    }

    static func context(_ w: Int, _ h: Int, like img: CGImage?, sixteen: Bool, depth: BitDepth = .asSource, colors: ColorHandling = .keep) -> CGContext? {
        var space = img?.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        if !space.supportsOutput || space.model != .rgb { space = CGColorSpace(name: CGColorSpace.sRGB)! }
        if colors == .sRGB { space = CGColorSpace(name: CGColorSpace.sRGB)! }
        if colors == .displayP3 { space = CGColorSpace(name: CGColorSpace.displayP3)! }
        var bits = sixteen || (img?.bitsPerComponent ?? 8) > 8 ? 16 : 8
        if depth == .eight { bits = 8 } else if depth == .sixteen { bits = 16 }
        if colors == .grey {
            // Grey bitmaps hold no transparency: the caller fills the background first.
            return CGContext(data: nil, width: w, height: h, bitsPerComponent: bits, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!,
                             bitmapInfo: CGImageAlphaInfo.none.rawValue)
                ?? CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        }
        let info = CGImageAlphaInfo.premultipliedLast.rawValue
        return CGContext(data: nil, width: w, height: h, bitsPerComponent: bits, bytesPerRow: 0, space: space, bitmapInfo: info)
            ?? CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    static func rotate(_ img: CGImage, _ r: ImageRotation, flipH: Bool, flipV: Bool) -> CGImage {
        guard r != .none || flipH || flipV else { return img }
        let w = img.width, h = img.height
        let swapSides = r == .left || r == .right
        let W = swapSides ? h : w, H = swapSides ? w : h
        guard let ctx = context(W, H, like: img, sixteen: false) else { return img }
        ctx.translateBy(x: CGFloat(W) / 2, y: CGFloat(H) / 2)
        switch r {
        case .left: ctx.rotate(by: .pi / 2)
        case .right: ctx.rotate(by: -.pi / 2)
        case .half: ctx.rotate(by: .pi)
        case .none: break
        }
        ctx.scaleBy(x: flipH ? -1 : 1, y: flipV ? -1 : 1)
        ctx.draw(img, in: CGRect(x: -CGFloat(w) / 2, y: -CGFloat(h) / 2, width: CGFloat(w), height: CGFloat(h)))
        return ctx.makeImage() ?? img
    }

    static func crop(_ img: CGImage, _ c: CropRect) -> CGImage {
        guard !c.isEmpty else { return img }
        let r = CGRect(x: c.x, y: c.y, width: c.width, height: c.height).intersection(CGRect(x: 0, y: 0, width: img.width, height: img.height))
        guard !r.isEmpty else { return img }
        return img.cropping(to: r.integral) ?? img
    }

    static let ci = CIContext(options: [.cacheIntermediates: false])

    static func applyFilters(_ img: CGImage, _ steps: [FilterStep], look: ImageLook = .none) -> CGImage {
        guard !steps.isEmpty || look != .none else { return img }
        var im = CIImage(cgImage: img)
        let extent = im.extent
        if let name = look.filterName { im = im.applyingFilter(name) }
        for s in steps {
            let a = s.amount
            switch s.kind {
            case .mono: im = im.applyingFilter("CIPhotoEffectMono")
            case .sepia: im = im.applyingFilter("CISepiaTone", parameters: [kCIInputIntensityKey: a])
            case .invert: im = im.applyingFilter("CIColorInvert")
            case .blur: im = im.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: a]).cropped(to: extent)
            case .sharpen: im = im.applyingFilter("CISharpenLuminance", parameters: [kCIInputSharpnessKey: a])
            case .exposure: im = im.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: a])
            case .saturation: im = im.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: a])
            case .vignette: im = im.applyingFilter("CIVignette", parameters: [kCIInputIntensityKey: a, kCIInputRadiusKey: 1.0])
            case .noiseReduction: im = im.applyingFilter("CINoiseReduction", parameters: ["inputNoiseLevel": a, "inputSharpness": 0.4])
            case .pixellate: im = im.applyingFilter("CIPixellate", parameters: [kCIInputScaleKey: a, kCIInputCenterKey: CIVector(x: 0, y: 0)]).cropped(to: extent)
            case .posterize: im = im.applyingFilter("CIColorPosterize", parameters: ["inputLevels": a])
            case .brightness: im = im.applyingFilter("CIColorControls", parameters: [kCIInputBrightnessKey: a])
            case .contrast: im = im.applyingFilter("CIColorControls", parameters: [kCIInputContrastKey: a])
            case .gamma: im = im.applyingFilter("CIGammaAdjust", parameters: ["inputPower": 1 / max(a, 0.01)])
            case .hue: im = im.applyingFilter("CIHueAdjust", parameters: [kCIInputAngleKey: a * .pi / 180])
            case .vibrance: im = im.applyingFilter("CIVibrance", parameters: ["inputAmount": a])
            case .temperature: im = im.applyingFilter("CITemperatureAndTint", parameters: ["inputNeutral": CIVector(x: 6500, y: 0), "inputTargetNeutral": CIVector(x: a, y: 0)])
            case .tint: im = im.applyingFilter("CITemperatureAndTint", parameters: ["inputNeutral": CIVector(x: 6500, y: 0), "inputTargetNeutral": CIVector(x: 6500, y: a)])
            case .highlights: im = im.applyingFilter("CIHighlightShadowAdjust", parameters: ["inputHighlightAmount": a])
            case .shadows: im = im.applyingFilter("CIHighlightShadowAdjust", parameters: ["inputShadowAmount": a])
            case .bloom: im = im.clampedToExtent().applyingFilter("CIBloom", parameters: [kCIInputIntensityKey: a, kCIInputRadiusKey: 10]).cropped(to: extent)
            }
        }
        return ci.createCGImage(im, from: extent, format: .RGBA8, colorSpace: img.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)) ?? img
    }

    /// Replaces pixels close to one colour (tolerance 0–100) by another (may be transparent).
    static func swapColor(_ img: CGImage, _ s: ColorSwap) -> CGImage {
        let w = img.width, h = img.height
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = ctx.data else { return img }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        let from = HexColor.components(s.from), to = HexColor.components(s.to)
        let limit = s.tolerance / 100 * 441.7
        let p = data.bindMemory(to: UInt8.self, capacity: w * h * 4)
        let ta = to.a
        for i in 0..<(w * h) {
            let a = Double(p[i * 4 + 3]) / 255
            guard a > 0 else { continue }
            let r = Double(p[i * 4]) / a, g = Double(p[i * 4 + 1]) / a, b = Double(p[i * 4 + 2]) / a
            let d = ((r - from.r * 255) * (r - from.r * 255) + (g - from.g * 255) * (g - from.g * 255) + (b - from.b * 255) * (b - from.b * 255)).squareRoot()
            if d <= limit {
                p[i * 4] = UInt8(to.r * 255 * ta); p[i * 4 + 1] = UInt8(to.g * 255 * ta); p[i * 4 + 2] = UInt8(to.b * 255 * ta); p[i * 4 + 3] = UInt8(ta * 255)
            }
        }
        return ctx.makeImage() ?? img
    }

    /// Cuts the subject out (Vision's foreground mask); the rest becomes transparent.
    static func removeBackground(_ img: CGImage) throws -> CGImage {
        let handler = VNImageRequestHandler(cgImage: img, options: [:])
        let req = VNGenerateForegroundInstanceMaskRequest()
        try handler.perform([req])
        guard let obs = req.results?.first, !obs.allInstances.isEmpty else { throw ImageError(L("No subject was found to keep.")) }
        let buffer = try obs.generateMaskedImage(ofInstances: obs.allInstances, from: handler, croppedToInstancesExtent: false)
        let im = CIImage(cvPixelBuffer: buffer)
        guard let out = ci.createCGImage(im, from: im.extent) else { throw ImageError(L("The background couldn't be removed.")) }
        return out
    }

    static func prepare(_ base: CGImage, job: ImageJob) throws -> CGImage {
        var img = crop(base, job.settings.crop)
        img = rotate(img, job.preset.rotation, flipH: job.preset.flipHorizontal, flipV: job.preset.flipVertical)
        if job.settings.removeBackground { img = try removeBackground(img) }
        if let s = job.settings.colorSwap { img = swapColor(img, s) }
        return applyFilters(img, job.settings.filters, look: job.settings.look)
    }

    /// The colour changes of a job (replace a colour, look, filters) on a small picture, for the live preview.
    public static func previewAdjustments(_ img: CGImage, settings: ImageSettings) -> CGImage {
        var out = img
        if let s = settings.colorSwap { out = swapColor(out, s) }
        return applyFilters(out, settings.filters, look: settings.look)
    }

    /// Draws a prepared picture into the output canvas.
    static func render(_ img: CGImage, plan: SizePlan, format: ImageFormat, job: ImageJob) -> CGImage? {
        // Size maths ran on the original; crops and rotations change the source, so plan again on what is drawn.
        var p = plan
        if !job.settings.crop.isEmpty || job.preset.rotation == .left || job.preset.rotation == .right {
            p = ImageSizing.plan(sourceW: Double(img.width), sourceH: Double(img.height), dpi: 72, preset: job.preset, settings: job.settings)
            if [.ico, .icns].contains(format) {
                let side = plan.width
                let k = Double(side) / Double(max(p.width, p.height))
                p.drawW *= k; p.drawH *= k; p.drawX = (Double(side) - p.drawW) / 2; p.drawY = (Double(side) - p.drawH) / 2
                p.width = side; p.height = side
            }
        }
        guard let ctx = context(p.width, p.height, like: img, sixteen: false, depth: job.settings.bitDepth, colors: job.settings.colorHandling) else { return nil }
        let full = CGRect(x: 0, y: 0, width: p.width, height: p.height)
        if !format.holdsAlpha || job.settings.colorHandling == .grey {
            ctx.setFillColor(HexColor.cgColor(job.settings.background)); ctx.fill(full)
        }
        if job.preset.resize && job.preset.fit == .letterbox && p.drawW < Double(p.width) + 0.5 && !(p.drawX == 0 && p.drawY == 0) {
            ctx.setFillColor(HexColor.cgColor(job.settings.letterboxColor)); ctx.fill(full)
        }
        ctx.interpolationQuality = .high
        // Core Graphics counts y from the bottom.
        ctx.draw(img, in: CGRect(x: p.drawX, y: Double(p.height) - p.drawY - p.drawH, width: p.drawW, height: p.drawH))
        return ctx.makeImage()
    }

    // MARK: Encoding

    static func properties(_ src: [CFString: Any], format: ImageFormat, job: ImageJob, quality: Int) -> [CFString: Any] {
        let s = job.settings
        var out: [CFString: Any] = [:]
        switch s.metadata {
        case .keep:
            out = src
            out.removeValue(forKey: kCGImagePropertyPixelWidth); out.removeValue(forKey: kCGImagePropertyPixelHeight)
            if !s.keepLocation { out.removeValue(forKey: kCGImagePropertyGPSDictionary) }
        case .stripPrivate:
            for k in [kCGImagePropertyDPIWidth, kCGImagePropertyDPIHeight, kCGImagePropertyColorModel, kCGImagePropertyProfileName] { if let v = src[k] { out[k] = v } }
            if s.keepLocation, let g = src[kCGImagePropertyGPSDictionary] { out[kCGImagePropertyGPSDictionary] = g }
        case .stripAll: break
        }
        // The written pixels decide depth and colours (a copied "8 bits" or "RGB" would undo the choice).
        out.removeValue(forKey: kCGImagePropertyDepth)
        if s.colorHandling != .keep { out.removeValue(forKey: kCGImagePropertyColorModel); out.removeValue(forKey: kCGImagePropertyProfileName) }
        // Pixels are drawn upright.
        out[kCGImagePropertyOrientation] = 1
        if var tiff = out[kCGImagePropertyTIFFDictionary] as? [CFString: Any] { tiff[kCGImagePropertyTIFFOrientation] = 1; out[kCGImagePropertyTIFFDictionary] = tiff }
        if format.isLossy { out[kCGImageDestinationLossyCompressionQuality] = Double(max(1, min(100, quality))) / 100 }
        if format == .png, s.pngInterlace != .standard {
            var png = (out[kCGImagePropertyPNGDictionary] as? [CFString: Any]) ?? [:]
            png[kCGImagePropertyPNGInterlaceType] = s.pngInterlace == .on ? 1 : 0
            out[kCGImagePropertyPNGDictionary] = png
        }
        if format == .tiff, s.tiffCompression != .standard {
            var tiff = (out[kCGImagePropertyTIFFDictionary] as? [CFString: Any]) ?? [:]
            tiff[kCGImagePropertyTIFFCompression] = s.tiffCompression == .none ? 1 : s.tiffCompression == .lzw ? 5 : s.tiffCompression == .deflate ? 8 : 32773
            out[kCGImagePropertyTIFFDictionary] = tiff
        }
        let e = s.metadataEdit
        if !e.isEmpty {
            var iptc = (out[kCGImagePropertyIPTCDictionary] as? [CFString: Any]) ?? [:]
            var tiff = (out[kCGImagePropertyTIFFDictionary] as? [CFString: Any]) ?? [:]
            if !e.title.isEmpty { iptc[kCGImagePropertyIPTCObjectName] = e.title }
            if !e.author.isEmpty { iptc[kCGImagePropertyIPTCByline] = [e.author]; tiff[kCGImagePropertyTIFFArtist] = e.author }
            if !e.copyright.isEmpty { iptc[kCGImagePropertyIPTCCopyrightNotice] = e.copyright; tiff[kCGImagePropertyTIFFCopyright] = e.copyright }
            if !e.description.isEmpty { iptc[kCGImagePropertyIPTCCaptionAbstract] = e.description; tiff[kCGImagePropertyTIFFImageDescription] = e.description }
            if !e.keywords.isEmpty { iptc[kCGImagePropertyIPTCKeywords] = e.keywords.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }
            out[kCGImagePropertyIPTCDictionary] = iptc
            out[kCGImagePropertyTIFFDictionary] = tiff
            MetadataTag.apply(e.tags, to: &out)
        }
        return out
    }

    static func encode(src: CGImageSource, count: Int, plan: SizePlan, format: ImageFormat, props: [CFString: Any], job: ImageJob,
                       to url: URL, cancelled: () -> Bool, gain: [CFString: Any]? = nil) throws {
        let frames = format.holdsFrames && format != .pdf ? count : 1
        var images: [(CGImage, [CFString: Any])] = []
        for i in 0..<frames {
            if cancelled() { throw ImageError(L("Stopped.")) }
            let fp = (CGImageSourceCopyPropertiesAtIndex(src, i, nil) as? [CFString: Any]) ?? props
            guard let base = uprightImage(src, i, props: fp) else { throw ImageError(L("The picture couldn't be decoded.")) }
            let prepared = try prepare(base, job: job)
            guard let out = render(prepared, plan: plan, format: format, job: job) else { throw ImageError(L("The picture is too large to process.")) }
            images.append((out, fp))
        }
        try save(images, format: format, props: props, job: job, to: url, gain: gain)
    }

    static func save(_ images: [(CGImage, [CFString: Any])], format: ImageFormat, props: [CFString: Any], job: ImageJob, to url: URL,
                     gain: [CFString: Any]? = nil) throws {
        let q = job.settings.quality(for: format, preset: job.preset)
        if format == .pdf { return try writePDF(images.map(\.0), to: url, password: job.settings.pdfPassword) }
        func data(_ quality: Int, _ imgs: [(CGImage, [CFString: Any])]) throws -> Data {
            let d = NSMutableData()
            guard let uti = format.uti, let dest = CGImageDestinationCreateWithData(d, uti as CFString, imgs.count, nil) else {
                throw ImageError(Lf(L("This Mac can't write %@."), format.title))
            }
            for (img, fp) in imgs {
                var p = properties(fp, format: format, job: job, quality: quality)
                if format == .gif, let gif = fp[kCGImagePropertyGIFDictionary] { p[kCGImagePropertyGIFDictionary] = gif }
                CGImageDestinationAddImage(dest, img, p as CFDictionary)
            }
            if let gain, imgs.count == 1, imgs[0].0.width == images[0].0.width {
                CGImageDestinationAddAuxiliaryDataInfo(dest, kCGImageAuxiliaryDataTypeHDRGainMap, gain as CFDictionary)
            }
            guard CGImageDestinationFinalize(dest) else { throw ImageError(Lf(L("The picture couldn't be written as %@."), format.title)) }
            return d as Data
        }
        var out = try data(q, images)
        let target = job.settings.targetKB * 1024
        if target > 0 && out.count > target {
            if format.isLossy && job.settings.targetStrategy == .compression {
                var lo = 1, hi = q, best: Data?
                while lo <= hi {
                    let mid = (lo + hi) / 2
                    let d = try data(mid, images)
                    if d.count <= target { best = d; lo = mid + 1 } else { hi = mid - 1 }
                }
                if let best { out = best } else { out = try data(1, images) }
            } else {
                var imgs = images
                var tries = 0
                while out.count > target && tries < 16 {
                    tries += 1
                    imgs = imgs.map { (img, p) in
                        let w = max(1, Int(Double(img.width) * 0.85)), h = max(1, Int(Double(img.height) * 0.85))
                        guard let c = context(w, h, like: img, sixteen: false) else { return (img, p) }
                        c.interpolationQuality = .high
                        c.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
                        return (c.makeImage() ?? img, p)
                    }
                    out = try data(q, imgs)
                }
            }
        }
        if format == .dataURI {
            out = Data(("data:image/png;base64," + out.base64EncodedString()).utf8)
        }
        try out.write(to: url)
    }

    static func writePDF(_ images: [CGImage], to url: URL, password: String) throws {
        var aux: [CFString: Any] = [kCGPDFContextCreator: (Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String) ?? "Grabwell Toolbox"]
        if !password.isEmpty { aux[kCGPDFContextUserPassword] = password; aux[kCGPDFContextOwnerPassword] = password }
        guard let ctx = CGContext(url as CFURL, mediaBox: nil, aux as CFDictionary) else { throw ImageError(L("The PDF couldn't be created.")) }
        for img in images {
            var box = CGRect(x: 0, y: 0, width: img.width, height: img.height)
            ctx.beginPage(mediaBox: &box)
            ctx.draw(img, in: box)
            ctx.endPage()
        }
        ctx.closePDF()
    }

    // MARK: Several files into one

    /// All pictures stitched into one PDF (one page each), in the order given.
    public static func stitchPDF(_ inputs: [URL], job: ImageJob, name: String, cancelled: () -> Bool = { false }) -> ImageResult {
        let first = inputs.first ?? URL(fileURLWithPath: "/")
        do {
            var images: [CGImage] = []
            for u in inputs {
                if cancelled() { throw ImageError(L("Stopped.")) }
                guard let src = CGImageSourceCreateWithURL(u as CFURL, nil) else { continue }
                let props = (CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]) ?? [:]
                guard let base = uprightImage(src, 0, props: props) else { continue }
                let (w, h) = (base.width, base.height)
                let plan = ImageSizing.plan(sourceW: Double(w), sourceH: Double(h), dpi: 72, preset: job.preset, settings: job.settings)
                if let img = render(try prepare(base, job: job), plan: plan, format: .pdf, job: job) { images.append(img) }
            }
            guard !images.isEmpty else { throw ImageError(L("None of the files could be read as pictures.")) }
            let folder = job.folder ?? first.deletingLastPathComponent()
            let base = name.isEmpty ? first.deletingPathExtension().lastPathComponent : name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            let target = folder.appendingPathComponent(base + ".pdf")
            var j = job
            j.settings.replaceOriginals = false
            j.settings.afterSuccess = .keep
            j.preset.afterSuccess = .keep
            return try write(input: first, target: target, job: j, note: nil) { tmp in try writePDF(images, to: tmp, password: job.settings.pdfPassword) }
        } catch {
            return ImageResult(input: first, status: .failed, message: ImageError.from(error).message)
        }
    }

    /// An animated GIF from several pictures (frames per second, loops; 0 = forever).
    public static func animatedGIF(_ inputs: [URL], job: ImageJob, name: String, cancelled: () -> Bool = { false }) -> ImageResult {
        let first = inputs.first ?? URL(fileURLWithPath: "/")
        do {
            var frames: [CGImage] = []
            var size: (Int, Int)?
            for u in inputs {
                if cancelled() { throw ImageError(L("Stopped.")) }
                guard let src = CGImageSourceCreateWithURL(u as CFURL, nil) else { continue }
                let props = (CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]) ?? [:]
                guard let base = uprightImage(src, 0, props: props) else { continue }
                var plan = ImageSizing.plan(sourceW: Double(base.width), sourceH: Double(base.height), dpi: 72, preset: job.preset, settings: job.settings)
                if let s = size {
                    // Later frames take the first frame's size (letterboxed).
                    let k = min(Double(s.0) / Double(base.width), Double(s.1) / Double(base.height))
                    plan = SizePlan(width: s.0, height: s.1, drawX: (Double(s.0) - Double(base.width) * k) / 2, drawY: (Double(s.1) - Double(base.height) * k) / 2,
                                    drawW: Double(base.width) * k, drawH: Double(base.height) * k, unchanged: false)
                } else { size = (plan.width, plan.height) }
                if let img = render(try prepare(base, job: job), plan: plan, format: .gif, job: job) { frames.append(img) }
            }
            guard !frames.isEmpty else { throw ImageError(L("None of the files could be read as pictures.")) }
            let folder = job.folder ?? first.deletingLastPathComponent()
            let base = name.isEmpty ? first.deletingPathExtension().lastPathComponent : name
            let delay = 1 / max(1, min(30, job.settings.gifFPS))
            var j = job
            j.settings.afterSuccess = .keep; j.settings.replaceOriginals = false; j.preset.afterSuccess = .keep
            return try write(input: first, target: folder.appendingPathComponent(base + ".gif"), job: j, note: nil) { tmp in
                guard let dest = CGImageDestinationCreateWithURL(tmp as CFURL, "com.compuserve.gif" as CFString, frames.count, nil) else {
                    throw ImageError(L("This Mac can't write GIF."))
                }
                CGImageDestinationSetProperties(dest, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: job.settings.gifLoops]] as CFDictionary)
                for f in frames {
                    CGImageDestinationAddImage(dest, f, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay]] as CFDictionary)
                }
                guard CGImageDestinationFinalize(dest) else { throw ImageError(L("The GIF couldn't be written.")) }
            }
        } catch {
            return ImageResult(input: first, status: .failed, message: ImageError.from(error).message)
        }
    }

    // MARK: PDF pages to pictures

    /// "1-3, 5" → [1, 2, 3, 5]; empty = every page. Nil when it can't be read.
    public static func pages(_ text: String, count: Int) -> [Int]? {
        let t = text.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { return Array(1...max(1, count)) }
        var out: [Int] = []
        for part in t.split(separator: ",") {
            let r = part.split(separator: "-").map { $0.trimmingCharacters(in: .whitespaces) }
            if r.count == 1, let n = Int(r[0]), (1...count).contains(n) { out.append(n) }
            else if r.count == 2, let a = Int(r[0]), let b = Int(r[1]), a <= b, a >= 1, b <= count { out += Array(a...b) }
            else { return nil }
        }
        var seen = Set<Int>()
        return out.filter { seen.insert($0).inserted }
    }

    static func pdfToImages(_ input: URL, base: URL?, job: ImageJob, cancelled: () -> Bool) throws -> ImageResult {
        guard let doc = CGPDFDocument(input as CFURL) else { throw ImageError(L("The PDF can't be opened.")) }
        if doc.isEncrypted && !doc.isUnlocked { throw ImageError(L("The PDF is locked with a password.")) }
        let count = doc.numberOfPages
        guard count > 0 else { throw ImageError(L("The PDF has no pages.")) }
        guard let pages = pages(job.settings.pdfPages, count: count), !pages.isEmpty else {
            throw ImageError(Lf(L("The pages “%@” aren't in this PDF (it has %d)."), job.settings.pdfPages, count))
        }
        let (format, note) = outputFormat(for: input, preset: job.preset, settings: job.settings)
        let ext = outputExtension(format, input: input, settings: job.settings)
        var outputs: [URL] = []
        var job2 = job
        job2.preset.afterSuccess = .keep
        job2.settings.replaceOriginals = false
        for n in pages {
            if cancelled() { throw ImageError(L("Stopped.")) }
            guard let page = doc.page(at: n) else { continue }
            let box = page.getBoxRect(.cropBox)
            let k = max(0.25, min(8, job.settings.pdfScale))
            let w = Int(box.width * k), h = Int(box.height * k)
            guard let ctx = context(w, h, like: nil, sixteen: false) else { continue }
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.scaleBy(x: k, y: k)
            ctx.translateBy(x: -box.minX, y: -box.minY)
            ctx.drawPDFPage(page)
            guard let img = ctx.makeImage() else { continue }
            let prepared = try prepare(img, job: job)
            let plan = ImageSizing.plan(sourceW: Double(prepared.width), sourceH: Double(prepared.height), dpi: 72 * k, preset: job.preset, settings: job.settings)
            guard let out = render(prepared, plan: plan, format: format, job: job) else { continue }
            let target = try outputURL(input: input, base: base, job: job2, ext: ext, actualW: out.width, actualH: out.height, page: n, pages: count)
            let r = try write(input: input, target: target, job: job2, note: note) { tmp in try save([(out, [:])], format: format, props: [:], job: job, to: tmp) }
            outputs += r.outputs
        }
        let handling = job.preset.afterSuccess ?? job.settings.afterSuccess
        if handling != .keep { try? handleOriginal(input, handling, job: job) }
        return ImageResult(input: input, outputs: outputs, status: .done, message: note ?? "")
    }
}

/// Photo metadata as rename tokens (only for image files).
public enum PhotoMetadata {
    public static func tokens(_ url: URL, source: MetadataSource) -> [String: String] {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return [:] }
        var t: [String: String] = [:]
        func put(_ k: String, _ v: Any?) {
            if let s = v as? String, !s.isEmpty { t[k] = s } else if let n = v as? NSNumber { t[k] = n.stringValue }
            else if let a = v as? [Any], !a.isEmpty { t[k] = a.map { "\($0)" }.joined(separator: ", ") }
        }
        if source == .exif {
            let tiff = p[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
            let exif = p[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
            let gps = p[kCGImagePropertyGPSDictionary] as? [CFString: Any] ?? [:]
            put("$CAMERA_MAKE", tiff[kCGImagePropertyTIFFMake]); put("$CAMERA_MODEL", tiff[kCGImagePropertyTIFFModel])
            put("$LENS", exif[kCGImagePropertyExifLensModel]); put("$AUTHOR", tiff[kCGImagePropertyTIFFArtist])
            put("$COPYRIGHT", tiff[kCGImagePropertyTIFFCopyright])
            if let iso = (exif[kCGImagePropertyExifISOSpeedRatings] as? [NSNumber])?.first { t["$ISO"] = iso.stringValue }
            if let f = exif[kCGImagePropertyExifFNumber] as? Double { t["$APERTURE"] = String(format: "f%.1f", f) }
            if let e = exif[kCGImagePropertyExifExposureTime] as? Double, e > 0 { t["$SHUTTER"] = e >= 1 ? String(format: "%.0fs", e) : "1-\(Int((1 / e).rounded()))" }
            if let fl = exif[kCGImagePropertyExifFocalLength] as? Double { t["$FOCAL"] = String(format: "%.0fmm", fl) }
            if let fl = exif[kCGImagePropertyExifFlash] as? Int { t["$FLASH"] = fl & 1 == 1 ? L("Flash") : L("No flash") }
            put("$WIDTH", p[kCGImagePropertyPixelWidth]); put("$HEIGHT", p[kCGImagePropertyPixelHeight])
            if let la = gps[kCGImagePropertyGPSLatitude] as? Double { t["$LATITUDE"] = String(format: "%.5f%@", la, (gps[kCGImagePropertyGPSLatitudeRef] as? String) ?? "") }
            if let lo = gps[kCGImagePropertyGPSLongitude] as? Double { t["$LONGITUDE"] = String(format: "%.5f%@", lo, (gps[kCGImagePropertyGPSLongitudeRef] as? String) ?? "") }
            if let al = gps[kCGImagePropertyGPSAltitude] as? Double { t["$ALTITUDE"] = String(format: "%.0fm", al) }
            if let b = exif[kCGImagePropertyExifExposureBiasValue] as? Double { t["$EXPOSURE_BIAS"] = String(format: "%+.1f", b) }
            put("$ORIENTATION", p[kCGImagePropertyOrientation]); put("$COLOR_SPACE", p[kCGImagePropertyColorModel])
            if let d = exif[kCGImagePropertyExifDateTimeOriginal] as? String { dateParts(d, prefix: "$TAKEN_", into: &t) }
        } else if let meta = CGImageSourceCopyMetadataAtIndex(src, 0, nil) {
            func xmp(_ path: String) -> String? {
                guard let tag = CGImageMetadataCopyTagWithPath(meta, nil, path as CFString) else { return nil }
                let v = CGImageMetadataTagCopyValue(tag)
                if let s = v as? String { return s }
                if let a = v as? [CGImageMetadataTag] { return a.compactMap { CGImageMetadataTagCopyValue($0) as? String }.joined(separator: ", ") }
                return nil
            }
            t["$TITLE"] = xmp("dc:title"); t["$DESCRIPTION"] = xmp("dc:description"); t["$CREATOR"] = xmp("dc:creator")
            t["$RIGHTS"] = xmp("dc:rights"); t["$SUBJECT"] = xmp("dc:subject"); t["$CREATOR_TOOL"] = xmp("xmp:CreatorTool")
            t["$DOCUMENT_ID"] = xmp("xmpMM:DocumentID"); t["$INSTANCE_ID"] = xmp("xmpMM:InstanceID")
            if let d = xmp("xmp:CreateDate") { dateParts(d.replacingOccurrences(of: "-", with: ":").replacingOccurrences(of: "T", with: " "), prefix: "$CREATED_", into: &t) }
            t = t.filter { !$0.value.isEmpty }
        }
        return t
    }

    /// "2026:12:24 18:30:05" → year, month, day, hour, minute, second tokens.
    static func dateParts(_ s: String, prefix: String, into t: inout [String: String]) {
        let parts = s.split(whereSeparator: { $0 == ":" || $0 == " " }).map(String.init)
        let names = ["YYYY", "MM", "DD", "hh", "mm", "ss"]
        for (i, n) in names.enumerated() where i < parts.count { t[prefix + n] = String(parts[i].prefix(i == 0 ? 4 : 2)) }
    }
}

/// Components of "#RRGGBB" or "#RRGGBBAA" for the image tools.
extension HexColor {
    public static func components(_ hex: String) -> (r: Double, g: Double, b: Double, a: Double) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard let v = UInt64(s, radix: 16) else { return (0, 0, 0, 1) }
        if s.count == 8 { return (Double((v >> 24) & 255) / 255, Double((v >> 16) & 255) / 255, Double((v >> 8) & 255) / 255, Double(v & 255) / 255) }
        return (Double((v >> 16) & 255) / 255, Double((v >> 8) & 255) / 255, Double(v & 255) / 255, 1)
    }
    public static func cgColor(_ hex: String) -> CGColor {
        let c = components(hex)
        return CGColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: c.a)
    }
}
