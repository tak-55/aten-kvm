// ASPEED AST2xxx "JPEG + VQ" video decoder, ported from the vendor Java client (product/kn/j.java).
// Frame = 12 34 56 78 | 8-byte header (byte 10: bit4 = YUV444, low nibble = quant selector) |
// bitstream of LE32 words read MSB-first | 87 65 43 21. Blocks not sent keep their old pixels.
import Foundation

final class AspeedDecoder {
    private(set) var width = 0, height = 0
    /// 0xFFRRGGBB per pixel (BGRA in memory on little-endian).
    private(set) var pixels: [UInt32] = []

    func resize(_ w: Int, _ h: Int) {
        guard w != width || h != height else { return }
        width = w; height = h
        pixels = [UInt32](repeating: 0xFF00_0000, count: w * h)
    }

    // MARK: tables

    private static let zigzag: [Int] = [0,1,5,6,14,15,27,28,2,4,7,13,16,26,29,42,3,8,12,17,25,30,41,43,9,11,18,24,31,40,44,53,10,19,23,32,39,45,52,54,20,22,33,38,46,51,55,60,21,34,37,47,50,56,59,61,35,36,48,49,57,58,62,63]
    private static func chroma(_ head: [Int], _ v: Int) -> [Int] { head + [Int](repeating: v, count: 64 - head.count) }
    // Selector 0 (coarsest) ... 11 (finest), natural order.
    private static let luma: [[Int]] = [
        [20,13,12,20,30,50,63,76,15,15,17,23,32,72,75,68,17,16,20,30,50,71,86,70,17,21,27,36,63,108,100,77,22,27,46,70,85,136,128,96,30,43,68,80,101,130,141,115,61,80,97,108,128,151,150,126,90,115,118,122,140,125,128,123],
        [17,12,10,17,26,43,55,66,13,13,15,20,28,63,65,60,15,14,17,26,43,62,75,61,15,18,24,31,55,95,87,67,19,24,40,61,74,119,112,84,26,38,60,70,88,113,123,100,53,70,85,95,112,132,131,110,78,100,103,107,122,109,112,108],
        [14,9,9,14,21,36,46,55,10,10,12,17,23,52,54,49,12,11,14,21,36,51,62,50,12,15,19,26,46,78,72,56,16,19,33,50,61,98,93,69,21,31,49,58,73,94,102,83,44,58,70,78,93,109,108,91,65,83,86,88,101,90,93,89],
        [11,7,7,11,17,28,36,43,8,8,10,13,18,41,43,39,10,9,11,17,28,40,49,40,10,12,15,20,36,62,57,44,12,15,26,40,48,78,74,55,17,25,39,46,58,74,81,66,35,46,56,62,74,86,86,72,51,66,68,70,80,71,74,71],
        [9,6,5,9,13,22,28,34,6,6,7,10,14,32,33,30,7,7,9,13,22,32,38,31,7,9,12,16,28,48,45,34,10,12,20,31,38,61,57,43,13,19,30,36,45,58,63,51,27,36,43,48,57,68,67,56,40,51,53,55,63,56,57,55],
        [6,4,3,6,9,15,19,22,4,4,5,7,9,21,22,20,5,4,6,9,15,21,25,21,5,6,8,10,19,32,30,23,6,8,13,21,25,40,38,28,9,13,20,24,30,39,42,34,18,24,29,32,38,45,45,37,27,34,35,36,42,37,38,37],
        [3,2,1,3,4,7,9,11,2,2,2,3,4,10,11,10,2,2,3,4,7,10,12,10,2,3,4,5,9,16,15,11,3,4,6,10,12,20,19,14,4,6,10,12,15,19,21,17,9,12,14,16,19,22,22,18,13,17,17,18,21,18,19,18],
        [2,1,1,2,3,5,6,7,1,1,1,2,3,7,7,6,1,1,2,3,5,7,8,7,1,2,2,3,6,10,10,7,2,2,4,7,8,13,12,9,3,4,6,8,10,13,14,11,6,8,9,10,12,15,15,12,9,11,11,12,14,12,12,12],
        [2,1,1,2,3,5,6,7,1,1,1,2,3,7,7,6,1,1,2,3,5,7,8,7,1,2,2,3,6,10,10,7,2,2,4,7,8,13,12,9,3,4,6,8,10,13,14,11,6,8,9,10,12,15,15,12,9,11,11,12,14,12,12,12],
        [1,1,1,1,2,3,4,5,1,1,1,1,2,5,5,5,1,1,1,2,3,5,6,5,1,1,2,2,4,8,7,5,1,2,3,5,6,10,9,7,2,3,5,6,7,9,10,8,4,6,7,8,9,11,11,9,6,8,8,9,10,9,9,9],
        [1,1,1,1,1,2,3,3,1,1,1,1,1,3,3,3,1,1,1,1,2,3,4,3,1,1,1,1,3,5,5,3,1,1,2,3,4,6,6,4,1,2,3,4,5,6,7,5,3,4,4,5,6,7,7,6,4,5,5,6,7,6,6,6],
        [1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,2,1,1,1,1,1,1,2,2,1,1,1,1,1,2,3,3,2,1,1,1,2,2,3,3,2,1,2,2,2,3,3,3,3,2,2,2,3,3,3,3,3]]
    private static let chromaT: [[Int]] = [
        chroma([31,33,45,88,185,185,185,185,33,39,48,123,185,185,185,185,45,48,105,185,185,185,185,185,88,123], 185),
        chroma([27,29,39,76,160,160,160,160,29,34,42,107,160,160,160,160,39,42,91,160,160,160,160,160,76,107], 160),
        chroma([22,24,32,63,133,133,133,133,24,28,34,88,133,133,133,133,32,34,75,133,133,133,133,133,63,88], 133),
        chroma([18,19,26,51,108,108,108,108,19,22,28,72,108,108,108,108,26,28,61,108,108,108,108,108,51,72], 108),
        chroma([13,14,19,38,80,80,80,80,14,17,21,53,80,80,80,80,19,21,45,80,80,80,80,80,38,53], 80),
        chroma([9,10,13,26,55,55,55,55,10,11,14,37,55,55,55,55,13,14,31,55,55,55,55,55,26,37], 55),
        chroma([4,5,6,13,27,27,27,27,5,5,7,18,27,27,27,27,6,7,15,27,27,27,27,27,13,18], 27),
        chroma([3,3,4,8,18,18,18,18,3,3,4,12,18,18,18,18,4,4,10,18,18,18,18,18,8,12], 18),
        chroma([2,2,3,7,15,15,15,15,2,3,4,10,15,15,15,15,3,4,8,15,15,15,15,15,7,10], 15),
        chroma([2,2,3,5,12,12,12,12,2,2,3,8,12,12,12,12,3,3,7,12,12,12,12,12,5,8], 12),
        chroma([1,1,2,4,9,9,9,9,1,1,2,6,9,9,9,9,2,2,5,9,9,9,9,9,4,6], 9),
        chroma([1,1,1,2,6,6,6,6,1,1,1,4,6,6,6,6,1,1,3,6,6,6,6,6,2,4], 6)]
    private static let aan: [Float] = [1.0, 1.3870399, 1.306563, 1.1758755, 1.0, 0.78569496, 0.5411961, 0.27589938]
    private static func scaled(_ t: [Int]) -> [Float] { (0..<64).map { Float(t[$0]) * aan[$0 / 8] * aan[$0 % 8] } }
    private static let lumaQ = luma.map(scaled), chromaQ = chromaT.map(scaled)

