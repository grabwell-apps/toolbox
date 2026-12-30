import XCTest
@testable import ToolboxCore

/// Network Tools core: every hosts file, address, reply and counter here is made up; nothing is read from or sent
/// to the network (the scanner runs against `StubProber`).
final class NetworkTests: XCTestCase {
    let macHosts = """
    ##
    # Host Database
    #
    # localhost is used to configure the loopback interface
    ##
    127.0.0.1\tlocalhost
    255.255.255.255\tbroadcasthost
    ::1             localhost

    # work
    10.0.0.5\tbuild.example  # build box
    # 10.0.0.6\tstaging.example
    not an entry line

    """

    func testReadingKeepsEveryLineAndFindsEntries() {
        let d = HostsDocument(text: macHosts)
        XCTAssertEqual(d.text, macHosts, "reading and writing back changes nothing")
        let e = d.orderedEntries
        XCTAssertEqual(e.map(\.address), ["127.0.0.1", "255.255.255.255", "::1", "10.0.0.5", "10.0.0.6"])
        XCTAssertEqual(e[3].comment, "build box")
        XCTAssertFalse(e[4].active, "a commented line that looks like an entry is a switched-off entry")
        XCTAssertTrue(e[0].active && e[2].active, "the Mac's default lines are ordinary entries")
        XCTAssertEqual(d.additionalLines.first, "##")
        XCTAssertTrue(d.additionalLines.contains("not an entry line") && d.additionalLines.contains("# work"))
        XCTAssertTrue(HostsDocument(text: "").orderedEntries.isEmpty, "a missing file is an empty list")
        let crlf = HostsDocument(text: "127.0.0.1 a\r\n# x\r\n")
        XCTAssertEqual(crlf.text, "127.0.0.1 a\r\n# x\r\n", "Windows line endings are kept")
    }

    func testEditsChangeOnlyTheirLines() {
        var d = HostsDocument(text: macHosts)
        let style = d.detectedStyle(indentActive: false)
        XCTAssertEqual(style.separator, "\t")
        let build = d.orderedEntries[3]
        d.setActive(build.id, false)
        XCTAssertTrue(d.text.contains("# 10.0.0.5\tbuild.example  # build box"), "switching off only puts \"# \" in front")
        d.setActive(build.id, true)
        XCTAssertEqual(d.text, macHosts, "switching back on restores the line exactly")
        let staging = d.orderedEntries[4]
        d.setActive(staging.id, true)
        XCTAssertTrue(d.text.contains("\n10.0.0.6\tstaging.example\n"))
        var changed = build; changed.names = ["build.example", "ci.example"]
        d.update(changed, style: style)
        XCTAssertTrue(d.text.contains("10.0.0.5\tbuild.example ci.example # build box"))
        XCTAssertTrue(d.text.hasPrefix("##\n# Host Database\n#\n"), "comments stay where they were")
        XCTAssertTrue(d.text.contains("\n\n# work\n"), "blank lines stay")
        let id = d.add(HostsEntry(address: "192.168.1.9", names: ["nas.local"]), style: style)
        XCTAssertEqual(d.orderedEntries.last?.id, id, "new entries go to the end")
        XCTAssertTrue(d.text.hasSuffix("not an entry line\n192.168.1.9\tnas.local\n"))
        d.delete(id)
        XCTAssertFalse(d.text.contains("nas.local"))
        var indented = HostsDocument(text: "# 1.2.3.4 a\n")
        indented.add(HostsEntry(address: "5.6.7.8", names: ["b"]), style: HostsStyle(separator: " ", indentActive: true))
        XCTAssertEqual(indented.text, "# 1.2.3.4 a\n  5.6.7.8 b\n")
    }

    func testReorderMovesEntriesAmongEntryLines() {
        var d = HostsDocument(text: "# top\n1.1.1.1 a\n# middle\n2.2.2.2 b\n3.3.3.3 c\n")
        let ids = d.orderedEntries.map(\.id)
        d.move(ids[2], by: -1)
        XCTAssertEqual(d.text, "# top\n1.1.1.1 a\n# middle\n3.3.3.3 c\n2.2.2.2 b\n")
        d.move(fromOffsets: IndexSet(integer: 0), toOffset: 3)
        XCTAssertEqual(d.orderedEntries.map(\.address), ["3.3.3.3", "2.2.2.2", "1.1.1.1"])
        XCTAssertTrue(d.text.hasPrefix("# top\n3.3.3.3 c\n# middle\n"), "text lines stay put")
    }

    func testAdditionalContentKeepsPositions() {
        var d = HostsDocument(text: "# head\n1.1.1.1 a\n# note\n2.2.2.2 b\n")
        XCTAssertEqual(d.additionalText, "# head\n# note")
        d.setAdditional("# head\n# note\n# added", atTop: true)
        XCTAssertEqual(d.text, "# head\n1.1.1.1 a\n# note\n# added\n2.2.2.2 b\n", "a new line goes after the kept line before it")
        d.setAdditional("# first\n# head\n# note", atTop: true)
        XCTAssertEqual(d.text, "# first\n# head\n1.1.1.1 a\n# note\n2.2.2.2 b\n")
        d.setAdditional("# replaced", atTop: false)
        XCTAssertEqual(d.text, "1.1.1.1 a\n2.2.2.2 b\n# replaced\n", "with nothing kept, the block goes where the setting says")
    }

