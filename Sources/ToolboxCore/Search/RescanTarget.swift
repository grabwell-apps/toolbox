import Foundation

/// What `run search rescan <path>` (and anything else that reads one folder again on the user's request) may do with
/// a path (fix round 6, BUG 38). The check happens before anything is scheduled, so the reply tells the truth: a path
/// that doesn't exist, isn't a folder or can't be opened is refused, and so is one the indexed place never enters
/// (another disk's mount point under "/", a folder left out by the settings).
public enum RescanTarget: Equatable, Sendable {
    /// One of the indexed places itself (a folder, a disk or a file list): read it again as a whole.
    case place(String)
    /// A folder inside the indexed place at this path: read it and everything below it again.
    case inside(String)
    case missing
    case notFolder
    case unreadable
    /// Not in any indexed place (or on another disk that the place holding it doesn't enter).
    case outside
    /// Inside the place at this path, but File Search's settings leave it out.
    case leftOut(String)

    /// What is on disk at a path, as far as a rescan cares.
    public enum DiskState: Equatable, Sendable { case folder, file, missing, unreadable }

    /// `stat` and `access`: a folder we may list and enter, a file, nothing, or a folder this account can't open.
    /// (macOS's privacy refusals don't show here; those folders are tried again, which is the point of a rescan.)
    public static func diskState(_ path: String) -> DiskState {
        var st = stat()
        guard stat(path, &st) == 0 else { return errno == EACCES ? .unreadable : .missing }
        guard st.st_mode & S_IFMT == S_IFDIR else { return .file }
        return access(path, R_OK | X_OK) == 0 ? .folder : .unreadable
    }

    /// The indexed place (not a file list) that holds `path`: the deepest one, so a disk indexed as its own place
    /// wins over "/".
    public static func holder(of path: String, in sources: [IndexSource]) -> IndexSource? {
        sources.filter { $0.kind != .fileList && (path == $0.path || path.hasPrefix($0.path == "/" ? "/" : $0.path + "/")) }
            .max { $0.path.count < $1.path.count }
    }

    public static func check(_ path: String, sources: [IndexSource], rules: IndexRules,
                             state: (String) -> DiskState = RescanTarget.diskState) -> RescanTarget {
        // A file list is a file: it only has to exist.
        if let list = sources.first(where: { $0.kind == .fileList && $0.path == path }) {
            return state(path) == .missing ? .missing : .place(list.path)
        }
        switch state(path) {
        case .missing: return .missing
        case .file: return .notFolder
        case .unreadable: return .unreadable
        case .folder: break
        }
        if let src = sources.first(where: { $0.kind != .fileList && $0.path == path }) { return .place(src.path) }
        guard let src = holder(of: path, in: sources) else { return .outside }
        if rules.excludes(path: path, below: src.path) {
            // Other disks' mount points and the data volume's second name are their own places, never part of "/".
            var p = path
            while p.count > src.path.count && p.count > 1 {
                if IndexRules.alwaysExcluded.contains(p) { return .outside }
                p = (p as NSString).deletingLastPathComponent
            }
            return .leftOut(src.path)
        }
        return .inside(src.path)
    }

    /// The command line's error for a refused path (nil when the rescan may go ahead).
    public func refusal(for path: String) -> String? {
        switch self {
        case .place, .inside: return nil
        case .missing: return Lf(L("“%@” doesn't exist, so there is nothing to read again."), path)
        case .notFolder: return Lf(L("“%@” is a file, not a folder: give the folder that holds it."), path)
        case .unreadable: return Lf(L("“%@” can't be opened by this account, so it can't be read again."), path)
        case .outside: return Lf(L("“%@” isn't in an indexed place, so there is nothing to read again. Add it under Settings › File Search › Folders."), path)
        case .leftOut(let place): return Lf(L("“%@” is inside “%@” but File Search's settings leave it out (Settings › File Search › Left out of the index), so there is nothing to read again."), path, place)
        }
    }
}
