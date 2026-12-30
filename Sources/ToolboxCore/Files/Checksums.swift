import CommonCrypto
import CryptoKit
import Foundation

/// The algorithms the checksum window offers (ordered weakest to strongest; the order is also the list order).
public enum HashAlgorithm: String, Codable, CaseIterable, Sendable, Comparable {
    case crc32, crc32c = "crc32c", crc64 = "crc64", adler32, xxh32 = "xxh32", xxh64 = "xxh64", md4 = "md4", ed2k = "ed2k", md5, sha1
    case ripemd160 = "ripemd160", sha224, sha256, sha384, sha512
    case sha3_224 = "sha3-224", sha3_256 = "sha3-256", sha3_384 = "sha3-384", sha3_512 = "sha3-512", keccak256 = "keccak256"
    case blake2s = "blake2s", blake2b = "blake2b", blake3 = "blake3", sm3 = "sm3"

    public var title: String {
        switch self {
        case .crc32: return "CRC32"
        case .crc32c: return "CRC32C"
        case .crc64: return "CRC64"
        case .adler32: return "Adler-32"
        case .xxh32: return "xxHash32"
        case .xxh64: return "xxHash64"
        case .md4: return "MD4"
        case .ed2k: return "eD2k"
        case .md5: return "MD5"
        case .sha1: return "SHA-1"
        case .ripemd160: return "RIPEMD-160"
        case .sha224: return "SHA-224"
        case .sha256: return "SHA-256"
        case .sha384: return "SHA-384"
        case .sha512: return "SHA-512"
        case .sha3_224: return "SHA3-224"
        case .sha3_256: return "SHA3-256"
        case .sha3_384: return "SHA3-384"
        case .sha3_512: return "SHA3-512"
        case .keccak256: return "Keccak-256"
        case .blake2s: return "BLAKE2s"
        case .blake2b: return "BLAKE2b"
        case .blake3: return "BLAKE3"
        case .sm3: return "SM3"
        }
    }
    /// Families for the settings list.
    public var family: String {
        switch self {
        case .crc32, .crc32c, .crc64, .adler32, .xxh32, .xxh64: return L("Quick checks")
        case .md4, .ed2k, .md5, .sha1, .ripemd160: return L("Older hashes")
        case .sha224, .sha256, .sha384, .sha512: return "SHA-2"
        case .sha3_224, .sha3_256, .sha3_384, .sha3_512, .keccak256: return "SHA-3"
        case .blake2s, .blake2b, .blake3, .sm3: return L("BLAKE and others")
        }
    }
    /// Length of the digest in bytes.
    public var byteCount: Int {
        switch self {
        case .crc32, .crc32c, .adler32, .xxh32: return 4
        case .crc64, .xxh64: return 8
        case .md4, .ed2k, .md5: return 16
        case .sha1, .ripemd160: return 20
        case .sha224, .sha3_224: return 28
        case .sha256, .sha3_256, .keccak256, .blake2s, .blake3, .sm3: return 32
        case .sha384, .sha3_384: return 48
        case .sha512, .sha3_512, .blake2b: return 64
        }
    }
    /// Collisions can be made on purpose: a match only says the file wasn't damaged by accident.
    public var isInsecure: Bool { [.crc32, .crc32c, .crc64, .adler32, .xxh32, .xxh64, .md4, .ed2k, .md5, .sha1].contains(self) }
    public static let defaultOn: Set<HashAlgorithm> = [.md5, .sha1, .sha256, .sha512]
    /// What a bare hash on the clipboard most likely is, by length.
    public static let commonForClipboard: Set<HashAlgorithm> = [.crc32, .crc64, .md5, .sha1, .sha224, .sha256, .sha384, .sha512]
    /// Weakest first (used to prefer a secure match).
    public var strength: Int { HashAlgorithm.allCases.firstIndex(of: self)! }
    public static func < (a: HashAlgorithm, b: HashAlgorithm) -> Bool { a.strength < b.strength }

    /// The extension of a checksum file written for this algorithm.
    public var fileExtension: String {
        switch self { case .crc32: return "sfv"; case .blake2b: return "b2"; default: return rawValue }
    }

