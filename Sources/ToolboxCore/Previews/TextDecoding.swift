import Foundation

/// The one rule every text preview (code, Markdown, CSV, JSON, G-code) uses to turn bytes into text. It never gives
/// an empty preview without a reason: when it can't read the text it says so.
///
/// 1. A byte-order mark decides (UTF-8, UTF-16 and UTF-32, either byte order).
/// 2. Without one, zero bytes mean UTF-16 when they sit in every other position (as in mostly-Latin UTF-16 text),
///    otherwise the file is binary.
/// 3. Valid UTF-8 (plain ASCII included) is UTF-8.
/// 4. UTF-8 with a few broken bytes is repaired (the bytes show as �) when "Repair bad UTF-8" is on.
/// 5. Anything else is read as Western (Windows Latin 1), with a line saying so, unless it is full of control
///    characters (then binary).
public enum TextDecoding {
    public struct Decoded: Equatable, Sendable {
        public var text: String
        /// Plain name of the encoding used.
        public var encoding: String
        /// A sentence for the preview's message band when the reading wasn't straightforward.
        public var note: String?
    }

    public enum Outcome: Equatable, Sendable {
        case text(Decoded)
        case binary
    }

    /// How much of the file the binary and UTF-16 checks look at.
    static let sampleSize = 64 * 1024

    public static func decode(_ data: Data, repair: Bool = true) -> Outcome {
        if data.isEmpty { return .text(Decoded(text: "", encoding: "UTF-8", note: nil)) }
        let b = [UInt8](data.prefix(4))
        if b.count >= 3, b[0] == 0xEF, b[1] == 0xBB, b[2] == 0xBF {
            return utf8(data.dropFirst(3), repair: repair, name: L("UTF-8 with BOM"))
        }
        if b.count >= 4, b[0] == 0xFF, b[1] == 0xFE, b[2] == 0, b[3] == 0 {
            return wide(data.dropFirst(4), .utf32LittleEndian, name: "UTF-32 LE")
        }
        if b.count >= 4, b[0] == 0, b[1] == 0, b[2] == 0xFE, b[3] == 0xFF {
            return wide(data.dropFirst(4), .utf32BigEndian, name: "UTF-32 BE")
        }
        if b.count >= 2, b[0] == 0xFF, b[1] == 0xFE { return wide(data.dropFirst(2), .utf16LittleEndian, name: "UTF-16 LE") }
        if b.count >= 2, b[0] == 0xFE, b[1] == 0xFF { return wide(data.dropFirst(2), .utf16BigEndian, name: "UTF-16 BE") }

        let sample = [UInt8](data.prefix(sampleSize))
        var zerosEven = 0, zerosOdd = 0
        for (i, v) in sample.enumerated() where v == 0 { if i % 2 == 0 { zerosEven += 1 } else { zerosOdd += 1 } }
        if zerosEven + zerosOdd > 0 {
            let half = max(1, sample.count / 2)
            if zerosOdd * 10 >= half * 3 && zerosEven * 20 <= zerosOdd { return wide(data, .utf16LittleEndian, name: "UTF-16 LE") }
            if zerosEven * 10 >= half * 3 && zerosOdd * 20 <= zerosEven { return wide(data, .utf16BigEndian, name: "UTF-16 BE") }
            return .binary
        }
        return utf8(data[...], repair: repair, name: "UTF-8")
    }

    private static func wide(_ data: Data.SubSequence, _ enc: String.Encoding, name: String) -> Outcome {
        var d = Data(data)
        let unit = (enc == .utf32LittleEndian || enc == .utf32BigEndian) ? 4 : 2
        if d.count % unit != 0 { d = d.prefix(d.count - d.count % unit) }
        if let s = String(data: d, encoding: enc) { return .text(Decoded(text: s, encoding: name, note: nil)) }
        // Broken surrogates: decode unit by unit, replacing what doesn't fit.
        if unit == 2 {
            let little = enc == .utf16LittleEndian
            var units: [UInt16] = []
            units.reserveCapacity(d.count / 2)
            d.withUnsafeBytes { (p: UnsafeRawBufferPointer) in
                var i = 0
                while i + 1 < p.count {
                    let a = UInt16(p[i]), c = UInt16(p[i + 1])
                    units.append(little ? (c << 8 | a) : (a << 8 | c))
                    i += 2
                }
            }
            let s = String(decoding: units, as: UTF16.self)
            return .text(Decoded(text: s, encoding: name, note: L("Some characters in this file are damaged and show as �.")))
        }
        return .binary
    }

