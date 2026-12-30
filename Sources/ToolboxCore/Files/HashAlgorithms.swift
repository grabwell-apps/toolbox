import Foundation

/// A hash computed piece by piece (our own code, written from the published specifications).
protocol StreamHash: AnyObject {
    func update(_ p: UnsafeRawBufferPointer)
    func finish() -> Data
}

/// Cuts input into fixed-size blocks. `lazy` keeps a full block until more input arrives (BLAKE2 and BLAKE3 must
/// know which block is the last one).
struct BlockBuffer {
    let size: Int
    var buf: [UInt8] = []
    var total: UInt64 = 0
    init(_ size: Int) { self.size = size; buf.reserveCapacity(size) }

    mutating func feed(_ p: UnsafeRawBufferPointer, lazy: Bool = false, _ f: (UnsafeRawBufferPointer) -> Void) {
        total &+= UInt64(p.count)
        var i = 0
        while i < p.count {
            if lazy && buf.count == size { buf.withUnsafeBytes(f); buf.removeAll(keepingCapacity: true) }
            // Whole blocks straight from the input when nothing is buffered.
            if buf.isEmpty && !lazy {
                while p.count - i >= size { f(UnsafeRawBufferPointer(rebasing: p[i..<(i + size)])); i += size }
                if i == p.count { break }
            }
            let n = min(size - buf.count, p.count - i)
            buf.append(contentsOf: UnsafeRawBufferPointer(rebasing: p[i..<(i + n)]))
            i += n
            if !lazy && buf.count == size { buf.withUnsafeBytes(f); buf.removeAll(keepingCapacity: true) }
        }
    }

    /// MD-style padding: 0x80, zeros, then the length in bits (8 bytes, little- or big-endian).
    func padding(bigEndian: Bool, lengthBytes: Int = 8) -> [UInt8] {
        let bits = total &* 8
        var pad: [UInt8] = [0x80]
        while (Int(total % UInt64(size)) + pad.count) % size != size - lengthBytes { pad.append(0) }
        var len = [UInt8](repeating: 0, count: lengthBytes)
        for i in 0..<min(8, lengthBytes) {
            let b = UInt8((bits >> (8 * UInt64(i))) & 0xFF)
            if bigEndian { len[lengthBytes - 1 - i] = b } else { len[i] = b }
        }
        return pad + len
    }
}

@inline(__always) func rotl32(_ x: UInt32, _ n: UInt32) -> UInt32 { (x << (n & 31)) | (x >> ((32 - n) & 31)) }
@inline(__always) func rotr32(_ x: UInt32, _ n: UInt32) -> UInt32 { (x >> (n & 31)) | (x << ((32 - n) & 31)) }
@inline(__always) func rotl64(_ x: UInt64, _ n: UInt64) -> UInt64 { (x << (n & 63)) | (x >> ((64 - n) & 63)) }
@inline(__always) func rotr64(_ x: UInt64, _ n: UInt64) -> UInt64 { (x >> (n & 63)) | (x << ((64 - n) & 63)) }

extension UnsafeRawBufferPointer {
    @inline(__always) func le32(_ i: Int) -> UInt32 { UInt32(littleEndian: loadUnaligned(fromByteOffset: i, as: UInt32.self)) }
    @inline(__always) func be32(_ i: Int) -> UInt32 { UInt32(bigEndian: loadUnaligned(fromByteOffset: i, as: UInt32.self)) }
    @inline(__always) func le64(_ i: Int) -> UInt64 { UInt64(littleEndian: loadUnaligned(fromByteOffset: i, as: UInt64.self)) }
}

func bytesLE<T: FixedWidthInteger>(_ words: [T]) -> Data {
    var d = Data(capacity: words.count * MemoryLayout<T>.size)
    for w in words { withUnsafeBytes(of: w.littleEndian) { d.append(contentsOf: $0) } }
    return d
}
func bytesBE<T: FixedWidthInteger>(_ words: [T]) -> Data {
    var d = Data(capacity: words.count * MemoryLayout<T>.size)
    for w in words { withUnsafeBytes(of: w.bigEndian) { d.append(contentsOf: $0) } }
    return d
}

// MARK: - CRC-32C, CRC-64

