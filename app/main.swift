// CV211 KVM viewer: native macOS client for the ATEN CV211/CV211CP USB laptop KVM.
import AppKit
import Carbon.HIToolbox
import ImageIO
import UniformTypeIdentifiers

/// Localized UI string; English is the key, translations live in <lang>.lproj/Localizable.strings.
func L(_ key: String) -> String { NSLocalizedString(key, comment: "") }

func makeImage(_ d: AspeedDecoder) -> CGImage? {
    let data = d.pixels.withUnsafeBufferPointer { Data(buffer: $0) } as CFData
    guard let provider = CGDataProvider(data: data) else { return nil }
    return CGImage(width: d.width, height: d.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: d.width * 4,
                   space: CGColorSpaceCreateDeviceRGB(),
                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                   provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
}

// MARK: - bridge process

let logURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/CV211 KVM.log")

/// Appends to ~/Library/Logs/CV211 KVM.log (bridge stderr + session status), truncated at 1 MB.
func logHandle() -> FileHandle {
    let fm = FileManager.default
    if let size = (try? fm.attributesOfItem(atPath: logURL.path))?[.size] as? Int, size > 1_000_000 { try? fm.removeItem(at: logURL) }
    if !fm.fileExists(atPath: logURL.path) { fm.createFile(atPath: logURL.path, contents: nil) }
    let h = FileHandle(forWritingAtPath: logURL.path)!
    h.seekToEndOfFile()
    return h
}

enum Setup {
    /// Starts kvmbridge (unprivileged USB <-> localhost tunnel) on a free port.
    static func startBridge() throws -> (Process, UInt16) {
        let s = socket(AF_INET, SOCK_STREAM, 0)
        var a = sockaddr_in(); a.sin_family = sa_family_t(AF_INET); a.sin_addr.s_addr = inet_addr("127.0.0.1")
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, len); getsockname(s, $0, &len) } }
        let port = UInt16(bigEndian: a.sin_port)
        close(s)

        let p = Process()
        p.executableURL = Bundle.main.url(forAuxiliaryExecutable: "kvmbridge")
        p.arguments = [String(port)]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = logHandle()
        try p.run()
        // wait for "READY" so the session does not race the bind
        var seen = ""
        let deadline = Date().addingTimeInterval(5)
        while !seen.contains("READY"), Date() < deadline, p.isRunning {
            seen += String(decoding: out.fileHandleForReading.availableData, as: UTF8.self)
        }
        guard seen.contains("READY") else { p.terminate(); throw KVMError.io(String(format: L("kvmbridge did not start (log: %@)"), logURL.path)) }
        return (p, port)
    }
}

// MARK: - view

