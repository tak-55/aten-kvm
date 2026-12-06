// Crypto pieces of the ATEN "KN" login/session protocol, ported from the vendor Java client.
import CommonCrypto
import Foundation

// MARK: - OBF: keyless nibble-scatter obfuscation used for every login blob (mq.java)

enum OBF {
    static let size = 3968

    private static func link(_ x: UInt8, _ y: UInt8) -> Int {
        let hi = Int((x & 0xF0) | ((y >> 4) & 0x0F)) & 0x7F
        let lo = Int(((x << 4) & 0xF0) | (y & 0x0F))
        return (hi * 473 + lo) % size
    }

    private static func endMarker(_ b: [UInt8]) -> (UInt8, UInt8) {
        (~(((b[3] << 4) & 0xF0) | ((b[2] >> 4) & 0x0F)), ~((b[3] & 0xF0) | (b[2] & 0x0F)))
    }

    static func decode(_ b: [UInt8]) -> [UInt8]? {
        guard b.count >= 4 else { return nil }
        let (e0, e1) = endMarker(b)
        var prev = 0, p = link(b[0], b[1]), out: [UInt8] = []
        while p < b.count - 3 {
            if b[p + 2] == e0 && b[p + 3] == e1 { return out }
            out.append((((b[p + 2] ^ b[prev]) << 4) & 0xF0) | (((b[p + 3] ^ b[prev + 1]) >> 4) & 0x0F))
            prev = p
            p = link(b[p], b[p + 1])
        }
        return nil
    }

    static func encode(_ data: [UInt8]) -> [UInt8] {
        func rnd() -> UInt8 { UInt8.random(in: 0...254) }
        var b = (0..<size).map { _ in rnd() }
        func free(_ i: Int, _ count: Int) -> Bool {
            if i <= 3 || i >= size - 3 { return false }
            var q = 0
            for _ in 0..<count {
                q = link(b[q], b[q + 1])
                if abs(i - q) <= 3 { return false }
            }
            return true
        }
        let (e0, e1) = endMarker(b)
        var cur = 0, maxPos = 0
        func nextFree(_ count: Int) -> Int {
            while true {
                let p = link(b[cur], b[cur + 1])
                if free(p, count) { return p }
                b[cur] = rnd(); b[cur + 1] = rnd()  // re-roll the link bytes
            }
        }
        for (k, v) in data.enumerated() {
            let p = nextFree(k)
            repeat {
                b[p + 2] = (((v >> 4) & 0x0F) | (rnd() & 0xF0)) ^ b[cur]
                b[p + 3] = (((v << 4) & 0xF0) | (rnd() & 0x0F)) ^ b[cur + 1]
            } while b[p + 2] == e0 && b[p + 3] == e1
            cur = p; maxPos = max(maxPos, p)
        }
        let p = nextFree(data.count)
        b[p + 2] = e0; b[p + 3] = e1
        return Array(b[0..<(max(maxPos, p) + 4)])
    }
}

// MARK: - Minimal unsigned bignum (only modexp with small exponents is needed)

struct BigUInt: Equatable {
    var limbs: [UInt32]  // little-endian, no trailing zeros

    init(_ limbs: [UInt32]) { self.limbs = limbs; trim() }
    init(_ v: UInt64) { self.init([UInt32(truncatingIfNeeded: v), UInt32(v >> 32)]) }

    /// Vendor layout: each 4-byte group is a little-endian word, the first group most significant.
    init(vendorBytes b: [UInt8]) {
        var words: [UInt32] = []
        for i in stride(from: 0, to: b.count, by: 4) {
            words.append(UInt32(b[i]) | UInt32(b[i + 1]) << 8 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 24)
        }
        self.init(words.reversed())
    }

    /// Words most-significant first, padded to `n` words (Java `f` 64-word layout uses n=64).
    func words(_ n: Int) -> [UInt32] {
        (0..<n).map { i in let j = n - 1 - i; return j < limbs.count ? limbs[j] : 0 }
    }

    private mutating func trim() { while limbs.last == 0 { limbs.removeLast() } }
    var bitWidth: Int { limbs.isEmpty ? 0 : limbs.count * 32 - limbs.last!.leadingZeroBitCount }
    func bit(_ i: Int) -> Bool { i / 32 < limbs.count && (limbs[i / 32] >> (i % 32)) & 1 == 1 }

