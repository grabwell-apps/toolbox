import ImageIO
import XCTest
@testable import ToolboxCore

/// Round A of M5: more hash algorithms, eD2k and magnet links, crop maths, rulers, estimates, tags, groups.
final class FileToolsRoundTests: XCTestCase {
    func hex(_ a: HashAlgorithm, _ s: String) -> String { hex(a, Data(s.utf8)) }
    func hex(_ a: HashAlgorithm, _ d: Data, pieces: [Int] = []) -> String {
        var h = MultiHasher([a])
        if pieces.isEmpty { h.update(d) } else {
            var i = 0, k = 0
            while i < d.count { let n = min(pieces[k % pieces.count], d.count - i); h.update(d.subdata(in: i..<(i + n))); i += n; k += 1 }
        }
        return Hex.string(h.finish()[a]!)
    }

    func testKnownVectors() {
        XCTAssertEqual(hex(.md4, ""), "31d6cfe0d16ae931b73c59d7e0c089c0")
        XCTAssertEqual(hex(.md4, "abc"), "a448017aaf21d8525fc10ae87aa6729d")
        XCTAssertEqual(hex(.md4, "message digest"), "d9130a8164549fe818874806e1c7014b")
        XCTAssertEqual(hex(.ed2k, "abc"), "a448017aaf21d8525fc10ae87aa6729d")
        XCTAssertEqual(hex(.ripemd160, ""), "9c1185a5c5e9fc54612808977ee8f548b2258d31")
        XCTAssertEqual(hex(.ripemd160, "abc"), "8eb208f7e05d987a9b044a8e98c6b087f15a0bfc")
        XCTAssertEqual(hex(.sha3_256, ""), "a7ffc6f8bf1ed76651c14756a061d662f580ff4de43b49fa82d80a4b80f8434a")
        XCTAssertEqual(hex(.sha3_256, "abc"), "3a985da74fe225b2045c172d6bd390bd855f086e3e9d525b46bfe24511431532")
        XCTAssertEqual(hex(.sha3_224, "abc"), "e642824c3f8cf24ad09234ee7d3c766fc9a3a5168d0c94ad73b46fdf")
        XCTAssertEqual(hex(.sha3_384, "abc"), "ec01498288516fc926459f58e2c6ad8df9b473cb0fc08c2596da7cf0e49be4b298d88cea927ac7f539f1edf228376d25")
        XCTAssertEqual(hex(.sha3_512, "abc"), "b751850b1a57168a5693cd924b6b096e08f621827444f70d884f5d0240d2712e10e116e9192af3c91a7ec57647e3934057340b4cf408d5a56592f8274eec53f0")
        XCTAssertEqual(hex(.keccak256, ""), "c5d2460186f7233c927e7db2dcc703c0e500b653ca82273b7bfad8045d85a470")
        XCTAssertEqual(hex(.blake2b, ""), "786a02f742015903c6c6fd852552d272912f4740e15847618a86e217f71f5419d25e1031afee585313896444934eb04b903a685b1448b755d56f701afe9be2ce")
        XCTAssertEqual(hex(.blake2b, "abc"), "ba80a53f981c4d0d6a2797b69f12f6e94c212f14685ac4b74b12bb6fdbffa2d17d87c5392aab792dc252d5de4533cc9518d38aa8dbf1925ab92386edd4009923")
        XCTAssertEqual(hex(.blake2s, "abc"), "508c5e8c327c14e2e1a72ba34eeb452f37458b209ed63a294d999b4c86675982")
        XCTAssertEqual(hex(.blake3, ""), "af1349b9f5f9a1a6a0404dea36dcc9499bcb25c9adc112b7cc9a93cae41f3262")
        XCTAssertEqual(hex(.sm3, "abc"), "66c7f0f462eeedd9d1f2d46bdc10e4e24167c4875cf2f7a2297da02b8f4ba8e0")
        XCTAssertEqual(hex(.xxh32, ""), "02cc5d05")
        XCTAssertEqual(hex(.xxh32, "abc"), "32d153ff")
        XCTAssertEqual(hex(.xxh64, ""), "ef46db3751d8e999")
        XCTAssertEqual(hex(.xxh64, "abc"), "44bc2cf5ad770999")
        XCTAssertEqual(hex(.crc64, "123456789"), "995dc9bbdf1939fa")
        XCTAssertEqual(hex(.crc32c, "123456789"), "e3069283")
    }

    /// The official BLAKE3 vectors use bytes 0, 1, … 250, 0, 1 … (crossing chunk and tree boundaries).
    func testBLAKE3Tree() {
        func input(_ n: Int) -> Data { Data((0..<n).map { UInt8($0 % 251) }) }
        XCTAssertEqual(hex(.blake3, input(1)), "2d3adedff11b61f14c886e35afa036736dcd87a74d27b5c1510225d0f592e213")
        XCTAssertEqual(hex(.blake3, input(1024)), "42214739f095a406f3fc83deb889744ac00df831c10daa55189b5d121c855af7")
        XCTAssertEqual(hex(.blake3, input(1025)), "d00278ae47eb27b34faecf67b4fe263f82d5412916c1ffd97c8cb7fb814b8444")
        XCTAssertEqual(hex(.blake3, input(2048)), "e776b6028c7cd22a4d0ba182a8bf62205d2ef576467e838ed6f2529b85fba24a")
    }

