import XCTest
@testable import ToolboxCore

/// Scanner fixes from the second desk run: echo replies matched to their own probe, and the ARP cache read.
/// Every packet here is made up; nothing is sent.
final class ScannerFixesTests: XCTestCase {
    func ip(_ s: String) -> UInt32 { IPText.v4(s)! }

    /// An echo reply as the socket hands it over: IPv4 header (TTL, source) then the ICMP reply echoing the request.
    func reply(from src: String, to request: [UInt8], ttl: UInt8 = 64, type: UInt8 = 0, id: UInt16? = nil, seq: UInt16? = nil, ipHeader: Bool = true) -> [UInt8] {
        var icmp = request
        icmp[0] = type
        if let id { icmp[4] = UInt8(id >> 8); icmp[5] = UInt8(id & 255) }
        if let seq { icmp[6] = UInt8(seq >> 8); icmp[7] = UInt8(seq & 255) }
        guard ipHeader else { return icmp }
        let s = ip(src)
        var h: [UInt8] = [0x45, 0, 0, UInt8(20 + icmp.count), 0, 0, 0, 0, ttl, 1, 0, 0,
                          UInt8(s >> 24), UInt8((s >> 16) & 255), UInt8((s >> 8) & 255), UInt8(s & 255), 10, 10, 0, 142]
        h += icmp
        return h
    }

    func testRequestLayoutAndChecksum() {
        let p = EchoPacket.request(id: 0x1234, sequence: 1, token: 0x0102030405060708)
        XCTAssertEqual(p.count, 8 + EchoPacket.payloadSize)
        XCTAssertEqual(Array(p[0..<2]), [8, 0])
        XCTAssertEqual(Array(p[4..<8]), [0x12, 0x34, 0, 1])
        XCTAssertEqual(Array(p[8..<16]), [1, 2, 3, 4, 5, 6, 7, 8])
        XCTAssertEqual(EchoPacket.checksum(p), 0, "a packet with its checksum in place sums to zero")
    }

    func testOwnReplyMatches() {
        let req = EchoPacket.request(id: 77, sequence: 1, token: 99)
        let r = reply(from: "10.10.0.1", to: req, ttl: 63)
        XCTAssertEqual(EchoPacket.matchReply(r, from: ip("10.10.0.1"), target: ip("10.10.0.1"), id: 77, sequence: 1, token: 99), 63)
        XCTAssertEqual(EchoPacket.matchReply(r, from: nil, target: ip("10.10.0.1"), id: 77, sequence: 1, token: 99), 63)
    }

    /// BUG 14: one real reply reached every waiting probe and each took it as its own.
    func testOneReplyCountsOnlyForItsOwnProbe() {
        // 30 probes waiting on 10.10.2.180-.209; only .194 exists. Every socket receives its reply.
        var probes: [(target: String, id: UInt16, token: UInt64)] = []
        for (n, last) in (180...209).enumerated() { probes.append(("10.10.2.\(last)", UInt16(500 + n), UInt64(9000 + n))) }
        let real = probes.first { $0.target == "10.10.2.194" }!
        let packet = reply(from: real.target, to: EchoPacket.request(id: real.id, sequence: 1, token: real.token))
        let credited = probes.filter {
            EchoPacket.matchReply(packet, from: ip(real.target), target: ip($0.target), id: $0.id, sequence: 1, token: $0.token) != nil
        }.map(\.target)
        XCTAssertEqual(credited, ["10.10.2.194"])
    }

    func testRepliesThatAreNotOursAreIgnored() {
        let req = EchoPacket.request(id: 10, sequence: 1, token: 5)
        let t = ip("10.10.0.1")
        // Another address (header and socket agree)
        XCTAssertNil(EchoPacket.matchReply(reply(from: "10.10.0.2", to: req), from: ip("10.10.0.2"), target: t, id: 10, sequence: 1, token: 5))
        // Header says another address even when the socket didn't say
        XCTAssertNil(EchoPacket.matchReply(reply(from: "10.10.0.2", to: req), from: nil, target: t, id: 10, sequence: 1, token: 5))
        // Same address, another probe's identifier and token
        let other = EchoPacket.request(id: 11, sequence: 1, token: 6)
        XCTAssertNil(EchoPacket.matchReply(reply(from: "10.10.0.1", to: other), from: t, target: t, id: 10, sequence: 1, token: 5))
        // Another sequence
        XCTAssertNil(EchoPacket.matchReply(reply(from: "10.10.0.1", to: req, seq: 2), from: t, target: t, id: 10, sequence: 1, token: 5))
        // Not an echo reply (our own request looped back, or "unreachable")
        XCTAssertNil(EchoPacket.matchReply(reply(from: "10.10.0.1", to: req, type: 8), from: t, target: t, id: 10, sequence: 1, token: 5))
        XCTAssertNil(EchoPacket.matchReply(reply(from: "10.10.0.1", to: req, type: 3), from: t, target: t, id: 10, sequence: 1, token: 5))
        // Too short to read
        XCTAssertNil(EchoPacket.matchReply(Array(reply(from: "10.10.0.1", to: req).prefix(24)), from: t, target: t, id: 10, sequence: 1, token: 5))
    }

