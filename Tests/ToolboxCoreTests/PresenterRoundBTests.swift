import XCTest
@testable import ToolboxCore

final class PresenterRoundBTests: XCTestCase {
    func testFavouritesAndGradient() {
        XCTAssertEqual(PenFavourites.colour(forKey: "1", in: PenFavourites.defaults), "#FF2D2D")
        XCTAssertNil(PenFavourites.colour(forKey: "6", in: PenFavourites.defaults))
        XCTAssertNil(PenFavourites.colour(forKey: "3", in: ["#000000"]))
        XCTAssertEqual(PenFavourites.hex(0, 1, 1), "#FF0000")
        XCTAssertEqual(PenFavourites.hex(1.0 / 3, 1, 1), "#00FF00")
        let (a, b) = PenFavourites.gradient(hue: 0.1)
        XCTAssertTrue(PenFavourites.isHex(a) && PenFavourites.isHex(b))
        XCTAssertNotEqual(a, b)
        XCTAssertEqual(PenFavourites.gradient(hue: 1.1).0, a, "hues wrap")
        XCTAssertFalse(PenFavourites.isHex("#12345G"))
    }

    func testSelectionPasteAndClipboard() {
        var board = DrawBoard()
        let a = DrawItem(id: board.newID(), shape: .line, points: [CGPoint(x: 0, y: 0), CGPoint(x: 50, y: 0)], color: "#FF0000", width: 4, created: 0)
        let b = DrawItem(id: board.newID(), shape: .rectangle, points: [CGPoint(x: 200, y: 200), CGPoint(x: 260, y: 240)], color: "#00FF00", width: 4, created: 0)
        board.add(a); board.add(b)
        XCTAssertEqual(DrawSelection.ids(in: CGRect(x: -10, y: -10, width: 80, height: 30), items: board.items), [a.id])
        XCTAssertEqual(DrawSelection.click(CGPoint(x: 25, y: 0), items: board.items, selection: []), [a.id])
        XCTAssertEqual(DrawSelection.click(CGPoint(x: 25, y: 0), items: board.items, selection: [a.id]), [])
        XCTAssertEqual(DrawSelection.click(CGPoint(x: 500, y: 500), items: board.items, selection: [a.id]), [], "empty space clears")
        let data = AnnotationClipboard.encode([a, b])
        let back = AnnotationClipboard.decode(data)
        XCTAssertEqual(back, [a, b])
        XCTAssertEqual(DrawSelection.pasteOffset(back, existing: board.items), CGPoint(x: 20, y: 20))
        XCTAssertEqual(DrawSelection.pasteOffset(back, existing: []), .zero)
        let ids = board.paste(back, offset: CGPoint(x: 20, y: 20), now: 9)
        XCTAssertEqual(board.items.count, 4)
        XCTAssertEqual(ids.count, 2)
        XCTAssertTrue(ids.isDisjoint(with: [a.id, b.id]))
        XCTAssertEqual(board.items[2].points[0], CGPoint(x: 20, y: 20))
        board.undo()
        XCTAssertEqual(board.items.count, 2, "a paste is one undo step")
        board.remove([a.id, b.id])
        XCTAssertTrue(board.items.isEmpty)
        board.undo()
        XCTAssertEqual(board.items.count, 2)
        let old = try? JSONDecoder().decode(DrawItem.self, from: Data(##"{"id":1,"shape":"line","points":[[0,0],[1,1]],"color":"#FF0000","width":3,"highlighter":false,"filled":false,"blur":0,"lines":[],"textSize":0,"rightAligned":false,"created":0}"##.utf8))
        XCTAssertNotNil(old, "drawings saved before the gradient pen still load")
    }

    func testAutoEraseToggleAndCrop() {
        XCTAssertEqual(AutoEraseToggle.next(current: .never, setting: .never), .afterSeconds)
        XCTAssertEqual(AutoEraseToggle.next(current: .never, setting: .immediately), .immediately)
        XCTAssertEqual(AutoEraseToggle.next(current: .afterSeconds, setting: .afterSeconds), .never)
        XCTAssertEqual(CropArea.pixels(CGRect(x: 10, y: 10, width: 100, height: 50), scale: 2, limit: CGSize(width: 1000, height: 1000)), CGRect(x: 20, y: 20, width: 200, height: 100))
        XCTAssertEqual(CropArea.pixels(CGRect(x: 900, y: 0, width: 300, height: 50), scale: 1, limit: CGSize(width: 1000, height: 1000))?.width, 100, "clipped to the picture")
        XCTAssertNil(CropArea.pixels(CGRect(x: 0, y: 0, width: 0.5, height: 50), scale: 1, limit: CGSize(width: 100, height: 100)))
        XCTAssertTrue(DrawKeys.list.contains { $0.keys == "⇧⌘C / ⇧⌘S" })
    }
}
