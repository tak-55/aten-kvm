// ATEN "KN" KVM session over the kvmbridge localhost tunnel:
// TLS login (HTTP POST /KVMIP, OBF + RSA) -> plain session socket (2-byte-header messages).
import Foundation
import Network

enum KVMError: Error, CustomStringConvertible {
    case io(String), protocolError(String)
    var description: String { switch self { case .io(let s), .protocolError(let s): return s } }
}

// MARK: - blocking TLS client on top of Network.framework (login only)

private final class SyncTLS {
    private let conn: NWConnection
    private let q = DispatchQueue(label: "kvm.tls")
    private var buf: [UInt8] = []

    init(port: UInt16) throws {
        let tls = NWProtocolTLS.Options()
        let so = tls.securityProtocolOptions
        // The device speaks old TLS with RSA key exchange and a self-signed certificate. The link is
        // 127.0.0.1 -> kvmbridge -> USB cable, so certificate verification adds nothing here.
        sec_protocol_options_set_min_tls_protocol_version(so, .TLSv10)
        sec_protocol_options_set_verify_block(so, { _, _, done in done(true) }, q)
        for cs: tls_ciphersuite_t in [.ECDHE_RSA_WITH_AES_256_GCM_SHA384, .ECDHE_RSA_WITH_AES_128_GCM_SHA256,
                                      .RSA_WITH_AES_256_GCM_SHA384, .RSA_WITH_AES_128_GCM_SHA256,
                                      .RSA_WITH_AES_256_CBC_SHA256, .RSA_WITH_AES_128_CBC_SHA256,
                                      .RSA_WITH_AES_256_CBC_SHA, .RSA_WITH_AES_128_CBC_SHA] {
            sec_protocol_options_append_tls_ciphersuite(so, cs)
        }
        conn = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: NWParameters(tls: tls))
        let sem = DispatchSemaphore(value: 0)
        var failure: String?
        conn.stateUpdateHandler = { st in
            switch st {
            case .ready: sem.signal()
            case .failed(let e), .waiting(let e): failure = "\(e)"; sem.signal()
            default: break
            }
        }
        conn.start(queue: q)
        if sem.wait(timeout: .now() + 30) == .timedOut {
            conn.cancel()
            // the bridge blocks writing to IKVMDISK until macOS' Removable Volumes consent is answered
            throw KVMError.io(L("Cannot open the USB device. If macOS asks for access to removable volumes, click Allow, then reconnect with ⌘R."))
        }
        if let f = failure { conn.cancel(); throw KVMError.io("TLS: \(f)") }
        conn.stateUpdateHandler = nil
    }

    func send(_ d: [UInt8]) throws {
        let sem = DispatchSemaphore(value: 0); var err: NWError?
        conn.send(content: Data(d), completion: .contentProcessed { err = $0; sem.signal() })
        sem.wait()
        if let e = err { throw KVMError.io("TLS send: \(e)") }
    }

    private func more() throws {
        let sem = DispatchSemaphore(value: 0); var chunk: Data?; var err: NWError?; var eof = false
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { d, _, done, e in chunk = d; eof = done; err = e; sem.signal() }
        if sem.wait(timeout: .now() + 20) == .timedOut { throw KVMError.io("TLS receive timeout") }
        if let d = chunk, !d.isEmpty { buf += d; return }
        if let e = err { throw KVMError.io("TLS receive: \(e)") }
        if eof { throw KVMError.io("TLS closed by device") }
    }

    func readLine() throws -> String {
        while true {
            if let i = buf.firstIndex(of: 0x0A) {
                let line = String(decoding: buf[0..<i], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                buf.removeFirst(i + 1); return line
            }
            try more()
        }
    }

    func read(_ n: Int) throws -> [UInt8] {
        while buf.count < n { try more() }
        defer { buf.removeFirst(n) }
        return Array(buf[0..<n])
    }

    func close() { conn.cancel() }
}

// MARK: - session