    static func * (a: BigUInt, b: BigUInt) -> BigUInt {
        var r = [UInt32](repeating: 0, count: a.limbs.count + b.limbs.count + 1)
        for (i, x) in a.limbs.enumerated() {
            var carry: UInt64 = 0
            for (j, y) in b.limbs.enumerated() {
                let t = UInt64(x) * UInt64(y) + UInt64(r[i + j]) + carry
                r[i + j] = UInt32(truncatingIfNeeded: t); carry = t >> 32
            }
            r[i + b.limbs.count] = UInt32(carry)
        }
        return BigUInt(r)
    }

    static func >= (a: BigUInt, b: BigUInt) -> Bool {
        if a.limbs.count != b.limbs.count { return a.limbs.count > b.limbs.count }
        for i in stride(from: a.limbs.count - 1, through: 0, by: -1) where a.limbs[i] != b.limbs[i] {
            return a.limbs[i] > b.limbs[i]
        }
        return true
    }

    private mutating func subtract(_ b: BigUInt) {
        var borrow: Int64 = 0
        for i in 0..<limbs.count {
            var t = Int64(limbs[i]) - borrow - (i < b.limbs.count ? Int64(b.limbs[i]) : 0)
            borrow = t < 0 ? 1 : 0
            if t < 0 { t += 1 << 32 }
            limbs[i] = UInt32(t)
        }
        trim()
    }

    private mutating func shiftLeft1(or bit: Bool) {
        var carry: UInt32 = bit ? 1 : 0
        for i in 0..<limbs.count { let c = limbs[i] >> 31; limbs[i] = limbs[i] << 1 | carry; carry = c }
        if carry != 0 { limbs.append(carry) }
    }

    // ponytail: bitwise long division, O(bits*limbs); fine for a handful of 1024-bit ops at login.
    static func % (a: BigUInt, m: BigUInt) -> BigUInt {
        var r = BigUInt([])
        for i in stride(from: a.bitWidth - 1, through: 0, by: -1) {
            r.shiftLeft1(or: a.bit(i))
            if r >= m { r.subtract(m) }
        }
        return r
    }

    func power(_ e: BigUInt, mod m: BigUInt) -> BigUInt {
        var r = BigUInt([1])
        for i in stride(from: e.bitWidth - 1, through: 0, by: -1) {
            r = (r * r) % m
            if e.bit(i) { r = (r * self) % m }
        }
        return r
    }
}

// MARK: - RSA wrapper of the login (ey.java)

struct ServerKey {
    let n: BigUInt, e: BigUInt
    static let vendorN = BigUInt(vendorHex: "2f524c334dffd3b9c1ee573f5e826c73aa982d9b6d0250653743817f68301bff3421c7504c4971885f70c873464029127619812f9fe274eba0d05e81ccd80bfbd405f900bba5e299421ba755eae0bd257b2eeda167e487f59deced0685a4347118d61ff8d56ed36e6ebc5a2d1aa3ce38e529c0cb259d46be6fd028f587113e7")

    /// blob1 bytes 256..511 carry the server key, "signed" with the vendor key (e=7).
    init?(blob1: [UInt8]) {
        guard blob1.count >= 512 else { return nil }
        let r1 = BigUInt(vendorBytes: Array(blob1[256..<384])).power(BigUInt(7), mod: Self.vendorN).words(64)
        let r2 = BigUInt(vendorBytes: Array(blob1[384..<512])).power(BigUInt(7), mod: Self.vendorN).words(64)
        let nWords = Array(r1[46..<64]) + Array(r2[50..<64])  // 32 words, most significant first
        n = BigUInt(nWords.reversed())
        e = BigUInt(UInt64(r2[32]) << 32 | UInt64(r2[33]))
    }