    /// From a label in a checksum file ("SHA256", "sha-256", "SHA3-256", "BLAKE2b-512", "MD5").
    public static func named(_ s: String) -> HashAlgorithm? {
        let n = s.lowercased().filter { $0.isLetter || $0.isNumber }
        switch n {
        case "crc32", "crc", "sfv": return .crc32
        case "crc32c", "castagnoli": return .crc32c
        case "crc64", "crc64xz", "crc64ecma": return .crc64
        case "adler32", "adler": return .adler32
        case "xxh32", "xxhash32": return .xxh32
        case "xxh64", "xxhash64", "xxhash", "xxh": return .xxh64
        case "md4": return .md4
        case "ed2k", "edonkey", "edonkey2000", "ed2khash": return .ed2k
        case "md5": return .md5
        case "sha1", "sha": return .sha1
        case "ripemd160", "rmd160", "ripemd": return .ripemd160
        case "sha224", "sha2224": return .sha224
        case "sha256", "sha2256": return .sha256
        case "sha384", "sha2384": return .sha384
        case "sha512", "sha2512": return .sha512
        case "sha3224": return .sha3_224
        case "sha3256", "sha3": return .sha3_256
        case "sha3384": return .sha3_384
        case "sha3512": return .sha3_512
        case "keccak256", "keccak": return .keccak256
        case "blake2s", "blake2s256", "b2s": return .blake2s
        case "blake2b", "blake2b512", "blake2", "b2": return .blake2b
        case "blake3", "b3": return .blake3
        case "sm3": return .sm3
        default: return nil
        }
    }

    /// Algorithms with this digest length.
    public static func withLength(_ bytes: Int) -> [HashAlgorithm] { allCases.filter { $0.byteCount == bytes } }

    /// Our own implementation for the ones CryptoKit and CommonCrypto don't have.
    func makeStream() -> StreamHash? {
        switch self {
        case .crc32c: return CRC32C()
        case .crc64: return CRC64Stream()
        case .xxh32: return XXHash32()
        case .xxh64: return XXHash64()
        case .md4: return MD4()
        case .ed2k: return ED2K()
        case .ripemd160: return RIPEMD160()
        case .sha3_224: return SHA3(bits: 224)
        case .sha3_256: return SHA3(bits: 256)
        case .sha3_384: return SHA3(bits: 384)
        case .sha3_512: return SHA3(bits: 512)
        case .keccak256: return SHA3(bits: 256, suffix: 0x01)
        case .blake2s: return BLAKE2s()
        case .blake2b: return BLAKE2b()
        case .blake3: return BLAKE3()
        case .sm3: return SM3()
        default: return nil
        }
    }
}

/// Streams a file through several algorithms at once.
public struct MultiHasher {
    var md5 = Insecure.MD5(), sha1 = Insecure.SHA1(), sha256 = SHA256(), sha384 = SHA384(), sha512 = SHA512()
    var sha224 = CC_SHA256_CTX()
    var crc: UInt32 = 0xFFFF_FFFF
    var adlerA: UInt32 = 1, adlerB: UInt32 = 0
    public let algorithms: Set<HashAlgorithm>

    var streams: [HashAlgorithm: StreamHash] = [:]

    public init(_ algorithms: Set<HashAlgorithm>) {
        self.algorithms = algorithms
        CC_SHA224_Init(&sha224)
        for a in algorithms { if let s = a.makeStream() { streams[a] = s } }
    }

