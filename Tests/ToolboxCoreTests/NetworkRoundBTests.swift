import XCTest
@testable import ToolboxCore

final class NetworkRoundBTests: XCTestCase {
    func testNetBIOSRequestAndAnswer() {
        let q = [UInt8](NetBIOS.request(id: 0x1234))
        XCTAssertEqual(q.count, 50)
        XCTAssertEqual(Array(q[0..<2]), [0x12, 0x34])
        XCTAssertEqual(q[12], 0x20)
        XCTAssertEqual(Array(q[13..<15]), [0x43, 0x4B], "“*” encodes as CK")
        XCTAssertEqual(Array(q[46..<50]), [0x00, 0x21, 0x00, 0x01], "NBSTAT, class IN")
        let a = NetBIOS.answer(id: 7, names: [("NAS", 0x00, false), ("WORKGROUP", 0x00, true), ("NAS", 0x20, false), ("BOB", 0x03, false), ("NAS", 0x03, false)], mac: [0x00, 0x11, 0x32, 1, 2, 3])
        let info = NetBIOS.parse(a, id: 7)
        XCTAssertEqual(info, NetBIOSInfo(name: "NAS", group: "WORKGROUP", user: "BOB", mac: "00:11:32:01:02:03"))
        XCTAssertNil(NetBIOS.parse(a, id: 8), "another request's answer is ignored")
        XCTAssertNil(NetBIOS.parse(Data(q)), "a request isn't an answer")
        XCTAssertNil(NetBIOS.parse(Data([0, 1, 2])))
    }

    func testProbeAddsNetBIOSAndHTTP() {
        let p = StubProber()
        p.pings = ["10.0.0.5": .reply(ms: 3, ttl: 128)]
        p.open = ["10.0.0.5": [80, 445]]
        p.netbios = ["10.0.0.5": NetBIOS.answer(id: 1, names: [("PC1", 0x00, false), ("HOME", 0x00, true)])]
        p.pages = ["10.0.0.5": "HTTP/1.1 200 OK\r\n\r\n<TITLE> Camera </TITLE>"]
        var o = ScanOptions()
        o.httpProbe = true
        let r = ScanEngine.probe("10.0.0.5", prober: p, options: o, ports: [80, 445])
        XCTAssertEqual(r.netbios?.name, "PC1")
        XCTAssertEqual(r.name, "PC1", "with no reverse name, the NetBIOS name is used")
        XCTAssertEqual(r.http, "Camera")
        XCTAssertEqual(ScanText.cell(r, .os, labels: ScanLabels(), comment: ""), "Windows")
        o.netbiosLookup = false; o.httpProbe = nil
        let r2 = ScanEngine.probe("10.0.0.5", prober: p, options: o, ports: [80])
        XCTAssertNil(r2.netbios); XCTAssertNil(r2.http)
        XCTAssertEqual(ScanText.cell(r2, .http, labels: ScanLabels(), comment: ""), ScanLabels().notScanned)
        let old = try? JSONDecoder().decode(ScanOptions.self, from: JSONEncoder().encode(ScanOptions()))
        XCTAssertNotNil(old)
    }

    func testOSGuessAndHTTPPattern() {
        XCTAssertEqual(OSGuess.text(ttl: 63), "macOS, Linux, iOS or Android")
        XCTAssertEqual(OSGuess.text(ttl: 60, vendor: "Apple"), "macOS or iOS")
        XCTAssertEqual(OSGuess.text(ttl: 127), "Windows")
        XCTAssertEqual(OSGuess.text(ttl: 250), "Network device (router, printer…)")
        XCTAssertEqual(OSGuess.text(ttl: nil), "")
        XCTAssertEqual(HTTPProbe.match("HTTP/1.0 200 OK\r\nX: y", pattern: ""), "HTTP/1.0 200 OK")
        XCTAssertEqual(HTTPProbe.match("model=XR500 fw=1.2", pattern: "model=(\\w+)"), "XR500")
        XCTAssertEqual(HTTPProbe.match("abc", pattern: "b"), "b")
        XCTAssertEqual(HTTPProbe.match("abc", pattern: "zzz"), "")
        XCTAssertNotNil(HTTPProbe.problem("(unclosed"))
        XCTAssertNil(HTTPProbe.problem(""))
    }

    func testDeviceWatchAndSpoofing() {
        var known: [String: String] = [:], router = ""
        let t1 = ["192.168.0.1": "AA:00:00:00:00:01", "192.168.0.9": "AA:00:00:00:00:09"]
        XCTAssertTrue(DeviceWatch.check(t1, known: &known, router: "192.168.0.1", routerMAC: &router).joined.isEmpty)
        XCTAssertEqual(router, "AA:00:00:00:00:01")
        var t2 = t1; t2["192.168.0.20"] = "AA:00:00:00:00:20"
        let c2 = DeviceWatch.check(t2, known: &known, router: "192.168.0.1", routerMAC: &router)
        XCTAssertEqual(c2.joined.map(\.ip), ["192.168.0.20"])
        XCTAssertTrue(c2.spoofing.isEmpty)
        var t3 = t2; t3["192.168.0.1"] = "AA:00:00:00:00:20"
        let c3 = DeviceWatch.check(t3, known: &known, router: "192.168.0.1", routerMAC: &router)
        XCTAssertEqual(c3.spoofing.count, 2, "router MAC changed and shared with another address")
        XCTAssertEqual(router, "AA:00:00:00:00:01", "a suspicious MAC isn't learned as the router's")
    }