    func testMillionA() {
        let a = Data(repeating: 0x61, count: 1_000_000)
        XCTAssertEqual(hex(.sha3_256, a), "5c8875ae474a3634ba4fd55ec85bffd661f32aca75c6d699d0cdcb6c115891c1")
    }

    /// Any way of cutting the input gives the same hash (block and buffer edges).
    func testPiecesDontMatter() {
        let d = Data((0..<5000).map { UInt8(($0 * 7 + 3) % 256) })
        for a in HashAlgorithm.allCases {
            let whole = hex(a, d)
            XCTAssertEqual(hex(a, d, pieces: [1, 63, 64, 65, 127, 128, 129, 1000]), whole, a.title)
            XCTAssertEqual(hex(a, d, pieces: [7]), whole, a.title)
            XCTAssertEqual(whole.count, a.byteCount * 2, a.title)
        }
    }

    func testED2KParts() {
        // Two parts: the MD4 of the two parts' MD4s.
        let part = ED2K.part
        let d = Data(repeating: 1, count: part + 10)
        let expect = MD4.digest(MD4.digest(Data(repeating: 1, count: part)) + MD4.digest(Data(repeating: 1, count: 10)))
        XCTAssertEqual(hex(.ed2k, d, pieces: [1 << 20]), Hex.string(expect))
    }

    func testNamesAndLengths() {
        XCTAssertEqual(HashAlgorithm.named("SHA3-256"), .sha3_256)
        XCTAssertEqual(HashAlgorithm.named("BLAKE2b-512"), .blake2b)
        XCTAssertEqual(HashAlgorithm.named("b3"), .blake3)
        XCTAssertEqual(HashAlgorithm.named("XXH64"), .xxh64)
        XCTAssertEqual(ChecksumFile.algorithm(forExtension: "b2"), .blake2b)
        XCTAssertTrue(HashAlgorithm.withLength(32).contains(.blake3))
        XCTAssertTrue(HashAlgorithm.ed2k.isInsecure && !HashAlgorithm.sha3_256.isInsecure)
        XCTAssertGreaterThanOrEqual(HashAlgorithm.allCases.count, 24)
        // BSD tags with the new names.
        let e = ChecksumFile.parse("SHA3-256 (a.txt) = 3a985da74fe225b2045c172d6bd390bd855f086e3e9d525b46bfe24511431532\nXXH64 (b.txt) = 44bc2cf5ad770999")
        XCTAssertEqual(e.map(\.algorithm), [.sha3_256, .xxh64])
    }

    func testEd2kAndMagnetLinks() {
        let text = """
        ed2k://|file|My%20Film.avi|1234|A448017AAF21D8525FC10AE87AA6729D|/
        magnet:?xt=urn:sha1:VNEM6VCCVHPLEUYYHE5LMVBGUBFYOOYE&dn=report+final.pdf&xl=10
        magnet:?xt=urn:btih:c12fe1c06bba254a9dc9f519b335aa7c1367a88a&dn=ignored
        """
        let e = ChecksumFile.parse(text)
        XCTAssertEqual(e.count, 2)
        XCTAssertEqual(e[0].name, "My Film.avi")
        XCTAssertEqual(e[0].algorithm, .ed2k)
        XCTAssertEqual(Hex.string(e[0].digest), "a448017aaf21d8525fc10ae87aa6729d")
        XCTAssertEqual(e[1].name, "report final.pdf")
        XCTAssertEqual(e[1].algorithm, .sha1)
        XCTAssertEqual(e[1].digest.count, 20)
        XCTAssertNil(ChecksumFile.linkHashes("abc  file.txt"))
        XCTAssertTrue(ChecksumFile.extensions.contains("magnet") && ChecksumFile.extensions.contains("b3"))
    }

