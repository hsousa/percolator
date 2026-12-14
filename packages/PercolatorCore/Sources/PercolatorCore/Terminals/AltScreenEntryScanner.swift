/// Finds where a program switches to the alternate screen (`CSI ? Pm h` naming 47, 1047 or 1049) in a terminal's output,
/// across chunk boundaries (#1386). libghostty's formatter reads only the active screen, so the mirror formats the
/// primary screen just before the switch's final byte is parsed (the attach snapshot's primary part, ADR 0049).
/// 7-bit CSI only (`ESC [`): 0x9B is a UTF-8 continuation byte in a UTF-8 stream.
struct AltScreenEntryScanner {
    private enum State {
        case ground
        case escape
        /// Inside `ESC [`: the parameter bytes so far; nil once they can't name a private mode set we care about.
        case csi([UInt8]?)
    }

    /// Longer parameter strings are never a mode switch we care about (bounds memory on hostile output).
    static let maxParameterBytes = 64
    private static let alternateModes: Set<String> = ["47", "1047", "1049"]
    private var state = State.ground

    /// The indices in `bytes` of each final `h` that switches to the alternate screen, in order.
    mutating func entries(in bytes: some Collection<UInt8>) -> [Int] {
        var found: [Int] = []
        for (index, byte) in bytes.enumerated() {
            switch state {
            case .ground:
                if byte == 0x1B { state = .escape }
            case .escape:
                state = byte == UInt8(ascii: "[") ? .csi([]) : (byte == 0x1B ? .escape : .ground)
            case .csi(let parameters):
                switch byte {
                case 0x1B:
                    state = .escape
                case 0x30...0x3F:
                    guard var parameters, parameters.count < Self.maxParameterBytes else {
                        state = .csi(nil)
                        continue
                    }
                    parameters.append(byte)
                    state = .csi(parameters)
                case 0x20...0x2F:
                    state = .csi(nil)
                case 0x40...0x7E:
                    if byte == UInt8(ascii: "h"), let parameters, Self.switchesToAlternate(parameters) { found.append(index) }
                    state = .ground
                case 0x18, 0x1A:
                    state = .ground
                default:
                    break  // C0 controls inside a CSI are executed, the sequence goes on
                }
            }
        }
        return found
    }

    private static func switchesToAlternate(_ parameters: [UInt8]) -> Bool {
        guard parameters.first == UInt8(ascii: "?") else { return false }
        let modes = String(decoding: parameters.dropFirst(), as: UTF8.self).split(separator: ";", omittingEmptySubsequences: false)
        return modes.contains { alternateModes.contains(String($0)) }
    }
}