    static let crcTable: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 { c = c & 1 == 1 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    public mutating func update(_ data: Data) {
        let a = algorithms
        if a.contains(.md5) { md5.update(data: data) }
        if a.contains(.sha1) { sha1.update(data: data) }
        if a.contains(.sha256) { sha256.update(data: data) }
        if a.contains(.sha384) { sha384.update(data: data) }
        if a.contains(.sha512) { sha512.update(data: data) }
        if a.contains(.sha224) { data.withUnsafeBytes { p in _ = CC_SHA224_Update(&sha224, p.baseAddress, CC_LONG(p.count)) } }
        if !streams.isEmpty { data.withUnsafeBytes { p in for s in streams.values { s.update(p) } } }
        if a.contains(.crc32) || a.contains(.adler32) {
            let doCRC = a.contains(.crc32), doAdler = a.contains(.adler32)
            var c = crc, aa = adlerA, bb = adlerB
            data.withUnsafeBytes { (p: UnsafeRawBufferPointer) in
                var n = 0
                for byte in p {
                    if doCRC { c = MultiHasher.crcTable[Int((c ^ UInt32(byte)) & 0xFF)] ^ (c >> 8) }
                    if doAdler {
                        aa += UInt32(byte); bb += aa
                        n += 1
                        if n == 5552 { aa %= 65521; bb %= 65521; n = 0 }
                    }
                }
            }
            crc = c; adlerA = aa % 65521; adlerB = bb % 65521
        }
    }

    public mutating func finish() -> [HashAlgorithm: Data] {
        var out: [HashAlgorithm: Data] = [:]
        for alg in algorithms {
            switch alg {
            case .md5: out[alg] = Data(md5.finalize())
            case .sha1: out[alg] = Data(sha1.finalize())
            case .sha256: out[alg] = Data(sha256.finalize())
            case .sha384: out[alg] = Data(sha384.finalize())
            case .sha512: out[alg] = Data(sha512.finalize())
            case .sha224:
                var d = [UInt8](repeating: 0, count: 28)
                CC_SHA224_Final(&d, &sha224)
                out[alg] = Data(d)
            case .crc32:
                let v = crc ^ 0xFFFF_FFFF
                out[alg] = Data([UInt8(v >> 24), UInt8((v >> 16) & 255), UInt8((v >> 8) & 255), UInt8(v & 255)])
            case .adler32:
                let v = (adlerB << 16) | adlerA
                out[alg] = Data([UInt8(v >> 24), UInt8((v >> 16) & 255), UInt8((v >> 8) & 255), UInt8(v & 255)])
            default:
                if let s = streams[alg] { out[alg] = s.finish() }
            }
        }
        return out
    }

    /// Hashes a file in 1 MB pieces; `progress` gets the bytes read so far; `stop` ends early (throws).
    public static func hash(file url: URL, algorithms: Set<HashAlgorithm>, progress: (Int64) -> Void = { _ in }, stop: () -> Bool = { false }) throws -> [HashAlgorithm: Data] {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        var hasher = MultiHasher(algorithms)
        var total: Int64 = 0
        while true {
            if stop() { throw ToolboxFileError(L("Stopped.")) }
            // Each chunk is let go at once: on a background queue running one long job (a launch items scan hashing
            // hundreds of programs) the read buffers otherwise piled up until the job ended (BUG 53: 2.1 GB).
            let n: Int = try autoreleasepool {
                let chunk = try h.read(upToCount: 1 << 20) ?? Data()
                if !chunk.isEmpty { hasher.update(chunk) }
                return chunk.count
            }
            if n == 0 { break }
            total += Int64(n)
            progress(total)
        }
        return hasher.finish()
    }
}

public enum Hex {
    public static func string(_ d: Data, upper: Bool = false) -> String {
        d.map { String(format: upper ? "%02X" : "%02x", $0) }.joined()
    }
    public static func data(_ s: String) -> Data? {
        let chars = Array(s.lowercased())
        guard chars.count % 2 == 0, !chars.isEmpty else { return nil }
        var out = Data(capacity: chars.count / 2)
        var i = 0
        while i < chars.count {
            guard let b = UInt8(String(chars[i...i + 1]), radix: 16) else { return nil }
            out.append(b); i += 2
        }
        return out
    }
}

/// One expected hash read from a checksum file or typed in.
public struct ExpectedHash: Equatable, Sendable {
    /// File name or path as written (nil = applies to the file it sits beside, or to whatever was opened).
    public var name: String?
    public var algorithm: HashAlgorithm?
    public var digest: Data
    public init(name: String?, algorithm: HashAlgorithm?, digest: Data) { self.name = name; self.algorithm = algorithm; self.digest = digest }
    /// Algorithms this could be (named, or guessed from the length).
    public var candidates: [HashAlgorithm] { algorithm.map { [$0] } ?? HashAlgorithm.withLength(digest.count) }
}

/// Reading and writing checksum files.
public enum ChecksumFile {
    /// Extensions opened as checksum files (Open With, double-click once associated).
    public static let extensions: [String] = [
        // CHECKSUM-EXTENSIONS-BEGIN (scripts/build-app.sh reads these lines for the app's document types)
        "md5", "md5sum", "md5sums", "sha1", "sha1sum", "sha1sums", "sha", "sha224", "sha224sum", "sha256", "sha256sum", "sha256sums",
        "sha384", "sha384sum", "sha512", "sha512sum", "sha512sums", "sha2", "sfv", "crc", "crc32", "hash", "hashes", "sums",
        "checksum", "checksums", "digest", "adler32", "asc", "sum",
        "sha224sums", "sha384sums", "sha3", "sha3-224", "sha3-256", "sha3-384", "sha3-512", "keccak256", "b2", "b2sum", "b2sums",
        "blake2", "blake2b", "blake2s", "b3", "b3sum", "blake3", "xxh", "xxh32", "xxh64", "xxhsum", "crc64", "crc32c", "md4",
        "ed2k", "magnet", "ripemd160", "rmd160", "sm3",
        // CHECKSUM-EXTENSIONS-END
    ]
    /// Bigger files are never taken as checksum files.
    public static let maxSize = 32 * 1024 * 1024