    func testCropMath() {
        let W = 1000.0, H = 800.0
        let c = CropMath.clamp(CropRect(x: -5, y: 790, width: 2000, height: 50), width: W, height: H)
        XCTAssertEqual(c, CropRect(x: 0, y: 750, width: 1000, height: 50))
        let start = CropRect(x: 100, y: 100, width: 200, height: 200)
        // Moving stops at the edge.
        XCTAssertEqual(CropMath.drag(start, handle: .move, dx: 5000, dy: -50, ratio: nil, width: W, height: H), CropRect(x: 800, y: 50, width: 200, height: 200))
        // Free corner drag.
        XCTAssertEqual(CropMath.drag(start, handle: .bottomRight, dx: 50, dy: 20, ratio: nil, width: W, height: H), CropRect(x: 100, y: 100, width: 250, height: 220))
        // Square ratio: the corner keeps it and the opposite corner stays.
        let sq = CropMath.drag(start, handle: .topLeft, dx: -60, dy: -10, ratio: 1, width: W, height: H)
        XCTAssertEqual(sq.width, sq.height)
        XCTAssertEqual(sq.x + sq.width, 300); XCTAssertEqual(sq.y + sq.height, 300)
        // Edge with a ratio grows around the centre.
        let edge = CropMath.drag(start, handle: .right, dx: 100, dy: 0, ratio: 1, width: W, height: H)
        XCTAssertEqual(edge.width, 300); XCTAssertEqual(edge.height, 300); XCTAssertEqual(edge.y, 50)
        // Can't shrink below a pixel or cross over.
        let tiny = CropMath.drag(start, handle: .left, dx: 500, dy: 0, ratio: nil, width: W, height: H)
        XCTAssertEqual(tiny.width, 1)
        // Fitting an aspect.
        let wide = CropMath.initial(width: W, height: H, ratio: 16.0 / 9)
        XCTAssertEqual(wide.width, 1000); XCTAssertEqual(wide.height, 563, accuracy: 1); XCTAssertEqual(wide.y, 119, accuracy: 1)
        XCTAssertEqual(CropAspect.original.ratio(originalW: 1000, originalH: 800), 1.25)
        XCTAssertNil(CropAspect.free.ratio(originalW: 1, originalH: 1))
    }

    func testRulerTicks() {
        XCTAssertEqual(RulerTicks.step(pointsPerPixel: 1), 50)
        XCTAssertEqual(RulerTicks.step(pointsPerPixel: 0.1), 500)
        XCTAssertEqual(RulerTicks.step(pointsPerPixel: 4), 20)
        XCTAssertEqual(RulerTicks.marks(length: 100, step: 50), [0, 50, 100])
    }

    func testQueueEstimate() {
        var e = QueueEstimate()
        XCTAssertEqual(e.expected(megapixels: 2), 4)
        e.learn(seconds: 1, megapixels: 4)
        XCTAssertEqual(e.secondsPerMegapixel, 0.25)
        XCTAssertEqual(e.fraction(elapsed: 0.5, megapixels: 4), 0.5)
        XCTAssertEqual(e.fraction(elapsed: 10, megapixels: 4), 0.95)
        XCTAssertEqual(e.remaining(elapsed: 0.25, megapixels: 4), 0.75)
    }

    func testMetadataTags() {
        var props: [CFString: Any] = [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFArtist: "Ann"]]
        MetadataTag.apply(["keywords": "sea, sun", "rating": "9", "headline": "Hello", "author": ""], to: &props)
        let read = MetadataTag.read(props)
        XCTAssertEqual(read["keywords"], "sea, sun")
        XCTAssertEqual(read["rating"], "5")
        XCTAssertEqual(read["headline"], "Hello")
        XCTAssertNil(read["author"])
        XCTAssertNotNil(MetadataTag.formatNote("gif"))
        XCTAssertNil(MetadataTag.formatNote("jpg"))
        var m = MetadataEdit()
        XCTAssertTrue(m.isEmpty)
        m.tags["city"] = "Lahore"
        XCTAssertFalse(m.isEmpty)
        let back = try! JSONDecoder().decode(MetadataEdit.self, from: JSONEncoder().encode(m))
        XCTAssertEqual(back.tags["city"], "Lahore")
        XCTAssertEqual(try! JSONDecoder().decode(MetadataEdit.self, from: Data(#"{"title":"x"}"#.utf8)).title, "x")
    }

    func testGroupsAndSettings() {
        XCTAssertEqual(ImageGroupKind.of(extension: "JPG"), .photos)
        XCTAssertEqual(ImageGroupKind.of(extension: "png"), .graphics)
        XCTAssertEqual(ImageGroupKind.of(extension: "gif", frames: 4), .animated)
        XCTAssertEqual(ImageGroupKind.of(extension: "pdf"), .documents)
        XCTAssertTrue(GroupOptions().isDefault)
        XCTAssertFalse(GroupOptions(presetID: "small").isDefault)
        // Old settings with 16 bits on read as "16 bits per channel".
        let old = try! JSONDecoder().decode(ImageSettings.self, from: Data(#"{"sixteenBit":true}"#.utf8))
        XCTAssertEqual(old.bitDepth, .sixteen)
        XCTAssertEqual(ImageSettings().bitDepth, .asSource)
        XCTAssertFalse(ImageCodecs.tiffCompressions.isEmpty)
        XCTAssertTrue(FilterKind.allCases.count >= 21 && FilterKind.allCases.allSatisfy { $0.title != "" })
    }

    func testLooksAndFiltersRun() {
        let ctx = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.8, green: 0.3, blue: 0.1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        let img = ctx.makeImage()!
        var s = ImageSettings()
        s.look = .noir
        s.filters = FilterKind.allCases.map { FilterStep($0) }
        let out = ImageProcessor.previewAdjustments(img, settings: s)
        XCTAssertEqual(out.width, 8); XCTAssertEqual(out.height, 8)
    }
}
