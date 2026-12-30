import Foundation

/// Ping packets for the scanner. Every ICMP socket in the app sees every echo reply that arrives, so a reply only
/// counts for the probe whose address, identifier, sequence and payload it carries.
public enum EchoPacket {
    /// Payload length after the 8-byte ICMP header.
    public static let payloadSize = 24

    /// An echo request: type 8, the identifier and sequence, then a per-probe token (8 bytes) and filler.
    public static func request(id: UInt16, sequence: UInt16, token: UInt64) -> [UInt8] {
        var p: [UInt8] = [8, 0, 0, 0, UInt8(id >> 8), UInt8(id & 255), UInt8(sequence >> 8), UInt8(sequence & 255)]
        p += tokenBytes(token)
        p += Array(repeating: 0x42, count: payloadSize - 8)
        let sum = checksum(p)
        p[2] = UInt8(sum >> 8); p[3] = UInt8(sum & 255)
        return p
    }

    static func tokenBytes(_ t: UInt64) -> [UInt8] { (0..<8).map { UInt8((t >> (56 - 8 * UInt64($0))) & 255) } }

    public static func checksum(_ b: [UInt8]) -> UInt16 {
        var sum: UInt32 = 0
        var i = 0
        while i + 1 < b.count { sum += UInt32(b[i]) << 8 | UInt32(b[i + 1]); i += 2 }
        if i < b.count { sum += UInt32(b[i]) << 8 }
        while sum >> 16 != 0 { sum = (sum & 0xFFFF) + (sum >> 16) }
        return ~UInt16(sum)
    }

    /// The TTL when `packet` is the echo reply to this probe, else nil.
    /// - packet: what the socket received; on macOS it starts with the IPv4 header, which is skipped when present.
    /// - from: the sender the socket reported (host order), checked when known.
    /// - target: the address pinged (host order). The sender must be this address.
    /// The reply must be type 0 with the same sequence, and the same identifier or (should the system ever change
    /// the identifier) the probe's token echoed back in the payload.
    public static func matchReply(_ packet: [UInt8], from: UInt32?, target: UInt32, id: UInt16, sequence: UInt16, token: UInt64) -> Int? {
        if let f = from, f != target { return nil }
        var icmp = 0
        var ttl = 64
        if packet.count >= 20, packet[0] >> 4 == 4 {
            let ihl = Int(packet[0] & 0x0F) * 4
            guard ihl >= 20, packet.count >= ihl + 8 else { return nil }
            let src = UInt32(packet[12]) << 24 | UInt32(packet[13]) << 16 | UInt32(packet[14]) << 8 | UInt32(packet[15])
            guard src == target, packet[9] == 1 else { return nil }
            ttl = Int(packet[8])
            icmp = ihl
        } else if from == nil {
            return nil // without an IP header the sender must come from the socket
        }
        guard packet.count >= icmp + 8, packet[icmp] == 0, packet[icmp + 1] == 0 else { return nil }
        let rid = UInt16(packet[icmp + 4]) << 8 | UInt16(packet[icmp + 5])
        let rseq = UInt16(packet[icmp + 6]) << 8 | UInt16(packet[icmp + 7])
        guard rseq == sequence else { return nil }
        let echoed = packet.count >= icmp + 16 && Array(packet[(icmp + 8)..<(icmp + 16)]) == tokenBytes(token)
        guard rid == id || echoed else { return nil }
        return ttl
    }
}

/// This Mac's table of addresses on the local network and their hardware (MAC) addresses.
public enum ARPCache {
    /// Entries kept: complete, unicast, not all zeros or all ones. Address → "AA:BB:CC:DD:EE:FF".
    static func keep(_ ip: String, _ mac: [UInt8]) -> (String, String)? {
        guard mac.count == 6, mac[0] & 0x01 == 0, let m = MACText.normalized(mac.map { String(format: "%02x", $0) }.joined(separator: ":")) else { return nil }
        guard let v = IPText.v4(ip), v >> 28 != 0xE, v != 0xFFFF_FFFF else { return nil }
        return (ip, m)
    }

    /// The kernel's routing dump of link-layer entries (sysctl NET_RT_FLAGS with RTF_LLINFO): one message per entry,
    /// each a header of `headerSize` bytes, then the IPv4 socket address, then the link-layer address.
    public static func parse(routeDump b: [UInt8], headerSize: Int) -> [String: String] {
        var out: [String: String] = [:]
        var off = 0
        while off + headerSize <= b.count {
            let msglen = Int(b[off]) | Int(b[off + 1]) << 8
            guard msglen >= headerSize, off + msglen <= b.count else { break }
            defer { off += msglen }
            let sa = off + headerSize
            guard sa + 8 <= off + msglen, b[sa + 1] == 2 /* AF_INET */ else { continue }
            let salen = Int(b[sa])
            let ip = "\(b[sa + 4]).\(b[sa + 5]).\(b[sa + 6]).\(b[sa + 7])"
            let dl = sa + (salen == 0 ? 4 : (salen + 3) & ~3)
            guard dl + 8 <= off + msglen, b[dl + 1] == 18 /* AF_LINK */ else { continue }
            let nlen = Int(b[dl + 5]), alen = Int(b[dl + 6])
            guard alen == 6, dl + 8 + nlen + 6 <= off + msglen else { continue }
            if let (a, m) = keep(ip, Array(b[(dl + 8 + nlen)..<(dl + 8 + nlen + 6)])) { out[a] = m }
        }
        return out
    }

    /// The text of `arp -an`: "? (192.168.1.1) at a4:5e:60:1:2:3 on en0 ifscope [ethernet]"; incomplete entries skipped.
    public static func parse(arpOutput text: String) -> [String: String] {
        var out: [String: String] = [:]
        for line in text.split(separator: "\n") {
            let s = String(line)
            guard let o = s.firstIndex(of: "("), let c = s.firstIndex(of: ")"), o < c, let at = s.range(of: " at ") else { continue }
            let ip = String(s[s.index(after: o)..<c])
            guard let mac = s[at.upperBound...].split(separator: " ").first.flatMap({ MACText.bytes(String($0)) }) else { continue }
            if let (a, m) = keep(ip, mac) { out[a] = m }
        }
        return out
    }

    /// The table plus this Mac's own addresses (which are never in it) with their interface's MAC.
    public static func withOwnAddresses(_ table: [String: String], interfaces: [NetInterface]) -> [String: String] {
        var t = table
        for i in interfaces where !i.address.isEmpty && !i.mac.isEmpty && t[i.address] == nil {
            if let m = MACText.normalized(i.mac) { t[i.address] = m }
        }
        return t
    }
}