/// Reflected CRCs (CRC-32C Castagnoli; CRC-64 as used by xz, ECMA-182 polynomial).
final class CRC32C: StreamHash {
    static let table: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 { c = c & 1 == 1 ? 0x82F6_3B78 ^ (c >> 1) : c >> 1 }
        return c
    }
    var crc: UInt32 = 0xFFFF_FFFF
    func update(_ p: UnsafeRawBufferPointer) {
        var c = crc
        for b in p { c = CRC32C.table[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        crc = c
    }
    func finish() -> Data { bytesBE([crc ^ 0xFFFF_FFFF]) }
}

final class CRC64Stream: StreamHash {
    static let table: [UInt64] = (0..<256).map { i -> UInt64 in
        var c = UInt64(i)
        for _ in 0..<8 { c = c & 1 == 1 ? 0xC96C_5795_D787_0F42 ^ (c >> 1) : c >> 1 }
        return c
    }
    var crc: UInt64 = ~0
    func update(_ p: UnsafeRawBufferPointer) {
        var c = crc
        for b in p { c = CRC64Stream.table[Int((c ^ UInt64(b)) & 0xFF)] ^ (c >> 8) }
        crc = c
    }
    func finish() -> Data { bytesBE([~crc]) }
}

// MARK: - xxHash

final class XXHash32: StreamHash {
    static let p1: UInt32 = 2_654_435_761, p2: UInt32 = 2_246_822_519, p3: UInt32 = 3_266_489_917, p4: UInt32 = 668_265_263, p5: UInt32 = 374_761_393
    var v: [UInt32] = [p1 &+ p2, p2, 0, 0 &- p1]
    var blocks = BlockBuffer(16)
    var sawStripe = false
    @inline(__always) static func round(_ acc: UInt32, _ x: UInt32) -> UInt32 { rotl32(acc &+ x &* p2, 13) &* p1 }
    func update(_ p: UnsafeRawBufferPointer) {
        blocks.feed(p) { b in
            sawStripe = true
            for i in 0..<4 { v[i] = XXHash32.round(v[i], b.le32(i * 4)) }
        }
    }
    func finish() -> Data {
        typealias X = XXHash32
        var h: UInt32 = sawStripe ? rotl32(v[0], 1) &+ rotl32(v[1], 7) &+ rotl32(v[2], 12) &+ rotl32(v[3], 18) : X.p5
        h &+= UInt32(truncatingIfNeeded: blocks.total)
        blocks.buf.withUnsafeBytes { r in
            var i = 0
            while r.count - i >= 4 { h &+= r.le32(i) &* X.p3; h = rotl32(h, 17) &* X.p4; i += 4 }
            while i < r.count { h &+= UInt32(r[i]) &* X.p5; h = rotl32(h, 11) &* X.p1; i += 1 }
        }
        h ^= h >> 15; h &*= X.p2; h ^= h >> 13; h &*= X.p3; h ^= h >> 16
        return bytesBE([h])
    }
}

final class XXHash64: StreamHash {
    static let p1: UInt64 = 11_400_714_785_074_694_791, p2: UInt64 = 14_029_467_366_897_019_727, p3: UInt64 = 1_609_587_929_392_839_161
    static let p4: UInt64 = 9_650_029_242_287_828_579, p5: UInt64 = 2_870_177_450_012_600_261
    var v: [UInt64] = [p1 &+ p2, p2, 0, 0 &- p1]
    var blocks = BlockBuffer(32)
    var sawStripe = false
    @inline(__always) static func round(_ acc: UInt64, _ x: UInt64) -> UInt64 { rotl64(acc &+ x &* p2, 31) &* p1 }
    @inline(__always) static func merge(_ acc: UInt64, _ x: UInt64) -> UInt64 { ((acc ^ round(0, x)) &* p1) &+ p4 }
    func update(_ p: UnsafeRawBufferPointer) {
        blocks.feed(p) { b in
            sawStripe = true
            for i in 0..<4 { v[i] = XXHash64.round(v[i], b.le64(i * 8)) }
        }
    }
    func finish() -> Data {
        typealias X = XXHash64
        var h: UInt64
        if sawStripe {
            h = rotl64(v[0], 1) &+ rotl64(v[1], 7) &+ rotl64(v[2], 12) &+ rotl64(v[3], 18)
            for x in v { h = X.merge(h, x) }
        } else { h = X.p5 }
        h &+= blocks.total
        blocks.buf.withUnsafeBytes { r in
            var i = 0
            while r.count - i >= 8 { h ^= X.round(0, r.le64(i)); h = rotl64(h, 27) &* X.p1 &+ X.p4; i += 8 }
            if r.count - i >= 4 { h ^= UInt64(r.le32(i)) &* X.p1; h = rotl64(h, 23) &* X.p2 &+ X.p3; i += 4 }
            while i < r.count { h ^= UInt64(r[i]) &* X.p5; h = rotl64(h, 11) &* X.p1; i += 1 }
        }
        h ^= h >> 33; h &*= X.p2; h ^= h >> 29; h &*= X.p3; h ^= h >> 32
        return bytesBE([h])
    }
}

// MARK: - MD4 and eD2k

final class MD4: StreamHash {
    var s: [UInt32] = [0x6745_2301, 0xEFCD_AB89, 0x98BA_DCFE, 0x1032_5476]
    var blocks = BlockBuffer(64)
    static let o2 = [0, 4, 8, 12, 1, 5, 9, 13, 2, 6, 10, 14, 3, 7, 11, 15]
    static let o3 = [0, 8, 4, 12, 2, 10, 6, 14, 1, 9, 5, 13, 3, 11, 7, 15]

    func compress(_ b: UnsafeRawBufferPointer) {
        var x = [UInt32](repeating: 0, count: 16)
        for i in 0..<16 { x[i] = b.le32(i * 4) }
        var a = s[0], bb = s[1], c = s[2], d = s[3]
        let s1: [UInt32] = [3, 7, 11, 19], s2: [UInt32] = [3, 5, 9, 13], s3: [UInt32] = [3, 9, 11, 15]
        for i in 0..<16 {
            let t = rotl32(a &+ ((bb & c) | (~bb & d)) &+ x[i], s1[i % 4]); (a, bb, c, d) = (d, t, bb, c)
        }
        for i in 0..<16 {
            let t = rotl32(a &+ ((bb & c) | (bb & d) | (c & d)) &+ x[MD4.o2[i]] &+ 0x5A82_7999, s2[i % 4]); (a, bb, c, d) = (d, t, bb, c)
        }
        for i in 0..<16 {
            let t = rotl32(a &+ (bb ^ c ^ d) &+ x[MD4.o3[i]] &+ 0x6ED9_EBA1, s3[i % 4]); (a, bb, c, d) = (d, t, bb, c)
        }
        s[0] &+= a; s[1] &+= bb; s[2] &+= c; s[3] &+= d
    }
    func update(_ p: UnsafeRawBufferPointer) { blocks.feed(p) { compress($0) } }
    func finish() -> Data {
        let pad = blocks.padding(bigEndian: false)
        pad.withUnsafeBytes { p in var b = blocks; b.feed(p) { compress($0) } }
        return bytesLE(s)
    }
    static func digest(_ d: Data) -> Data { let m = MD4(); d.withUnsafeBytes { m.update($0) }; return m.finish() }
}

/// eD2k: MD4 of each 9,728,000-byte part; one part gives its own MD4, several give the MD4 of their MD4s.
final class ED2K: StreamHash {
    static let part = 9_728_000
    var current = MD4()
    var inPart = 0
    var parts: [Data] = []
    func update(_ p: UnsafeRawBufferPointer) {
        var i = 0
        while i < p.count {
            if inPart == ED2K.part { parts.append(current.finish()); current = MD4(); inPart = 0 }
            let n = min(ED2K.part - inPart, p.count - i)
            current.update(UnsafeRawBufferPointer(rebasing: p[i..<(i + n)]))
            inPart += n; i += n
        }
    }
    func finish() -> Data {
        let all = parts + [current.finish()]
        return all.count == 1 ? all[0] : MD4.digest(all.reduce(Data(), +))
    }
}

// MARK: - RIPEMD-160

final class RIPEMD160: StreamHash {
    var h: [UInt32] = [0x6745_2301, 0xEFCD_AB89, 0x98BA_DCFE, 0x1032_5476, 0xC3D2_E1F0]
    var blocks = BlockBuffer(64)
    static let r: [Int] = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15,
                           7, 4, 13, 1, 10, 6, 15, 3, 12, 0, 9, 5, 2, 14, 11, 8,
                           3, 10, 14, 4, 9, 15, 8, 1, 2, 7, 0, 6, 13, 11, 5, 12,
                           1, 9, 11, 10, 0, 8, 12, 4, 13, 3, 7, 15, 14, 5, 6, 2,
                           4, 0, 5, 9, 7, 12, 2, 10, 14, 1, 3, 8, 11, 6, 15, 13]
    static let rr: [Int] = [5, 14, 7, 0, 9, 2, 11, 4, 13, 6, 15, 8, 1, 10, 3, 12,
                            6, 11, 3, 7, 0, 13, 5, 10, 14, 15, 8, 12, 4, 9, 1, 2,
                            15, 5, 1, 3, 7, 14, 6, 9, 11, 8, 12, 2, 10, 0, 4, 13,
                            8, 6, 4, 1, 3, 11, 15, 0, 5, 12, 2, 13, 9, 7, 10, 14,
                            12, 15, 10, 4, 1, 5, 8, 7, 6, 2, 13, 14, 0, 3, 9, 11]
    static let s: [UInt32] = [11, 14, 15, 12, 5, 8, 7, 9, 11, 13, 14, 15, 6, 7, 9, 8,
                              7, 6, 8, 13, 11, 9, 7, 15, 7, 12, 15, 9, 11, 7, 13, 12,
                              11, 13, 6, 7, 14, 9, 13, 15, 14, 8, 13, 6, 5, 12, 7, 5,
                              11, 12, 14, 15, 14, 15, 9, 8, 9, 14, 5, 6, 8, 6, 5, 12,
                              9, 15, 5, 11, 6, 8, 13, 12, 5, 12, 13, 14, 11, 8, 5, 6]
    static let ss: [UInt32] = [8, 9, 9, 11, 13, 15, 15, 5, 7, 7, 8, 11, 14, 14, 12, 6,
                               9, 13, 15, 7, 12, 8, 9, 11, 7, 7, 12, 7, 6, 15, 13, 11,
                               9, 7, 15, 11, 8, 6, 6, 14, 12, 13, 5, 14, 13, 13, 7, 5,
                               15, 5, 8, 11, 14, 14, 6, 14, 6, 9, 12, 9, 12, 5, 15, 8,
                               8, 5, 12, 9, 12, 5, 14, 6, 8, 13, 6, 5, 15, 13, 11, 11]
    static let k: [UInt32] = [0, 0x5A82_7999, 0x6ED9_EBA1, 0x8F1B_BCDC, 0xA953_FD4E]
    static let kk: [UInt32] = [0x50A2_8BE6, 0x5C4D_D124, 0x6D70_3EF3, 0x7A6D_76E9, 0]

    @inline(__always) static func f(_ j: Int, _ x: UInt32, _ y: UInt32, _ z: UInt32) -> UInt32 {
        switch j / 16 {
        case 0: return x ^ y ^ z
        case 1: return (x & y) | (~x & z)
        case 2: return (x | ~y) ^ z
        case 3: return (x & z) | (y & ~z)
        default: return x ^ (y | ~z)
        }
    }

    func compress(_ b: UnsafeRawBufferPointer) {
        typealias R = RIPEMD160
        var x = [UInt32](repeating: 0, count: 16)
        for i in 0..<16 { x[i] = b.le32(i * 4) }
        var a = h[0], bl = h[1], c = h[2], d = h[3], e = h[4]
        var a2 = h[0], b2 = h[1], c2 = h[2], d2 = h[3], e2 = h[4]
        for j in 0..<80 {
            var t = rotl32(a &+ R.f(j, bl, c, d) &+ x[R.r[j]] &+ R.k[j / 16], R.s[j]) &+ e
            a = e; e = d; d = rotl32(c, 10); c = bl; bl = t
            t = rotl32(a2 &+ R.f(79 - j, b2, c2, d2) &+ x[R.rr[j]] &+ R.kk[j / 16], R.ss[j]) &+ e2
            a2 = e2; e2 = d2; d2 = rotl32(c2, 10); c2 = b2; b2 = t
        }
        let t = h[1] &+ c &+ d2
        h[1] = h[2] &+ d &+ e2; h[2] = h[3] &+ e &+ a2; h[3] = h[4] &+ a &+ b2; h[4] = h[0] &+ bl &+ c2; h[0] = t
    }
    func update(_ p: UnsafeRawBufferPointer) { blocks.feed(p) { compress($0) } }
    func finish() -> Data {
        let pad = blocks.padding(bigEndian: false)
        pad.withUnsafeBytes { p in var b = blocks; b.feed(p) { compress($0) } }
        return bytesLE(h)
    }
}