    func testIdentifierChangedOnTheWayStillMatchesByToken() {
        let req = EchoPacket.request(id: 10, sequence: 1, token: 0xABCDEF)
        let t = ip("10.10.0.1")
        XCTAssertEqual(EchoPacket.matchReply(reply(from: "10.10.0.1", to: req, id: 4242), from: t, target: t, id: 10, sequence: 1, token: 0xABCDEF), 64)
    }

    func testReplyWithoutIPHeaderNeedsTheSender() {
        let req = EchoPacket.request(id: 10, sequence: 1, token: 5)
        let t = ip("10.10.0.1")
        let bare = reply(from: "10.10.0.1", to: req, ipHeader: false)
        XCTAssertEqual(EchoPacket.matchReply(bare, from: t, target: t, id: 10, sequence: 1, token: 5), 64)
        XCTAssertNil(EchoPacket.matchReply(bare, from: ip("10.10.0.9"), target: t, id: 10, sequence: 1, token: 5))
        XCTAssertNil(EchoPacket.matchReply(bare, from: nil, target: t, id: 10, sequence: 1, token: 5))
    }

    // MARK: ARP cache (BUG 15)

    /// One routing message as the kernel writes it: header, IPv4 address (16 bytes), link-layer address.
    func entry(_ addr: String, mac: [UInt8], headerSize: Int = 92, name: String = "") -> [UInt8] {
        let a = ip(addr)
        let sin: [UInt8] = [16, 2, 0, 0, UInt8(a >> 24), UInt8((a >> 16) & 255), UInt8((a >> 8) & 255), UInt8(a & 255)] + Array(repeating: 0, count: 8)
        let nb = Array(name.utf8)
        var dl: [UInt8] = [0, 18, 4, 0, 6, UInt8(nb.count), UInt8(mac.count), 0] + nb + mac
        while dl.count < 20 || dl.count % 4 != 0 { dl.append(0) }
        dl[0] = UInt8(dl.count)
        var m = [UInt8](repeating: 0, count: headerSize) + sin + dl
        m[0] = UInt8(m.count & 255); m[1] = UInt8(m.count >> 8)
        return m
    }

    func testRouteDumpParse() {
        var dump: [UInt8] = []
        dump += entry("10.10.0.1", mac: [0xd8, 0x47, 0x32, 0xae, 0x36, 0xb0])
        dump += entry("10.10.4.238", mac: [0xe6, 0xc7, 0xc4, 0x6b, 0x6b, 0x7e], name: "en0")
        dump += entry("10.10.3.200", mac: [])                                 // incomplete: no answer to ARP
        dump += entry("224.0.0.251", mac: [0x01, 0x00, 0x5e, 0x00, 0x00, 0xfb]) // multicast
        dump += entry("10.10.7.255", mac: [0xff, 0xff, 0xff, 0xff, 0xff, 0xff]) // broadcast
        let t = ARPCache.parse(routeDump: dump, headerSize: 92)
        XCTAssertEqual(t, ["10.10.0.1": "D8:47:32:AE:36:B0", "10.10.4.238": "E6:C7:C4:6B:6B:7E"])
        // A cut-off dump keeps what is whole and stops.
        XCTAssertEqual(ARPCache.parse(routeDump: Array(dump.prefix(dump.count - 3)), headerSize: 92).count, 2)
        XCTAssertEqual(ARPCache.parse(routeDump: [], headerSize: 92), [:])
    }

    func testArpTextParse() {
        let text = """
        ? (10.10.0.1) at d8:47:32:ae:36:b0 on en0 ifscope [ethernet]
        ? (10.10.0.142) at b2:a7:1e:7d:4c:34 on en0 ifscope permanent [ethernet]
        ? (10.10.3.200) at (incomplete) on en0 ifscope [ethernet]
        ? (10.10.4.238) at e6:c7:c4:6b:6b:7e on en0 ifscope [ethernet]
        ? (224.0.0.251) at 1:0:5e:0:0:fb on en0 ifscope permanent [ethernet]
        ? (10.10.2.5) at a4:5e:60:1:2:3 on en0 ifscope [ethernet]
        """
        XCTAssertEqual(ARPCache.parse(arpOutput: text), ["10.10.0.1": "D8:47:32:AE:36:B0", "10.10.0.142": "B2:A7:1E:7D:4C:34",
                                                          "10.10.4.238": "E6:C7:C4:6B:6B:7E", "10.10.2.5": "A4:5E:60:01:02:03"])
    }

    func testOwnAddressGetsItsInterfaceMAC() {
        let t = ARPCache.withOwnAddresses(["10.10.0.1": "D8:47:32:AE:36:B0"],
                                          interfaces: [NetInterface(name: "en0", address: "10.10.0.142", prefix: 21, mac: "3C:22:FB:00:11:22"),
                                                       NetInterface(name: "lo0", address: "127.0.0.1", prefix: 8)])
        XCTAssertEqual(t, ["10.10.0.1": "D8:47:32:AE:36:B0", "10.10.0.142": "3C:22:FB:00:11:22"])
    }

