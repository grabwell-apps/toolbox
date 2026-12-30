import AppKit
import QuickLookThumbnailing

/// Finder icons drawn from the file's content: SVG drawings, QOI pictures, 3D models in one colour, the picture a
/// slicer embedded in G-code, and (when switched on) the first lines of text files. A damaged or empty file keeps
/// macOS's generic icon.
@objc(ThumbnailProvider)
final class ThumbnailProvider: QLThumbnailProvider {
    struct NoThumbnail: Error {}

    override func provideThumbnail(for request: QLFileThumbnailRequest, _ handler: @escaping (QLThumbnailReply?, Error?) -> Void) {
        let (settings, _) = ExtensionHome.settings()
        let maxSize = request.maximumSize
        let maxPixels = Int(max(maxSize.width, maxSize.height) * max(1, request.scale))
        let url = request.fileURL

        func fitted(_ w: CGFloat, _ h: CGFloat) -> CGSize {
            guard w > 0, h > 0 else { return maxSize }
            let k = min(maxSize.width / w, maxSize.height / h)
            return CGSize(width: max(1, w * k), height: max(1, h * k))
        }

        if url.pathExtension.lowercased() == "svg" {
            guard settings.enabled, settings.isThumbnailOn("svg"), let d = try? Data(contentsOf: url), !d.isEmpty,
                  case .text(let t) = TextDecoding.decode(d) else { return handler(nil, NoThumbnail()) }
            let info = SVGInfo.inspect(t.text)
            guard info.error == nil, let img = NSImage(data: Data(info.safe.utf8)), img.size.width > 0 else { return handler(nil, NoThumbnail()) }
            let size = fitted(img.size.width, img.size.height)
            // Drawn at the icon's size from the vector data, so it stays sharp; transparent background.
            handler(QLThumbnailReply(contextSize: size, currentContextDrawing: {
                img.draw(in: CGRect(origin: .zero, size: size))
                return true
            }), nil)
            return
        }
        switch PreviewThumbnails.make(url: url, data: nil, settings: settings, maxPixels: maxPixels) {
        case .image(let cg):
            let size = fitted(CGFloat(cg.width), CGFloat(cg.height))
            handler(QLThumbnailReply(contextSize: size, drawing: { ctx in
                ctx.interpolationQuality = .high
                ctx.draw(cg, in: CGRect(origin: .zero, size: size))
                return true
            }), nil)
        case .none:
            handler(nil, NoThumbnail())
        }
    }
}