    public static func isChecksumFile(_ url: URL) -> Bool { extensions.contains(url.pathExtension.lowercased()) }

    /// The algorithm a file's extension names (`.sha256`, `.sfv`).
    public static func algorithm(forExtension ext: String) -> HashAlgorithm? {
        let e = ext.lowercased().replacingOccurrences(of: "sums", with: "").replacingOccurrences(of: "sum", with: "")
        return e == "sfv" || e == "crc" ? .crc32 : HashAlgorithm.named(e)
    }

    /// A digest written in hex, base64 or base32.
    static func digest(_ token: String) -> Data? {
        let t = token.trimmingCharacters(in: CharacterSet(charactersIn: " \t*\"'"))
        if t.allSatisfy(\.isHexDigit), [8, 16, 32, 40, 56, 64, 96, 128].contains(t.count) { return Hex.data(t) }
        if t.count >= 8, t.count % 4 == 0 || t.hasSuffix("="), let d = Data(base64Encoded: t), [16, 20, 28, 32, 48, 64].contains(d.count) { return d }
        if let d = base32(t), [16, 20, 28, 32, 48, 64].contains(d.count) { return d }
        return nil
    }

    static func base32(_ s: String) -> Data? {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
        let t = s.uppercased().trimmingCharacters(in: CharacterSet(charactersIn: "="))
        guard t.count >= 16, t.allSatisfy({ alphabet.contains($0) }) else { return nil }
        var bits = 0, value = 0
        var out = Data()
        for c in t {
            value = (value << 5) | alphabet.firstIndex(of: c)!
            bits += 5
            if bits >= 8 { out.append(UInt8((value >> (bits - 8)) & 255)); bits -= 8 }
        }
        return out
    }

