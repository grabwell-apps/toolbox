import Quartz
import UniformTypeIdentifiers

/// The Quick Look preview extension (data-based: we hand Quick Look an HTML page with its pictures; Quick Look draws
/// it without scripts). One copy per family (Markdown, code and data, pictures, 3D and printing) so each can be
/// switched on or off in System Settings. Anything we can't show goes back to macOS's own preview.
@objc(PreviewProvider)
final class PreviewProvider: QLPreviewProvider, QLPreviewingController {
    struct LeaveToSystem: Error {}

    func providePreview(for request: QLFilePreviewRequest) async throws -> QLPreviewReply {
        let (settings, damaged) = ExtensionHome.settings()
        var r = PreviewRequest(url: request.fileURL, settings: settings)
        r.settingsDamaged = damaged
        r.bundleID = ExtensionHome.appID
        r.appName = ExtensionHome.appName
        let page = PreviewRenderer.render(r)
        if page.fallBackToSystem {
            ExtensionHome.log("system preview for \(request.fileURL.pathExtension): \(page.notes.joined(separator: " "))")
            throw LeaveToSystem()
        }
        if !page.notes.isEmpty && settings.debug { ExtensionHome.log("\(request.fileURL.lastPathComponent): \(page.notes.joined(separator: " | "))") }
        if settings.debug {
            let dir = ExtensionHome.folder.appendingPathComponent("Debug")
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? Data(page.standalone().utf8).write(to: dir.appendingPathComponent("last preview.html"))
        }
        // Suggest a size (Quick Look fits it to the screen itself). No screen is asked for: in an extension that
        // would open a window-server connection, which macOS checks against Input Monitoring (BUG 27).
        let size = CGSize(width: min(page.size.width, 1600), height: min(page.size.height, 1200))
        if settings.engine == .richText, let rtf = page.rtf {
            return QLPreviewReply(dataOfContentType: .rtf, contentSize: size) { reply in
                reply.title = request.fileURL.lastPathComponent
                return Data(rtf.utf8)
            }
        }
        let attachments = page.attachments
        let html = page.html
        return QLPreviewReply(dataOfContentType: .html, contentSize: size) { reply in
            reply.stringEncoding = .utf8
            reply.title = request.fileURL.lastPathComponent
            var out: [String: QLPreviewReplyAttachment] = [:]
            for (name, a) in attachments {
                out[name] = QLPreviewReplyAttachment(data: a.data, contentType: UTType(mimeType: a.mime) ?? .data)
            }
            reply.attachments = out
            return Data(html.utf8)
        }
    }
}
