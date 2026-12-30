import Foundation

// Hosts profiles: several hosts files (local, downloaded, combined) of which one can be made the system hosts file.

public enum HostsProfileKind: String, Codable, CaseIterable, Sendable {
    case local, remote, combined
    public var title: String {
        switch self {
        case .local: return L("Local")
        case .remote: return L("Remote")
        case .combined: return L("Combined")
        }
    }
}

public struct HostsProfile: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var kind: HostsProfileKind
    /// Remote: the address it downloads from.
    public var url = ""
    /// Combined: the ids of the local and remote profiles it merges, in order.
    public var members: [String] = []
    /// Remote: the server's Last-Modified of the last download, and when that was (nil = never downloaded).
    public var lastModified = ""
    public var downloaded: Date?
    public var lastError = ""
    public var failureNotified = false
    /// Active remote or combined profile whose text changed in the background: waits for Apply.
    public var updateReady = false
    public var isOriginal = false

    public init(id: String = UUID().uuidString, name: String, kind: HostsProfileKind) {
        self.id = id; self.name = name; self.kind = kind
    }

    public var isReadOnly: Bool { kind != .local }
    public var isAvailable: Bool { kind != .remote || downloaded != nil }
}

/// The list of profiles and which one is the system hosts file.
public struct HostsLibrary: Codable, Equatable, Sendable {
    public var profiles: [HostsProfile] = []
    public var activeID: String?
    public init() {}

    public static let fileName = "profiles.json"
    public static let defaultLocalText = "127.0.0.1\tlocalhost\n255.255.255.255\tbroadcasthost\n::1\tlocalhost\nfe80::1%lo0\tlocalhost\n"

    public static func decode(_ d: Data?) -> HostsLibrary {
        guard let d else { return HostsLibrary() }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        return (try? dec.decode(HostsLibrary.self, from: d)) ?? HostsLibrary()
    }
    public func encoded() -> Data {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]; e.dateEncodingStrategy = .iso8601
        return (try? e.encode(self)) ?? Data()
    }

    /// Local, then remote, then combined; each in the order they were made.
    public var ordered: [HostsProfile] { HostsProfileKind.allCases.flatMap { k in profiles.filter { $0.kind == k } } }
    public func profile(_ id: String?) -> HostsProfile? { id.flatMap { i in profiles.first { $0.id == i } } }
    public var active: HostsProfile? { profile(activeID) }
    public mutating func modify(_ id: String, _ f: (inout HostsProfile) -> Void) {
        if let i = profiles.firstIndex(where: { $0.id == id }) { f(&profiles[i]) }
    }

    /// "Hosts File", then "Hosts File 2", "Hosts File 3"…
    public func uniqueName(_ base: String, excluding: String? = nil) -> String {
        let taken = Set(profiles.filter { $0.id != excluding }.map { $0.name.lowercased() })
        if !taken.contains(base.lowercased()) { return base }
        var n = 2
        while taken.contains("\(base) \(n)".lowercased()) { n += 1 }
        return "\(base) \(n)"
    }

    public enum NameError: Error, LocalizedError, Equatable {
        case slash, exists
        public var errorDescription: String? {
            switch self {
            case .slash: return L("A name can't contain a forward slash.")
            case .exists: return L("A hosts file with that name already exists.")
            }
        }
    }

    /// Renames in place. An empty or unchanged name is ignored (false).
    @discardableResult
    public mutating func rename(_ id: String, to raw: String) throws -> Bool {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let p = profile(id), p.name != name else { return false }
        if name.contains("/") { throw NameError.slash }
        if profiles.contains(where: { $0.id != id && $0.name.lowercased() == name.lowercased() }) { throw NameError.exists }
        modify(id) { $0.name = name }
        return true
    }

    /// Remove is only offered while more than one profile is left.
    public var canRemove: Bool { profiles.count > 1 }

    /// The next profile in the list, or the previous one when it was last.
    public func neighbour(of id: String) -> HostsProfile? {
        let list = ordered
        guard let i = list.firstIndex(where: { $0.id == id }) else { return nil }
        if i + 1 < list.count { return list[i + 1] }
        return i > 0 ? list[i - 1] : nil
    }

    /// Which profile becomes active when this one is removed (nil when it isn't active).
    public func successorOnRemove(_ id: String) -> HostsProfile? { activeID == id ? neighbour(of: id) : nil }

    /// Removes the profile (and it from combined profiles); returns the profile that became active, if any.
    @discardableResult
    public mutating func remove(_ id: String) -> HostsProfile? {
        guard canRemove else { return nil }
        let next = successorOnRemove(id)
        profiles.removeAll { $0.id == id }
        for i in profiles.indices { profiles[i].members.removeAll { $0 == id } }
        if activeID == id { activeID = next?.id }
        return next
    }

    /// Previous / next profile for the shortcuts: Local, Remote, Combined, wrapping round, skipping files not yet
    /// downloaded.
    public func step(from id: String?, by delta: Int) -> HostsProfile? {
        let list = ordered.filter(\.isAvailable)
        guard !list.isEmpty else { return nil }
        guard let id, let i = list.firstIndex(where: { $0.id == id }) else { return delta >= 0 ? list.first : list.last }
        let j = ((i + delta) % list.count + list.count) % list.count
        return list[j]
    }

    /// Combined profiles that include this profile.
    public func combinedContaining(_ id: String) -> [HostsProfile] { profiles.filter { $0.kind == .combined && $0.members.contains(id) } }

    /// Local and remote profiles a combined profile can include.
    public var combinable: [HostsProfile] { ordered.filter { $0.kind != .combined } }

    /// The merged text: each part headed with its profile's name.
    public static func combinedText(_ parts: [(name: String, text: String)]) -> String {
        parts.map { p in
            var t = p.text
            if !t.isEmpty && !t.hasSuffix("\n") { t += "\n" }
            return "# Hosts File: \(p.name)\n" + t
        }.joined(separator: "\n")
    }

    // MARK: Remote profiles

    /// Only http:// and https:// addresses with a host are accepted.
    public static func remoteURL(_ s: String) -> URL? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let u = URL(string: t), let scheme = u.scheme?.lowercased(), scheme == "http" || scheme == "https", let h = u.host, !h.isEmpty else { return nil }
        return u
    }

    public func hasRemote(_ url: URL) -> Bool { profiles.contains { $0.kind == .remote && $0.url == url.absoluteString } }

    /// A remote profile is named after the address's host, numbered on a clash.
    public func remoteName(for url: URL) -> String { uniqueName(url.host ?? L("Remote File")) }

    /// A file dropped or opened is imported under its own name (numbered on a clash).
    public func importName(for fileName: String) -> String {
        let base = (fileName as NSString).deletingPathExtension
        return uniqueName(base.isEmpty ? L("Hosts File") : base)
    }
}