    /// Parses the formats people use: GNU `*sum` (`hash  name`, `hash *name`), BSD tags (`SHA256 (name) = hash`),
    /// SFV (`name CRC`), corz `.hash` (comments with `#`), `Algorithm: hash` lines, PowerShell and certutil output,
    /// hash-only files, eD2k and magnet links; clear-signed files are unwrapped.
    public static func parse(_ text: String, fileName: String = "") -> [ExpectedHash] {
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n")
        // Clear-signed: keep the signed text only.
        if let start = lines.firstIndex(where: { $0.hasPrefix("-----BEGIN PGP SIGNED MESSAGE-----") }) {
            var body = Array(lines[(start + 1)...])
            if let blank = body.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces).isEmpty }) { body = Array(body[(blank + 1)...]) }
            if let sig = body.firstIndex(where: { $0.hasPrefix("-----BEGIN PGP SIGNATURE-----") }) { body = Array(body[..<sig]) }
            lines = body.map { $0.hasPrefix("- ") ? String($0.dropFirst(2)) : $0 }
        }
        let extAlg = algorithm(forExtension: (fileName as NSString).pathExtension)
        let isSFV = ["sfv", "crc"].contains((fileName as NSString).pathExtension.lowercased())
        var out: [ExpectedHash] = []
        var certutilAlg: HashAlgorithm?
        var certutilName: String?
        for raw in lines {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix(";") || line.hasPrefix("//") { continue }
            if line.hasPrefix("\\") { line.removeFirst() } // GNU escaped names
            if let links = linkHashes(line) { out += links; continue }
            // certutil: "SHA256 hash of file.txt:" then the hash on the next line.
            if let r = line.range(of: " hash of ", options: .caseInsensitive), line.hasSuffix(":") {
                certutilAlg = HashAlgorithm.named(String(line[..<r.lowerBound]))
                certutilName = String(line[r.upperBound...].dropLast())
                continue
            }
            if line.lowercased().hasPrefix("certutil") { continue }
            // BSD tagged: ALG (name) = hash
            if let open = line.firstIndex(of: "("), let close = line.range(of: ") = ", options: .backwards), open < close.lowerBound,
               let alg = HashAlgorithm.named(String(line[..<open]).trimmingCharacters(in: .whitespaces)),
               let d = digest(String(line[close.upperBound...])) {
                out.append(ExpectedHash(name: String(line[line.index(after: open)..<close.lowerBound]), algorithm: alg, digest: d)); continue
            }
            // "Algorithm: hash" or "Name: hash"
            if let colon = line.firstIndex(of: ":"), !line.contains("  "), let d = digest(String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)) {
                let label = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
                out.append(ExpectedHash(name: nil, algorithm: HashAlgorithm.named(label) ?? extAlg, digest: d)); continue
            }
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            if parts.count == 1, let d = digest(parts[0]) {
                // A hash alone (also certutil's second line, sometimes with spaces between bytes).
                out.append(ExpectedHash(name: certutilName, algorithm: certutilAlg ?? extAlg, digest: d))
                certutilAlg = nil; certutilName = nil
                continue
            }
            if certutilAlg != nil, let d = digest(parts.joined()) {
                out.append(ExpectedHash(name: certutilName, algorithm: certutilAlg, digest: d)); certutilAlg = nil; certutilName = nil; continue
            }
            guard parts.count >= 2 else { continue }
            // PowerShell Get-FileHash table: Algorithm Hash Path
            if parts.count >= 3, let alg = HashAlgorithm.named(parts[0]), let d = digest(parts[1]) {
                out.append(ExpectedHash(name: parts[2...].joined(separator: " "), algorithm: alg, digest: d)); continue
            }
            if parts[0] == "Algorithm" || parts[0].hasPrefix("---") { continue }
            // GNU: hash, then the name (after "  " or " *"); SFV: name, then the CRC.
            if !isSFV, let d = digest(parts[0]) {
                var name = String(line.dropFirst(parts[0].count))
                if name.hasPrefix(" *") || name.hasPrefix("  ") || name.hasPrefix(" ") || name.hasPrefix("\t") { name = String(name.drop { $0 == " " || $0 == "\t" }) }
                if name.hasPrefix("*") { name.removeFirst() }
                out.append(ExpectedHash(name: name, algorithm: extAlg, digest: d)); continue
            }
            if let last = parts.last, last.count == 8, let d = Hex.data(last) {
                out.append(ExpectedHash(name: String(line.dropLast(last.count)).trimmingCharacters(in: .whitespaces), algorithm: .crc32, digest: d)); continue
            }
            if let last = parts.last, let d = digest(last) {
                out.append(ExpectedHash(name: String(line.dropLast(last.count)).trimmingCharacters(in: .whitespaces), algorithm: extAlg, digest: d))
            }
        }
        return out
    }

    /// eD2k links (`ed2k://|file|name|size|hash|/`) and magnet links with file hashes (`xt=urn:sha1:…`, `urn:md5:`,
    /// `urn:ed2k:`; torrent info hashes aren't file hashes and are skipped). nil = the line is no link.
    public static func linkHashes(_ line: String) -> [ExpectedHash]? {
        let l = line.trimmingCharacters(in: .whitespaces)
        let lower = l.lowercased()
        if lower.hasPrefix("ed2k://") {
            let parts = l.components(separatedBy: "|")
            guard parts.count >= 5, parts[1].lowercased() == "file", let d = Hex.data(parts[4]), d.count == 16 else { return [] }
            return [ExpectedHash(name: parts[2].removingPercentEncoding ?? parts[2], algorithm: .ed2k, digest: d)]
        }
        guard lower.hasPrefix("magnet:?") else { return nil }
        var name: String?
        var found: [ExpectedHash] = []
        for pair in l.dropFirst(8).split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
            guard kv.count == 2 else { continue }
            let key = kv[0].lowercased()
            let value = kv[1].replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? kv[1]
            if key == "dn" { name = value; continue }
            guard key == "xt" || key.hasPrefix("xt.") else { continue }
            let f = value.split(separator: ":").map(String.init)
            guard f.count >= 3, f[0].lowercased() == "urn" else { continue }
            let algs: [String: HashAlgorithm] = ["sha1": .sha1, "md5": .md5, "ed2k": .ed2k, "ed2khash": .ed2k]
            guard let alg = algs[f[1].lowercased()] else { continue }
            let token = f[2]
            let d = token.allSatisfy(\.isHexDigit) ? Hex.data(token) : base32(token)
            if let d, d.count == alg.byteCount { found.append(ExpectedHash(name: nil, algorithm: alg, digest: d)) }
        }
        return found.map { var e = $0; e.name = name; return e }
    }

    /// Hash-looking pieces of pasted text (any order, any separators).
    public static func hashes(in text: String) -> [Data] {
        let tokens = text.split(whereSeparator: { !($0.isLetter || $0.isNumber || $0 == "+" || $0 == "/" || $0 == "=") })
        var seen = Set<Data>()
        return tokens.compactMap { digest(String($0)) }.filter { seen.insert($0).inserted }
    }

    public enum ExportFormat: Hashable, Sendable {
        case plain(HashAlgorithm), corz, sfv
        public var title: String {
            switch self {
            case .plain(let a): return Lf(L("%@ (.%@)"), a.title, a.fileExtension)
            case .corz: return L("All algorithms (.hash)")
            case .sfv: return L("SFV (.sfv)")
            }
        }
        public var fileExtension: String {
            switch self { case .plain(let a): return a.fileExtension; case .corz: return "hash"; case .sfv: return "sfv" }
        }
        public var id: String {
            switch self { case .plain(let a): return a.rawValue; case .corz: return "corz"; case .sfv: return "sfv" }
        }
        public static func from(id: String) -> ExportFormat? {
            if id == "corz" { return .corz }
            if id == "sfv" { return .sfv }
            return HashAlgorithm(rawValue: id).map { .plain($0) }
        }
    }

    public struct ExportOptions: Codable, Equatable, Sendable {
        public var upperCase = true
        public var lfOnly = true
        public var doubleSpace = false
        public var forwardSlashes = true
        public var corzComments = true
        public var banner = true
        public var bannerDate = false
        public init() {}
    }

    /// The text of a checksum file for these files (sorted by name; only files with a hash for the format).
    public static func export(_ files: [(name: String, hashes: [HashAlgorithm: Data])], format: ExportFormat, options o: ExportOptions,
                              appName: String, version: String, now: Date = Date()) -> String {
        let nl = o.lfOnly ? "\n" : "\r\n"
        var lines: [String] = []
        let comment = format == .sfv ? ";" : "#"
        if o.banner {
            lines.append("\(comment) \(Lf(L("Made with %@ %@"), appName, version))")
            if o.bannerDate {
                let f = ISO8601DateFormatter()
                lines.append("\(comment) \(f.string(from: now))")
            }
        }
        func name(_ n: String) -> String { o.forwardSlashes ? n : n.replacingOccurrences(of: "/", with: "\\") }
        func hex(_ d: Data) -> String { Hex.string(d, upper: o.upperCase) }
        for f in files.sorted(by: { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) {
            switch format {
            case .plain(let a):
                guard let d = f.hashes[a] else { continue }
                lines.append(hex(d) + (o.doubleSpace ? "  " : " *") + name(f.name))
            case .sfv:
                guard let d = f.hashes[.crc32] else { continue }
                lines.append(name(f.name) + " " + hex(d))
            case .corz:
                for a in HashAlgorithm.allCases.reversed() {
                    guard let d = f.hashes[a] else { continue }
                    if o.corzComments { lines.append("#\(a.rawValue)#\(name(f.name))") }
                    lines.append(hex(d) + (o.doubleSpace ? "  " : " *") + name(f.name))
                }
            }
        }
        return lines.joined(separator: nl) + nl
    }

    /// Does any file have a hash for this format?
    public static func canExport(_ files: [(name: String, hashes: [HashAlgorithm: Data])], format: ExportFormat) -> Bool {
        switch format {
        case .plain(let a): return files.contains { $0.hashes[a] != nil }
        case .sfv: return files.contains { $0.hashes[.crc32] != nil }
        case .corz: return files.contains { !$0.hashes.isEmpty }
        }
    }
}