final class KVMView: NSView {
    var session: KVMSession?
    private var pressed: Set<Int> = []
    private var lastPanel = NSSize.zero

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.contentsGravity = .resizeAspect
        layer?.magnificationFilter = .linear
    }
    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    func show(_ img: CGImage) { layer?.contents = img }

    override func layout() {
        super.layout()
        if lastPanel != bounds.size { lastPanel = bounds.size; session?.windowSize(panelW: Int(bounds.width), panelH: Int(bounds.height)) }
    }

    // MARK: keyboard

    private func key(_ code: Int, down: Bool) {
        guard let m = Keymap.make[code] else { return }
        if down { guard !pressed.contains(code) else { return }; pressed.insert(code) }  // target generates repeat
        else { guard pressed.remove(code) != nil else { return } }
        session?.sendScancodes(down ? m : Keymap.breakCode(m))
    }

    override func keyDown(with e: NSEvent) { key(Int(e.keyCode), down: true) }
    override func keyUp(with e: NSEvent) { key(Int(e.keyCode), down: false) }
    override func flagsChanged(with e: NSEvent) {
        let code = Int(e.keyCode)
        let flag: NSEvent.ModifierFlags? = [kVK_Shift: .shift, kVK_RightShift: .shift, kVK_Control: .control, kVK_RightControl: .control,
                                            kVK_Option: .option, kVK_RightOption: .option, kVK_Command: .command, kVK_RightCommand: .command,
                                            kVK_CapsLock: .capsLock][code]
        guard let f = flag else { return }
        if code == kVK_CapsLock { key(code, down: true); key(code, down: false); return }  // macOS reports lock state, not key state
        key(code, down: e.modifierFlags.contains(f) && !pressed.contains(code))
    }

    func releaseAll() { for c in pressed { key(c, down: false) } }

    // MARK: mouse

    /// Maps a view point into remote framebuffer coordinates (aspect-fit, y down).
    private func remote(_ e: NSEvent) -> (Int, Int, Int, Int)? {
        guard let s = session, s.remoteW > 0 else { return nil }
        let p = convert(e.locationInWindow, from: nil)
        let scale = min(bounds.width / CGFloat(s.remoteW), bounds.height / CGFloat(s.remoteH))
        let w = CGFloat(s.remoteW) * scale, h = CGFloat(s.remoteH) * scale
        let ox = (bounds.width - w) / 2, oy = (bounds.height - h) / 2
        let x = Int(((p.x - ox) / scale).rounded(.down)), y = Int(((bounds.height - p.y - oy) / scale).rounded(.down))
        return (max(0, min(s.remoteW - 1, x)), max(0, min(s.remoteH - 1, y)), Int(p.x), Int(bounds.height - p.y))
    }
    private func move(_ e: NSEvent) { if let (x, y, px, py) = remote(e) { session?.mouseMove(x: x, y: y, panelX: px, panelY: py) } }

    override func mouseMoved(with e: NSEvent) { move(e) }
    override func mouseDragged(with e: NSEvent) { move(e) }
    override func rightMouseDragged(with e: NSEvent) { move(e) }
    override func otherMouseDragged(with e: NSEvent) { move(e) }
    override func mouseDown(with e: NSEvent) { move(e); session?.mouseButton(1, down: true) }
    override func mouseUp(with e: NSEvent) { session?.mouseButton(1, down: false) }
    override func rightMouseDown(with e: NSEvent) { move(e); session?.mouseButton(2, down: true) }
    override func rightMouseUp(with e: NSEvent) { session?.mouseButton(2, down: false) }
    override func otherMouseDown(with e: NSEvent) { session?.mouseButton(4, down: true) }
    override func otherMouseUp(with e: NSEvent) { session?.mouseButton(4, down: false) }
    override func scrollWheel(with e: NSEvent) {
        let d = e.hasPreciseScrollingDeltas ? e.scrollingDeltaY / 10 : e.scrollingDeltaY
        guard abs(d) >= 1 else { return }
        for _ in 0..<min(5, Int(abs(d))) { session?.mouseWheel(down: d < 0) }
    }
}

