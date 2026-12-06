/// Device capability list sent after login (raw message 4, sub 16): (id, value) byte pairs, 0-terminated.
/// Some ids carry extra bytes after the value; layout follows the vendor client (KNProductImp).
struct DeviceInfo {
    var canHomeMouse = false
    var firmware: String?   // e.g. "V1.0.093"
    var buildDate: String?  // yyyyMMdd

    init(capabilities b: ArraySlice<UInt8>) {
        var i = b.startIndex
        func s(_ x: UInt8) -> String { String(Int8(bitPattern: x)) }  // vendor prints signed bytes
        func two(_ x: UInt8) -> String { let t = s(x); return t.count == 1 ? "0" + t : t }
        while i + 1 < b.endIndex, b[i] != 0 {
            let id = b[i], v = b[i + 1]
            let extra = [31: 3, 50: 3, 51: 3, 52: 1][Int(id)] ?? 0
            guard i + 2 + extra <= b.endIndex else { return }
            let x = b[(i + 2)..<(i + 2 + extra)].map { $0 }
            switch id {
            case 34: canHomeMouse = v != 0
            case 50: firmware = "V\(s(v)).\(s(x[0])).\(s(x[1]))\(s(x[2]))"
            case 51: buildDate = "\(2000 + Int(Int8(bitPattern: v)))\(two(x[0]))\(two(x[1]))"
            default: break
            }
            i += 2 + extra
        }
    }
}