    func testAppStampAwaySummaryZoomAndLog() {
        var known: [String: String] = [:]
        XCTAssertNil(AppStamp.changed("A", stamp: "1.0|1", known: &known))
        XCTAssertNil(AppStamp.changed("A", stamp: "1.0|1", known: &known))
        XCTAssertEqual(AppStamp.changed("A", stamp: "1.1|2", known: &known)?.old, "1.0|1")
        XCTAssertEqual(AppStamp.version("1.1 (5)|2"), "1.1 (5)")
        let since = Date(timeIntervalSince1970: 1000)
        let a = [TrafficAlert(date: Date(timeIntervalSince1970: 900), kind: .dnsChanged, text: ""),
                 TrafficAlert(date: Date(timeIntervalSince1970: 1100), kind: .dnsChanged, text: ""),
                 TrafficAlert(date: Date(timeIntervalSince1970: 1200), kind: .internetLost, text: "")]
        XCTAssertEqual(AwaySummary.text(a, since: since)?.contains("2 alerts"), true)
        XCTAssertNil(AwaySummary.text(a, since: Date(timeIntervalSince1970: 2000)))
        let now = Date(timeIntervalSince1970: 10_000)
        let w = TrafficZoom.window(.fiveMinutes, zoom: 5, position: 1, now: now)
        XCTAssertEqual(w.upperBound, now)
        XCTAssertEqual(w.upperBound.timeIntervalSince(w.lowerBound), 60, accuracy: 0.001)
        XCTAssertEqual(TrafficZoom.window(.fiveMinutes, zoom: 5, position: 0, now: now).lowerBound, now.addingTimeInterval(-300))
        XCTAssertEqual(TrafficZoom.window(.fiveMinutes, zoom: 0.5, position: 1, now: now).lowerBound, now.addingTimeInterval(-300), "zoom stops at 1×")
        XCTAssertTrue(HostsLog.line("Saved\nx", at: Date(timeIntervalSince1970: 0)).hasSuffix("  Saved x\n"))
        let big = String(repeating: "0123456789\n", count: 60_000)
        XCTAssertLessThan(HostsLog.trimmed(big).utf8.count, big.utf8.count)
    }

    func testDNSGroupsMoveAndMarks() throws {
        var list = [DNSServer(id: "a", name: "A", group: .general, v4: ["1.1.1.1"]), DNSServer(id: "x", name: "X", group: .family, v4: ["2.2.2.2"]),
                    DNSServer(id: "b", name: "B", group: .general, v4: ["3.3.3.3"]), DNSServer(id: "c", name: "C", group: .general, v4: ["4.4.4.4"])]
        let moved = DNSList.move(list, section: ["a", "b", "c"], from: IndexSet(integer: 2), to: 0)
        XCTAssertEqual(moved.map(\.id), ["c", "x", "a", "b"], "other groups keep their places")
        var mine = DNSServer(id: "m", name: "M", group: .custom, v4: ["5.5.5.5"]); mine.groupName = "Lab"
        list.append(mine)
        var groups = ["Lab", "Empty"]
        XCTAssertEqual(DNSList.sections(list, userGroups: groups), ["general", "family", "g:Lab", "g:Empty"])
        XCTAssertEqual(DNSList.sectionTitle("g:Lab"), "Lab")
        let parsed = try DNSList.parse(DNSList.export(list))
        XCTAssertEqual(parsed.first { $0.name == "M" }?.groupName, "Lab")
        DNSList.deleteGroup("Lab", servers: &list, groups: &groups)
        XCTAssertEqual(groups, ["Empty"])
        XCTAssertEqual(list.last?.sectionKey, "custom")
        XCTAssertNotNil(DNSList.groupProblem("lab ", existing: ["Lab"]))
        XCTAssertNotNil(DNSList.groupProblem("General", existing: []))
        XCTAssertNil(DNSList.groupProblem("Work", existing: ["Lab"]))
        let old = try JSONDecoder().decode(DNSSettings.self, from: Data(#"{"servers":[{"id":"q","name":"Q","group":"general","v4":["9.9.9.9"],"v6":[],"retired":false}]}"#.utf8))
        XCTAssertEqual(old.servers.first?.groupName, nil)
        XCTAssertEqual(old.groups, [])
        XCTAssertEqual(old.skipTest, [])
        XCTAssertFalse(TrafficAlertKind.whileAway.defaultOn)
        XCTAssertTrue(TrafficAlertKind.arpSpoofing.defaultOn)
    }
}