    /// The table fills MAC and maker on every row it knows, and a device that only answered ARP on this Mac's own
    /// network counts as alive, found by ARP.
    func testScanUsesTheTableForMACAndAsSecondFinder() {
        let p = StubProber()
        p.pings = ["10.10.0.1": .reply(ms: 2, ttl: 64)]
        p.arp = ["10.10.0.1": "D8:47:32:AE:36:B0", "10.10.4.238": "E6:C7:C4:6B:6B:7E"]
        var o = ScanOptions()
        o.lookUpNames = false
        let local = [ip("10.10.0.0")...ip("10.10.7.255")]
        let e = ScanEngine(prober: p, options: o, ports: [], local: local, synchronous: true)
        var out: [HostResult] = []
        e.onFinish = { list, _ in out = list }
        e.start(["10.10.0.1", "10.10.0.2", "10.10.4.238"])
        let by = Dictionary(uniqueKeysWithValues: out.map { ($0.address, $0) })
        XCTAssertEqual(by["10.10.0.1"]?.mac, "D8:47:32:AE:36:B0")
        XCTAssertEqual(by["10.10.0.1"]?.detection, .ping)
        XCTAssertEqual(by["10.10.4.238"]?.status, .alive)
        XCTAssertEqual(by["10.10.4.238"]?.detection, .arp)
        XCTAssertEqual(by["10.10.4.238"]?.mac, "E6:C7:C4:6B:6B:7E")
        XCTAssertNotEqual(by["10.10.0.2"]?.status, .alive)
        XCTAssertEqual(by["10.10.0.2"]?.mac, "")
    }
}

/// Found in the retest: the empty search (every file) sorted 1.5 M names while holding the index, freezing the window.
final class SearchSortRetestTests: XCTestCase {
    func key(_ s: String) -> ResultSorter.TextKey { ResultSorter.TextKey(s) }

    func testTextKeysOrderLikeFinder() {
        let names = ["file10.txt", "File2.txt", "file1.txt", "Écran.png", "ecran 2.png", "zeta", "Alpha", "file02.txt", "file2.txt", "a", ""]
        let sorted = names.sorted { key($0) < key($1) }
        XCTAssertEqual(sorted, ["", "a", "Alpha", "ecran 2.png", "Écran.png", "file1.txt", "File2.txt", "file2.txt", "file02.txt", "file10.txt", "zeta"]
                        .sorted { key($0) < key($1) }, "a total order")
        func before(_ a: String, _ b: String, line: UInt = #line) { XCTAssertTrue(key(a) < key(b), "\(a) < \(b)", line: line); XCTAssertFalse(key(b) < key(a), line: line) }
        before("file2.txt", "file10.txt")
        before("file1.txt", "File2.txt")
        before("Alpha", "beta")
        before("a", "ab")
        before("file2", "file02")
        before("v1.9", "v1.10")
        before("12345678901234567890", "123456789012345678901")
        XCTAssertEqual(key("Écran"), key("ecran"))
        XCTAssertEqual(key("README"), key("readme"))
        XCTAssertFalse(key("x") < key("x"))
    }

    func testSortOrderAndCancel() {
        let idx = SearchQueryTests.sample()
        var items: [UInt32] = idx.read { (0..<idx.count).map(UInt32.init).filter { !idx.flagSet($0).contains(.root) } }
        _ = ResultSorter.sort(&items, index: idx, spec: SortSpec(column: "name", ascending: true), foldersFirst: false)
        let names = idx.read { items.map { idx.name($0) } }
        XCTAssertEqual(names, names.sorted { key($0) < key($1) })
        XCTAssertEqual(names.first, ".hidden.png")
        // Cancelled after the keys are read: false, and the list is left as it was.
        let before = items
        var calls = 0
        XCTAssertFalse(ResultSorter.sort(&items, index: idx, spec: SortSpec(column: "size", ascending: false), foldersFirst: false,
                                         cancelled: { calls += 1; return calls > 4 }))
        XCTAssertEqual(items, before)
    }

    /// The index can be written while a sort runs (the sort holds only its own copy of the keys).
    func testIndexIsFreeWhileSorting() {
        let idx = SearchQueryTests.sample()
        var items: [UInt32] = idx.read { (0..<idx.count).map(UInt32.init).filter { !idx.flagSet($0).contains(.root) } }
        var freeDuringSort = false
        var calls = 0
        _ = ResultSorter.sort(&items, index: idx, spec: SortSpec(column: "name", ascending: true), foldersFirst: false, cancelled: {
            calls += 1
            // The last check comes after the keys are read: another thread can take the index then.
            if calls == 4 {
                let done = DispatchSemaphore(value: 0)
                DispatchQueue.global().async { idx.write { }; done.signal() }
                freeDuringSort = done.wait(timeout: .now() + 2) == .success
            }
            return false
        })
        XCTAssertTrue(freeDuringSort)
    }
}