    func testDuplicates() {
        let d = HostsDocument(text: """
        10.0.0.1 a.test
        10.0.0.2 a.test
        # 10.0.0.3 b.test
        10.0.0.4 b.test
        fe80::1 a.test
        10.0.0.9 x
        10.0.0.9 y
        0.0.0.0 ads.test
        127.0.0.1 ads.test
        """)
        let e = d.orderedEntries
        let dups = d.duplicates(loopbackCounts: false)
        XCTAssertTrue(dups.isSuperset(of: [e[0].id, e[1].id]), "same family, shared name")
        XCTAssertTrue(dups.isSuperset(of: [e[2].id, e[3].id]), "switched-off lines count")
        XCTAssertFalse(dups.contains(e[4].id), "another address family doesn't")
        XCTAssertTrue(dups.isSuperset(of: [e[5].id, e[6].id]), "one address on two short lines")
        XCTAssertFalse(dups.contains(e[7].id) || dups.contains(e[8].id), "0.0.0.0 and 127.0.0.1 stay quiet by default")
        XCTAssertTrue(d.duplicates(loopbackCounts: true).isSuperset(of: [e[7].id, e[8].id]))
        var f = HostsFilter(); f.host = "A.TE"
        XCTAssertEqual(e.filter { f.matches($0, duplicates: dups) }.count, 3, "filters ignore case")
        f = HostsFilter(); f.onlyDuplicates = true
        XCTAssertTrue(f.isOn)
        XCTAssertEqual(e.filter { f.matches($0, duplicates: dups) }.count, dups.count)
    }

    func testValidationLongLinesAndSyntax() {
        XCTAssertNil(HostsEntry.addressProblem("fe80::1%lo0"))
        XCTAssertNotNil(HostsEntry.addressProblem("300.1.1.1"))
        XCTAssertNil(HostsEntry.namesProblem("a.example b_c.local"))
        XCTAssertNotNil(HostsEntry.namesProblem("bad name!"))
        XCTAssertNotNil(HostsEntry.namesProblem(""))
        var d = HostsDocument(text: "1.2.3.4 " + (1...12).map { "h\($0)" }.joined(separator: " ") + " # c\n")
        XCTAssertTrue(d.orderedEntries[0].isLong)
        XCTAssertEqual(d.splitLongLines(style: HostsStyle(separator: " ")), 1)
        XCTAssertEqual(d.orderedEntries.map(\.names.count), [9, 3])
        let spans = HostsSyntax.spans("1.2.3.4 good bad! # note")
        XCTAssertEqual(spans.map(\.kind), [.address, .invalidName, .comment])
        XCTAssertEqual(HostsSyntax.spans("999.1.1.1 a").first?.kind, .invalidAddress)
        XCTAssertEqual(HostsSyntax.problemLines("1.1.1.1 a\nbad line\n# fine"), [2])
        XCTAssertEqual(HostsEncoding.decode(HostsEncoding.encode("x", bom: true)).bom, true)
    }

