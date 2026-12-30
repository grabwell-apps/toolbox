import XCTest
@testable import ToolboxCore

/// Fix round 5: the core rules behind the fixes for Sidedesk run 3 (BUG 34-37).
final class FixRound5Tests: XCTestCase {
    func key(_ s: String) -> ResultSorter.TextKey { ResultSorter.TextKey(s) }

    // BUG 35: the compact sort keys order exactly like the per-item keys did.
    func testNaturalCompareIsThreeWay() {
        func cmp(_ a: String, _ b: String) -> Int {
            let x = Array(a.utf8), y = Array(b.utf8)
            return x.withUnsafeBufferPointer { p in y.withUnsafeBufferPointer { q in
                ResultSorter.naturalCompare(.init(p.baseAddress, 0, p.count), .init(q.baseAddress, 0, q.count))
            } }
        }
        XCTAssertEqual(cmp("file2", "file10"), -1)
        XCTAssertEqual(cmp("file10", "file2"), 1)
        XCTAssertEqual(cmp("file2", "file02"), -1)
        XCTAssertEqual(cmp("x", "x"), 0)
        XCTAssertEqual(cmp("", ""), 0)
        XCTAssertEqual(cmp("a", "ab"), -1)
        XCTAssertEqual(cmp("v1.9", "v1.10"), -1)
        // A key in two pieces (a folder's path, then a name) compares like the joined text.
        let joined = Array("/users/shared/file 10".utf8), parts = Array("/users/shared/file 9".utf8)
        let r = joined.withUnsafeBufferPointer { p in parts.withUnsafeBufferPointer { q in
            ResultSorter.naturalCompare(.init(p.baseAddress, 0, 14, then: 14, p.count - 14), .init(q.baseAddress, 0, q.count))
        } }
        XCTAssertEqual(r, 1, "file 10 after file 9 across the two pieces")
    }

    func testCompactColumnsSortLikeTextKeys() {
        let idx = FileIndex()
        var all: [UInt32] = []
        idx.write {
            let root = idx.addRoot(path: "/r", kind: .folder)
            let a = idx.add(.init(name: "Photos 10", isFolder: true), to: root)
            let b = idx.add(.init(name: "photos 9", isFolder: true), to: root)
            let c = idx.add(.init(name: "Écran", isFolder: true), to: root)
            all = [a, b, c]
            for (k, f) in [a, b, c].enumerated() {
                for n in ["IMG 2.JPG", "img 10.jpg", "Café.txt", "notes", "IMG 02.jpg", "z\(k).md"] {
                    all.append(idx.add(.init(name: n, isFolder: false, size: Int64(n.count * (k + 1))), to: f))
                }
            }
        }
        let paths = idx.read { Dictionary(uniqueKeysWithValues: all.map { ($0, idx.path($0)) }) }
        let names = idx.read { Dictionary(uniqueKeysWithValues: all.map { ($0, idx.name($0)) }) }
        func folder(_ i: UInt32) -> String { idx.read { idx.parentPath(i) } }
        for column in ["name", "path", "fullpath", "ext", "size", "type", "attributes"] {
            var items = all.shuffled()
            XCTAssertTrue(ResultSorter.sort(&items, index: idx, spec: SortSpec(column: column), foldersFirst: false))
            for (x, y) in zip(items, items.dropFirst()) {
                switch column {
                case "name": XCTAssertFalse(key(names[y]!) < key(names[x]!), "\(column): \(names[x]!) before \(names[y]!)")
                case "path":
                    XCTAssertFalse(key(folder(y)) < key(folder(x)), "\(column): \(folder(x)) before \(folder(y))")
                    if key(folder(x)) == key(folder(y)) { XCTAssertFalse(key(names[y]!) < key(names[x]!), "path ties fall back to the name") }
                case "fullpath": XCTAssertFalse(key(paths[y]!) < key(paths[x]!), "\(column): \(paths[x]!) before \(paths[y]!)")
                default: break
                }
            }
        }
        var bySize = all
        XCTAssertTrue(ResultSorter.sort(&bySize, index: idx, spec: SortSpec(column: "size", ascending: false), foldersFirst: true))
        idx.read {
            XCTAssertEqual(bySize.prefix(3).map { idx.isFolder($0) }, [true, true, true], "folders first")
            let files = bySize.dropFirst(3).map { idx.sizeOf($0) }
            XCTAssertEqual(files, files.sorted(by: >))
        }
    }

