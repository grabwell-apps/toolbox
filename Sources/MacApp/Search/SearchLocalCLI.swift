import AppKit
import ToolboxCore

/// File Search from the command line: `find` prints from the index the app keeps (a running app saves it first, so
/// results are current), `filelist` walks one folder. Other actions go to the running app as links.
enum SearchLocalCLI {
    static func out(_ s: String, _ code: Int32 = 0) -> CLIRunner.Outcome { CLIRunner.Outcome(output: s, code: code) }

    static func run(_ action: String, _ args: [String], domain: String?) -> CLIRunner.Outcome? {
        let store = SettingsStore(defaults: CLIRunner.defaults(for: domain))
        let settings = store.load("settings.tool.search", default: SearchSettings())
        let data = ZonesLocalCLI.dataFolder(domain: domain)
        switch action {
        case "find":
            let r: SearchCLI.FindRequest
            do { r = try SearchCLI.parseFind(args, saved: settings) } catch { return out(error.localizedDescription, 1) }
            let index: FileIndex
            if let list = r.list {
                do { index = FileList.index(try FileList.read(URL(fileURLWithPath: (list as NSString).expandingTildeInPath)), label: list, listPath: list) }
                catch { return out(error.localizedDescription, 1) }
            } else {
                let folder = settings.index.indexFolder.isEmpty ? data.appendingPathComponent(AppModel.searchIndexFolder)
                    : URL(fileURLWithPath: (settings.index.indexFolder as NSString).expandingTildeInPath)
                let url = folder.appendingPathComponent(settings.index.indexFileName(host: Host.current().localizedName ?? "Mac", user: NSUserName()))
                askRunningAppToSave(url)
                do { index = try FileIndex.load(from: url).0 }
                catch FileIndex.LoadError.missing { return out(Lf(L("There is no index yet. Switch on File Search in %@ first."), AppInfo.name), 1) }
                catch { return out(error.localizedDescription, 1) }
            }
            let lib = (try? SearchLibrary.decode(Data(contentsOf: data.appendingPathComponent("Search/library.json")))) ?? SearchLibrary()
            let runs = (try? JSONDecoder().decode(RunHistory.self, from: Data(contentsOf: data.appendingPathComponent("Search/run history.json")))) ?? RunHistory()
            let om = (try? JSONDecoder().decode(Omissions.self, from: Data(contentsOf: data.appendingPathComponent("Search/omissions.json")))) ?? Omissions()
            do {
                let text = try SearchCLI.find(r, index: index, settings: settings, library: lib, runHistory: runs, omissions: om)
                if let e = r.export {
                    let u = URL(fileURLWithPath: (e as NSString).expandingTildeInPath)
                    try System.write(Data(text.utf8), to: u)
                    return out(Lf(L("Written to %@."), u.path))
                }
                return out(text)
            } catch { return out(error.localizedDescription, 1) }
        case "filelist":
            let r: SearchCLI.FileListRequest
            do { r = try SearchCLI.parseFileList(args) } catch { return out(error.localizedDescription, 1) }
            let folder = (r.folder as NSString).expandingTildeInPath
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: folder, isDirectory: &isDir), isDir.boolValue else {
                return out(Lf(L("“%@” isn't a folder."), r.folder), 1)
            }
            let entries = FileList.make(folder: folder, subfolders: r.subfolders, include: r.include, exclude: r.exclude, skipHidden: r.skipHidden)
            let d = FileList.write(entries, format: r.format)
            if let o = r.out {
                do { try System.write(d, to: URL(fileURLWithPath: (o as NSString).expandingTildeInPath)) } catch { return out(error.localizedDescription, 1) }
                return out(Lf(L("%d items written to %@."), entries.count, o))
            }
            return out(String(decoding: d, as: UTF8.self))
        default:
            return nil
        }
    }

    /// A running app saves its index and says so; waits up to 3 s (then reads what is on disk).
    static func askRunningAppToSave(_ url: URL) {
        if System.selfTest { return System.record("post tool:search:save") }
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: AppInfo.bundleID).contains { $0.processIdentifier != getpid() }
        guard running else { return }
        let request = UUID().uuidString
        var done = false
        let center = DistributedNotificationCenter.default()
        let token = center.addObserver(forName: Notification.Name(AppInfo.bundleID + ".search-saved"), object: nil, queue: .main) { n in
            if n.object as? String == request { done = true }
        }
        defer { center.removeObserver(token) }
        System.postToRunningApp("tool:search:save \(request)")
        let end = Date().addingTimeInterval(3)
        while !done && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    }
}
