// On-screen PC keyboard: sends keys macOS keeps for itself or that a Mac keyboard lacks
// (Win, F-keys, PrintScreen, Pause, Alt+Tab, ...). Modifier keys latch until the next key.
import AppKit

final class KeyboardPanel: NSPanel {
    private struct Key {
        let label: String, make: [UInt8], width: CGFloat, modifier: Bool
        init(_ label: String, _ make: [UInt8], _ width: CGFloat = 1, modifier: Bool = false) {
            self.label = label; self.make = make; self.width = width; self.modifier = modifier
        }
    }

    // PS/2 Set 2 make codes (= physical key positions). Empty make = spacer.
    private static let functionRow: [Key] = [
        Key("Esc", [0x76]), Key("", [], 0.5),
        Key("F1", [0x05]), Key("F2", [0x06]), Key("F3", [0x04]), Key("F4", [0x0C]), Key("", [], 0.5),
        Key("F5", [0x03]), Key("F6", [0x0B]), Key("F7", [0x83]), Key("F8", [0x0A]), Key("", [], 0.5),
        Key("F9", [0x01]), Key("F10", [0x09]), Key("F11", [0x78]), Key("F12", [0x07]), Key("", [], 0.5),
        Key("PrtSc", [0xE0, 0x7C]), Key("ScrLk", [0x7E]), Key("Pause", pause)]
    private static let nav1: [Key] = [Key("", [], 0.5), Key("Ins", [0xE0, 0x70]), Key("Home", [0xE0, 0x6C]), Key("PgUp", [0xE0, 0x7D])]
    private static let nav2: [Key] = [Key("", [], 0.5), Key("Del", [0xE0, 0x71]), Key("End", [0xE0, 0x69]), Key("PgDn", [0xE0, 0x7A])]
    private static let up: [Key] = [Key("", [], 1.5), Key("↑", [0xE0, 0x75]), Key("", [], 1)]
    private static let arrows: [Key] = [Key("", [], 0.5), Key("←", [0xE0, 0x6B]), Key("↓", [0xE0, 0x72]), Key("→", [0xE0, 0x74])]
    private static func letters(_ s: String, _ codes: [UInt8]) -> [Key] { zip(s, codes).map { Key(String($0), [$1]) } }

    private static let us: [[Key]] = [
        functionRow,
        [Key("`", [0x0E])] + letters("1234567890", [0x16, 0x1E, 0x26, 0x25, 0x2E, 0x36, 0x3D, 0x3E, 0x46, 0x45])
            + [Key("-", [0x4E]), Key("=", [0x55]), Key("Back", [0x66], 2)] + nav1,
        [Key("Tab", [0x0D], 1.5)] + letters("QWERTYUIOP", [0x15, 0x1D, 0x24, 0x2D, 0x2C, 0x35, 0x3C, 0x43, 0x44, 0x4D])
            + [Key("[", [0x54]), Key("]", [0x5B]), Key("\\", [0x5D], 1.5)] + nav2,
        [Key("Caps", [0x58], 1.75)] + letters("ASDFGHJKL", [0x1C, 0x1B, 0x23, 0x2B, 0x34, 0x33, 0x3B, 0x42, 0x4B])
            + [Key(";", [0x4C]), Key("'", [0x52]), Key("Enter", [0x5A], 2.25), Key("", [], 3.5)],
        [Key("Shift", [0x12], 2.25, modifier: true)] + letters("ZXCVBNM", [0x1A, 0x22, 0x21, 0x2A, 0x32, 0x31, 0x3A])
            + [Key(",", [0x41]), Key(".", [0x49]), Key("/", [0x4A]), Key("Shift", [0x59], 2.75, modifier: true)] + up,
        [Key("Ctrl", [0x14], 1.25, modifier: true), Key("Win", [0xE0, 0x1F], 1.25, modifier: true),
         Key("Alt", [0x11], 1.25, modifier: true), Key("Space", [0x29], 6.25), Key("Alt", [0xE0, 0x11], 1.25, modifier: true),
         Key("Win", [0xE0, 0x27], 1.25, modifier: true), Key("Menu", [0xE0, 0x2F], 1.25),
         Key("Ctrl", [0xE0, 0x14], 1.25, modifier: true)] + arrows,
    ]

