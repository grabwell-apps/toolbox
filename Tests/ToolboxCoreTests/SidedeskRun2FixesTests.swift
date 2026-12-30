import XCTest
@testable import ToolboxCore

/// Fixes after the second real-Mac test: the index never reads private data again on its own, stale entries are
/// pruned without being read, and the index can be released.
final class SidedeskRun2FixesTests: XCTestCase {
    var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("tb-run2-\(UUID().uuidString)")
        let fm = FileManager.default
        for rel in ["Library/Containers/com.example.app/Data", "Library/Weather/cache", "Library/Application Support/Mine", "Docs/sub", "Locked"] {
            try fm.createDirectory(at: dir.appendingPathComponent(rel), withIntermediateDirectories: true)
        }
        for rel in ["Library/Containers/com.example.app/Data/secret.db", "Library/Weather/cache/w.db", "Library/Application Support/Mine/notes.txt",
                    "Docs/a.txt", "Docs/sub/b.txt", "Locked/hidden.txt"] {
            fm.createFile(atPath: dir.appendingPathComponent(rel).path, contents: Data("x".utf8))
        }
    }

    override func tearDownWithError() throws {
        chmod(dir.appendingPathComponent("Locked").path, 0o755)
        try? FileManager.default.removeItem(at: dir)
    }

    /// Rules for an index whose home folder is the test folder.
    func rules(privateData: Bool = false) -> IndexRules {
        var r = IndexRules()
        r.home = dir.path
        r.skipOtherAppsData = !privateData
        return r
    }

    /// An index of the test folder built with private data included (as an older version did).
    func staleIndex() -> FileIndex {
        let index = FileIndex()
        let root = index.write { index.addRoot(path: dir.path, kind: .folder) }
        IndexWalker(index: index, rules: rules(privateData: true)).walk(root)
        return index
    }

    func find(_ index: FileIndex, _ rel: String) -> UInt32? { index.read { index.find(dir.appendingPathComponent(rel).path) } }

    // MARK: Private data

    func testPrivateDataList() {
        let h = "/Users/someone"
        for rel in ["Library/Containers", "Library/Group Containers", "Library/Biome", "Library/DuetExpertCenter", "Library/Weather",
                    "Library/Mail", "Library/Messages", "Library/Safari", "Library/Application Support/AddressBook", "Pictures/Photos Library.photoslibrary"] {
            XCTAssertTrue(PrivateData.isPrivateFolder(h + "/" + rel, home: "/Users/me"), rel)
        }
        for p in ["/private/var/protected", "/Library/Trial", "/System/Library/AssetsV2/com_apple_MobileAsset_UAF_FM_Visual"] {
            XCTAssertTrue(PrivateData.isPrivateFolder(p), p)
        }
        for rel in ["Library", "Library/Application Support", "Library/Caches", "Documents", "Pictures", "Library/Application Support/PowerToys for Mac"] {
            XCTAssertFalse(PrivateData.isPrivateFolder(h + "/" + rel, home: "/Users/me"), rel)
        }
        XCTAssertTrue(PrivateData.isPrivate(h + "/Library/Weather/x/y.db", home: "/Users/me"))
        XCTAssertFalse(PrivateData.isPrivate(h + "/Documents/Weather", home: "/Users/me"))
        // The Full Disk Access probe still reads only the privacy database.
        for p in FullDiskAccessProbe.paths(home: h) { XCTAssertFalse(FullDiskAccessProbe.isOtherAppsData(p)) }
    }

    func testOtherPeoplesHomesAreLeftOutUnlessAsked() {
        var r = IndexRules()
        r.home = "/Users/me"
        XCTAssertTrue(r.skipFolder(path: "/Users/other", name: "other", hidden: false))
        XCTAssertFalse(r.skipFolder(path: "/Users/me", name: "me", hidden: false))
        XCTAssertFalse(r.skipFolder(path: "/Users/Shared", name: "Shared", hidden: false))
        XCTAssertFalse(r.skipFolder(path: "/Users/other/Documents", name: "Documents", hidden: false), "only the home folder itself is checked while walking")
        XCTAssertTrue(r.excludes(path: "/Users/other/Documents/x", below: "/"))
        XCTAssertFalse(r.excludes(path: "/Users/me/Documents/x", below: "/"))
        XCTAssertFalse(r.excludes(path: "/Users/other/Documents/x", below: "/Users/other"), "a folder the user added is never excluded by what holds it")
        var s = IndexSettings()
        XCTAssertTrue(s.rules.skipOtherHomes)
        s.otherUsersHomes = true
        XCTAssertFalse(s.rules.skipOtherHomes)
    }

    // MARK: Stale entries

    func testPruneRemovesEntriesTheRulesLeaveOut() {
        let index = staleIndex()
        XCTAssertNotNil(find(index, "Library/Containers/com.example.app/Data/secret.db"))
        XCTAssertNotNil(find(index, "Library/Weather/cache/w.db"))
        let removed = index.write { IndexWalker.prune(index, rules: rules()) }
        XCTAssertEqual(removed, 7, "Containers with its 3 entries, Weather with its 2, nothing else")
        XCTAssertNil(find(index, "Library/Containers"))
        XCTAssertNil(find(index, "Library/Weather"))
        XCTAssertNotNil(find(index, "Library/Application Support/Mine/notes.txt"))
        XCTAssertNotNil(find(index, "Docs/sub/b.txt"))
    }

    func testRescanNeverReadsStaleExcludedFolders() {
        for fast in [false, true] {
            let index = staleIndex()
            let root = index.read { index.roots[0].index }
            let w = IndexWalker(index: index, rules: rules())
            var read: [String] = []
            w.willRead = { read.append($0) }
            w.rescan(root, deep: true, fast: fast)
            XCTAssertFalse(read.contains { $0.contains("/Library/Containers") || $0.contains("/Library/Weather") }, "fast \(fast): \(read)")
            XCTAssertNil(find(index, "Library/Containers/com.example.app"), "fast \(fast)")
            XCTAssertNil(find(index, "Library/Weather/cache"), "fast \(fast)")
            XCTAssertNotNil(find(index, "Docs/sub/b.txt"))
        }
        // Started on a stale folder directly (a change event from an old index): it leaves unread.
        let index = staleIndex()
        let stale = find(index, "Library/Containers/com.example.app")!
        let w = IndexWalker(index: index, rules: rules())
        var read: [String] = []
        w.willRead = { read.append($0) }
        w.rescan(stale, deep: true)
        XCTAssertTrue(read.isEmpty, "\(read)")
        XCTAssertNil(find(index, "Library/Containers/com.example.app"))
    }

    func testRefusedFolderIsTriedAgainOnlyWhenAsked() throws {
        let locked = dir.appendingPathComponent("Locked").path
        XCTAssertEqual(chmod(locked, 0), 0)
        let index = FileIndex()
        let root = index.write { index.addRoot(path: dir.path, kind: .folder) }
        let first = IndexWalker(index: index, rules: rules())
        var read: [String] = []
        first.willRead = { read.append($0) }
        first.walk(root)
        XCTAssertTrue(read.contains(locked), "the first index tries once")
        XCTAssertTrue(first.unreadableFolders.contains(locked))
        let lockedID = try XCTUnwrap(find(index, "Locked"))
        XCTAssertTrue(index.read { index.flagSet(lockedID).contains(.unread) })

        // Automatic rescans (catching up, change events) don't ask again, whether deep or started on it.
        let auto = IndexWalker(index: index, rules: rules())
        read = []
        auto.willRead = { read.append($0) }
        auto.rescan(root, deep: true)
        auto.rescan(lockedID, deep: false)
        auto.rescan(root, deep: true, fast: true)
        XCTAssertFalse(read.contains(locked), "\(read)")

        // A rescan the user asked for does (after access was granted, say).
        XCTAssertEqual(chmod(locked, 0o755), 0)
        let asked = IndexWalker(index: index, rules: rules())
        asked.retryUnread = true
        read = []
        asked.willRead = { read.append($0) }
        asked.rescan(root, deep: true, fast: true)
        XCTAssertTrue(read.contains(locked))
        XCTAssertNotNil(find(index, "Locked/hidden.txt"))
        XCTAssertFalse(index.read { index.flagSet(lockedID).contains(.unread) })
    }

    func testEnginePrunesASavedIndexOnLoadWithoutReadingIt() throws {
        let store = dir.appendingPathComponent("store")
        try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
        let url = store.appendingPathComponent("index.gwsindex")
        let old = staleIndex()
        try old.save(to: url)
        XCTAssertNotNil(find(try FileIndex.load(from: url).0, "Library/Containers/com.example.app/Data/secret.db"))
        // The store folder is inside the indexed folder in this test; leave it out of the comparison.
        var r = rules()
        r.excludedFolders = [store.path]
        let e = IndexEngine(fileURL: url, rules: r)
        e.busyCheck = { false }
        var ready = false
        e.onStatus = { if $0.phase == .ready { ready = true } }
        e.start(sources: [IndexSource(path: dir.path, kind: .folder, label: "t", watch: false)])
        let end = Date().addingTimeInterval(10)
        while !(ready && e.isIdle) && Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
        XCTAssertTrue(ready && e.isIdle)
        XCTAssertNil(find(e.index, "Library/Containers"))
        XCTAssertNil(find(e.index, "Library/Weather"))
        XCTAssertNotNil(find(e.index, "Docs/sub/b.txt"))
        e.stop(save: true)
        XCTAssertNil(find(try FileIndex.load(from: url).0, "Library/Containers"), "the pruned index is what is saved")
    }

    // MARK: Memory (BUG 12)

    func testIndexIsLoadedOnlyWhileSearchingByDefault() {
        var s = SearchSettings()
        XCTAssertFalse(s.keepIndexLoaded)
        XCTAssertFalse(s.startsIndexAtLaunch(indexExists: true), "nothing is loaded at launch")
        XCTAssertTrue(s.releasesIndex(windowsOpen: 0, busy: false))
        XCTAssertFalse(s.releasesIndex(windowsOpen: 1, busy: false))
        XCTAssertFalse(s.releasesIndex(windowsOpen: 0, busy: true), "not while it is being built or caught up")
        s.keepIndexLoaded = true
        XCTAssertTrue(s.startsIndexAtLaunch(indexExists: true))
        XCTAssertFalse(s.startsIndexAtLaunch(indexExists: false))
        XCTAssertFalse(s.releasesIndex(windowsOpen: 0, busy: false))
        // Settings saved before the change (with the old key) still read, with the new default.
        let old = #"{"indexOnLogin": true}"#
        let back: SearchSettings? = JSONObject.decode(JSONObject.merge(JSONObject.encode(SearchSettings())!, over: JSONObject.parse(old)!))
        XCTAssertEqual(back?.keepIndexLoaded, false)
    }

    func testStreamedSaveRoundTripsAcrossPieces() throws {
        // Enough entries for several 1 MB pieces, with non-ASCII names and an odd byte count.
        let index = FileIndex(keepAccessed: true)
        let root = index.write { index.addRoot(path: "/r", kind: .folder) }
        index.write {
            for i in 0..<60_000 {
                index.add(FileIndex.NewItem(name: i % 7 == 0 ? "café-\(i).txt" : "file-\(i).dat", isFolder: false, size: Int64(i), modified: Int32(i),
                                            created: Int32(i), accessed: Int32(i), flags: []), to: root)
            }
        }
        let url = dir.appendingPathComponent("big.gwsindex")
        try index.save(to: url)
        let (back, _) = try FileIndex.load(from: url)
        XCTAssertEqual(back.count, index.count)
        XCTAssertNotNil(back.read { back.find("/r/café-700.txt") })
        XCTAssertEqual(back.read { back.sizeOf(back.find("/r/file-59999.dat")!) }, 59_999)
        // The checksum written while streaming is the one a load checks.
        let data = try Data(contentsOf: url)
        XCTAssertEqual(FileIndex.checksum(data.prefix(data.count - 8)), data.suffix(8).withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) }.littleEndian)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent(".big.gwsindex.saving").path))
        // A damaged byte is still noticed.
        var bad = data
        bad[bad.count / 2] ^= 0xFF
        XCTAssertThrowsError(try FileIndex.decode(bad))
    }
}
