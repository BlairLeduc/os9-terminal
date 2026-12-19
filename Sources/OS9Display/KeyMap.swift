/// The byte OS-9 expects for each key: pico-os9's `os9_keymap.c`, which has them from
/// NitrOS-9's vtio.asm and keydrv_cc3.asm (its docs/design.md §8 #8 and #31).
public enum Key: Hashable, Sendable {
    case character(Character)
    case enter, backspace, forwardDelete, tab, escape
    case up, down, left, right
    case home, end, pageUp, pageDown
    case f1, f2
}

public struct Modifiers: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let shift = Modifiers(rawValue: 1)
    public static let control = Modifiers(rawValue: 2)
    /// The CoCo 3's Alt, which sets bit 7.
    public static let alt = Modifiers(rawValue: 4)
}

public enum KeyMap {
    public static let interrupt: UInt8 = 0x03
    public static let quit: UInt8 = 0x05
    public static let endOfFile: UInt8 = 0x1B

    /// nil if OS-9 has nothing for that key.
    public static func byte(for key: Key, _ modifiers: Modifiers = []) -> UInt8? {
        guard let plain = withoutAlt(key, shift: modifiers.contains(.shift),
                                     control: modifiers.contains(.control)) else { return nil }
        guard modifiers.contains(.alt) else { return plain }
        // Alt makes `@` to `Z` lower case, then sets bit 7. $9B no program gets.
        let byte = ((0x40...0x5A).contains(plain) ? plain | 0x20 : plain) | 0x80
        return byte == 0x9B ? nil : byte
    }

    private static func withoutAlt(_ key: Key, shift: Bool, control: Bool) -> UInt8? {
        func pick(_ plain: UInt8, _ shifted: UInt8, _ controlled: UInt8) -> UInt8 {
            shift ? shifted : control ? controlled : plain
        }
        return switch key {
        case .enter: 0x0D
        case .backspace: 0x08
        case .forwardDelete: 0x7F
        case .tab: 0x09
        // With Shift it is Break, as on the PicoCalc, and Ctrl+Break is end of file again.
        case .escape: shift && !control ? quit : endOfFile
        case .up: pick(0x0C, 0x1C, 0x13)
        case .down: pick(0x0A, 0x1A, 0x12)
        case .left: pick(0x08, 0x18, 0x10)
        case .right: pick(0x09, 0x19, 0x11)
        // The PicoCalc's own keys of these names are its shifted arrows.
        case .pageUp: 0x1C
        case .pageDown: 0x1A
        case .home: 0x18
        case .end: 0x19
        case .f1: pick(0xB1, 0xB3, 0xB5)
        case .f2: pick(0xB2, 0xB4, 0xB6)
        case .character(let c): control ? controlByte(c) : printable(c)
        }
    }

    private static func printable(_ c: Character) -> UInt8? {
        guard let ascii = c.asciiValue, (0x20...0x7E).contains(ascii) else { return nil }
        return ascii
    }

    private static func controlByte(_ c: Character) -> UInt8? {
        switch c {
        case "a"..."z", "A"..."Z": c.asciiValue.map { $0 & 0x1F }
        case "@", "2": 0x00
        case "[": 0x1B
        case "\\": 0x1C
        case "]": 0x1D
        case "^", "6": 0x1E
        case "_", "-": 0x1F
        default: printable(c)
        }
    }
}