    // JIS 109: same scancodes for shared positions, JIS legends, plus 半角/全角, ¥, ろ, 無変換, 変換, かな.
    private static let jis: [[Key]] = [
        functionRow,
        [Key("半/全", [0x0E])] + letters("1234567890", [0x16, 0x1E, 0x26, 0x25, 0x2E, 0x36, 0x3D, 0x3E, 0x46, 0x45])
            + [Key("-", [0x4E]), Key("^", [0x55]), Key("¥", [0x6A]), Key("Back", [0x66])] + nav1,
        [Key("Tab", [0x0D], 1.5)] + letters("QWERTYUIOP", [0x15, 0x1D, 0x24, 0x2D, 0x2C, 0x35, 0x3C, 0x43, 0x44, 0x4D])
            + [Key("@", [0x54]), Key("[", [0x5B]), Key("Enter", [0x5A], 1.5)] + nav2,
        [Key("英数", [0x58], 1.75)] + letters("ASDFGHJKL", [0x1C, 0x1B, 0x23, 0x2B, 0x34, 0x33, 0x3B, 0x42, 0x4B])
            + [Key(";", [0x4C]), Key(":", [0x52]), Key("]", [0x5D]), Key("Enter", [0x5A], 1.25), Key("", [], 3.5)],
        [Key("Shift", [0x12], 2.25, modifier: true)] + letters("ZXCVBNM", [0x1A, 0x22, 0x21, 0x2A, 0x32, 0x31, 0x3A])
            + [Key(",", [0x41]), Key(".", [0x49]), Key("/", [0x4A]), Key("\\", [0x51]), Key("Shift", [0x59], 1.75, modifier: true)] + up,
        [Key("Ctrl", [0x14], 1.25, modifier: true), Key("Win", [0xE0, 0x1F], 1.25, modifier: true),
         Key("Alt", [0x11], 1.25, modifier: true), Key("無変換", [0x67], 1.25), Key("Space", [0x29], 3.75),
         Key("変換", [0x64], 1.25), Key("かな", [0x13], 1.25), Key("Alt", [0xE0, 0x11], 1.25, modifier: true),
         Key("Menu", [0xE0, 0x2F], 1.25), Key("Ctrl", [0xE0, 0x14], 1.25, modifier: true)] + arrows,
    ]
    /// Pause has no break code: the whole make+break sequence is sent as one make.
    private static let pause: [UInt8] = [0xE1, 0x14, 0x77, 0xE1, 0xF0, 0x14, 0xF0, 0x77]

    /// Numeric keypad, one entry per main-keyboard row 1...5 (tall + and Enter appear on both of their rows).
    private static let keypad: [[Key]] = [
        [Key("Num", [0x77]), Key("/", [0xE0, 0x4A]), Key("*", [0x7C]), Key("-", [0x7B])],
        [Key("7", [0x6C]), Key("8", [0x75]), Key("9", [0x7D]), Key("+", [0x79])],
        [Key("4", [0x6B]), Key("5", [0x73]), Key("6", [0x74]), Key("+", [0x79])],
        [Key("1", [0x69]), Key("2", [0x72]), Key("3", [0x7A]), Key("Ent", [0xE0, 0x5A])],
        [Key("0", [0x70], 2), Key(".", [0x71]), Key("Ent", [0xE0, 0x5A])],
    ]

    private static let combos: [(String, [[UInt8]])] = [
        ("Ctrl+Alt+Del", [[0x14], [0x11], [0xE0, 0x71]]),
        ("Ctrl+Shift+Esc", [[0x14], [0x12], [0x76]]),
        ("Alt+Tab", [[0x11], [0x0D]]),
        ("Alt+F4", [[0x11], [0x0C]]),
        ("Win+L", [[0xE0, 0x1F], [0x4B]]),
        ("Win+R", [[0xE0, 0x1F], [0x2D]]),
        ("NumLock", [[0x77]]),
    ]

    private let send: ([UInt8]) -> Void
    private var modifierButtons: [NSButton] = []
    private var actions: [NSButton: () -> Void] = [:]

