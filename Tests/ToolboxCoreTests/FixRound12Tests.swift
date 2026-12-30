import XCTest
@testable import ToolboxCore

/// Fix round 12 (Sidedesk run 11).
final class FixRound12Tests: XCTestCase {
    /// BUG 53: hashing a big file inside one long background job keeps no read buffers (they used to pile up until the
    /// job ended: a launch items scan reached 2.1 GB).
    func testHashingKeepsNoReadBuffers() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("gt-hash-\(UUID().uuidString).bin")
        defer { try? FileManager.default.removeItem(at: url) }
        let mb = 96
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let h = try FileHandle(forWritingTo: url)
        let block = Data(repeating: 0xA5, count: 1 << 20)
        for _ in 0..<mb { h.write(block) }
        try h.close()
        var grew = 0.0
        let done = expectation(description: "hashed")
        DispatchQueue.global(qos: .utility).async {
            let before = SearchMemoryBench.footprint().now
            var peak = before
            _ = try? MultiHasher.hash(file: url, algorithms: [.sha256], progress: { _ in peak = max(peak, SearchMemoryBench.footprint().now) })
            grew = peak - before
            done.fulfill()
        }
        wait(for: [done], timeout: 60)
        XCTAssertLessThan(grew, 32, "hashing \(mb) MB grew the footprint by \(grew) MB")
    }
}