// MARK: - SHA-3 and Keccak

final class SHA3: StreamHash {
    static let rc: [UInt64] = [
        0x0000_0000_0000_0001, 0x0000_0000_0000_8082, 0x8000_0000_0000_808A, 0x8000_0000_8000_8000, 0x0000_0000_0000_808B, 0x0000_0000_8000_0001,
        0x8000_0000_8000_8081, 0x8000_0000_0000_8009, 0x0000_0000_0000_008A, 0x0000_0000_0000_0088, 0x0000_0000_8000_8009, 0x0000_0000_8000_000A,
        0x0000_0000_8000_808B, 0x8000_0000_0000_008B, 0x8000_0000_0000_8089, 0x8000_0000_0000_8003, 0x8000_0000_0000_8002, 0x8000_0000_0000_0080,
        0x0000_0000_0000_800A, 0x8000_0000_8000_000A, 0x8000_0000_8000_8081, 0x8000_0000_0000_8080, 0x0000_0000_8000_0001, 0x8000_0000_8000_8008,
    ]
    static let rotc: [UInt64] = [1, 3, 6, 10, 15, 21, 28, 36, 45, 55, 2, 14, 27, 41, 56, 8, 25, 43, 62, 18, 39, 61, 20, 44]
    static let piln: [Int] = [10, 7, 11, 17, 18, 3, 5, 16, 8, 21, 24, 4, 15, 23, 19, 13, 12, 2, 20, 14, 22, 9, 6, 1]
    var st = [UInt64](repeating: 0, count: 25)
    let outBytes: Int
    let suffix: UInt8
    var blocks: BlockBuffer