    func encrypt(_ msg: [UInt8]) -> [UInt8] {
        var w = [UInt32](repeating: 0, count: 64)
        for i in 33..<64 { w[i] = UInt32.random(in: 0...0x7FFF_FFFF) }  // Java's padding never sets bit 31
        let padded = msg + [UInt8](repeating: 0, count: (4 - msg.count % 4) % 4)
        for k in 0..<(padded.count / 4) {
            w[33 + k] = UInt32(padded[4 * k]) | UInt32(padded[4 * k + 1]) << 8 | UInt32(padded[4 * k + 2]) << 16 | UInt32(padded[4 * k + 3]) << 24
        }
        let c = BigUInt(w.reversed()).power(e, mod: n).words(64)
        return c[32..<64].flatMap { le32($0) }
    }

    /// blob2 = server-"signed" session keys: K1, K2, counter seed, AES-256 key.
    func sessionKeys(_ blob2: [UInt8]) -> SessionKeys {
        let s = BigUInt(vendorBytes: Array(blob2[0..<128])).power(e, mod: n).words(64)
        var aes = (32..<40).flatMap { le32(s[$0]) }
        let sum = (32..<40).reduce(UInt32(0)) { $0 &+ s[$1] }
        aes.replaceSubrange(0..<4, with: le32(sum))
        return SessionKeys(k1: le32(s[33]) + le32(s[34]), k2: le32(s[35]) + le32(s[36]), seed: le32(s[37]), aes: aes)
    }
}

extension BigUInt {
    init(vendorHex hex: String) {
        var limbs: [UInt32] = []
        var end = hex.endIndex
        while end > hex.startIndex {
            let start = hex.index(end, offsetBy: -8, limitedBy: hex.startIndex) ?? hex.startIndex
            limbs.append(UInt32(hex[start..<end], radix: 16)!)
            end = start
        }
        self.init(limbs)
    }
}

func le32(_ v: UInt32) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 24)] }

struct SessionKeys { var k1, k2, seed, aes: [UInt8] }

// MARK: - dy: non-standard DES variant (no IP/FP, no P-box, linear S-box index) — port 1:1

enum DESx {
    private static let pc1: [Int] = [57,49,41,33,25,17,9,1,58,50,42,34,26,18,10,2,59,51,43,35,27,19,11,3,60,52,44,36,63,55,47,39,31,23,15,7,62,54,46,38,30,22,14,6,61,53,45,37,29,21,13,5,28,20,12,4]
    private static let pc2: [Int] = [14,17,11,24,1,5,3,28,15,6,21,10,23,19,12,4,26,8,16,7,27,20,13,2,34,52,31,37,47,55,30,40,51,45,33,48,44,49,39,56,43,53,46,42,50,36,29,32]
    private static let sbox: [[UInt8]] = [
        [14,4,13,1,2,15,11,8,3,10,6,12,5,9,0,7,0,15,7,4,14,2,13,1,10,6,12,11,9,5,3,8,4,1,14,8,13,6,2,11,15,12,9,7,3,10,5,0,15,12,8,2,4,9,1,7,5,11,3,14,10,0,6,13],
        [15,1,8,14,6,11,3,4,9,7,2,13,12,0,5,10,3,13,4,7,15,2,8,14,12,0,1,10,6,9,11,5,0,14,7,11,10,4,13,1,5,8,12,6,9,3,2,15,13,8,10,1,3,15,4,2,11,6,7,12,0,5,14,9],
        [10,0,9,14,6,3,15,5,1,13,12,7,11,4,2,8,13,7,0,9,3,4,6,10,2,8,5,14,12,11,15,1,13,6,4,9,8,15,3,0,11,1,2,12,5,10,14,7,1,10,13,0,6,9,8,7,4,15,14,3,11,5,2,12],
        [7,13,14,3,0,6,9,10,1,2,8,5,11,12,4,15,13,8,11,5,6,15,0,3,4,7,2,12,1,10,14,8,10,6,9,0,12,11,7,13,15,1,3,14,5,2,9,4,3,15,0,6,10,1,13,8,9,4,5,11,12,7,2,14],
        [2,12,4,1,7,10,11,6,8,5,3,15,13,0,14,9,14,11,2,12,4,7,13,1,5,0,15,10,3,9,8,6,4,2,1,11,10,13,7,8,15,9,12,5,6,3,0,14,11,8,12,7,1,14,2,13,6,15,0,9,10,4,5,3],
        [12,1,10,15,9,2,6,8,0,13,3,4,14,7,5,11,10,15,4,2,7,12,9,5,6,1,13,14,0,11,3,8,9,14,15,5,2,8,12,3,7,0,4,10,1,13,11,6,4,3,2,12,9,5,15,10,11,14,1,7,6,0,8,13],
        [4,11,2,14,15,0,8,13,3,12,9,7,5,10,6,1,13,0,11,7,4,9,1,10,14,3,5,12,2,15,8,6,1,4,11,13,12,3,7,14,10,15,6,8,0,5,9,2,6,11,13,8,1,4,10,7,9,5,0,15,14,2,3,12],
        [13,2,8,4,6,15,11,1,10,9,3,14,5,0,12,7,1,15,13,8,10,3,7,4,12,5,6,11,0,14,9,2,7,11,4,1,9,12,14,2,0,6,10,13,15,3,5,8,2,1,14,7,4,10,8,13,15,12,9,0,3,5,6,11]]

