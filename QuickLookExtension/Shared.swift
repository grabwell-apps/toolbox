import Foundation

// Shared by the preview and thumbnail extensions (built by scripts/build-app.sh together with
// Sources/ToolboxCore/Previews/*.swift). The extensions only read the settings the app writes and draw; they never
// change anything outside their own folder in the app's data folder.

/// Interface text (the app's own helper of the same name lives in ToolboxCore).
/// "{app}" stands for the app's name, as in ToolboxCore.
func L(_ s: String) -> String {
    let t = NSLocalizedString(s, bundle: .main, comment: "")
    return t.contains("{app}") ? t.replacingOccurrences(of: "{app}", with: ExtensionHome.appName) : t
}

enum ExtensionHome {
    static let info = Bundle.main.infoDictionary ?? [:]
    static var appID: String { info["ToolboxAppBundleID"] as? String ?? "app.grabwell.toolbox" }
    static var appName: String { info["ToolboxAppName"] as? String ?? "PowerToys for Mac" }

    /// `Previews` in the app's data folder, in the user's real home (the sandbox's home is the extension's container).
    static var folder: URL {
        let home = getpwuid(getuid()).flatMap { $0.pointee.pw_dir.map { String(cString: $0) } } ?? NSHomeDirectory()
        return URL(fileURLWithPath: home).appendingPathComponent("Library/Application Support").appendingPathComponent(appID)
            .appendingPathComponent(PreviewSettings.folderName)
    }

    static func settings() -> (PreviewSettings, Bool) {
        let url = folder.appendingPathComponent(PreviewSettings.fileName)
        guard let d = try? Data(contentsOf: url) else { return (PreviewSettings(), false) }
        let r = PreviewSettings.read(d)
        return (r.settings, r.damaged)
    }

    /// One line in `Previews/Logs/preview.log` (kept under 256 KB): what went wrong, for bug reports.
    static func log(_ line: String) {
        let dir = folder.appendingPathComponent("Logs")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("preview.log")
        if let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int, size > 256 * 1024 {
            try? FileManager.default.removeItem(at: url.deletingPathExtension().appendingPathExtension("old.log"))
            try? FileManager.default.moveItem(at: url, to: url.deletingPathExtension().appendingPathExtension("old.log"))
        }
        let stamp = ISO8601DateFormatter().string(from: Date())
        let text = "\(stamp) \(line)\n"
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(Data(text.utf8)); try? h.close() }
        else { try? Data(text.utf8).write(to: url) }
    }
}