    /// `suffix` 0x06 for SHA-3, 0x01 for the original Keccak.
    init(bits: Int, suffix: UInt8 = 0x06) {
        outBytes = bits / 8
        self.suffix = suffix
        blocks = BlockBuffer(200 - 2 * outBytes)
    }

    static func permute(_ st: inout [UInt64]) {
        var bc = [UInt64](repeating: 0, count: 5)
        for r in 0..<24 {
            for i in 0..<5 { bc[i] = st[i] ^ st[i + 5] ^ st[i + 10] ^ st[i + 15] ^ st[i + 20] }
            for i in 0..<5 {
                let t = bc[(i + 4) % 5] ^ rotl64(bc[(i + 1) % 5], 1)
                for j in stride(from: 0, to: 25, by: 5) { st[j + i] ^= t }
            }
            var t = st[1]
            for i in 0..<24 { let j = piln[i]; let tmp = st[j]; st[j] = rotl64(t, rotc[i]); t = tmp }
            for j in stride(from: 0, to: 25, by: 5) {
                for i in 0..<5 { bc[i] = st[j + i] }
                for i in 0..<5 { st[j + i] ^= ~bc[(i + 1) % 5] & bc[(i + 2) % 5] }
            }
            st[0] ^= rc[r]
        }
    }