    static func schedule(_ key: [UInt8]) -> [[UInt8]] {
        var c = [UInt8](repeating: 0, count: 8), subs: [[UInt8]] = []
        for i in 0..<8 {
            var v: UInt8 = 0
            for j in 0..<7 {
                let bit = pc1[i * 7 + j] - 1
                v |= UInt8(((Int(key[bit / 8]) << (bit % 8)) & 128) >> (j + 1))
            }
            c[i] = v
        }
        for round in 1...16 {
            let s = [1, 2, 9, 16].contains(round) ? 1 : 2
            let n = (0..<8).map { i -> UInt8 in
                UInt8((Int(c[i]) << s) & 127) | UInt8((Int(c[(i + 1) % 8]) >> (7 - s)) & ((1 << s) - 1))
            }
            subs.append((0..<8).map { i -> UInt8 in
                var v = 0
                for j in 0..<6 {
                    let bit = pc2[i * 6 + j] - 1
                    v |= ((Int(n[bit / 7]) << ((bit % 7) + 1)) & 128) >> (j + 2)
                }
                return UInt8(v)
            })
            c = n
        }
        return subs
    }

    private static func f(_ r: ArraySlice<UInt8>, _ k: [UInt8]) -> [UInt8] {
        let r0 = r[r.startIndex], r1 = r[r.startIndex + 1], r2 = r[r.startIndex + 2], r3 = r[r.startIndex + 3]
        let e: [UInt8] = [((r3 & 1) << 5) | ((r0 & 248) >> 3), ((r1 & 128) >> 7) | ((r0 & 31) << 1),
                          ((r0 & 1) << 5) | ((r1 & 248) >> 3), ((r2 & 128) >> 7) | ((r1 & 31) << 1),
                          ((r1 & 1) << 5) | ((r2 & 248) >> 3), ((r3 & 128) >> 7) | ((r2 & 31) << 1),
                          ((r2 & 1) << 5) | ((r3 & 248) >> 3), ((r0 & 128) >> 7) | ((r3 & 31) << 1)]
        let s = (0..<8).map { sbox[$0][Int(e[$0] ^ (k[$0] & 63))] }
        return [(s[0] << 4) | s[1], (s[2] << 4) | s[3], (s[4] << 4) | s[5], (s[6] << 4) | s[7]]
    }

    static func encrypt(_ subs: [[UInt8]], _ blk: [UInt8]) -> [UInt8] {
        var x = blk
        for i in 0..<16 { let fr = f(x[4..<8], subs[i]); x = Array(x[4..<8]) + (0..<4).map { x[$0] ^ fr[$0] } }
        return x
    }

    static func decrypt(_ subs: [[UInt8]], _ blk: [UInt8]) -> [UInt8] {
        var x = blk
        for i in 0..<16 { let fr = f(x[0..<4], subs[15 - i]); x = (0..<4).map { x[4 + $0] ^ fr[$0] } + Array(x[0..<4]) }
        return x
    }
}

/// ex.java: per-block counter construction over DESx. Encrypt and decrypt counters are independent.
final class ExCipher {
    private let k1: [[UInt8]], k2: [[UInt8]]
    private var encCtr: UInt32, decCtr: UInt32

