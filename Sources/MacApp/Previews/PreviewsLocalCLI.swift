import Foundation
import ToolboxCore

/// Previews commands the command-line process runs itself (no app needed): `render`, `check`, `formats` and
/// `reset-thumbnails`. Settings come from the saved preview settings; options on the command line apply to that run
/// only and are never saved. `sample` opens a window, so it goes to the running app.
enum PreviewsLocalCLI {
    /// nil = not handled here (sent to the running app).
    static func run(_ action: String, _ args: [String], domain: String?) -> CLIRunner.Outcome? {
        let store = SettingsStore(defaults: CLIRunner.defaults(for: domain))
        let saved = store.load("settings.tool.previews", default: PreviewSettings())
        switch action {
        case "render": return render(args, settings: saved)
        case "check": return check(args, settings: saved)
        case "formats": return CLIRunner.Outcome(output: PreviewCLI.formatsText(json: args.contains("--json"), bundleID: AppInfo.bundleID), code: 0)
        case "reset-thumbnails":
            return System.resetThumbnailCache()
                ? CLIRunner.Outcome(output: L("Quick Look will draw thumbnails again the next time Finder shows them."), code: 0)
                : CLIRunner.Outcome(output: L("macOS didn't reset the thumbnail cache."), code: 1)
        default: return nil
        }
    }

    static func render(_ args: [String], settings: PreviewSettings) -> CLIRunner.Outcome {
        let o: PreviewCLI.RenderOptions
        do { o = try PreviewCLI.parseRender(args, settings: settings) }
        catch let f as PreviewCLI.Failure { return CLIRunner.Outcome(output: f.message, code: 1) }
        catch { return CLIRunner.Outcome(output: error.localizedDescription, code: 1) }
        let url = URL(fileURLWithPath: (o.file as NSString).expandingTildeInPath)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return CLIRunner.Outcome(output: Lf(L("There is no file at %@."), url.path), code: 1)
        }
        let page = PreviewsTool.render(url: url, data: nil, settings: o.settings, forceFormat: o.forceFormat, inline: true)
        if page.fallBackToSystem {
            return CLIRunner.Outcome(output: Lf(L("%@ isn't text or a format the previews draw, so macOS's own preview shows it. Use --as <language> to show it as text anyway."), url.lastPathComponent), code: 2)
        }
        if o.rtf && page.rtf == nil {
            return CLIRunner.Outcome(output: Lf(L("%@ has no rich text form (tables, trees, pictures and diagrams need HTML). Use --format html."), page.kind), code: 1)
        }
        let html = o.rtf ? page.rtf! : page.standalone()
        guard let out = PreviewCLI.outputURL(o.out, for: o.file, rtf: o.rtf) else { return CLIRunner.Outcome(output: html, code: 0) }
        if out.standardizedFileURL == url.standardizedFileURL {
            return CLIRunner.Outcome(output: L("The output would replace the file itself. Choose another name with --out."), code: 1)
        }
        if System.selfTest && !System.isScratch(out) { System.record("write \(out.lastPathComponent)"); return CLIRunner.Outcome(output: out.path, code: 0) }
        do {
            try FileManager.default.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(html.utf8).write(to: out, options: .atomic)
        } catch {
            return CLIRunner.Outcome(output: Lf(L("Can't write %@: %@"), out.path, error.localizedDescription), code: 1)
        }
        return CLIRunner.Outcome(output: Lf(L("Wrote %@"), out.path), code: 0)
    }

    static func check(_ args: [String], settings: PreviewSettings) -> CLIRunner.Outcome {
        guard let path = args.first(where: { !$0.hasPrefix("-") }) else { return CLIRunner.Outcome(output: L("check needs a file."), code: 1) }
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return CLIRunner.Outcome(output: Lf(L("There is no file at %@."), url.path), code: 1)
        }
        return CLIRunner.Outcome(output: PreviewsTool.checkText(url, settings: settings), code: 0)
    }
}