    func absorb(_ b: UnsafeRawBufferPointer) {
        for i in 0..<(b.count / 8) { st[i] ^= b.le64(i * 8) }
        SHA3.permute(&st)
    }
    func update(_ p: UnsafeRawBufferPointer) { blocks.feed(p) { absorb($0) } }
    func finish() -> Data {
        var last = blocks.buf
        let rate = blocks.size
        last += [UInt8](repeating: 0, count: rate - last.count)
        last[blocks.buf.count] ^= suffix
        last[rate - 1] ^= 0x80
        last.withUnsafeBytes { absorb($0) }
        return bytesLE(st).prefix(outBytes)
    }
}

// MARK: - BLAKE2

let blake2Sigma: [[Int]] = [
    [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15],
    [14, 10, 4, 8, 9, 15, 13, 6, 1, 12, 0, 2, 11, 7, 5, 3],
    [11, 8, 12, 0, 5, 2, 15, 13, 10, 14, 3, 6, 7, 1, 9, 4],
    [7, 9, 3, 1, 13, 12, 11, 14, 2, 6, 5, 10, 4, 0, 15, 8],
    [9, 0, 5, 7, 2, 4, 10, 15, 14, 1, 11, 12, 6, 8, 3, 13],
    [2, 12, 6, 10, 0, 11, 8, 3, 4, 13, 7, 5, 15, 14, 1, 9],
    [12, 5, 1, 15, 14, 13, 4, 10, 0, 7, 6, 3, 9, 2, 8, 11],
    [13, 11, 7, 14, 12, 1, 3, 9, 5, 0, 15, 4, 8, 6, 2, 10],
    [6, 15, 14, 9, 11, 3, 0, 8, 12, 2, 13, 7, 1, 4, 10, 5],
    [10, 2, 8, 4, 7, 6, 1, 5, 15, 11, 9, 14, 3, 12, 13, 0],
]
let blake2sIV: [UInt32] = [0x6A09_E667, 0xBB67_AE85, 0x3C6E_F372, 0xA54F_F53A, 0x510E_527F, 0x9B05_688C, 0x1F83_D9AB, 0x5BE0_CD19]

