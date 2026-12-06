// macOS virtual key code (kVK_*) -> PS/2 Scan Code Set 2 make bytes. Break = F0 before the last byte.
import Carbon.HIToolbox

enum Keymap {
    static let make: [Int: [UInt8]] = [
        kVK_ANSI_A: [0x1C], kVK_ANSI_B: [0x32], kVK_ANSI_C: [0x21], kVK_ANSI_D: [0x23], kVK_ANSI_E: [0x24],
        kVK_ANSI_F: [0x2B], kVK_ANSI_G: [0x34], kVK_ANSI_H: [0x33], kVK_ANSI_I: [0x43], kVK_ANSI_J: [0x3B],
        kVK_ANSI_K: [0x42], kVK_ANSI_L: [0x4B], kVK_ANSI_M: [0x3A], kVK_ANSI_N: [0x31], kVK_ANSI_O: [0x44],
        kVK_ANSI_P: [0x4D], kVK_ANSI_Q: [0x15], kVK_ANSI_R: [0x2D], kVK_ANSI_S: [0x1B], kVK_ANSI_T: [0x2C],
        kVK_ANSI_U: [0x3C], kVK_ANSI_V: [0x2A], kVK_ANSI_W: [0x1D], kVK_ANSI_X: [0x22], kVK_ANSI_Y: [0x35],
        kVK_ANSI_Z: [0x1A],
        kVK_ANSI_1: [0x16], kVK_ANSI_2: [0x1E], kVK_ANSI_3: [0x26], kVK_ANSI_4: [0x25], kVK_ANSI_5: [0x2E],
        kVK_ANSI_6: [0x36], kVK_ANSI_7: [0x3D], kVK_ANSI_8: [0x3E], kVK_ANSI_9: [0x46], kVK_ANSI_0: [0x45],
        kVK_ANSI_Minus: [0x4E], kVK_ANSI_Equal: [0x55], kVK_ANSI_LeftBracket: [0x54], kVK_ANSI_RightBracket: [0x5B],
        kVK_ANSI_Backslash: [0x5D], kVK_ANSI_Semicolon: [0x4C], kVK_ANSI_Quote: [0x52], kVK_ANSI_Grave: [0x0E],
        kVK_ANSI_Comma: [0x41], kVK_ANSI_Period: [0x49], kVK_ANSI_Slash: [0x4A],
        kVK_Return: [0x5A], kVK_Tab: [0x0D], kVK_Space: [0x29], kVK_Delete: [0x66], kVK_Escape: [0x76],
        kVK_ForwardDelete: [0xE0, 0x71], kVK_Help: [0xE0, 0x70] /* Insert on PC keyboards */,
        kVK_Home: [0xE0, 0x6C], kVK_End: [0xE0, 0x69], kVK_PageUp: [0xE0, 0x7D], kVK_PageDown: [0xE0, 0x7A],
        kVK_LeftArrow: [0xE0, 0x6B], kVK_RightArrow: [0xE0, 0x74], kVK_UpArrow: [0xE0, 0x75], kVK_DownArrow: [0xE0, 0x72],
        kVK_Shift: [0x12], kVK_RightShift: [0x59], kVK_Control: [0x14], kVK_RightControl: [0xE0, 0x14],
        kVK_Option: [0x11], kVK_RightOption: [0xE0, 0x11], kVK_Command: [0xE0, 0x1F], kVK_RightCommand: [0xE0, 0x27],
        kVK_CapsLock: [0x58],
        kVK_F1: [0x05], kVK_F2: [0x06], kVK_F3: [0x04], kVK_F4: [0x0C], kVK_F5: [0x03], kVK_F6: [0x0B],
        kVK_F7: [0x83], kVK_F8: [0x0A], kVK_F9: [0x01], kVK_F10: [0x09], kVK_F11: [0x78], kVK_F12: [0x07],
        kVK_F13: [0xE0, 0x7C] /* PrintScreen */, kVK_F14: [0x7E] /* ScrollLock */,
        kVK_ANSI_Keypad0: [0x70], kVK_ANSI_Keypad1: [0x69], kVK_ANSI_Keypad2: [0x72], kVK_ANSI_Keypad3: [0x7A],
        kVK_ANSI_Keypad4: [0x6B], kVK_ANSI_Keypad5: [0x73], kVK_ANSI_Keypad6: [0x74], kVK_ANSI_Keypad7: [0x6C],
        kVK_ANSI_Keypad8: [0x75], kVK_ANSI_Keypad9: [0x7D], kVK_ANSI_KeypadDecimal: [0x71],
        kVK_ANSI_KeypadMultiply: [0x7C], kVK_ANSI_KeypadPlus: [0x79], kVK_ANSI_KeypadMinus: [0x7B],
        kVK_ANSI_KeypadDivide: [0xE0, 0x4A], kVK_ANSI_KeypadEnter: [0xE0, 0x5A], kVK_ANSI_KeypadClear: [0x77] /* NumLock */,
        kVK_ANSI_KeypadEquals: [0x55],
        // JIS keyboards
        kVK_JIS_Yen: [0x6A], kVK_JIS_Underscore: [0x51], kVK_JIS_Eisu: [0x67] /* Muhenkan */,
        kVK_JIS_Kana: [0x64] /* Henkan */, kVK_ISO_Section: [0x61],
    ]

    static func breakCode(_ m: [UInt8]) -> [UInt8] { Array(m.dropLast()) + [0xF0, m.last!] }

    static let ctrlAltDel: [UInt8] = [0x14, 0x11, 0xE0, 0x71, 0xE0, 0xF0, 0x71, 0xF0, 0x11, 0xF0, 0x14]
}
