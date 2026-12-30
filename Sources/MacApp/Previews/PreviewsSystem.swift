import AppKit
import ToolboxCore
import UniformTypeIdentifiers

/// A Quick Look extension as macOS reports it.
enum QuickLookExtensionStatus: Equatable {
    case on, off, notRegistered, notBundled
    /// macOS knows the extension only from another copy of the app, at this path.
    case otherCopy(String)
    var title: String {
        switch self {
        case .on: return L("On")
        case .off: return L("Off: switch it on in Login Items & Extensions › Quick Look")
        case .notRegistered: return L("Not registered yet: macOS registers it once the app runs from Applications")
        case .notBundled: return L("Only in the packaged app (this is a development build)")
        case .otherCopy(let p): return Lf(L("macOS uses the extension of another copy of the app (%@): open this copy once from its place, or remove the other one"), p)
        }
    }

    init(_ s: ExtensionRegistry.State) {
        switch s {
        case .on: self = .on
        case .off: self = .off
        case .notRegistered: self = .notRegistered
        case .otherCopy(let p): self = .otherCopy(p)
        }
    }
    var symbol: String { self == .on ? "checkmark.circle.fill" : "exclamationmark.circle" }
}

/// Previews' part of the gateway: extension status from pluginkit, other Quick Look extensions, the thumbnail cache
/// and Finder. In the self-test these only record and answer from stubs; nothing registers or resets Quick Look.
extension System {
    static var stubQuickLookStatus: [String: QuickLookExtensionStatus] = [:]
    static var stubOtherQuickLook = ""

    static func previewExtensionID(_ family: PreviewFamily) -> String { AppInfo.bundleID + "." + family.extensionSuffix }
    static var thumbnailExtensionID: String { AppInfo.bundleID + ".thumbnails" }
    static func previewAppexName(_ family: PreviewFamily) -> String { "\(AppInfo.executable)Preview\(family.rawValue.capitalized).appex" }
    static var thumbnailAppexName: String { "\(AppInfo.executable)Thumbnails.appex" }

    /// What macOS uses for the running copy's extension (fix round 6): its row in the registry, "-" off, "+" on, and
    /// no choice = on (Quick Look's default). Before, a line was read with `pluginkit -m -i`, which shows one copy
    /// (the newest registered, maybe another copy's), and the General page didn't redraw with the answer (run 4 note).
    static func quickLookStatus(id: String, appex: String, rows: [ExtensionRegistry.Row]? = nil) -> QuickLookExtensionStatus {
        if usesRegistryStub { return QuickLookExtensionStatus(ExtensionRegistry.state(id: id, rows: rows ?? ourExtensionRows(), runningApp: runningAppPath, defaultOn: true)) }
        if selfTest { return stubQuickLookStatus[id] ?? .off }
        let url = Bundle.main.bundleURL.appendingPathComponent("Contents/PlugIns/\(appex)")
        guard FileManager.default.fileExists(atPath: url.path) else { return .notBundled }
        return QuickLookExtensionStatus(ExtensionRegistry.state(id: id, rows: rows ?? ourExtensionRows(), runningApp: runningAppPath, defaultOn: true))
    }

    /// Asks macOS to use the extension (the user's own choice, as in System Settings).
    @discardableResult
    static func enableQuickLookExtension(_ id: String) -> Bool {
        if selfTest { record("quick look extension on \(id)"); stubQuickLookStatus[id] = .on; return true }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pluginkit")
        p.arguments = ["-e", "use", "-i", id]
        do { try p.run() } catch { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }

    /// Every Quick Look preview extension macOS knows, as `pluginkit -m -v -p` prints them.
    static var quickLookListing: String {
        if selfTest { return stubOtherQuickLook }
        return pluginkit(["-m", "-v", "-p", "com.apple.quicklook.preview"])
    }

    private static func pluginkit(_ args: [String]) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pluginkit")
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    /// `qlmanage -r cache`: Quick Look draws thumbnails again the next time Finder shows them.
    @discardableResult
    static func resetThumbnailCache() -> Bool {
        if selfTest { record("reset thumbnail cache"); return true }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/qlmanage")
        p.arguments = ["-r", "cache"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }

    /// Finder quits and opens again (its windows come back).
    static func relaunchFinder() {
        if selfTest { return record("relaunch finder") }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        p.arguments = ["Finder"]
        try? p.run()
    }

    /// The file's content type and the types it conforms to, as macOS sees them (reads metadata only).
    static func contentType(of url: URL) -> (id: String, conforms: [String]) {
        let t = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType
            ?? UTType(filenameExtension: url.pathExtension) ?? .data
        var seen: [String] = []
        for s in t.supertypes where !seen.contains(s.identifier) { seen.append(s.identifier) }
        return (t.identifier, seen.sorted())
    }
}