// MARK: - app

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation {
    var window: NSWindow!
    let view = KVMView(frame: NSRect(x: 0, y: 0, width: 1024, height: 768))
    var bridge: Process?
    var session: KVMSession?
    var presenting = false

    func applicationDidFinishLaunching(_ n: Notification) {
        buildMenu()
        window = NSWindow(contentRect: view.frame, styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "CV211 KVM"
        window.contentView = view
        window.delegate = self
        window.contentAspectRatio = NSSize(width: 4, height: 3)
        window.center()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(view)
        NSApp.activate(ignoringOtherApps: true)
        connect()
    }

    func buildMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem(); main.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: L("About CV211 KVM"), action: #selector(about), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: L("Hide CV211 KVM"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: L("Quit CV211 KVM"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        let kItem = NSMenuItem(); main.addItem(kItem)
        let k = NSMenu(title: L("Keyboard"))
        k.addItem(withTitle: L("Virtual Keyboard"), action: #selector(toggleKeyboard), keyEquivalent: "k")
        k.addItem(withTitle: L("Send Ctrl+Alt+Del"), action: #selector(ctrlAltDel), keyEquivalent: "")
        k.addItem(withTitle: L("Mouse Sync"), action: #selector(mouseSync), keyEquivalent: "m")
        k.addItem(withTitle: L("Reconnect"), action: #selector(reconnect), keyEquivalent: "r")
        kItem.submenu = k
        let vItem = NSMenuItem(); main.addItem(vItem)
        let v = NSMenu(title: L("Video"))
        v.addItem(withTitle: L("Auto Sync"), action: #selector(autoSync), keyEquivalent: "u")
        vItem.submenu = v
        let mItem = NSMenuItem(); main.addItem(mItem)
        let m = NSMenu(title: L("Media"))
        m.addItem(withTitle: L("Mount ISO Image…"), action: #selector(mountImage), keyEquivalent: "")
        m.addItem(withTitle: L("Unmount"), action: #selector(unmountImage), keyEquivalent: "")
        mItem.submenu = m
        let hItem = NSMenuItem(); main.addItem(hItem)
        let h = NSMenu(title: L("Help"))
        h.addItem(withTitle: L("CV211 KVM Help"), action: #selector(showHelp), keyEquivalent: "?")
        h.addItem(withTitle: L("Show Log File"), action: #selector(showLog), keyEquivalent: "")
        hItem.submenu = h
        NSApp.helpMenu = h
        NSApp.mainMenu = main
    }

    func status(_ s: String) { DispatchQueue.main.async { self.window.title = "CV211 KVM — \(s)" } }

    func connect() {
        do {
            let (p, port) = try Setup.startBridge()
            bridge = p
            let s = KVMSession(port: port)
            s.onStatus = { [weak self] in self?.status($0) }
            window.subtitle = ""
            s.onMedia = { [weak self, weak s] st in
                let name = s?.mediaName ?? ""
                DispatchQueue.main.async {
                    self?.window.subtitle = switch st {
                    case .idle: ""
                    case .mounting: String(format: L("Mounting %@…"), name)
                    case .mounted: String(format: L("Mounted: %@"), name)
                    }
                }
            }
            s.onResolution = { [weak self] w, h in
                DispatchQueue.main.async { self?.window.contentAspectRatio = NSSize(width: w, height: h) }
            }
            s.onFrame = { [weak self] d in
                guard let self, !self.presenting, let img = makeImage(d) else { return }
                self.presenting = true
                DispatchQueue.main.async { self.view.show(img); self.presenting = false }
            }
            view.session = s
            session = s
            s.start()
        } catch {
            status("\(error)")
        }
    }

    @objc func reconnect() {
        view.releaseAll()
        session?.stop(); bridge?.terminate(); bridge?.waitUntilExit()
        connect()
    }

    @objc func about() {
        var text = ""
        if let fw = session?.device.firmware { text = String(format: L("CV211 firmware: %@"), fw + (session?.device.buildDate.map { " (\($0))" } ?? "")) + "\n\n" }
        let credits = NSAttributedString(string: text + L("Unofficial client. Not affiliated with or endorsed by ATEN International Co., Ltd. ATEN and CV211 are trademarks of their respective owners."),
                                         attributes: [.font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize), .foregroundColor: NSColor.secondaryLabelColor])
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Bundled HTML help, in the user's language (en.lproj / ja.lproj).
    @objc func showHelp() {
        if let url = Bundle.main.url(forResource: "Help", withExtension: "html") { NSWorkspace.shared.open(url) }
    }

    @objc func showLog() {
        if !FileManager.default.fileExists(atPath: logURL.path) { FileManager.default.createFile(atPath: logURL.path, contents: nil) }
        NSWorkspace.shared.open(logURL)
    }

    @objc func ctrlAltDel() { session?.sendScancodes(Keymap.ctrlAltDel) }
    @objc func mouseSync() { session?.mouseSync() }

    lazy var keyboard = KeyboardPanel { [weak self] in self?.session?.sendScancodes($0) }
    /// Menu toggle; the check mark follows the panel (also when closed with its own close button).
    @objc func toggleKeyboard() {
        if keyboard.isVisible { keyboard.orderOut(nil); return }
        if !keyboardPlaced {  // first show: park it under the KVM window
            keyboard.setFrameTopLeftPoint(NSPoint(x: window.frame.minX, y: window.frame.minY - 8))
            keyboardPlaced = true
        }
        keyboard.orderFront(nil)
    }
    private var keyboardPlaced = false

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(toggleKeyboard) { item.state = keyboard.isVisible ? .on : .off }
        if item.action == #selector(mountImage) { return session?.mediaState == .idle }
        if item.action == #selector(unmountImage) { return session.map { $0.mediaState != .idle } ?? false }
        return true
    }

    /// Virtual media: present an ISO image to the target as a read-only CD.
    @objc func mountImage() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [UTType(filenameExtension: "iso")].compactMap { $0 }
        p.message = L("Choose an ISO image to present to the target as a read-only CD.")
        guard p.runModal() == .OK, let url = p.url, let s = session else { return }
        if !s.mountImage(url) {
            let a = NSAlert()
            a.messageText = L("Cannot mount the image")
            a.informativeText = L("The device is not ready for virtual media yet, or the file cannot be read. Try again in a few seconds.")
            a.runModal()
        }
    }
    @objc func unmountImage() { session?.unmountImage() }
    @objc func autoSync() {
        guard let s = session else { return }
        s.autoSync(); status(L("Auto syncing…"))
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { self.status("\(s.remoteW)×\(s.remoteH)") }
    }
    func windowDidResignKey(_ n: Notification) { view.releaseAll() }
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ n: Notification) {
        view.releaseAll()
        session?.stop()
        bridge?.terminate(); bridge?.waitUntilExit()  // bridge returns the device to mass-storage mode -> disk restored
    }
}

// MARK: - headless self-check: connect, decode one frame, write PNG

func snapshot(_ path: String) -> Never {
    do {
        let (bridge, port) = try Setup.startBridge()
        let s = KVMSession(port: port)
        let done = DispatchSemaphore(value: 0)
        var frames = 0
        var lastStatus = "", woke = false
        s.onStatus = { st in
            if st != lastStatus { FileHandle.standardError.write(Data("status: \(st)\n".utf8)); lastStatus = st }
            if st == L("No signal"), !woke { woke = true; s.sendScancodes([0x12]); s.sendScancodes([0xF0, 0x12]) }  // wake a blanked screen
        }
        let autosync = CommandLine.arguments.contains("--autosync")
        let start = Date()
        var syncAt: Date?, saved = false
        s.onFrame = { d in
            frames += 1
            if frames == 10, autosync { s.autoSync(); syncAt = Date() }
            if frames == 5, let i = CommandLine.arguments.firstIndex(of: "--mount"), i + 1 < CommandLine.arguments.count {
                DispatchQueue.global().async {
                    Thread.sleep(forTimeInterval: 2)  // let the device answer the virtual media hello
                    let ok = s.mountImage(URL(fileURLWithPath: CommandLine.arguments[i + 1]))
                    FileHandle.standardError.write(Data("mount: \(ok ? "sent" : "refused")\n".utf8))
                    Thread.sleep(forTimeInterval: 20)
                    FileHandle.standardError.write(Data("mount: state \(s.mediaState), \(s.mediaReads) read requests\n".utf8))
                    s.unmountImage()
                }
            }
            if frames == 5, CommandLine.arguments.contains("--mousesync") { s.mouseMove(x: 500, y: 400, panelX: 500, panelY: 400); s.mouseSync() }
            if autosync, frames % 20 == 0 { FileHandle.standardError.write(Data("frames \(frames)\n".utf8)) }
            guard autosync ? (syncAt.map { Date().timeIntervalSince($0) > 5 } ?? false) && !saved : (CommandLine.arguments.contains("--mount") ? frames > 5 && Date().timeIntervalSince(start) > 30 : frames == 30), !saved, let img = makeImage(d),
                  let dst = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
            CGImageDestinationAddImage(dst, img, nil)
            CGImageDestinationFinalize(dst)
            saved = true
            done.signal()
        }
        s.start()
        let ok = done.wait(timeout: .now() + 60) == .success
        s.stop(); bridge.terminate(); bridge.waitUntilExit()
        print(ok ? "snapshot written: \(path) (\(s.remoteW)x\(s.remoteH))" : "snapshot failed")
        exit(ok ? 0 : 1)
    } catch {
        print("error: \(error)"); exit(1)
    }
}

if let i = CommandLine.arguments.firstIndex(of: "--snapshot"), i + 1 < CommandLine.arguments.count {
    snapshot(CommandLine.arguments[i + 1])
}
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