final class BLAKE2b: StreamHash {
    static let iv: [UInt64] = [0x6A09_E667_F3BC_C908, 0xBB67_AE85_84CA_A73B, 0x3C6E_F372_FE94_F82B, 0xA54F_F53A_5F1D_36F1,
                               0x510E_527F_ADE6_82D1, 0x9B05_688C_2B3E_6C1F, 0x1F83_D9AB_FB41_BD6B, 0x5BE0_CD19_137E_2179]
    var h: [UInt64]
    let outBytes: Int
    var blocks = BlockBuffer(128)
    var counter: UInt64 = 0
    init(bytes: Int = 64) {
        outBytes = bytes
        h = BLAKE2b.iv
        h[0] ^= 0x0101_0000 ^ UInt64(bytes)
    }
    func compress(_ b: UnsafeRawBufferPointer, last: Bool) {
        var m = [UInt64](repeating: 0, count: 16)
        for i in 0..<(b.count / 8) { m[i] = b.le64(i * 8) }
        var v = h + BLAKE2b.iv
        v[12] ^= counter
        if last { v[14] = ~v[14] }
        func g(_ a: Int, _ b: Int, _ c: Int, _ d: Int, _ x: UInt64, _ y: UInt64) {
            v[a] = v[a] &+ v[b] &+ x; v[d] = rotr64(v[d] ^ v[a], 32)
            v[c] = v[c] &+ v[d]; v[b] = rotr64(v[b] ^ v[c], 24)
            v[a] = v[a] &+ v[b] &+ y; v[d] = rotr64(v[d] ^ v[a], 16)
            v[c] = v[c] &+ v[d]; v[b] = rotr64(v[b] ^ v[c], 63)
        }
        for r in 0..<12 {
            let s = blake2Sigma[r % 10]
            g(0, 4, 8, 12, m[s[0]], m[s[1]]); g(1, 5, 9, 13, m[s[2]], m[s[3]])
            g(2, 6, 10, 14, m[s[4]], m[s[5]]); g(3, 7, 11, 15, m[s[6]], m[s[7]])
            g(0, 5, 10, 15, m[s[8]], m[s[9]]); g(1, 6, 11, 12, m[s[10]], m[s[11]])
            g(2, 7, 8, 13, m[s[12]], m[s[13]]); g(3, 4, 9, 14, m[s[14]], m[s[15]])
        }
        for i in 0..<8 { h[i] ^= v[i] ^ v[i + 8] }
    }
    func update(_ p: UnsafeRawBufferPointer) {
        blocks.feed(p, lazy: true) { b in counter &+= 128; compress(b, last: false) }
    }
    func finish() -> Data {
        counter &+= UInt64(blocks.buf.count)
        let block = blocks.buf + [UInt8](repeating: 0, count: 128 - blocks.buf.count)
        block.withUnsafeBytes { compress($0, last: true) }
        return bytesLE(h).prefix(outBytes)
    }
}