/// How a calculated hash compares with what was expected.
public enum HashVerdict: Int, Comparable, Sendable {
    case notChecked, mismatch, insecureMatch, match, error
    public static func < (a: HashVerdict, b: HashVerdict) -> Bool { a.rawValue < b.rawValue }
    public var title: String {
        switch self {
        case .match: return L("Match")
        case .insecureMatch: return L("Match (weak algorithm)")
        case .mismatch: return L("Mismatch")
        case .notChecked: return L("Not checked")
        case .error: return L("Error")
        }
    }
    public var symbol: String {
        switch self {
        case .match: return "checkmark.seal.fill"
        case .insecureMatch: return "checkmark.circle"
        case .mismatch: return "xmark.octagon.fill"
        case .notChecked: return "circle.dotted"
        case .error: return "exclamationmark.triangle.fill"
        }
    }
}

public enum ChecksumMatching {
    /// Compares a name in a checksum file with a file's name relative to the common folder.
    public static func sameFile(_ expected: String?, _ relative: String) -> Bool {
        guard let e = expected?.replacingOccurrences(of: "\\", with: "/"), !e.isEmpty else { return true }
        let a = e.hasPrefix("./") ? String(e.dropFirst(2)) : e
        let x = a.precomposedStringWithCanonicalMapping.lowercased(), y = relative.precomposedStringWithCanonicalMapping.lowercased()
        return x == y || x.hasSuffix("/" + y) || y.hasSuffix("/" + x)
    }