    init(send: @escaping ([UInt8]) -> Void) {
        self.send = send
        super.init(contentRect: .zero, styleMask: [.titled, .closable, .utilityWindow, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        title = L("Virtual Keyboard")
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true  // clicks don't steal focus from the KVM window
        hidesOnDeactivate = false
        isReleasedWhenClosed = false

        build()
    }

    private static let numpadKey = "keyboardNumpad"
    private var showsNumpad: Bool {
        get { UserDefaults.standard.bool(forKey: Self.numpadKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.numpadKey) }
    }

    private static let layoutKey = "keyboardLayout"
    private var isJIS: Bool {
        get { UserDefaults.standard.string(forKey: Self.layoutKey) == "jis" }
        set { UserDefaults.standard.set(newValue ? "jis" : "us", forKey: Self.layoutKey) }
    }

    private func build() {
        modifierButtons = []; actions = [:]
        let unit: CGFloat = 46
        let rows = NSStackView()
        rows.orientation = .vertical; rows.alignment = .leading; rows.spacing = 4
        let picker = NSSegmentedControl(labels: ["US", "JIS"], trackingMode: .selectOne, target: self, action: #selector(layoutChanged(_:)))
        picker.selectedSegment = isJIS ? 1 : 0
        picker.controlSize = .small
        picker.refusesFirstResponder = true
        let numpad = NSButton(checkboxWithTitle: L("Numeric Keypad"), target: self, action: #selector(numpadChanged(_:)))
        numpad.state = showsNumpad ? .on : .off
        numpad.controlSize = .small
        numpad.refusesFirstResponder = true
        let header = NSStackView(views: [picker, numpad]); header.spacing = 16
        rows.addArrangedSubview(header)
        var layout = isJIS ? Self.jis : Self.us
        if showsNumpad { for i in 1...5 { layout[i] += [Key("", [], 0.5)] + Self.keypad[i - 1] } }
        for row in layout {
            let line = NSStackView(); line.spacing = 4
            for key in row {
                let w = key.width * unit + (key.width - 1) * 4
                if key.make.isEmpty {
                    let spacer = NSView(); spacer.widthAnchor.constraint(equalToConstant: max(0, w)).isActive = true
                    line.addArrangedSubview(spacer); continue
                }
                let b = button(key.label, width: w, toggle: key.modifier)
                if key.modifier { modifierButtons.append(b); b.identifier = NSUserInterfaceItemIdentifier(key.make.map { String($0) }.joined(separator: ",")) }
                else { actions[b] = { [unowned self] in tap(key.make) } }
                line.addArrangedSubview(b)
            }
            rows.addArrangedSubview(line)
        }
        let comboLine = NSStackView(); comboLine.spacing = 4
        for (label, keys) in Self.combos where !(showsNumpad && label == "NumLock") {  // keypad has its own
            let b = button(label, width: 0, toggle: false)
            actions[b] = { [unowned self] in combo(keys) }
            comboLine.addArrangedSubview(b)
        }
        rows.addArrangedSubview(comboLine)
        rows.edgeInsets = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        let topLeft = NSPoint(x: frame.minX, y: frame.maxY)
        contentView = rows
        setContentSize(rows.fittingSize)
        if frame.width > 0 { setFrameTopLeftPoint(topLeft) }  // keep the panel anchored when switching
    }

    @objc private func numpadChanged(_ b: NSButton) {
        showsNumpad = b.state == .on
        DispatchQueue.main.async { self.build() }
    }

    @objc private func layoutChanged(_ c: NSSegmentedControl) {
        isJIS = c.selectedSegment == 1
        DispatchQueue.main.async { self.build() }  // don't tear down the control inside its own action
    }

    private func button(_ title: String, width: CGFloat, toggle: Bool) -> NSButton {
        let b = NSButton(title: title, target: self, action: #selector(pressed(_:)))
        b.bezelStyle = .rounded
        b.controlSize = .small
        b.setButtonType(toggle ? .pushOnPushOff : .momentaryPushIn)
        b.refusesFirstResponder = true
        if width > 0 { b.widthAnchor.constraint(equalToConstant: width).isActive = true }
        return b
    }

    @objc private func pressed(_ b: NSButton) { actions[b]?() }

    private var latched: [[UInt8]] {
        modifierButtons.filter { $0.state == .on }.compactMap { $0.identifier?.rawValue.split(separator: ",").compactMap { UInt8($0) } }
    }

    /// One key with the latched modifiers held around it; modifiers release afterwards.
    private func tap(_ make: [UInt8]) {
        let mods = latched
        mods.forEach(send)
        send(make)
        if make != Self.pause { send(Keymap.breakCode(make)) }
        mods.reversed().forEach { send(Keymap.breakCode($0)) }
        modifierButtons.forEach { $0.state = .off }
    }

    /// Press all keys in order, release in reverse.
    private func combo(_ keys: [[UInt8]]) {
        keys.forEach(send)
        keys.reversed().forEach { send(Keymap.breakCode($0)) }
    }
}