    /// 16-bit Huffman lookup: next 16 bits -> (codeLength << 16) | symbol. JPEG Annex K tables.
    private static func lut(_ bits: [Int], _ vals: [Int]) -> [UInt32] {
        var t = [UInt32](repeating: 0, count: 65536), code = 0, k = 0
        for len in 1...16 {
            for _ in 0..<bits[len] {
                let base = code << (16 - len)
                for x in base..<(base + (1 << (16 - len))) { t[x] = UInt32(len << 16 | vals[k]) }
                k += 1; code += 1
            }
            code <<= 1
        }
        return t
    }
    private static let dc0 = lut([0,0,1,5,1,1,1,1,1,1,0,0,0,0,0,0,0], Array(0...11))
    private static let dc1 = lut([0,0,3,1,1,1,1,1,1,1,1,1,0,0,0,0,0], Array(0...11))
    private static let ac0 = lut([0,0,2,1,3,3,2,4,3,5,5,4,4,0,0,1,125], [1,2,3,0,4,17,5,18,33,49,65,6,19,81,97,7,34,113,20,50,129,145,161,8,35,66,177,193,21,82,209,240,36,51,98,114,130,9,10,22,23,24,25,26,37,38,39,40,41,42,52,53,54,55,56,57,58,67,68,69,70,71,72,73,74,83,84,85,86,87,88,89,90,99,100,101,102,103,104,105,106,115,116,117,118,119,120,121,122,131,132,133,134,135,136,137,138,146,147,148,149,150,151,152,153,154,162,163,164,165,166,167,168,169,170,178,179,180,181,182,183,184,185,186,194,195,196,197,198,199,200,201,202,210,211,212,213,214,215,216,217,218,225,226,227,228,229,230,231,232,233,234,241,242,243,244,245,246,247,248,249,250])
    private static let ac1 = lut([0,0,2,1,2,4,4,3,4,7,5,4,4,0,1,2,119], [0,1,2,3,17,4,5,33,49,6,18,65,81,7,97,113,19,34,50,129,8,20,66,145,161,177,193,9,35,51,82,240,21,98,114,209,10,22,36,52,225,37,241,23,24,25,26,38,39,40,41,42,53,54,55,56,57,58,67,68,69,70,71,72,73,74,83,84,85,86,87,88,89,90,99,100,101,102,103,104,105,106,115,116,117,118,119,120,121,122,130,131,132,133,134,135,136,137,138,146,147,148,149,150,151,152,153,154,162,163,164,165,166,167,168,169,170,178,179,180,181,182,183,184,185,186,194,195,196,197,198,199,200,201,202,210,211,212,213,214,215,216,217,218,226,227,228,229,230,231,232,233,234,242,243,244,245,246,247,248,249,250])