    /// Sort keys live in pages mapped for the sort, which go back to macOS afterwards (the allocator kept freed blocks).
    func testPageArray() {
        let a = PageArray<UInt32>()
        for k in 0..<5000 { a.append(UInt32(k)) }
        XCTAssertEqual(a.count, 5000)
        XCTAssertEqual(a[4999], 4999)
        var b = a.buffer
        b.sort(by: >)
        XCTAssertEqual(a[0], 4999, "sorted in place")
        let bytes = PageArray<UInt8>(capacity: 3)
        let four: [UInt8] = [1, 2, 3, 4]
        four.withUnsafeBufferPointer { bytes.append(contentsOf: $0) }
        XCTAssertEqual(Array(bytes.buffer), four)
        XCTAssertEqual(PageArray<Double>().buffer.count, 0)
        let before = SearchMemoryBench.footprint().now
        autoreleasepool {
            let big = PageArray<UInt64>(capacity: 4 << 20)
            for k in 0..<(4 << 20) { big.append(UInt64(k)) } // 32 MB touched
            // At least 12 of the 32 MB show (under memory pressure macOS compresses part of it at once).
            XCTAssertGreaterThan(SearchMemoryBench.footprint().now, before + 12)
        }
        XCTAssertLessThan(SearchMemoryBench.footprint().now, before + 8, "the pages went back when the array went")
    }

    // BUG 36: the reply between the app and the command line.
    func testRunReply() {
        let (params, token) = RunReply.split(["arg00": "/x", RunReply.parameter: "T", "k": "v"])
        XCTAssertEqual(params, ["arg00": "/x", "k": "v"])
        XCTAssertEqual(token, "T")
        XCTAssertNil(RunReply.split(["arg00": "/x"]).token)
        XCTAssertNil(RunReply.split([RunReply.parameter: ""]).token, "an empty token is no token")
        XCTAssertEqual(RunArguments.fromLink(params), ["/x", "k=v"], "the token never reaches the tool")
        let r = RunReply.decode(RunReply.userInfo(code: 1, message: "not indexed"))
        XCTAssertEqual(r?.code, 1)
        XCTAssertEqual(r?.message, "not indexed")
        XCTAssertNil(RunReply.decode(["message": "no code"]))
        XCTAssertEqual(RunReply.notificationName(bundleID: "a.b"), "a.b.reply")
    }

    // BUG 37: sensors in natural order, ties broken by name then id.
    func testSensorsInNaturalOrder() {
        let raw = ["CPU die 10", "CPU die 1 #2", "CPU die 2", "CPU die 1", "CPU die 10 #2", "Battery #2", "Battery"]
        let list = raw.map { SensorReading(id: $0, name: $0, kind: .temperature, value: 40) }
        let shown = SensorLayout().apply(list).map(\.name)
        XCTAssertEqual(shown.filter { $0.hasPrefix("CPU") }, ["CPU die 1", "CPU die 1 #2", "CPU die 2", "CPU die 10", "CPU die 10 #2"])
        XCTAssertEqual(shown.filter { $0.hasPrefix("Battery") }, ["Battery", "Battery #2"])
        var layout = SensorLayout()
        layout.order = ["CPU die 2"]
        XCTAssertEqual(layout.apply(list).first?.name, "CPU die 2", "the user's own order still comes first")
    }
}
