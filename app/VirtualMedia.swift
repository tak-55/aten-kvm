/// Virtual media over the KN session (raw message sub 7), as in the vendor client's product/kn/ac.
/// Read-only ISO images only. Messages are raw payloads starting with the sub `00 07`.
/// Byte layouts: docs/virtual-media.md.
struct VirtualMedia {
    enum State { case idle, mounting, mounted }
    static let sectorSize = 2048  // ISO 9660

    private(set) var state = State.idle
    private var clientId: UInt32?    // cmd 7 p1=1, after hello
    private var dongle: UInt8 = 0    // cmd 9 p1
    private var resourceId: UInt32?  // cmd 8 p1=1, after the file announcement

    /// Registers as a client; the device enables virtual media and answers with our client id.
    func hello() -> [UInt8] {
        let name = Array("Java Client".utf8) + [UInt8](repeating: 0, count: 32 - 11)
        return [0, 7, 7, 0, 0, 0xFF] + Self.be(0) + Self.be(2) + name
    }

    /// Announces a read-only image of `sectors` 2048-byte sectors; nil until the device sent our client id.
    mutating func mount(sectors: Int) -> [UInt8]? {
        guard let id = clientId, state == .idle else { return nil }
        state = .mounting
        var m: [UInt8] = [0, 7, 8, 0, 0, 0] + Self.be(0) + Self.be(id)
        m += Self.be(UInt32(Self.sectorSize)) + Self.be(UInt32(sectors)) + Self.be(0)  // mode 0 = read-only
        return m + Array("Mount Item".utf8) + [0]
    }

    mutating func unmount() -> [UInt8] {
        state = .idle; resourceId = nil
        return [0, 7, 6, dongle, 0, 0]
    }

    /// Handles one device message; `read(sector, count)` returns image bytes (may be short at the end).
    /// Returns the replies to send.
    mutating func handle(_ p: [UInt8], read: (Int, Int) -> [UInt8]) -> [[UInt8]] {
        guard p.count >= 6 else { return [] }
        let cmd = p[2], p1 = p[3]
        switch cmd {
        case 9: dongle = p1
        case 7 where p1 == 1 && p.count >= 10: clientId = Self.int(p, 6)
        case 8 where p1 == 1 && p.count >= 10 && state == .mounting:
            let id = Self.int(p, 6)
            resourceId = id; state = .mounted
            return [[0, 7, 5, dongle, 0, 1] + Self.be(id) + Self.be(0)]
        case 1 where p.count >= 18 && state == .mounted && Self.int(p, 6) == resourceId:
            let sector = Int(Self.int(p, 10)), count = Int(Self.int(p, 14))
            var data = read(sector, count)
            data += [UInt8](repeating: 0, count: max(0, count * Self.sectorSize - data.count))
            let head: [UInt8] = [0, 7, 2, p[3], p[4], p[5]] + Self.be(resourceId!)
            return stride(from: 0, to: data.count, by: 512).map { head + data[$0..<min($0 + 512, data.count)] }
        default: break
        }
        return []
    }

    private static func be(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
    private static func int(_ p: [UInt8], _ i: Int) -> UInt32 {
        UInt32(p[i]) << 24 | UInt32(p[i + 1]) << 16 | UInt32(p[i + 2]) << 8 | UInt32(p[i + 3])
    }
}