    /// The verdict for one hash of one file given what is expected.
    public static func verdict(algorithm: HashAlgorithm, digest: Data, relative: String, expected: [ExpectedHash]) -> HashVerdict {
        let relevant = expected.filter { sameFile($0.name, relative) && $0.candidates.contains(algorithm) }
        if relevant.isEmpty { return .notChecked }
        if relevant.contains(where: { $0.digest == digest }) { return algorithm.isInsecure ? .insecureMatch : .match }
        return .mismatch
    }

    /// The file as a whole: matches when every algorithm that was checked has a right hash.
    public static func fileVerdict(_ v: [HashVerdict]) -> HashVerdict {
        if v.contains(.error) { return .error }
        let checked = v.filter { $0 != .notChecked }
        if checked.isEmpty { return .notChecked }
        if checked.contains(.mismatch) { return .mismatch }
        return checked.contains(.insecureMatch) && !checked.contains(.match) ? .insecureMatch : .match
    }

    /// The "Check against" box: which row's hash equals the typed one; a secure algorithm wins over a weak one.
    public static func find(_ typed: String, in rows: [(index: Int, algorithm: HashAlgorithm, digest: Data)]) -> (index: Int, algorithm: HashAlgorithm)? {
        let wanted = ChecksumFile.hashes(in: typed)
        guard !wanted.isEmpty else { return nil }
        let hits = rows.filter { wanted.contains($0.digest) }
        return hits.max { $0.algorithm < $1.algorithm }.map { ($0.index, $0.algorithm) }
    }

    /// Algorithms a hash on the clipboard asks for (by its length).
    public static func algorithmsFor(clipboard text: String) -> [HashAlgorithm] {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count <= 300, let d = ChecksumFile.hashes(in: t).first else { return [] }
        // The widely published ones of that length (an MD5-length hash doesn't switch on MD4 and eD2k).
        let all = HashAlgorithm.withLength(d.count)
        let common = all.filter { HashAlgorithm.commonForClipboard.contains($0) }
        return common.isEmpty ? all : common
    }