    /// Range limit after IDCT: index (384 + (v >> 3)) & 1023 -> level-shifted, saturated sample.
    private static let rangeLimit: [UInt8] = {
        var q = [UInt8](repeating: 0, count: 1408)
        for i in 0..<256 { q[256 + i] = UInt8(i) }
        for i in 256..<640 { q[256 + i] = 255 }
        for i in 0..<128 { q[1280 + i] = UInt8(i) }
        return q
    }()

    // MARK: bit reader (64-bit window fed with little-endian 32-bit words, MSB first)

    private var buf: [UInt8] = []
    private var pos = 0, acc: UInt64 = 0, nbits = 0

    @inline(__always) private func fill() {
        while nbits <= 32 {
            var w: UInt32 = 0
            if pos + 4 <= buf.count { w = UInt32(buf[pos]) | UInt32(buf[pos + 1]) << 8 | UInt32(buf[pos + 2]) << 16 | UInt32(buf[pos + 3]) << 24 }
            pos += 4; acc = acc << 32 | UInt64(w); nbits += 32
        }
    }
    @inline(__always) private func peek(_ k: Int) -> Int { Int((acc >> UInt64(nbits - k)) & ((1 << UInt64(k)) - 1)) }
    @inline(__always) private func skip(_ k: Int) { nbits -= k; acc &= (1 << UInt64(nbits)) - 1; fill() }
    @inline(__always) private func receive(_ k: Int) -> Int {
        var v = peek(k)
        if v & (1 << (k - 1)) == 0 { v += 1 - (1 << k) }
        skip(k); return v
    }

    // MARK: block decode

    private var yuv = [Int](repeating: 0, count: 768)
    private var zz = [Int](repeating: 0, count: 64), coef = [Int](repeating: 0, count: 64), ws = [Int](repeating: 0, count: 64)

    private func block(_ dc: [UInt32], _ ac: [UInt32], _ pred: inout Int, _ q: [Float], _ off: Int) {
        for i in 0..<64 { zz[i] = 0 }
        let d = dc[peek(16)]; skip(Int(d >> 16))
        let size = Int(d & 0xFFFF)
        if size != 0 { pred += receive(size) }
        zz[0] = pred
        var k = 1
        while true {
            let e = ac[peek(16)]; skip(Int(e >> 16))
            let rs = Int(e & 0xFFFF)
            if rs == 0 { break }
            if rs == 0xF0 { k += 16; continue }
            k += rs >> 4
            if k >= 64 { break }
            zz[k] = receive(rs & 15); k += 1
            if k >= 64 { break }
        }
        for i in 0..<64 { coef[i] = zz[Self.zigzag[i]] }
        idct(q, off)
    }