/// What a download of a remote hosts file means.
public enum RemoteHosts {
    public struct Reply: Equatable, Sendable {
        public var status: Int
        public var contentType: String
        public var lastModified: String
        public var body: Data
        public init(status: Int, contentType: String, lastModified: String = "", body: Data) {
            self.status = status; self.contentType = contentType; self.lastModified = lastModified; self.body = body
        }
    }

    public enum Outcome: Equatable, Sendable {
        case unchanged
        case updated(String)
        case refused(String)
        case failed(String)
    }

    /// Unchanged replies (304, the same Last-Modified, or the same text) do nothing; only plain text is accepted.
    public static func evaluate(_ r: Reply, previousText: String?, previousLastModified: String) -> Outcome {
        if r.status == 304 { return .unchanged }
        guard (200..<300).contains(r.status) else { return .failed(Lf(L("Failed to download (the server answered %d)."), r.status)) }
        let type = r.contentType.lowercased()
        if type.contains("html") { return .refused(L("The address returned a web page, not a hosts file.")) }
        if type.hasPrefix("image/") { return .refused(L("The address returned a picture, not a hosts file.")) }
        if !type.isEmpty && !type.hasPrefix("text/plain") && !type.contains("octet-stream") { return .refused(Lf(L("The address returned “%@”, not plain text."), r.contentType)) }
        let text = String(decoding: r.body, as: UTF8.self)
        let head = text.prefix(200).lowercased()
        if head.contains("<html") || head.contains("<!doctype") { return .refused(L("The address returned a web page, not a hosts file.")) }
        if !r.lastModified.isEmpty && r.lastModified == previousLastModified && previousText != nil { return .unchanged }
        if text == previousText { return .unchanged }
        return .updated(text)
    }

    public static let defaultInterval: Double = 3600
    public static let intervals: [Double] = [300, 900, 1800, 3600, 10800, 21600, 43200, 86400, 259200, 604800]
    public static func clamp(_ seconds: Double) -> Double { min(604_800, max(300, seconds)) }

    public static func intervalTitle(_ s: Double) -> String {
        if s < 3600 { return Lf(L("%d minutes"), Int(s / 60)) }
        if s < 86400 { return s == 3600 ? L("1 hour") : Lf(L("%d hours"), Int(s / 3600)) }
        return s == 86400 ? L("1 day") : Lf(L("%d days"), Int(s / 86400))
    }

    /// When the network comes back: update at once if any remote file was never downloaded, else restart the timer.
    public static func onReconnect(_ remotes: [HostsProfile]) -> Bool { remotes.contains { $0.kind == .remote && $0.downloaded == nil } }
}