final class KVMSession {
    var onFrame: ((AspeedDecoder) -> Void)?
    var onStatus: ((String) -> Void)?
    var onResolution: ((Int, Int) -> Void)?
    var onMedia: ((VirtualMedia.State) -> Void)?

    private let port: UInt16
    private var fd: Int32 = -1
    private let sendLock = NSLock()
    private var ex: ExCipher!
    private var aesKey: [UInt8] = []
    private var dr: DrReceiver?
    private var pending: [UInt8] = []  // session bytes that arrived inside the last TLS response
    private var running = true
    let decoder = AspeedDecoder()
    private(set) var remoteW = 0, remoteH = 0
    private var rate = 0, firstRequest = true, noSignal = false
    /// Mode reports (~1/s) since the last video request. Like the vendor client (af.java, aa >= 3), re-request
    /// video on every 4th unchanged report: after a mode switch (e.g. in the BIOS) the device can send one frame
    /// and then stall until it gets a new request.
    private var reportsSinceRequest = 0
    private var vm = VirtualMedia(), image: FileHandle?, imageName = ""
    private(set) var mediaReads = 0  // read requests served since the last mount (for --snapshot --mount)
    private let vmLock = NSLock()  // vm/image: device messages on the session thread, mount/unmount from the UI

    private static let hello = Array("QVRFTiBDQU5BREEgVEVDSE5PTE9HSUVT".utf8) + [1, 0, 0, 0x3C]
    private static let serial = Array("8B5UM7030FEYKMPE2B32".utf8)
    // USB mode credentials hard-coded in the vendor client.
    private static let user = Array("administrator".utf8), password = Array("password".utf8)

    init(port: UInt16) { self.port = port }

    func start() {
        Thread { [self] in
            do { try run() } catch { if running { onStatus?(String(format: L("Disconnected: %@"), "\(error)")) } }
            stop()
        }.start()
    }

    func stop() {
        running = false
        if fd >= 0 { Darwin.shutdown(fd, SHUT_RDWR); Darwin.close(fd); fd = -1 }
    }

    // MARK: login (TLS)

    private static func tlv(_ tag: UInt8, _ v: [UInt8]) -> [UInt8] { [tag] + v + (tag < 3 ? [0] : []) }

    private func post(_ t: SyncTLS, _ plain: [UInt8]) throws {
        let o = OBF.encode(plain)
        let body = [UInt8(o.count & 0xFF), UInt8(o.count >> 8)] + o
        let hdr = "POST /KVMIP?null HTTP/1.1\r\nContent-Type: application/x\r\nUser-Agent: CP0108 Java Client\r\n127.0.0.1\r\n"
            + "Content-Length: \(body.count)\r\nConnection: Keep-Alive\r\nCache-Control: no-cache\r\n\r\n"
        try t.send(Array(hdr.utf8) + body)
    }

    /// Returns the decoded blob and whatever follows it in the body (start of the session stream).
    private func response(_ t: SyncTLS) throws -> ([UInt8], [UInt8]) {
        var length = 0
        while true {
            let line = try t.readLine()
            if line.isEmpty { break }
            if line.hasPrefix("HTTP/"), !line.contains("200") { throw KVMError.protocolError("login: \(line)") }
            if line.lowercased().hasPrefix("content-length:") { length = Int(line.split(separator: ":")[1].trimmingCharacters(in: .whitespaces)) ?? 0 }
        }
        let body = try t.read(length)
        guard body.count >= 2 else { throw KVMError.protocolError("login: empty body") }
        let n = Int(body[0]) | Int(body[1]) << 8
        guard body.count >= 2 + n, let plain = OBF.decode(Array(body[2..<(2 + n)])) else { throw KVMError.protocolError("login: bad blob") }
        return (plain, Array(body[(2 + n)...]))
    }

