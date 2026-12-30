import Foundation
import ToolboxCore

/// File Tools commands the command-line process runs itself (no app needed): `resize`, `convert` and `checksum`.
/// Options not given come from the saved settings; nothing given on the command line is saved. Other actions open
/// windows, so they go to the running app.
enum FileToolsLocalCLI {
    /// Paths piped in (one per line) when no files are named. Never read in the self-test.
    static var stdinLines: () -> [String] = {
        guard !System.selfTest, isatty(FileHandle.standardInput.fileDescriptor) == 0 else { return [] }
        let data = FileHandle.standardInput.readDataToEndOfFile()
        return FileToolsCLI.listFile(String(decoding: data, as: UTF8.self))
    }

    /// nil = not handled here (sent to the running app).
    static func run(_ action: String, _ args: [String], domain: String?) -> CLIRunner.Outcome? {
        var lines: [String] = []
        let out: (String) -> Void = { lines.append($0) }
        switch action {
        case "checksum":
            let code = FileToolsCLI.checksum(args, out: out)
            return CLIRunner.Outcome(output: lines.joined(separator: "\n"), code: code)
        case "resize", "convert":
            let store = SettingsStore(defaults: CLIRunner.defaults(for: domain))
            let saved = store.load("settings.tool.filetools", default: FileToolsSettings()).images
            var rest = args
            var listInputs: [String] = []
            if let i = rest.firstIndex(of: "--list") {
                guard i + 1 < rest.count else { return CLIRunner.Outcome(output: L("--list needs a file."), code: 1) }
                let file = (rest[i + 1] as NSString).expandingTildeInPath
                guard let text = try? String(contentsOfFile: file, encoding: .utf8) else {
                    return CLIRunner.Outcome(output: Lf(L("Can't read the list file %@."), file), code: 1)
                }
                listInputs = FileToolsCLI.listFile(text)
                rest.removeSubrange(i...(i + 1))
            }
            if action == "convert" && !rest.contains("--preset") && !rest.contains("-p") {
                return CLIRunner.Outcome(output: L("convert needs --preset <name>. No files were changed."), code: 1)
            }
            let req: FileToolsCLI.ResizeRequest
            do { req = try FileToolsCLI.parseResize(rest, saved: saved) }
            catch { return CLIRunner.Outcome(output: error.localizedDescription, code: 1) }
            if req.showSettings { return CLIRunner.Outcome(output: FileToolsCLI.settingsText(saved), code: 0) }
            var inputs = req.inputs + listInputs
            if inputs.isEmpty { inputs = stdinLines() }
            let (urls, unmatched) = FileToolsCLI.expand(inputs)
            for u in unmatched { out(Lf(L("No files match %@."), u)) }
            if urls.isEmpty {
                out(L("No files were given. Name them, use --list, or pipe paths in."))
                return CLIRunner.Outcome(output: lines.joined(separator: "\n"), code: 1)
            }
            let folder = req.folder.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
            let ops = ImageFileOps(trash: { try System.trash($0) },
                                   remove: { u in
                                       if System.selfTest && !System.isScratch(u) { System.record("delete \(u.lastPathComponent)"); return }
                                       try FileManager.default.removeItem(at: u)
                                   })
            var code = FileToolsCLI.run(urls, preset: req.preset, settings: req.settings, folder: folder, ops: ops, out: out)
            if !unmatched.isEmpty { code = 1 }
            return CLIRunner.Outcome(output: lines.joined(separator: "\n"), code: code)
        default:
            return nil
        }
    }
}
