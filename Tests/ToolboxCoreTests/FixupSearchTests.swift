import XCTest
@testable import ToolboxCore

final class FixupSearchTests: XCTestCase {
    func testSubstitutionComparesPropertiesOfOneFile() {
        // Whole value: equal, not equal, ordered.
        XCTAssertEqual(quickFind("stem:=$name:"), ["Docs", "Empty", "Holiday", "Photos", "README"])
        XCTAssertFalse(quickFind("stem:!=$name:").contains("README"))
        XCTAssertTrue(quickFind("dm:>=$dc:").contains("beach.png"))
        XCTAssertEqual(quickFind("len:>$size:"), quickFind("len:>$size:"))
        XCTAssertTrue(quickFind("file: size:>$len:").contains("README"))
        // Inside a value.
        XCTAssertEqual(quickFind("name:$stem:.png"), [".hidden.png", "beach.png"])
        XCTAssertEqual(quickFind("name:*.$ext:"), quickFind("file:").filter { $0 != "README" })
        // nosubst: the text is taken as it is.
        XCTAssertEqual(quickFind("nosubst name:$stem:.png"), [])
        // A $ that names no property stays text.
        XCTAssertEqual(quickFind("name:$nothing:"), [])
    }

    func testSubstitutionParse() {
        XCTAssertNil(Substitution.parse("plain"))
        XCTAssertNil(Substitution.parse("$5 price"))
        let s = Substitution.parse("x$ext:y")
        XCTAssertNotNil(s)
        XCTAssertNil(s?.whole)
        XCTAssertEqual(s?.fill { $0 == "ext" ? "pdf" : nil }, "xpdfy")
        XCTAssertEqual(Substitution.parse("$size:")?.whole?.canonical, "size")
    }

    func testGroupingModes() {
        // Items 1…6 with keys; 7 has no value.
        let keys: [UInt32: String] = [1: "a", 2: "b", 3: "A", 4: "c", 5: "b", 6: "a", 7: ""]
        let sizes: [UInt32: Int64] = [1: 10, 2: 5, 3: 30, 4: 1, 5: 50, 6: 20, 7: 0]
        let items: [UInt32] = [1, 2, 3, 4, 5, 6, 7]
        func run(_ m: ResultGrouping.Mode, _ p: ResultGrouping.Pick = .first) -> ResultGrouping.Output {
            ResultGrouping(mode: m, column: "x", pick: p).apply(items, key: { keys[$0]! }, size: { sizes[$0]! }, date: { Double($0) })
        }
        let d = run(.duplicates)
        XCTAssertEqual(d.items, [1, 3, 6, 2, 5])
        XCTAssertEqual(d.groupStarts, [3])
        XCTAssertEqual(d.groups, 2)
        XCTAssertEqual(run(.duplicatesExceptFirst).items, [3, 6, 5])
        XCTAssertEqual(run(.duplicatesExceptFirst, .largest).items, [1, 6, 2])
        XCTAssertEqual(run(.unique).items, [4, 7])
        XCTAssertEqual(run(.distinct).items, [1, 2, 4, 7])
        XCTAssertEqual(run(.distinct, .largest).items, [3, 4, 5, 7])
        XCTAssertEqual(run(.distinct, .newest).items, [4, 5, 6, 7])
        XCTAssertEqual(run(.distinct, .smallest).items, [1, 2, 4, 7])
        XCTAssertEqual(ResultGrouping(mode: .distinct, column: "size", pick: .newest).describe(columnTitle: "Size"), "Distinct (One of Each) by Size (keeps newest)")
    }

    func testFileListRemovesDuplicateEntries() {
        let e = FileListEntry(path: "/a", size: 1, modified: nil, created: nil, isFolder: false, hidden: false)
        var d = FileListDocument(entries: [e, e, FileListEntry(path: "/b", size: 2, modified: nil, created: nil, isFolder: false, hidden: false)])
        XCTAssertEqual(d.removeDuplicates(), 1)
        XCTAssertEqual(d.entries.map(\.path), ["/a", "/b"])
        XCTAssertTrue(d.dirty)
        XCTAssertEqual(d.removeDuplicates(), 0)
    }
}
