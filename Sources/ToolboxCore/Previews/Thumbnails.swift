import CoreGraphics
import CoreText
import Foundation
import ImageIO

/// Content thumbnails for Finder icons (QOI, STL, OBJ, G-code, binary G-code, and text when the user wants it).
/// SVG thumbnails are drawn by the extension itself (AppKit). Foundation, CoreGraphics and CoreText only.
public enum PreviewThumbnails {
    public enum Outcome {
        case image(CGImage)
        /// Leave the file to macOS's generic icon (damaged, empty, switched off, nothing embedded).
        case none(String)
    }

    public static func make(url: URL, data: Data?, settings: PreviewSettings, maxPixels: Int) -> Outcome {
        guard settings.enabled else { return .none("off") }
        let format = PreviewFormats.format(forFileName: url.lastPathComponent)
        guard settings.isThumbnailOn(format.id) else { return .none("thumbnail off for \(format.id)") }
        let size = max(16, min(maxPixels, 2048))
        func load() -> Data? { data ?? (try? Data(contentsOf: url, options: .mappedIfSafe)) }
        switch format.id {
        case "qoi":
            guard let d = load(), let img = try? QOI.decode(d), let cg = img.cgImage() else { return .none("damaged QOI") }
            return .image(cg)
        case "stl", "obj":
            guard let d = load() else { return .none("unreadable") }
            do {
                let m = try MeshFile.read(d, fileExtension: format.id)
                let c = PreviewColor.parse(settings.modelColor) ?? (1, 0.79, 0.14)
                guard let cg = MeshRenderer.render(m, width: size, height: size, color: c).cgImage() else { return .none("render failed") }
                return .image(cg)
            } catch { return .none("damaged model") }
        case "gcode", "bgcode":
            guard let d = load() else { return .none("unreadable") }
            let pics = format.id == "bgcode" ? GCode.binaryPictures(d).pictures : GCode.pictures(d)
            guard let best = GCode.best(pics) else { return .none("no embedded picture") }
            if best.format == .qoi {
                guard let img = try? QOI.decode(best.data), let cg = img.cgImage() else { return .none("damaged picture") }
                return .image(cg)
            }
            guard let src = CGImageSourceCreateWithData(best.data as CFData, nil), let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return .none("damaged picture") }
            return .image(cg)
        case "markdown", "code", "json", "xml", "csv", "tsv", "other", "rmarkdown", "quarto", "mdx":
            guard let d = load(), !d.isEmpty, case .text(let t) = TextDecoding.decode(d.prefix(8192)) else { return .none("not text") }
            return text(t.text, size: size).map(Outcome.image) ?? .none("draw failed")
        default:
            return .none("not ours")
        }
    }

    /// The first lines of a text file on a white page, in a small monospaced font.
    public static func text(_ s: String, size: Int) -> CGImage? {
        let w = size * 3 / 4, h = size
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setStrokeColor(CGColor(gray: 0.8, alpha: 1))
        ctx.setLineWidth(max(1, CGFloat(size) / 256))
        ctx.stroke(CGRect(x: 0, y: 0, width: w, height: h).insetBy(dx: 0.5, dy: 0.5))
        let fontSize = max(4, CGFloat(size) / 26)
        let font = CTFontCreateWithName("Menlo" as CFString, fontSize, nil)
        let lines = s.replacingOccurrences(of: "\r", with: "").split(separator: "\n", omittingEmptySubsequences: false).prefix(Int(CGFloat(h) / (fontSize * 1.3)))
        let attrs: [NSAttributedString.Key: Any] = [NSAttributedString.Key(kCTFontAttributeName as String): font,
                                                     NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0.15, alpha: 1)]
        var y = CGFloat(h) - fontSize * 1.6
        for l in lines {
            let str = NSAttributedString(string: String(l.prefix(120)).replacingOccurrences(of: "\t", with: "    "), attributes: attrs)
            let line = CTLineCreateWithAttributedString(str)
            ctx.textPosition = CGPoint(x: fontSize, y: y)
            CTLineDraw(line, ctx)
            y -= fontSize * 1.3
            if y < 0 { break }
        }
        return ctx.makeImage()
    }
}
