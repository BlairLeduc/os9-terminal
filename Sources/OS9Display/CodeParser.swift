/// One thing OS-9 sent: a character, or a whole display code with its parameters.
public enum DisplayCode: Equatable, Sendable {
    /// `$20`-`$FF`.
    case character(UInt8)
    /// A one-byte control code, `$00`-`$1E`.
    case control(UInt8)
    /// `$02`: column and row as sent, each `$20` more than it means.
    case cursorXY(UInt8, UInt8)
    /// `$05`.
    case cursorSwitch(UInt8)
    /// `$1F` and its code.
    case attribute(UInt8)
    /// `$1B`, its code and its parameters. For `GPLoad` (`$2B`) those are the header's;
    /// the buffer's bytes that follow it are passed over.
    case escape(UInt8, [UInt8])
}

/// Splits OS-9's bytes into display codes, one byte at a time, so it makes no difference
/// where a serial read ends. Every `$1B` code's length is known, graphics codes too, so
/// none of one is ever taken for text.
///
/// The lengths are those of pico-os9's `esc_1b_arg_count` (its docs/design.md §8 #9, from
/// NitrOS-9's cowin.asm).
public struct CodeParser: Sendable {
    private enum State {
        case idle, cursorX, cursorY(UInt8), cursorSwitch, attribute, escape
        case parameters(code: UInt8, need: Int, got: [UInt8])
        case bufferData(left: Int)
    }
    private var state = State.idle

    public init() {}

    /// Whether a code has begun and the rest of it has not come.
    public var isMidCode: Bool {
        if case .idle = state { return false }
        return true
    }

    /// How many parameters follow `$1B` and `code`, or nil if there is no such code.
    /// `DWSet` has one more, the border, when its first says which type of screen.
    public static func parameterCount(_ code: UInt8) -> Int? {
        switch code {
        case 0x21, 0x23, 0x24, 0x30, 0x4F: 0   // Select OWEnd DWEnd DefPal FFill
        case 0x2F, 0x32...0x36: 1              // LSet FColor BColor Border ScaleSw DWProtSw
        case 0x3C, 0x3D, 0x3F: 1               // TCharSw BoldSw PropSw
        case 0x2A, 0x2E, 0x31, 0x39, 0x3A: 2   // KillBuf PSet Palette GCSet Font
        case 0x50, 0x53: 2                     // Circle FCircle
        case 0x61...0x63: 2                    // pico-os9's FColor16 BColor16 Border16
        case 0x25, 0x29: 4                     // CWArea DefGPB
        case 0x40...0x4B, 0x4E: 4              // SetDPtr to RBar, PutGC
        case 0x51, 0x54: 4                     // Ellipse FEllipse
        case 0x60: 4                           // pico-os9's Pal256
        case 0x2D: 6                           // PutBlk
        case 0x20, 0x22: 7                     // DWSet OWSet
        case 0x2B: 9                           // GPLoad, and then its data
        case 0x2C: 10                          // GetBlk
        case 0x52: 12                          // Arc
        default: nil
        }
    }

    /// Take one byte. The result is the code it finishes, if it finishes one.
    public mutating func next(_ byte: UInt8) -> DisplayCode? {
        switch state {
        case .idle:
            switch byte {
            case 0x02: state = .cursorX
            case 0x05: state = .cursorSwitch
            case 0x1B: state = .escape
            case 0x1F: state = .attribute
            case 0x20...: return .character(byte)
            default: return .control(byte)
            }
            return nil

        case .cursorX:
            state = .cursorY(byte)
            return nil
        case .cursorY(let x):
            state = .idle
            return .cursorXY(x, byte)
        case .cursorSwitch:
            state = .idle
            return .cursorSwitch(byte)
        case .attribute:
            state = .idle
            return .attribute(byte)

        case .escape:
            let need = Self.parameterCount(byte)
            guard let need, need > 0 else {
                state = .idle
                return need == nil ? nil : .escape(byte, [])
            }
            state = .parameters(code: byte, need: need, got: [])
            return nil

        case .parameters(let code, var need, var got):
            got.append(byte)
            if code == 0x20, got.count == 1, byte != 0x00, byte != 0xFF { need += 1 }
            if got.count < need {
                state = .parameters(code: code, need: need, got: got)
                return nil
            }
            state = .idle
            if code == 0x2B {
                let length = Int(got[7]) << 8 | Int(got[8])
                if length > 0 { state = .bufferData(left: length) }
            }
            return .escape(code, got)

        case .bufferData(let left):
            state = left > 1 ? .bufferData(left: left - 1) : .idle
            return nil
        }
    }
}