final class BLAKE2s: StreamHash {
    var h: [UInt32]
    let outBytes: Int
    var blocks = BlockBuffer(64)
    var counter: UInt64 = 0
    init(bytes: Int = 32) {
        outBytes = bytes
        h = blake2sIV
        h[0] ^= 0x0101_0000 ^ UInt32(bytes)
    }
    func compress(_ b: UnsafeRawBufferPointer, last: Bool) {
        var m = [UInt32](repeating: 0, count: 16)
        for i in 0..<16 { m[i] = b.le32(i * 4) }
        var v = h + blake2sIV
        v[12] ^= UInt32(truncatingIfNeeded: counter); v[13] ^= UInt32(truncatingIfNeeded: counter >> 32)
        if last { v[14] = ~v[14] }
        func g(_ a: Int, _ b: Int, _ c: Int, _ d: Int, _ x: UInt32, _ y: UInt32) {
            v[a] = v[a] &+ v[b] &+ x; v[d] = rotr32(v[d] ^ v[a], 16)
            v[c] = v[c] &+ v[d]; v[b] = rotr32(v[b] ^ v[c], 12)
            v[a] = v[a] &+ v[b] &+ y; v[d] = rotr32(v[d] ^ v[a], 8)
            v[c] = v[c] &+ v[d]; v[b] = rotr32(v[b] ^ v[c], 7)
        }
        for r in 0..<10 {
            let s = blake2Sigma[r]
            g(0, 4, 8, 12, m[s[0]], m[s[1]]); g(1, 5, 9, 13, m[s[2]], m[s[3]])
            g(2, 6, 10, 14, m[s[4]], m[s[5]]); g(3, 7, 11, 15, m[s[6]], m[s[7]])
            g(0, 5, 10, 15, m[s[8]], m[s[9]]); g(1, 6, 11, 12, m[s[10]], m[s[11]])
            g(2, 7, 8, 13, m[s[12]], m[s[13]]); g(3, 4, 9, 14, m[s[14]], m[s[15]])
        }
        for i in 0..<8 { h[i] ^= v[i] ^ v[i + 8] }
    }
    func update(_ p: UnsafeRawBufferPointer) {
        blocks.feed(p, lazy: true) { b in counter &+= 64; compress(b, last: false) }
    }
    func finish() -> Data {
        counter &+= UInt64(blocks.buf.count)
        let block = blocks.buf + [UInt8](repeating: 0, count: 64 - blocks.buf.count)
        block.withUnsafeBytes { compress($0, last: true) }
        return bytesLE(h).prefix(outBytes)
    }
}

// MARK: - BLAKE3 (256-bit output, no key)

final class BLAKE3: StreamHash {
    static let perm = [2, 6, 3, 10, 7, 0, 4, 13, 1, 11, 12, 5, 9, 14, 15, 8]
    static let chunkStart: UInt32 = 1, chunkEnd: UInt32 = 2, parent: UInt32 = 4, root: UInt32 = 8

    static func compress(_ cv: [UInt32], _ block: [UInt32], counter: UInt64, len: UInt32, flags: UInt32) -> [UInt32] {
        var s = cv + Array(blake2sIV[0..<4]) + [UInt32(truncatingIfNeeded: counter), UInt32(truncatingIfNeeded: counter >> 32), len, flags]
        var m = block
        func g(_ a: Int, _ b: Int, _ c: Int, _ d: Int, _ x: UInt32, _ y: UInt32) {
            s[a] = s[a] &+ s[b] &+ x; s[d] = rotr32(s[d] ^ s[a], 16)
            s[c] = s[c] &+ s[d]; s[b] = rotr32(s[b] ^ s[c], 12)
            s[a] = s[a] &+ s[b] &+ y; s[d] = rotr32(s[d] ^ s[a], 8)
            s[c] = s[c] &+ s[d]; s[b] = rotr32(s[b] ^ s[c], 7)
        }
        for r in 0..<7 {
            g(0, 4, 8, 12, m[0], m[1]); g(1, 5, 9, 13, m[2], m[3]); g(2, 6, 10, 14, m[4], m[5]); g(3, 7, 11, 15, m[6], m[7])
            g(0, 5, 10, 15, m[8], m[9]); g(1, 6, 11, 12, m[10], m[11]); g(2, 7, 8, 13, m[12], m[13]); g(3, 4, 9, 14, m[14], m[15])
            if r < 6 { m = perm.map { m[$0] } }
        }
        for i in 0..<8 { s[i] ^= s[i + 8]; s[i + 8] ^= cv[i] }
        return s
    }

    struct Output {
        var cv: [UInt32], block: [UInt32], counter: UInt64, len: UInt32, flags: UInt32
        var chainingValue: [UInt32] { Array(BLAKE3.compress(cv, block, counter: counter, len: len, flags: flags)[0..<8]) }
        var rootBytes: Data { bytesLE(Array(BLAKE3.compress(cv, block, counter: 0, len: len, flags: flags | BLAKE3.root)[0..<8])) }
    }

    // The chunk being read.
    var cv = blake2sIV
    var chunkCounter: UInt64 = 0
    var block: [UInt8] = []
    var blocksDone = 0
    var stack: [[UInt32]] = []