    init(_ keys: SessionKeys) {
        k1 = DESx.schedule(keys.k1); k2 = DESx.schedule(keys.k2)
        encCtr = UInt32(keys.seed[0]) | UInt32(keys.seed[1]) << 8 | UInt32(keys.seed[2]) << 16 | UInt32(keys.seed[3]) << 24
        decCtr = encCtr
    }

    private func blockKey(_ c: UInt32) -> [[UInt8]] { DESx.schedule(DESx.encrypt(k2, [0, 0, 0, 0] + le32(c))) }

    func encrypt(_ data: [UInt8]) -> [UInt8] {
        let d = data + [UInt8](repeating: 0, count: (8 - data.count % 8) % 8)
        var out: [UInt8] = []
        for i in stride(from: 0, to: d.count, by: 8) {
            let kb = blockKey(encCtr); encCtr &+= 1
            out += DESx.encrypt(kb, DESx.encrypt(k1, Array(d[i..<i + 8])))
        }
        return out
    }

    func decrypt(_ data: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        for i in stride(from: 0, to: data.count - data.count % 8, by: 8) {
            let kb = blockKey(decCtr); decCtr &+= 1
            out += DESx.decrypt(k1, DESx.decrypt(kb, Array(data[i..<i + 8])))
        }
        return out
    }
}

// MARK: - CommonCrypto helpers (AES-256-CBC zero IV PKCS7; DES/3DES ECB for the dr channel)

func ccCrypt(_ op: Int, _ alg: Int, _ options: Int, key: [UInt8], iv: [UInt8]?, _ data: [UInt8]) -> [UInt8]? {
    var out = [UInt8](repeating: 0, count: data.count + 32), moved = 0
    let r = CCCrypt(CCOperation(op), CCAlgorithm(alg), CCOptions(options), key, key.count, iv, data, data.count, &out, out.count, &moved)
    return r == kCCSuccess ? Array(out[0..<moved]) : nil
}

func aesEncrypt(_ key: [UInt8], _ d: [UInt8]) -> [UInt8] {
    ccCrypt(kCCEncrypt, kCCAlgorithmAES, kCCOptionPKCS7Padding, key: key, iv: [UInt8](repeating: 0, count: 16), d)!
}
func aesDecrypt(_ key: [UInt8], _ d: [UInt8]) -> [UInt8]? {
    ccCrypt(kCCDecrypt, kCCAlgorithmAES, kCCOptionPKCS7Padding, key: key, iv: [UInt8](repeating: 0, count: 16), d)
}

struct RC4 {
    private var s = [UInt8](0...255), i = 0, j = 0
    init(_ key: [UInt8]) {
        var j = 0
        for i in 0..<256 { j = (j + Int(s[i]) + Int(key[i % key.count])) & 255; s.swapAt(i, j) }
    }
    mutating func crypt(_ d: [UInt8]) -> [UInt8] {
        d.map { b in
            i = (i + 1) & 255; j = (j + Int(s[i])) & 255; s.swapAt(i, j)
            return b ^ s[(Int(s[i]) + Int(s[j])) & 255]
        }
    }
}

/// dr.java receive side: server messages wrapped as raw sub 0x000B, flags select the layers.
struct DrReceiver {
    let des: [UInt8], des3: [UInt8], aes: [UInt8]
    var rc4: RC4
    init(blob: [UInt8], aesKey: [UInt8]) {
        des = Array(blob[0..<8]); des3 = Array(blob[0..<24]); aes = aesKey; rc4 = RC4(Array(blob[0..<256]))
    }
    mutating func decrypt(flags: Int, _ data: [UInt8]) -> [UInt8]? {
        var d = data
        if flags & 1 != 0 { guard let x = ccCrypt(kCCDecrypt, kCCAlgorithmDES, kCCOptionECBMode, key: des, iv: nil, d) else { return nil }; d = x }
        if flags & 2 != 0 { guard let x = ccCrypt(kCCDecrypt, kCCAlgorithm3DES, kCCOptionECBMode, key: des3, iv: nil, d) else { return nil }; d = x }
        d = Array(d.dropLast(min(d.count, (flags >> 13) & 7)))
        if flags & 4 != 0 { guard let x = aesDecrypt(aes, d) else { return nil }; d = x }
        if flags & 8 != 0 { d = rc4.crypt(d) }
        return d
    }
}