    private static func utf8(_ data: Data.SubSequence, repair: Bool, name: String) -> Outcome {
        let bytes = [UInt8](data)
        // Count the broken sequences: none = UTF-8; a handful in a big UTF-8 file is damage, many mean another
        // encoding.
        let broken = invalidSequences(bytes)
        if broken == 0 { return .text(Decoded(text: String(decoding: bytes, as: UTF8.self), encoding: name, note: nil)) }
        if repair && broken * 100 <= bytes.count && hasMultibyteUTF8(bytes) {
            let s = String(decoding: bytes, as: UTF8.self)
            return .text(Decoded(text: s, encoding: name, note: Lf(L("%d places in this file aren't valid UTF-8 and show as �."), broken)))
        }
        let controls = bytes.prefix(sampleSize).filter { $0 < 0x20 && $0 != 9 && $0 != 10 && $0 != 13 && $0 != 12 && $0 != 27 }.count
        if controls * 20 > min(bytes.count, sampleSize) { return .binary }
        return .text(Decoded(text: windows1252(bytes), encoding: L("Western (Windows Latin 1)"),
                             note: L("This file isn't UTF-8: it is shown as Western (Windows Latin 1). Characters may look wrong if it uses another encoding.")))
    }

    static func invalidSequences(_ b: [UInt8]) -> Int {
        var i = 0, bad = 0
        while i < b.count {
            let c = b[i]
            let need: Int
            if c < 0x80 { i += 1; continue } else if c >= 0xC2 && c <= 0xDF { need = 1 } else if c >= 0xE0 && c <= 0xEF { need = 2 } else if c >= 0xF0 && c <= 0xF4 { need = 3 } else { bad += 1; i += 1; continue }
            var ok = i + need < b.count
            if ok { for k in 1...need where b[i + k] & 0xC0 != 0x80 { ok = false; break } }
            if ok { i += need + 1 } else { bad += 1; i += 1 }
        }
        return bad
    }

    static func hasMultibyteUTF8(_ b: [UInt8]) -> Bool {
        var i = 0
        while i + 1 < b.count {
            if b[i] >= 0xC2 && b[i] <= 0xF4 && b[i + 1] & 0xC0 == 0x80 { return true }
            i += 1
        }
        return false
    }

    /// Windows-1252: Latin 1 plus typographic characters in 0x80–0x9F.
    static func windows1252(_ b: [UInt8]) -> String {
        let high: [UInt32] = [0x20AC, 0xFFFD, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021, 0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0xFFFD, 0x017D, 0xFFFD,
                              0xFFFD, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014, 0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0xFFFD, 0x017E, 0x0178]
        var s = String.UnicodeScalarView()
        s.reserveCapacity(b.count)
        for v in b {
            let code: UInt32 = (v >= 0x80 && v <= 0x9F) ? high[Int(v - 0x80)] : UInt32(v)
            s.append(Unicode.Scalar(code)!)
        }
        return String(s)
    }

    /// CRLF and lone CR become LF; returns the text and the line-ending kind found.
    public static func normalizeLineEndings(_ s: String) -> (String, String) {
        let hasCRLF = s.contains("\r\n")
        let afterCRLF = hasCRLF ? s.replacingOccurrences(of: "\r\n", with: "\n") : s
        let hasCR = afterCRLF.contains("\r")
        let out = hasCR ? afterCRLF.replacingOccurrences(of: "\r", with: "\n") : afterCRLF
        let kind = hasCRLF && hasCR ? L("mixed") : hasCRLF ? "CRLF" : hasCR ? "CR" : "LF"
        return (out, kind)
    }
}