    private func login() throws {
        let t = try SyncTLS(port: port)
        defer { t.close() }
        try post(t, Self.hello)
        let (blob1, _) = try response(t)
        guard let key = ServerKey(blob1: blob1) else { throw KVMError.protocolError("login: bad server key") }
        let creds: [UInt8] = [0x00, 0xFF] + Self.tlv(1, Self.user) + Self.tlv(2, Self.password) + Self.tlv(3, [127, 0, 0, 1])
            + Self.tlv(4, [0, 0, 0, 0, 0, 0]) + Self.tlv(5, Self.serial) + Self.tlv(6, [0x00, 0x03]) + [0]
        try post(t, key.encrypt(creds))
        let (blob2, left) = try response(t)
        guard blob2.count >= 128 else { throw KVMError.protocolError("login: short key blob") }
        let keys = key.sessionKeys(blob2)
        ex = ExCipher(keys); aesKey = keys.aes
        pending = left
    }

    // MARK: socket I/O

    private func connectPlain() throws {
        fd = socket(AF_INET, SOCK_STREAM, 0)
        var a = sockaddr_in(); a.sin_family = sa_family_t(AF_INET); a.sin_port = port.bigEndian; a.sin_addr.s_addr = inet_addr("127.0.0.1")
        let r = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        if r != 0 { throw KVMError.io("connect: \(String(cString: strerror(errno)))") }
        var one: Int32 = 1
        setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))
    }

    private var rbuf = [UInt8](repeating: 0, count: 65536)
    private func recv(_ n: Int) throws -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(n)
        let take = min(n, pending.count)
        if take > 0 { out += pending[0..<take]; pending.removeFirst(take) }
        while out.count < n {
            let r = rbuf.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, min(n - out.count, $0.count)) }
            if r <= 0 { throw KVMError.io("session closed") }
            out += rbuf[0..<r]
        }
        return out
    }

    private func send(_ d: [UInt8]) {
        sendLock.lock(); defer { sendLock.unlock() }
        guard fd >= 0 else { return }
        var off = 0
        while off < d.count {
            let r = d[off...].withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
            if r <= 0 { return }
            off += r
        }
    }

    // MARK: outbound messages

    /// Capture origin reported by the device (type-6 mode header bytes 4..7), echoed back in requests.
    /// Note: shifting it does not move the picture on the CV211; use autoSync() instead.
    private var originX = 0, originY = 0

    private func videoRequest() {
        func le16(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF)] }
        var b: [UInt8] = [0x56, 0x0E, 0, 2] + le16(remoteH) + le16(originY) + le16(remoteW) + le16(originX) + le16(75) + le16(rate)
        b += le16(firstRequest ? 0x80 : 0) + [10, 0, 0x58, 0x45, 0, 0] + le16(0) + le16(1) + [3, 0]
        firstRequest = false
        reportsSinceRequest = 0
        send([30, 0x60] + b)
    }

    /// Vendor "Video Auto-Sync": the device re-measures the VGA timing/position for the current mode.
    func autoSync() {
        guard remoteW > 0 else { return }
        send([4, 0x20, UInt8(remoteW & 0xFF), UInt8(remoteW >> 8), UInt8(remoteH & 0xFF), UInt8(remoteH >> 8)])
    }

    private func sessionStart() {
        let off = TimeZone.current.secondsFromGMT() / 60
        var tz0: UInt8 = 0x80 | (TimeZone.current.isDaylightSavingTime() ? 0x40 : 0) | (off < 0 ? 0x20 : 0)
        tz0 |= UInt8((abs(off) >> 8) & 0x1F)
        let now = UInt32(Date().timeIntervalSince1970)
        send([0x10, 0xD0, 0x00, 0x0E, 0x20, tz0, UInt8(abs(off) & 0xFF), 0, 0,
              UInt8(now >> 24), UInt8(now >> 16 & 0xFF), UInt8(now >> 8 & 0xFF), UInt8(now & 0xFF), 0, 0, 0, 0, 0])
        send([4, 0, 0, 0x20, 0, 0])
        videoRequest()
        sendRaw(vm.hello())
    }

    /// Raw (type 0) message: 11-bit little-endian length, then the payload (which starts with the sub).
    private func sendRaw(_ m: [UInt8]) { send([UInt8(m.count & 0xFF), UInt8(m.count >> 8 & 0x07)] + m) }

    // MARK: virtual media (read-only ISO)

    var mediaState: VirtualMedia.State { vmLock.lock(); defer { vmLock.unlock() }; return vm.state }
    var mediaName: String { vmLock.lock(); defer { vmLock.unlock() }; return imageName }

    /// Presents `url` to the target as a read-only CD. False if the device is not ready yet or the file cannot be read.
    func mountImage(_ url: URL) -> Bool {
        guard let h = try? FileHandle(forReadingFrom: url), let size = try? h.seekToEnd() else { return false }
        vmLock.lock()
        let sectors = (Int(size) + VirtualMedia.sectorSize - 1) / VirtualMedia.sectorSize
        guard let m = vm.mount(sectors: sectors) else { vmLock.unlock(); try? h.close(); return false }
        image = h; imageName = url.lastPathComponent; mediaReads = 0
        vmLock.unlock()
        sendRaw(m)
        onMedia?(.mounting)
        return true
    }

    func unmountImage() {
        vmLock.lock()
        let m = vm.unmount()
        try? image?.close(); image = nil; imageName = ""
        vmLock.unlock()
        sendRaw(m)
        onMedia?(.idle)
    }

    private func media(_ p: [UInt8]) {
        vmLock.lock()
        let before = vm.state
        let replies = vm.handle(p) { [image] sector, count in
            guard let image, (try? image.seek(toOffset: UInt64(sector) * UInt64(VirtualMedia.sectorSize))) != nil else { return [] }
            return [UInt8](image.readData(ofLength: count * VirtualMedia.sectorSize))
        }
        let after = vm.state
        if !replies.isEmpty, p[2] == 1 { mediaReads += 1 }
        vmLock.unlock()
        replies.forEach(sendRaw)
        if after != before { onMedia?(after) }
    }

    private func rekey(_ kb: ArraySlice<UInt8>) {
        let b = Array(kb)
        let keys = SessionKeys(k1: Array(b[0..<8]), k2: Array(b[8..<16]), seed: [b[19], b[18], b[17], b[16]], aes: Array(b[20..<52]))
        sendLock.lock(); ex = ExCipher(keys); aesKey = keys.aes; sendLock.unlock()
    }

    private func bind(t1: [UInt8], t2: [UInt8]) {
        let inner: [UInt8] = [0x00, 0xFF] + Self.tlv(3, [127, 0, 0, 1]) + Self.tlv(4, [0, 0, 0, 0, 0, 0]) + Self.tlv(6, [0x00, 0x03]) + Self.tlv(8, Array(t2[0..<16]))
        sendLock.lock(); let enc = aesEncrypt(aesKey, ex.encrypt(inner)); sendLock.unlock()
        let o = OBF.encode(Self.hello + [0, 0, 0, 1] + t1 + enc)
        send([0xFF, 0xFF, 0xFF, 0xFF, UInt8(o.count & 0xFF), UInt8(o.count >> 8)] + o)
        Thread.sleep(forTimeInterval: 0.1)
    }

    /// One key event as PS/2 set 2 bytes (make or break).
    func sendScancodes(_ sc: [UInt8]) {
        guard ex != nil else { return }
        let plain: [UInt8] = [0xAA, 0x55, UInt8(sc.count & 0xFF), UInt8(sc.count >> 8)] + sc
        sendLock.lock(); let c = aesEncrypt(aesKey, ex.encrypt(plain)); sendLock.unlock()
        send([UInt8(c.count & 0xFF), 0x48 | UInt8((c.count >> 8) & 7)] + c)
    }

    private var mouseX = 0, mouseY = 0, buttons = 0
    private static let steps: [Int] = (1...122).filter { $0 <= 119 && $0 != 86 || $0 == 122 }.reversed()

    private static func pack12(_ x: Int, _ y: Int) -> [UInt8] { [UInt8(x & 0xFF), UInt8((x >> 8) & 0x0F) | UInt8((y & 0x0F) << 4), UInt8((y >> 4) & 0xFF)] }
    private func ps2(_ dx: Int, _ dy: Int, wheel: UInt8 = 0) -> [UInt8] {
        [UInt8((buttons | 0x08) & 0x3F) | (dy < 0 ? 0x20 : 0) | (dx < 0 ? 0x10 : 0), UInt8(truncatingIfNeeded: dx), UInt8(truncatingIfNeeded: dy), wheel]
    }
    private static func path(_ d: Int) -> [Int] {
        var left = abs(d), out: [Int] = []
        while left > 0 { let s = steps.first { $0 <= left }!; out.append(d < 0 ? -s : s); left -= s }
        return out
    }

    private var lastTarget = (x: 0, y: 0, px: 0, py: 0)
    /// Capability list from the device (raw sub 4/16): pointer homing, firmware version.
    private(set) var device = DeviceInfo(capabilities: [])

    /// Absolute pointer position in remote framebuffer coordinates (panel = view pixels, for the 0x56 trailer).
    /// The device gets the absolute 0x55 header plus PS/2 deltas for targets that only take a relative mouse.
    func mouseMove(x: Int, y: Int, panelX: Int, panelY: Int) {
        lastTarget = (x, y, panelX, panelY)
        let xs = Self.path(x - mouseX), ys = Self.path(mouseY - y)  // PS/2: +dy is up
        var deltas: [UInt8] = []
        for i in 0..<max(xs.count, ys.count) { deltas += ps2(i < xs.count ? xs[i] : 0, i < ys.count ? ys[i] : 0) }
        mouseX = x; mouseY = y
        // one message holds at most 254 payload bytes: split long paths, header first, trailer last
        var msgs: [[UInt8]] = [[0x55] + Self.pack12(x, y)]
        for d in stride(from: 0, to: deltas.count, by: 4) {
            if msgs[msgs.count - 1].count + 4 > 250 { msgs.append([]) }
            msgs[msgs.count - 1] += deltas[d..<(d + 4)]
        }
        if msgs[msgs.count - 1].count + 4 > 254 { msgs.append([]) }
        msgs[msgs.count - 1] += [0x56] + Self.pack12(panelX, panelY)
        for m in msgs { send([UInt8(m.count), 0x50] + m) }
    }

    /// Vendor "Adjust Mouse" / mouse sync: re-homes the target pointer to the top-left corner, then moves
    /// it back to where the local cursor is. Fixes drift on targets that only take relative mouse input.
    func mouseSync() {
        if device.canHomeMouse {
            send([4, 0x50, 0x60, 0, 0, 0])
        } else {
            send([72, 0x50] + [[UInt8]](repeating: [0x18, 0x81, 0x7F, 0x00], count: 18).flatMap { $0 })  // 18x (-127,+127)
        }
        mouseX = 0; mouseY = 0
        mouseMove(x: lastTarget.x, y: lastTarget.y, panelX: lastTarget.px, panelY: lastTarget.py)
    }

    func mouseButton(_ bit: Int, down: Bool) {
        if down { buttons |= bit } else { buttons &= ~bit }
        send([4, 0x50, UInt8((buttons | 8) & 0x3F), 0, 0, 0])
    }

    func mouseWheel(down: Bool) { send([4, 0x50, 0x08, 0, 0, down ? 0x01 : 0x0F]) }

    func windowSize(panelW: Int, panelH: Int) {
        guard remoteW > 0 else { return }
        send([8, 0x50, 0x50] + Self.pack12(panelW, panelH) + [0x51] + Self.pack12(remoteW, remoteH))
    }

    // MARK: inbound loop

    private func run() throws {
        onStatus?(L("Logging in…"))
        try login()
        try connectPlain()
        onStatus?(L("Connecting…"))
        var frame: [UInt8] = [], frames = 0
        while running {
            let h = try recv(2)
            let type = Int(h[1] >> 4), enc = h[1] & 0x08 != 0
            let len = (Int(h[1] & (type == 4 ? 3 : 7)) << 8) | Int(h[0])
            if type == 4 && h[1] & 0x04 != 0 {  // video stream: sub-header + params are not counted in len
                let sub = try recv(1)[0]
                _ = try recv(Int(sub >> 4))
                let data = try recv(len)
                switch sub & 0x0F {
                case 2: frame = data
                case 3: frame += data
                case 4:
                    frame += data
                    if frames == 0 { send([2, 0x60, 0x50, 0x0E]) }  // start frame mode
                    send([2, 0x60, 0x51, 0x0E])                      // ack: next frame please
                    frames += 1
                    if decoder.decode(frame) { onFrame?(decoder) }
                default: break
                }
                continue
            }
            let extra = type == 6 ? try recv(10) : (type == 2 && len == 0 ? try recv(8) : [])
            var p = try recv(len)
            if enc {
                guard let a = aesDecrypt(aesKey, p) else { continue }
                sendLock.lock(); p = ex.decrypt(a); sendLock.unlock()
            }
            switch type {
            case 0: try raw(p)
            case 6: mode(extra)
            case 2: videoRequest()  // video reset
            default: break          // 7: keyboard LEDs, others unused
            }
        }
    }

    private func mode(_ m: [UInt8]) {
        let w = Int(m[0]) | Int(m[1]) << 8, h = Int(m[2]) | Int(m[3]) << 8, r = Int(m[8])
        originX = Int(Int16(bitPattern: UInt16(m[4]) | UInt16(m[5]) << 8))
        originY = Int(Int16(bitPattern: UInt16(m[6]) | UInt16(m[7]) << 8))
        if r == 0 {  // no signal: forget the rate so the same mode coming back re-requests video
            if !noSignal { noSignal = true; rate = 0; onStatus?(L("No signal")) }
            return
        }
        noSignal = false
        guard r != 255, w > 0, h > 0 else { return }
        if w == remoteW, h == remoteH, r == rate {  // unchanged; m[9] != 0 skips the watchdog, as in the vendor client
            if m[9] == 0 { reportsSinceRequest += 1; if reportsSinceRequest > 3 { videoRequest() } }
            return
        }
        remoteW = w; remoteH = h; rate = r
        decoder.resize(w, h)
        onResolution?(w, h)
        onStatus?("\(w)×\(h) @\(r)Hz")
        videoRequest()
    }

    private func raw(_ p: [UInt8]) throws {
        guard p.count >= 2 else { return }
        let sub = Int(p[0]) << 8 | Int(p[1])
        switch sub {
        case 10:  // login result
            guard p.count >= 6 else { return }
            let code = Int32(bitPattern: UInt32(p[2]) << 24 | UInt32(p[3]) << 16 | UInt32(p[4]) << 8 | UInt32(p[5]))
            if code < 0 { throw KVMError.protocolError(String(format: L("Login failed: %@"), String(decoding: p[6...], as: UTF8.self))) }
            if code == 0x0100_003E {
                rekey(p[6..<134])
            } else if code == 0x0100_003C || code == 0x0100_003D {
                var o = 6 + 12
                let drBlob = Array(p[o..<(o + 256)]); o += 256
                let t1 = Array(p[o..<(o + 32)]); o += 32
                rekey(p[o..<(o + 256)]); o += 256
                let t2 = Array(p[o..<(o + 32)])
                bind(t1: t1, t2: t2)
                dr = DrReceiver(blob: drBlob, aesKey: aesKey)
            } else { return }
            sessionStart()
        case 4:  // device info; sub-sub 16 = capability list of (id, value) byte pairs, 0-terminated
            guard p.count >= 6, Int(p[2]) << 8 | Int(p[3]) == 16 else { return }
            device = DeviceInfo(capabilities: p[6...])
            FileHandle.standardError.write(Data("firmware: \(device.firmware ?? "?") build \(device.buildDate ?? "?")\n".utf8))
        case 7:  // virtual media
            media(p)
        case 11:  // channel-encrypted message: decrypt and feed back into the stream
            guard p.count >= 4, dr != nil, let d = dr!.decrypt(flags: Int(p[2]) << 8 | Int(p[3]), Array(p[4...])) else { return }
            pending = d + pending
        default: break
        }
    }
}