    /// Reformat pasted text: keep only the hash, in the list's letter case.
    public static func reformat(_ pasted: String, upper: Bool, singleOnly: Bool) -> String? {
        let all = ChecksumFile.hashes(in: pasted)
        if singleOnly && all.count != 1 { return nil }
        guard let first = all.first else { return nil }
        return Hex.string(first, upper: upper)
    }
}

/// Counts for the Summary button (weak matches count as matches).
public struct ChecksumSummary: Equatable, Sendable {
    public var match = 0, mismatch = 0, notChecked = 0, error = 0
    public init(_ verdicts: [HashVerdict]) {
        for v in verdicts {
            switch v {
            case .match, .insecureMatch: match += 1
            case .mismatch: mismatch += 1
            case .notChecked: notChecked += 1
            case .error: error += 1
            }
        }
    }
}

public struct ChecksumSettings: Codable, Equatable, Sendable {
    public var algorithms: [HashAlgorithm] = HashAlgorithm.allCases.filter { HashAlgorithm.defaultOn.contains($0) }
    public var upperCase = true
    public var monospaced = true
    public var colorMatch = "#2E9E44", colorInsecure = "#E08A00", colorMismatch = "#D93025", colorError = "#D93025"
    public var colorsOn = true
    public var autoFromClipboard = true
    public var clipboardOnlyIfNone = true
    public var clipboardOthersOff = false
    public var fillCheckFromClipboard = true
    public var reformatPaste = false
    public var singleHashOnly = false
    public var sidecar = false
    public var hashChecksumFileToo = false
    public var onlyFileAlgorithm = true
    public var exportFormat = "sha256"
    public var export = ChecksumFile.ExportOptions()
    public var lookupConsent = false
    public var lookupDisabled = false
    /// The result list's column widths and order, as the window saved them (JSON).
    public var columnLayout = ""
    public init() {}
    public init(from decoder: Decoder) throws {
        let d = ChecksumSettings()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func v<T: Decodable>(_ k: CodingKeys, _ def: T) -> T { (try? c.decodeIfPresent(T.self, forKey: k)) ?? def }
        algorithms = v(.algorithms, d.algorithms); upperCase = v(.upperCase, d.upperCase); monospaced = v(.monospaced, d.monospaced)
        colorMatch = v(.colorMatch, d.colorMatch); colorInsecure = v(.colorInsecure, d.colorInsecure); colorMismatch = v(.colorMismatch, d.colorMismatch)
        colorError = v(.colorError, d.colorError); colorsOn = v(.colorsOn, d.colorsOn); autoFromClipboard = v(.autoFromClipboard, d.autoFromClipboard)
        clipboardOnlyIfNone = v(.clipboardOnlyIfNone, d.clipboardOnlyIfNone); clipboardOthersOff = v(.clipboardOthersOff, d.clipboardOthersOff)
        fillCheckFromClipboard = v(.fillCheckFromClipboard, d.fillCheckFromClipboard); reformatPaste = v(.reformatPaste, d.reformatPaste)
        singleHashOnly = v(.singleHashOnly, d.singleHashOnly); sidecar = v(.sidecar, d.sidecar); hashChecksumFileToo = v(.hashChecksumFileToo, d.hashChecksumFileToo)
        onlyFileAlgorithm = v(.onlyFileAlgorithm, d.onlyFileAlgorithm); exportFormat = v(.exportFormat, d.exportFormat); export = v(.export, d.export)
        lookupConsent = v(.lookupConsent, d.lookupConsent); lookupDisabled = v(.lookupDisabled, d.lookupDisabled)
        columnLayout = v(.columnLayout, d.columnLayout)
    }

    /// Algorithms for a run, after a hash on the clipboard asked for some.
    public func algorithms(clipboard: String?) -> Set<HashAlgorithm> {
        var set = Set(algorithms)
        guard autoFromClipboard, let c = clipboard else { return set }
        let wanted = ChecksumMatching.algorithmsFor(clipboard: c)
        guard !wanted.isEmpty else { return set }
        if clipboardOnlyIfNone && !set.isDisjoint(with: wanted) { return set }
        if clipboardOthersOff { set = [] }
        set.formUnion(wanted)
        return set
    }
}
