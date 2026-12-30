import AppKit
import FinderSync
import ToolboxCore

/// Our extensions' state for the running copy (fix round 6). One `pluginkit -m -A -D -v` read lists every registered
/// copy of our extensions with its election and path; `ExtensionRegistry.state` picks the running copy's row. Reading
/// the registry changes nothing (no `-e`, `-a` or `-r`).
///
/// Self-test: `stubPluginkitOutput` (fake pluginkit text), `stubRunningAppPath` and `stubFinderDefaultOn` drive the
/// same decision; while `stubPluginkitOutput` is nil the older per-extension stubs answer instead.
extension System {
    static var stubPluginkitOutput: String?
    static var stubRunningAppPath = "/Applications/PowerToys for Mac.app"
    static var stubFinderDefaultOn = false
    /// Real registry reads (stays 0 in the self-test).
    static var realPluginkitReads = 0

    /// The running app's bundle path, as macOS registered its extensions.
    static var runningAppPath: String {
        selfTest ? stubRunningAppPath : Bundle.main.bundleURL.resolvingSymlinksInPath().path
    }

    /// Every registered copy of our extensions.
    static func ourExtensionRows() -> [ExtensionRegistry.Row] {
        let text: String
        if selfTest { text = stubPluginkitOutput ?? "" } else {
            realPluginkitReads += 1
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/pluginkit")
            p.arguments = ["-m", "-A", "-D", "-v"]
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = FileHandle.nullDevice
            do { try p.run() } catch { return [] }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            text = String(decoding: data, as: UTF8.self)
        }
        return ExtensionRegistry.ours(ExtensionRegistry.parse(text), bundleID: AppInfo.bundleID)
    }

    /// One read for several lookups: nil when there is nothing to read (a development build without extensions, or
    /// the self-test without the registry stub); each lookup then answers on its own.
    static func ourExtensionRowsIfBundled() -> [ExtensionRegistry.Row]? {
        if selfTest { return usesRegistryStub ? ourExtensionRows() : nil }
        guard FileManager.default.fileExists(atPath: Bundle.main.bundleURL.appendingPathComponent("Contents/PlugIns").path) else { return nil }
        return ourExtensionRows()
    }

    /// With no choice made, a Finder extension is on only when macOS says so (the extension point's default).
    static var finderExtensionOnByDefault: Bool {
        selfTest ? stubFinderDefaultOn : FIFinderSyncController.isExtensionEnabled
    }

    /// Whether the self-test uses the registry path (fake pluginkit output) instead of the simple stubs.
    static var usesRegistryStub: Bool { selfTest && stubPluginkitOutput != nil }
}