    // AAN fast IDCT exactly as the Java (float dequant, 8-bit fixed point constants).
    private func idct(_ q: [Float], _ off: Int) {
        for col in 0..<8 {
            let c = coef
            if (c[col + 8] | c[col + 16] | c[col + 24] | c[col + 32] | c[col + 40] | c[col + 48] | c[col + 56]) == 0 {
                let v = Int(Float(c[col]) * q[col])
                for r in 0..<8 { ws[col + 8 * r] = v }
                continue
            }
            let i9 = Int(Float(c[col]) * q[col]), i10 = Int(Float(c[col + 16]) * q[col + 16])
            let i11 = Int(Float(c[col + 32]) * q[col + 32]), i12 = Int(Float(c[col + 48]) * q[col + 48])
            let i13 = i9 + i11, i14 = i9 - i11, i15 = i10 + i12, i16 = (((i10 - i12) * 362) >> 8) - i15
            let i17 = i13 + i15, i18 = i13 - i15, i19 = i14 + i16, i20 = i14 - i16
            let i21 = Int(Float(c[col + 8]) * q[col + 8]), i22 = Int(Float(c[col + 24]) * q[col + 24])
            let i23 = Int(Float(c[col + 40]) * q[col + 40]), i24 = Int(Float(c[col + 56]) * q[col + 56])
            let i25 = i23 + i22, i26 = i23 - i22, i27 = i21 + i24, i28 = i21 - i24
            let i29 = i27 + i25, i30 = ((i27 - i25) * 362) >> 8, i31 = ((i26 + i28) * 473) >> 8
            let i32 = ((i28 * 277) >> 8) - i31, i33 = (((i26 * -669) >> 8) + i31) - i29, i34 = i30 - i33, i35 = i32 + i34
            ws[col] = i17 + i29; ws[col + 56] = i17 - i29; ws[col + 8] = i19 + i33; ws[col + 48] = i19 - i33
            ws[col + 16] = i20 + i34; ws[col + 40] = i20 - i34; ws[col + 32] = i18 + i35; ws[col + 24] = i18 - i35
        }
        let rl = Self.rangeLimit
        @inline(__always) func out(_ v: Int) -> Int { Int(rl[(384 + (v >> 3)) & 1023]) }
        for r in 0..<8 {
            let a = 8 * r
            let i39 = ws[a] + ws[a + 4], i40 = ws[a] - ws[a + 4], i41 = ws[a + 2] + ws[a + 6]
            let i42 = (((ws[a + 2] - ws[a + 6]) * 362) >> 8) - i41
            let i43 = i39 + i41, i44 = i39 - i41, i45 = i40 + i42, i46 = i40 - i42
            let i47 = ws[a + 5] + ws[a + 3], i48 = ws[a + 5] - ws[a + 3], i49 = ws[a + 1] + ws[a + 7], i50 = ws[a + 1] - ws[a + 7]
            let i51 = i49 + i47, i52 = ((i49 - i47) * 362) >> 8, i53 = ((i48 + i50) * 473) >> 8
            let i54 = ((i50 * 277) >> 8) - i53, i55 = (((i48 * -669) >> 8) + i53) - i51, i56 = i52 - i55, i57 = i54 + i56
            let o = off + a
            yuv[o] = out(i43 + i51); yuv[o + 7] = out(i43 - i51); yuv[o + 1] = out(i45 + i55); yuv[o + 6] = out(i45 - i55)
            yuv[o + 2] = out(i46 + i56); yuv[o + 5] = out(i46 - i56); yuv[o + 4] = out(i44 + i57); yuv[o + 3] = out(i44 - i57)
        }
    }

    // MARK: colour (BT.601 integer, as the Java)