    static func words(_ b: [UInt8]) -> [UInt32] {
        let padded = b + [UInt8](repeating: 0, count: 64 - b.count)
        return padded.withUnsafeBytes { p in (0..<16).map { p.le32($0 * 4) } }
    }
    var chunkLength: Int { blocksDone * 64 + block.count }
    var startFlag: UInt32 { blocksDone == 0 ? BLAKE3.chunkStart : 0 }
    var chunkOutput: Output { Output(cv: cv, block: BLAKE3.words(block), counter: chunkCounter, len: UInt32(block.count), flags: startFlag | BLAKE3.chunkEnd) }

    static func parentOutput(_ l: [UInt32], _ r: [UInt32]) -> Output { Output(cv: blake2sIV, block: l + r, counter: 0, len: 64, flags: parent) }

    func update(_ p: UnsafeRawBufferPointer) {
        var i = 0
        while i < p.count {
            if chunkLength == 1024 {
                var newCV = chunkOutput.chainingValue
                var total = chunkCounter + 1
                while total & 1 == 0 { newCV = BLAKE3.parentOutput(stack.removeLast(), newCV).chainingValue; total >>= 1 }
                stack.append(newCV)
                cv = blake2sIV; chunkCounter += 1; block = []; blocksDone = 0
            }
            if block.count == 64 {
                cv = Array(BLAKE3.compress(cv, BLAKE3.words(block), counter: chunkCounter, len: 64, flags: startFlag)[0..<8])
                blocksDone += 1; block = []
            }
            let n = min(64 - block.count, 1024 - chunkLength, p.count - i)
            block.append(contentsOf: UnsafeRawBufferPointer(rebasing: p[i..<(i + n)]))
            i += n
        }
    }
    func finish() -> Data {
        var out = chunkOutput
        var left = stack.count
        while left > 0 { left -= 1; out = BLAKE3.parentOutput(stack[left], out.chainingValue) }
        return out.rootBytes
    }
}

// MARK: - SM3

final class SM3: StreamHash {
    var v: [UInt32] = [0x7380_166F, 0x4914_B2B9, 0x1724_42D7, 0xDA8A_0600, 0xA96F_30BC, 0x1631_38AA, 0xE38D_EE4D, 0xB0FB_0E4E]
    var blocks = BlockBuffer(64)
    @inline(__always) static func p0(_ x: UInt32) -> UInt32 { x ^ rotl32(x, 9) ^ rotl32(x, 17) }
    @inline(__always) static func p1(_ x: UInt32) -> UInt32 { x ^ rotl32(x, 15) ^ rotl32(x, 23) }
    func compress(_ b: UnsafeRawBufferPointer) {
        var w = [UInt32](repeating: 0, count: 68)
        for i in 0..<16 { w[i] = b.be32(i * 4) }
        for j in 16..<68 { w[j] = SM3.p1(w[j - 16] ^ w[j - 9] ^ rotl32(w[j - 3], 15)) ^ rotl32(w[j - 13], 7) ^ w[j - 6] }
        var a = v[0], bb = v[1], c = v[2], d = v[3], e = v[4], f = v[5], g = v[6], h = v[7]
        for j in 0..<64 {
            let t: UInt32 = j < 16 ? 0x79CC_4519 : 0x7A87_9D8A
            let ss1 = rotl32(rotl32(a, 12) &+ e &+ rotl32(t, UInt32(j % 32)), 7)
            let ss2 = ss1 ^ rotl32(a, 12)
            let ff = j < 16 ? a ^ bb ^ c : (a & bb) | (a & c) | (bb & c)
            let gg = j < 16 ? e ^ f ^ g : (e & f) | (~e & g)
            let tt1 = ff &+ d &+ ss2 &+ (w[j] ^ w[j + 4])
            let tt2 = gg &+ h &+ ss1 &+ w[j]
            d = c; c = rotl32(bb, 9); bb = a; a = tt1
            h = g; g = rotl32(f, 19); f = e; e = SM3.p0(tt2)
        }
        let n = [a, bb, c, d, e, f, g, h]
        for i in 0..<8 { v[i] ^= n[i] }
    }
    func update(_ p: UnsafeRawBufferPointer) { blocks.feed(p) { compress($0) } }
    func finish() -> Data {
        let pad = blocks.padding(bigEndian: true)
        pad.withUnsafeBytes { p in var b = blocks; b.feed(p) { compress($0) } }
        return bytesBE(v)
    }
}