    func testBackupCleanup() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let files = (0..<8).map { (name: HostsBackups.name(at: now.addingTimeInterval(-Double($0) * 86400 * 4)), created: now.addingTimeInterval(-Double($0) * 86400 * 4)) } + [(name: "other.txt", created: Date.distantPast)]
        XCTAssertTrue(HostsBackups.isBackupName(files[0].name))
        XCTAssertEqual(HostsBackups.toDelete(files, mode: .count, keep: 5, days: 0, now: now).count, 3)
        XCTAssertEqual(HostsBackups.toDelete(files, mode: .count, keep: 0, days: 0, now: now), [], "a count under 1 deletes nothing")
        XCTAssertEqual(HostsBackups.toDelete(files, mode: .ageAndCount, keep: 5, days: 15, now: now).count, 3)
        XCTAssertEqual(HostsBackups.toDelete(files, mode: .ageAndCount, keep: 2, days: 15, now: now).count, 4, "only backups older than 15 days beyond the newest 2")
        XCTAssertFalse(HostsBackups.toDelete(files, mode: .count, keep: 1, days: 0, now: now).contains("other.txt"), "only backup names are touched")
    }

    func testProfiles() throws {
        var lib = HostsLibrary()
        let a = HostsProfile(name: "Original File", kind: .local)
        var r = HostsProfile(name: "lists.example", kind: .remote); r.url = "https://lists.example/hosts"
        let b = HostsProfile(name: lib.uniqueName("Hosts File"), kind: .local)
        lib.profiles = [r, a, b]
        XCTAssertEqual(lib.uniqueName("Hosts File"), "Hosts File 2")
        XCTAssertEqual(lib.ordered.map(\.kind), [.local, .local, .remote])
        XCTAssertThrowsError(try lib.rename(a.id, to: "a/b")) { XCTAssertEqual($0 as? HostsLibrary.NameError, .slash) }
        XCTAssertThrowsError(try lib.rename(a.id, to: "hosts file")) { XCTAssertEqual($0 as? HostsLibrary.NameError, .exists) }
        XCTAssertFalse(try lib.rename(a.id, to: "  "), "an empty name is ignored")
        lib.activeID = a.id
        XCTAssertEqual(lib.step(from: a.id, by: 1)?.id, b.id)
        XCTAssertEqual(lib.step(from: b.id, by: 1)?.id, a.id, "wraps round, skipping the remote file not yet downloaded")
        lib.modify(r.id) { $0.downloaded = Date(timeIntervalSince1970: 1_800_000_000) }
        XCTAssertEqual(lib.step(from: b.id, by: 1)?.id, r.id)
        var c = HostsProfile(name: "Both", kind: .combined); c.members = [a.id, r.id]
        lib.profiles.append(c)
        XCTAssertEqual(lib.combinedContaining(a.id).map(\.id), [c.id])
        XCTAssertEqual(lib.successorOnRemove(a.id)?.id, b.id, "removing the active file names its neighbour")
        lib.remove(a.id)
        XCTAssertEqual(lib.activeID, b.id)
        XCTAssertEqual(lib.profile(c.id)?.members, [r.id], "combined files drop the removed member")
        XCTAssertEqual(HostsLibrary.combinedText([("A", "1.1.1.1 a"), ("B", "2.2.2.2 b\n")]), "# Hosts File: A\n1.1.1.1 a\n\n# Hosts File: B\n2.2.2.2 b\n")
        XCTAssertNil(HostsLibrary.remoteURL("ftp://x/hosts"))
        let u = try XCTUnwrap(HostsLibrary.remoteURL("https://lists.example/other"))
        XCTAssertEqual(lib.remoteName(for: u), "lists.example 2")
        XCTAssertTrue(lib.hasRemote(URL(string: "https://lists.example/hosts")!))
        var one = HostsLibrary(); one.profiles = [a]
        XCTAssertFalse(one.canRemove)
        XCTAssertEqual(HostsLibrary.decode(lib.encoded()), lib)
    }

    func testRemoteDownloadOutcomes() {
        let text = Data("0.0.0.0 ads.example\n".utf8)
        XCTAssertEqual(RemoteHosts.evaluate(.init(status: 200, contentType: "text/plain; charset=utf-8", lastModified: "A", body: text), previousText: nil, previousLastModified: ""), .updated("0.0.0.0 ads.example\n"))
        XCTAssertEqual(RemoteHosts.evaluate(.init(status: 200, contentType: "text/plain", lastModified: "A", body: Data("changed".utf8)), previousText: "old", previousLastModified: "A"), .unchanged, "the same Last-Modified changes nothing")
        XCTAssertEqual(RemoteHosts.evaluate(.init(status: 200, contentType: "text/plain", body: text), previousText: "0.0.0.0 ads.example\n", previousLastModified: ""), .unchanged)
        XCTAssertEqual(RemoteHosts.evaluate(.init(status: 304, contentType: "", body: Data()), previousText: "x", previousLastModified: ""), .unchanged)
        if case .refused = RemoteHosts.evaluate(.init(status: 200, contentType: "text/html", body: text), previousText: nil, previousLastModified: "") {} else { XCTFail("web pages are refused") }
        if case .refused = RemoteHosts.evaluate(.init(status: 200, contentType: "image/png", body: text), previousText: nil, previousLastModified: "") {} else { XCTFail("pictures are refused") }
        if case .failed = RemoteHosts.evaluate(.init(status: 404, contentType: "text/plain", body: text), previousText: nil, previousLastModified: "") {} else { XCTFail("404 fails") }
        XCTAssertEqual(RemoteHosts.clamp(10), 300)
        XCTAssertEqual(RemoteHosts.clamp(1e9), 604_800)
        var p = HostsProfile(name: "r", kind: .remote)
        XCTAssertTrue(RemoteHosts.onReconnect([p]), "a file never downloaded updates as soon as the network is back")
        p.downloaded = Date()
        XCTAssertFalse(RemoteHosts.onReconnect([p]))
    }

    func testAddressRanges() throws {
        let none: (String) -> String? = { _ in nil }
        var t = try AddressRanges.parse("192.168.0.1-100, 192.168.0.200", resolve: none)
        XCTAssertEqual(t.count, 101)
        t = try AddressRanges.parse("10.0.0.0/24", resolve: none)
        XCTAssertEqual(t.v4, [IPText.v4("10.0.0.0")!...IPText.v4("10.0.0.255")!])
        t = try AddressRanges.parse("10.0.0.7/255.255.255.252", resolve: none)
        XCTAssertEqual(t.addresses(), ["10.0.0.4", "10.0.0.5", "10.0.0.6", "10.0.0.7"])
        t = try AddressRanges.parse("nas.local", resolve: { $0 == "nas.local" ? "192.168.1.20" : nil })
        XCTAssertEqual(t.addresses(), ["192.168.1.20"])
        XCTAssertThrowsError(try AddressRanges.parse("ghost.local", resolve: none)) { XCTAssertEqual($0 as? RangeError, .unknownHost("ghost.local")) }
        XCTAssertThrowsError(try AddressRanges.parse("10.0.0.9-3", resolve: none)) { XCTAssertEqual($0 as? RangeError, .invalidRange("10.0.0.9-3")) }
        XCTAssertThrowsError(try AddressRanges.parse("10.0.0.1/33", resolve: none)) { XCTAssertEqual($0 as? RangeError, .invalidMask("33")) }
        XCTAssertThrowsError(try AddressRanges.parse("10.0.0.1, ::1", resolve: none)) { XCTAssertEqual($0 as? RangeError, .mixed) }
        XCTAssertThrowsError(try AddressRanges.parse("10.0.0.0/8", resolve: none)) { if case .tooMany = $0 as? RangeError {} else { XCTFail() } }
        XCTAssertThrowsError(try AddressRanges.parse(" ", resolve: none)) { XCTAssertEqual($0 as? RangeError, .empty) }
        t = try AddressRanges.parse("fe80::1-fe80::3", resolve: none)
        XCTAssertEqual(t.count, 3)
        XCTAssertEqual(AddressRanges.prefix("255.255.255.0"), 24)
        XCTAssertNil(AddressRanges.prefix("255.0.255.0"))
        XCTAssertEqual(AddressRanges.text(AddressRanges.widen(IPText.v4("192.168.5.77")!)), "192.168.5.0-255")
        let lan = NetInterface(name: "en0", kind: "Wi-Fi", address: "192.168.5.77", prefix: 24)
        XCTAssertEqual(NetInterface.preferred([NetInterface(name: "lo0", address: "127.0.0.1", prefix: 8), lan]), lan)
        let local = [lan.block!]
        XCTAssertTrue(AddressRanges.isNetworkOrBroadcast(IPText.v4("192.168.5.255")!, local: local))
        XCTAssertFalse(AddressRanges.isNetworkOrBroadcast(IPText.v4("192.168.5.1")!, local: local))
        XCTAssertTrue(AddressRanges.isNetworkOrBroadcast(IPText.v4("10.1.1.0")!, local: local), ".0 elsewhere")
        let small = [IPText.v4("10.0.0.0")!...IPText.v4("10.0.3.255")!]
        XCTAssertFalse(AddressRanges.isNetworkOrBroadcast(IPText.v4("10.0.1.255")!, local: small), "on a /22 only its own ends are skipped")
        let rnd = RandomAddresses.make(base: IPText.v4("10.0.0.0")!, prefix: 24, count: 20, seed: 7)
        XCTAssertEqual(Set(rnd).count, 20)
        XCTAssertTrue(rnd.allSatisfy { $0 >> 8 == IPText.v4("10.0.0.0")! >> 8 })
        XCTAssertEqual(rnd, RandomAddresses.make(base: IPText.v4("10.0.0.0")!, prefix: 24, count: 20, seed: 7))
    }

    func testFileSourceAndPorts() throws {
        let r = try ScanFileSource.extract("router 192.168.1.1\n# comment 10.9.9.9\nprinter: 192.168.1.30:9100 and 192.168.1.1\nnas.local\nghost.local\n", resolve: { $0 == "nas.local" ? "192.168.1.40" : nil })
        XCTAssertEqual(r.targets.addresses(), ["192.168.1.1", "192.168.1.30", "192.168.1.40"], "repeats merge, comment lines are skipped")
        XCTAssertEqual(r.targets.extraPorts["192.168.1.30"], [9100])
        XCTAssertEqual(r.warnings.count, 1)
        XCTAssertTrue(r.warnings[0].contains("5"), "the warning names the line")
        XCTAssertThrowsError(try ScanFileSource.extract("  \n", resolve: { _ in nil })) { XCTAssertEqual($0 as? ScanFileSource.FileError, .empty) }
        XCTAssertThrowsError(try ScanFileSource.extract("hello world\n", resolve: { _ in nil })) { XCTAssertEqual($0 as? ScanFileSource.FileError, .noAddresses) }
        XCTAssertEqual(try PortList.parse("1-3,5,10-12"), [1, 2, 3, 5, 10, 11, 12])
        XCTAssertThrowsError(try PortList.parse("5-1"))
        XCTAssertThrowsError(try PortList.parse("70000"))
        XCTAssertEqual(PortList.text([1, 2, 3, 5, 10, 11]), "1-3,5,10-11")
        var o = ScanOptions(); o.customPorts = "9000"; o.lookFor = [.ssh]
        XCTAssertEqual(try o.portsToScan(extra: [9100]), [22, 80, 443, 8080, 9000, 9100])
    }

    func makeProber() -> StubProber {
        let p = StubProber()
        p.pings = ["192.168.5.1": .reply(ms: 2, ttl: 64), "192.168.5.2": .reply(ms: 10, ttl: 128)]
        p.open = ["192.168.5.1": [80, 443], "192.168.5.3": [22]]
        p.names = ["192.168.5.1": "router.lan"]
        p.servers = ["192.168.5.1": "lighttpd"]
        p.arp = ["192.168.5.1": "a4:5e:60:01:02:03", "192.168.5.4": "b8:27:eb:aa:bb:cc", "192.168.5.9": "3a:00:00:00:00:01"]
        return p
    }

    func testEngineProbesAndARPPass() {
        let p = makeProber()
        let lan = AddressRanges.block(IPText.v4("192.168.5.0")!, prefix: 24)
        let e = ScanEngine(prober: p, options: ScanOptions(), ports: [80, 443], local: [lan], synchronous: true)
        var finished: [HostResult] = []
        var aborted = true
        e.onFinish = { finished = $0; aborted = $1 }
        e.start(["192.168.5.1", "192.168.5.2", "192.168.5.3", "192.168.5.4", "192.168.5.5"])
        XCTAssertFalse(aborted)
        let by = Dictionary(uniqueKeysWithValues: finished.map { ($0.address, $0) })
        XCTAssertEqual(by["192.168.5.1"]?.detection, .ping)
        XCTAssertEqual(by["192.168.5.1"]?.openPorts, [80, 443])
        XCTAssertEqual(by["192.168.5.1"]?.services.map(\.kind), [.web, .secureWeb])
        XCTAssertEqual(by["192.168.5.1"]?.name, "router.lan")
        XCTAssertEqual(by["192.168.5.1"]?.webServer, "lighttpd")
        XCTAssertEqual(by["192.168.5.1"]?.mac, "A4:5E:60:01:02:03")
        XCTAssertEqual(by["192.168.5.3"]?.detection, .port, "a device that ignores ping but answers a port is alive")
        XCTAssertEqual(by["192.168.5.4"]?.status, .alive, "an ARP answer on the local network counts as alive")
        XCTAssertEqual(by["192.168.5.4"]?.detection, .arp)
        XCTAssertEqual(by["192.168.5.4"]?.vendor, "Raspberry Pi")
        XCTAssertEqual(by["192.168.5.5"]?.status, .dead)
        XCTAssertEqual(e.currentProgress.alive, 4)
        XCTAssertEqual(p.asked.filter { $0 == "arp" }.count, 1, "the ARP cache is read once, after the probes")
        // Elsewhere an ARP entry doesn't make a device alive.
        let far = ScanEngine(prober: p, options: ScanOptions(), ports: [], local: [], synchronous: true)
        var farResults: [HostResult] = []
        far.onFinish = { r, _ in farResults = r }
        far.start(["192.168.5.4"])
        XCTAssertEqual(farResults.first?.status, .dead)
        // Stopping midway.
        let s = ScanEngine(prober: p, options: ScanOptions(), ports: [], local: [lan], synchronous: true)
        var n = 0
        s.onResult = { _ in n += 1; if n == 2 { s.stop() } }
        var stopped = false
        s.onFinish = { _, a in stopped = a }
        s.start(["192.168.5.1", "192.168.5.2", "192.168.5.3", "192.168.5.5"])
        XCTAssertTrue(stopped)
        XCTAssertEqual(n, 2)
        var unknown = ScanOptions(); unknown.method = .ping
        let none = StubProber(); none.pings = ["10.0.0.1": .notPossible]
        XCTAssertEqual(ScanEngine.probe("10.0.0.1", prober: none, options: unknown, ports: []).status, .unknown, "a probe that can't be sent is unknown, not dead")
    }

    func testViewFilterSearchAndPicking() {
        var a = HostResult(address: "10.0.0.1"); a.status = .alive; a.openPorts = [22]; a.portsScanned = true
        var b = HostResult(address: "10.0.0.2"); b.status = .dead
        var c = HostResult(address: "10.0.0.3"); c.status = .alive; c.name = "printer"
        let rows = [a, b, c]
        XCTAssertEqual(ScanPicking.visible(rows, filter: .alive, search: "", text: { $0.address }).count, 2)
        XCTAssertEqual(rows.count, 3, "the filter never removes results")
        XCTAssertEqual(ScanPicking.visible(rows, filter: .all, search: "PRINT", text: { $0.name }).map(\.address), ["10.0.0.3"])
        XCTAssertEqual(ScanPicking.next(rows, after: 2, kind: .alive, forward: true), 0, "go-to wraps round")
        XCTAssertEqual(ScanPicking.next(rows, after: 0, kind: .alive, forward: false), 2)
        XCTAssertEqual(ScanPicking.next(rows, after: nil, kind: .withPorts, forward: true), 0)
        XCTAssertEqual(ScanPicking.select(rows, .withoutPorts), ["10.0.0.3"])
        XCTAssertEqual(ScanPicking.invert(rows, ["10.0.0.1"]), ["10.0.0.2", "10.0.0.3"])
        XCTAssertEqual(ScanPicking.find(rows, text: "10.0.0", after: 2, cell: { $0.address }), 0)
        XCTAssertEqual(ScanText.cell(b, .ports, labels: ScanLabels(), comment: ""), "[not scanned]")
        XCTAssertEqual(ScanText.cell(c, .name, labels: ScanLabels(), comment: ""), "printer")
        XCTAssertEqual(ScanText.cell(HostResult(address: "x"), .name, labels: ScanLabels(), comment: ""), "–")
        let s = ScanSummary(completed: true, seconds: 10, scanned: 4, alive: 2, withPorts: 1)
        XCTAssertEqual(s.perHost, 2.5)
    }

    func testExportLoadAndResume() throws {
        var a = HostResult(address: "10.0.0.1"); a.status = .alive; a.detection = .ping; a.pingMs = 3; a.openPorts = [80]; a.portsScanned = true; a.mac = "AA:BB:CC:00:11:22"; a.services = [ServiceFound(.web, 80)]
        var b = HostResult(address: "10.0.0.2"); b.status = .dead
        let cols = ScanColumn.defaults
        let csv = try ScanExport.render([a, b], format: .csv, columns: cols, target: "10.0.0.1-10", date: Date(), separator: ";", comment: { _ in "" })
        XCTAssertTrue(csv.hasPrefix("Status;Address;Ping"))
        XCTAssertTrue(try ScanExport.render([a], format: .html, columns: cols, target: "x<y", date: Date(), comment: { _ in "" }).contains("x&lt;y"))
        XCTAssertEqual(try ScanExport.render([a, b], format: .lst, columns: cols, target: "", date: Date(), comment: { _ in "" }), "10.0.0.1:80\n")
        XCTAssertThrowsError(try ScanExport.render([b], format: .lst, columns: cols, target: "", date: Date(), comment: { _ in "" })) { XCTAssertEqual($0 as? ScanExport.ExportError, .notEnoughData) }
        XCTAssertThrowsError(try ScanExport.render([], format: .csv, columns: cols, target: "", date: Date(), comment: { _ in "" })) { XCTAssertEqual($0 as? ScanExport.ExportError, .noResults) }
        XCTAssertNil(ScanExport.format(forFileName: "results.doc"))
        XCTAssertEqual(ScanExport.format(forFileName: "results.XML"), .xml)
        let txt = try ScanExport.render([a, b], format: .txt, columns: cols, target: "10.0.0.1-10", date: Date(), comment: { $0.address == "10.0.0.1" ? "my box" : "" })
        let loaded = try ScanExport.load(txt)
        XCTAssertEqual(loaded.target, "10.0.0.1-10")
        XCTAssertEqual(loaded.results.map(\.address), ["10.0.0.1", "10.0.0.2"])
        XCTAssertEqual(loaded.results[0].openPorts, [80])
        XCTAssertEqual(loaded.results[0].services, [ServiceFound(.web, 80)])
        XCTAssertFalse(loaded.results[1].portsScanned)
        XCTAssertEqual(ScanExport.resumeTarget(loaded.target, results: loaded.results), "10.0.0.3-10.0.0.10")
        XCTAssertThrowsError(try ScanExport.load("hello")) { XCTAssertEqual(($0 as? ScanExport.LoadError)?.line, 0) }
        XCTAssertThrowsError(try ScanExport.load(ScanExport.textHeader + "\nnot\tenough\n")) { XCTAssertEqual(($0 as? ScanExport.LoadError)?.line, 2) }
    }

    func testDevicesCommentsAndMACs() throws {
        XCTAssertEqual(MACText.normalized("a4-5e-60-1-2-3"), "A4:5E:60:01:02:03")
        XCTAssertEqual(MACText.normalized("a45e60010203"), "A4:5E:60:01:02:03")
        XCTAssertNil(MACText.normalized("ff:ff:ff:ff:ff:ff"))
        XCTAssertTrue(MACText.isPrivate("3A:00:00:00:00:01"))
        XCTAssertEqual(MACVendor.vendor("3a:00:00:00:00:01"), L("Private address (no maker)"))
        XCTAssertEqual(MACVendor.parseIEEE("00-11-22   (hex)\t\tExample Maker\n001122     (base 16)\t\tExample Maker\n"), ["001122": "Example Maker"])
        var book = DeviceBook()
        var r = HostResult(address: "10.0.0.5"); r.mac = "aa:bb:cc:dd:ee:01"
        book.setComment("printer upstairs", for: r)
        XCTAssertEqual(book.comments.keys.first, "AA:BB:CC:DD:EE:01", "kept by MAC address")
        r.address = "10.0.0.77"
        XCTAssertEqual(book.comment(for: r), "printer upstairs", "the comment follows the device to a new address")
        book.setComment("", for: r)
        XCTAssertTrue(book.comments.isEmpty, "an empty comment deletes it")
        let noMAC = HostResult(address: "10.0.0.8")
        book.setComment("by address", for: noMAC)
        XCTAssertEqual(book.comments["10.0.0.8"], "by address")
        try book.add(name: "NAS", address: "10.0.0.9", mac: "00:11:32:00:00:01")
        XCTAssertThrowsError(try book.add(name: "x", address: "10.0.0.9", mac: "")) { XCTAssertEqual($0 as? DeviceBook.DeviceError, .exists) }
        XCTAssertThrowsError(try book.add(name: "x", address: "10.0.0.10", mac: "zz")) { XCTAssertEqual($0 as? DeviceBook.DeviceError, .badMAC) }
        XCTAssertThrowsError(try book.add(name: "x", address: "nope", mac: "")) { XCTAssertEqual($0 as? DeviceBook.DeviceError, .badAddress) }
        book.forgetAll()
        XCTAssertTrue(book.comments.isEmpty && book.devices[0].mac.isEmpty && book.devices.count == 1)
        var favs: [ScanFavourite] = []
        try Favourites.add(&favs, name: "Home", target: "192.168.1.0/24")
        XCTAssertThrowsError(try Favourites.add(&favs, name: "home", target: "x"))
        var host = HostResult(address: "10.0.0.5"); host.openPorts = [22]
        XCTAssertEqual(try Openers.expand("ssh {name} -p {port}", host), "ssh '10.0.0.5' -p '22'", "a missing name falls back to the address")
        host.name = "it's.local"
        XCTAssertEqual(try Openers.expand("open http://{name}/", host), "open http://'it'\\''s.local'/")
        XCTAssertThrowsError(try Openers.expand("x {mac}", host))
        XCTAssertThrowsError(try Openers.expand("x {fetcher}", host))
        let pkt = try XCTUnwrap(WakeOnLAN.packet(mac: "aa:bb:cc:dd:ee:ff"))
        XCTAssertEqual(pkt.count, 102)
        XCTAssertEqual(Array(pkt.prefix(8)), [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xAA, 0xBB])
        XCTAssertTrue(ThreadAdvice.advise(threads: 32, attempts: 50, failures: 0).ok)
        XCTAssertEqual(ThreadAdvice.advise(threads: 100, attempts: 100, failures: 50).suggested, 40)
    }

    func testTrafficCountersAndHistory() {
        let out = """
        Safari.501,1000,200,
        tcp4 10.0.0.2:50000<->17.1.1.1:443,900,150,
        udp4 10.0.0.2:5353<->224.0.0.251:5353,100,50,
        mDNSResponder.300,10,10,
        """
        let parsed = TrafficParse.connections(out)
        XCTAssertEqual(parsed.processes[501]?.name, "Safari")
        XCTAssertEqual(parsed.connections.count, 2)
        XCTAssertEqual(parsed.connections[0].remote, "17.1.1.1")
        XCTAssertEqual(parsed.connections[0].remotePort, 443)
        XCTAssertEqual(TrafficParse.splitEndpoint("2001:db8::1.443").1, 443)
        let counter = TrafficCounter()
        XCTAssertTrue(counter.feed(parsed.processes, appName: { _, n in n }).isEmpty, "the first reading sets the baseline")
        let later = TrafficParse.connections("Safari.501,3000,700,\nmDNSResponder.300,10,10,\nNew.777,50,0,\n")
        let d = counter.feed(later.processes, appName: { _, n in n })
        XCTAssertEqual(d["Safari"], InOut(2000, 500))
        XCTAssertNil(d["mDNSResponder"], "no change, no entry")
        XCTAssertEqual(d["New"], InOut(50, 0), "a new process counts from zero")
        _ = counter.feed(connections: parsed.connections)
        let c2 = counter.feed(connections: TrafficParse.connections("Safari.501,0,0,\ntcp4 10.0.0.2:50000<->17.1.1.1:443,1900,150,\n").connections)
        XCTAssertEqual(c2.hosts["17.1.1.1"], InOut(1000, 0))
        XCTAssertEqual(c2.kinds[.secureWeb], InOut(1000, 0))
        XCTAssertEqual(TrafficKind.of(port: 53), .dns)
        var h = TrafficHistory()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        h.add(at: t0, apps: ["Safari": InOut(100, 10)], hosts: ["17.1.1.1": InOut(100, 10), "192.168.1.1": InOut(5, 5)], kinds: [.secureWeb: InOut(100, 10)], paths: ["Safari": "/Applications/Safari.app"])
        h.add(at: t0.addingTimeInterval(0.5), apps: ["Mail": InOut(1, 1)])
        h.add(at: t0.addingTimeInterval(2), apps: ["Safari": InOut(50, 0)], idle: true)
        let five = h.series(.fiveMinutes, now: t0.addingTimeInterval(2))
        XCTAssertEqual(five.count, 300, "empty seconds are filled so the graph scrolls evenly")
        XCTAssertEqual(five.last?.total, InOut(50, 0))
        XCTAssertTrue(five.last?.idle == true)
        XCTAssertEqual(five[five.count - 3].total, InOut(101, 11), "readings in one second add up")
        XCTAssertEqual(TrafficHistory.ranked(five[five.count - 3]).first?.0, "Safari")
        XCTAssertEqual(h.usageByApp(.day, now: t0).first?.0, "Safari")
        XCTAssertEqual(h.usageByHost(.day, now: t0, locality: .external).map(\.0), ["17.1.1.1"])
        XCTAssertEqual(h.usageByHost(.day, now: t0, locality: .local).map(\.0), ["192.168.1.1"])
        XCTAssertEqual(h.usageByKind(.day, now: t0).first?.0, TrafficKind.secureWeb.title)
        XCTAssertEqual(h.total(.week, now: t0), InOut(151, 11))
        XCTAssertEqual(TrafficHistory.decode(h.encoded()), h)
        let gone = AppCleanup.toRemove(h.apps, now: t0.addingTimeInterval(40 * 86400), uninstalled: true, inactive: true, exists: { _ in false })
        XCTAssertEqual(gone.map(\.0), ["Mail", "Safari"])
        XCTAssertEqual(gone.first { $0.0 == "Safari" }?.1, L("uninstalled"))
    }

    func testDataPlanAlertsAndBatching() {
        var plan = DataPlan(); plan.on = true; plan.limitGB = 1; plan.period = .month; plan.resetDay = 10
        let cal = Calendar(identifier: .gregorian)
        let now = cal.date(from: DateComponents(year: 2027, month: 3, day: 5, hour: 12))!
        XCTAssertEqual(cal.component(.month, from: plan.periodStart(now, calendar: cal)), 2, "before the reset day the period began last month")
        XCTAssertTrue(plan.shouldWarn(used: 2_000_000_000, now: now, warned: nil))
        XCTAssertFalse(plan.shouldWarn(used: 2_000_000_000, now: now, warned: now), "once per period")
        XCTAssertFalse(plan.shouldWarn(used: 10, now: now, warned: nil))
        var log = AlertsLog()
        log.add(TrafficAlert(date: now, kind: .dnsChanged, text: "x", app: "b"))
        log.add(TrafficAlert(date: now.addingTimeInterval(5), kind: .firstActivity, text: "y", app: "a"))
        XCTAssertEqual(log.unread, 2)
        XCTAssertEqual(log.sorted(.date).first?.text, "y")
        XCTAssertEqual(log.sorted(.app).first?.app, "a")
        log.markAllRead()
        XCTAssertEqual(log.unread, 0)
        var b = FirstActivityBatcher()
        b.start(now, firstEver: true)
        XCTAssertFalse(b.add("Early", now: now.addingTimeInterval(60)), "the first ten minutes learn quietly")
        XCTAssertTrue(b.add("Later", now: now.addingTimeInterval(700)))
        XCTAssertTrue(b.add("Another", now: now.addingTimeInterval(701)))
        XCTAssertEqual(b.flush(now.addingTimeInterval(702)), ["Later", "Another"], "names are shown together")
        _ = b.add("Third", now: now.addingTimeInterval(703))
        XCTAssertNil(b.flush(now.addingTimeInterval(720)), "at most once a minute")
        XCTAssertEqual(b.flush(now.addingTimeInterval(763)), ["Third"])
        let calm = (0..<40).map { TrafficPoint(t: now.addingTimeInterval(Double($0) * 60), total: InOut(1_000_000, 0)) }
        XCTAssertFalse(BandwidthWatch.isHigh(calm))
        XCTAssertTrue(BandwidthWatch.isHigh(calm + [TrafficPoint(t: now, total: InOut(500_000_000, 0))]))
        XCTAssertEqual(TrafficFormat.rate(1_000_000, .bits), "8.0 Mbit/s")
    }

    func testDNS() throws {
        XCTAssertEqual(DNSCommands.set(.servers(["1.1.1.1", "1.0.0.1"]), services: ["Wi-Fi"], router: "192.168.1.1", flush: true),
                       "/usr/sbin/networksetup -setdnsservers 'Wi-Fi' '1.1.1.1' '1.0.0.1' '192.168.1.1' && { /usr/bin/dscacheutil -flushcache; /usr/bin/killall -HUP mDNSResponder; }")
        XCTAssertEqual(DNSCommands.set(.automatic, services: ["Wi-Fi", "USB LAN"], router: nil, flush: false),
                       "/usr/sbin/networksetup -setdnsservers 'Wi-Fi' Empty && /usr/sbin/networksetup -setdnsservers 'USB LAN' Empty")
        XCTAssertFalse(DNSCommands.set(.servers(["2606:4700:4700::1111"]), services: ["Wi-Fi"], router: "192.168.1.1", flush: false).contains("192.168.1.1"), "the router is only added to IPv4 lists")
        let services = DNSCommands.parseServices("An asterisk (*) denotes that a network service is disabled.\nWi-Fi\n*Thunderbolt Bridge\nUSB LAN\n")
        XCTAssertEqual(services.map(\.name), ["Wi-Fi", "Thunderbolt Bridge", "USB LAN"])
        XCTAssertEqual(services.map(\.enabled), [true, false, true])
        XCTAssertEqual(DNSCommands.parseServers("There aren't any DNS Servers set on Wi-Fi.\n"), [])
        XCTAssertEqual(DNSCommands.parseServers("1.1.1.1\n1.0.0.1\n"), ["1.1.1.1", "1.0.0.1"])
        XCTAssertEqual(DNSCommands.parseRouter("   route to: default\ndestination: default\n    gateway: 192.168.1.1\n"), "192.168.1.1")
        let q = DNSQuery.make(id: 0x1234, name: "www.apple.com", ipv6: true)
        XCTAssertEqual(Array(q.prefix(4)), [0x12, 0x34, 0x01, 0x00])
        XCTAssertEqual(Array(q.suffix(4)), [0, 28, 0, 1])
        XCTAssertEqual(DNSQuery.check(Data([0x12, 0x34, 0x81, 0x80] + [UInt8](repeating: 0, count: 8)), id: 0x1234), .ok)
        XCTAssertEqual(DNSQuery.check(Data([0x12, 0x34, 0x81, 0x85] + [UInt8](repeating: 0, count: 8)), id: 0x1234), .refused)
        XCTAssertEqual(DNSQuery.check(Data([0x12, 0x35, 0x81, 0x80] + [UInt8](repeating: 0, count: 8)), id: 0x1234), .notAnAnswer)
        let list = DNSList.builtIn
        var a = DNSTiming(server: list[0]); a.first = .ms(30); a.second = .ms(90)
        var b = DNSTiming(server: list[1]); b.first = .ms(40); b.second = .ms(41)
        var c = DNSTiming(server: list[2]); c.first = .unreachable; c.second = .unreachable
        XCTAssertEqual(DNSTiming.ranked([c, b, a], pairs: false).map(\.server.id), [list[0].id, list[1].id, list[2].id])
        XCTAssertEqual(DNSTiming.ranked([c, b, a], pairs: true).map(\.server.id), [list[1].id, list[0].id, list[2].id], "ranking both servers together")
        let text = DNSList.export(Array(list.prefix(2)))
        let back = try DNSList.parse(text)
        XCTAssertEqual(back.map(\.v4), Array(list.prefix(2)).map(\.v4))
        XCTAssertThrowsError(try DNSList.parse("Name\tgeneral\t1.2.3\n")) { XCTAssertEqual(($0 as? DNSList.ImportError)?.line, 1) }
        XCTAssertNotNil(DNSList.problem("", ipv6: false))
        XCTAssertNotNil(DNSList.problem("1.1.1.1", ipv6: true))
        XCTAssertNil(DNSList.problem("::1", ipv6: true))
        XCTAssertTrue(list.contains { $0.retired }, "retired services are marked")
        XCTAssertTrue(list.filter { !$0.retired }.allSatisfy { s in s.v4.allSatisfy { IPText.family($0) == .v4 } && s.v6.allSatisfy { IPText.family($0) == .v6 } })
    }

    func testSettingsDefaultsAndCommandLine() throws {
        let s = try JSONDecoder().decode(NetworkSettings.self, from: Data("{\"hosts\":{\"keepCount\":3},\"dns\":{\"timeoutMs\":99999}}".utf8))
        XCTAssertEqual(s.hosts.keepCount, 3)
        XCTAssertTrue(s.hosts.showWarning, "missing keys get their defaults")
        XCTAssertEqual(s.dns.timeoutMs, 5000, "the wait per query is capped at 5000 ms")
        XCTAssertEqual(s.scanner.options.threads, 32)
        XCTAssertEqual(s.scanner.display, .alive)
        XCTAssertFalse(s.traffic.recordInBackground, "traffic isn't counted in the background unless asked")
        XCTAssertFalse(s.dns.applyAtLogin)
        var t = TrafficSettings()
        XCTAssertFalse(t.snoozed(at: Date()), "not snoozed by default")
        t.snoozeUntil = Date().timeIntervalSince1970 + TrafficSettings.snoozeLength
        XCTAssertTrue(t.snoozed(at: Date()))
        XCTAssertFalse(t.snoozed(at: Date(timeIntervalSinceNow: TrafficSettings.snoozeLength + 1)), "a snooze ends after 24 hours")
        let r = try NetworkCLI.parseScan(["192.168.1.1-10", "-o", "out.csv", "-q"])
        XCTAssertEqual(r.source, .range("192.168.1.1-10"))
        XCTAssertEqual(r.output, "out.csv")
        XCTAssertTrue(r.quiet)
        XCTAssertEqual(try NetworkCLI.parseScan(["--random", "10.0.0.0/24", "5"]).source, .random(base: "10.0.0.0", prefix: 24, count: 5))
        XCTAssertThrowsError(try NetworkCLI.parseScan(["10.0.0.1", "--file", "x.txt"]), "one source only")
        XCTAssertThrowsError(try NetworkCLI.parseScan([]))
        XCTAssertThrowsError(try NetworkCLI.parseScan(["--bogus"]))
        XCTAssertEqual(ToolCatalog.tool("network")?.isBuilt, true)
        XCTAssertEqual(ToolCatalog.tool("network")?.parts.map(\.id), ["hosts", "scanner", "traffic", "dns"])
        var st = NetworkState(); st.dnsBackups = ["Wi-Fi": []]
        XCTAssertEqual(NetworkState.decode(st.encoded()), st)
    }

    func testOpenerChecksAndPortPresets() {
        XCTAssertNil(Openers.problem(Opener(name: "SSH", command: "ssh {address}", inTerminal: true)))
        XCTAssertNotNil(Openers.problem(Opener(name: "", command: "ssh {address}", inTerminal: true)))
        XCTAssertNotNil(Openers.problem(Opener(name: "x", command: " ", inTerminal: true)))
        XCTAssertNotNil(Openers.problem(Opener(name: "x", command: "ssh {host}", inTerminal: true)))
        for d in Openers.defaults { XCTAssertNil(Openers.problem(d), d.name) }
        for (_, list) in PortList.presets { XCTAssertNoThrow(try PortList.parse(list)) }
    }
}