    @inline(__always) private func put(_ x: Int, _ y: Int, _ Y: Int, _ cb: Int, _ cr: Int) {
        guard x < width, y < height else { return }
        let c = 298 * (Y - 16), d = cb - 128, e = cr - 128
        let r = min(255, max(0, (c + 409 * e + 128) >> 8))
        let g = min(255, max(0, (c - 100 * d - 208 * e + 128) >> 8))
        let b = min(255, max(0, (c + 516 * d + 128) >> 8))
        pixels[y * width + x] = 0xFF00_0000 | UInt32(r << 16 | g << 8 | b)
    }

    private func draw420(_ bx: Int, _ by: Int) {
        for q in 0..<4 {
            let cbBase = [0, 4, 32, 36][q], x0 = bx * 16 + (q & 1) * 8, y0 = by * 16 + (q >> 1) * 8
            for yy in 0..<8 {
                for xx in 0..<8 {
                    let ci = 256 + cbBase + (yy >> 1) * 8 + (xx >> 1)
                    put(x0 + xx, y0 + yy, yuv[64 * q + yy * 8 + xx], yuv[ci], yuv[ci + 64])
                }
            }
        }
    }

    private func draw444(_ bx: Int, _ by: Int) {
        for yy in 0..<8 { for xx in 0..<8 { let i = yy * 8 + xx; put(bx * 8 + xx, by * 8 + yy, yuv[i], yuv[64 + i], yuv[128 + i]) } }
    }

    // MARK: frame

    /// Decodes one complete frame into `pixels`. Returns false on a malformed frame.
    @discardableResult
    func decode(_ frame: [UInt8]) -> Bool {
        guard frame.count > 16, frame[0] == 0x12, frame[1] == 0x34, frame[2] == 0x56, frame[3] == 0x78, width > 0 else { return false }
        let mode444 = frame[10] & 0x10 != 0, sel = Int(frame[10] & 0x0F) % 12
        let q = [Self.lumaQ[sel], Self.chromaQ[sel], Self.lumaQ[0], Self.chromaQ[0]]
        let bs = mode444 ? 8 : 16
        let cols = (width + bs - 1) / bs, total = cols * ((height + bs - 1) / bs)
        buf = frame; pos = 12; acc = 0; nbits = 0; fill()
        var pal: [Int] = [0x008080, 0xFF8080, 0x808080, 0xC08080], slot = [0, 1, 2, 3]
        var py = 0, pcb = 0, pcr = 0, bx = 0, by = 0, count = 0
        while count <= total {
            var code = peek(4)
            if code == 9 { break }
            if [8, 0xC, 0xD, 0xE, 0xF].contains(code) {  // *_SKIP variants carry an explicit block position
                bx = peek(12) & 0xFF; by = peek(20) & 0xFF; skip(20)
                code = code == 8 ? 0 : code - 8
            } else {
                skip(4)
            }
            switch code {
            case 0, 4:
                let qb = code == 0 ? 0 : 2
                if mode444 {
                    block(Self.dc0, Self.ac0, &py, q[qb], 0)
                    block(Self.dc1, Self.ac1, &pcb, q[qb + 1], 64)
                    block(Self.dc1, Self.ac1, &pcr, q[qb + 1], 128)
                    draw444(bx, by)
                } else {
                    for k in 0..<4 { block(Self.dc0, Self.ac0, &py, q[qb], 64 * k) }
                    block(Self.dc1, Self.ac1, &pcb, q[qb + 1], 256)
                    block(Self.dc1, Self.ac1, &pcr, q[qb + 1], 320)
                    draw420(bx, by)
                }
            case 5, 6, 7:
                let colours = [1, 2, 4][code - 5], bpp = code - 5
                for i in 0..<colours {
                    slot[i] = peek(3) & 3
                    if peek(1) == 0 { skip(3) } else { pal[slot[i]] = peek(27) & 0xFF_FFFF; skip(27) }
                }
                for i in 0..<64 {
                    var idx = 0
                    if bpp > 0 { idx = peek(bpp); skip(bpp) }
                    let c = pal[slot[idx]]
                    yuv[i] = c >> 16; yuv[64 + i] = (c >> 8) & 255; yuv[128 + i] = c & 255
                }
                // ponytail: VQ drawn as an 8x8 YUV444 block; the hardware only emits VQ in 444 mode.
                draw444(bx, by)
            default:
                return false  // 1,2,3,A,B: not used by this device
            }
            bx += 1
            if bx >= cols { bx = 0; by += 1 }
            count += 1
        }
        return true
    }
}
