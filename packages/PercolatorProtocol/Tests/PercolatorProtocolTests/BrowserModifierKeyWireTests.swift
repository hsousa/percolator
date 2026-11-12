import Foundation
import Testing

@testable import PercolatorProtocol

/// `browser.input` modifier keys (92, #373): the args form of a modifier key alone and of Caps Lock in `mods`, as the
/// daemon forwards them to the host.
@Suite("BrowserModifierKeyWire", .timeLimit(.minutes(1)))
struct BrowserModifierKeyWireTests {
    @Test func modifierKeysAndCapsLockHaveFixedArgs() throws {
        let rows: [(BrowserHostInput, [String: String])] = try [
            (.key(.init(down: true, code: 0x37, mods: 8)), ["type": "key", "phase": "down", "code": "55", "mods": "8"]),
            (.key(.init(down: false, code: 0x3D, mods: 1)), ["type": "key", "phase": "up", "code": "61", "mods": "1"]),
            (.key(.init(down: true, code: 0x39, mods: 16)), ["type": "key", "phase": "down", "code": "57", "mods": "16"]),
            (.key(.init(down: false, code: 0x39)), ["type": "key", "phase": "up", "code": "57"]),
            (.mouse(.init(phase: .down, x: 1, y: 2, mods: 17)), ["type": "mouse", "phase": "down", "x": "1", "y": "2", "mods": "17"]),
        ]
        for (input, args) in rows {
            #expect(input.args() == args)
            #expect(try BrowserHostInput(args: args) == input)
        }
    }

    @Test func takesOverExceptFocusAndModifierKeys() throws {
        #expect(!BrowserHostInput.focus(true).takesOver)
        #expect(!BrowserHostInput.key(try .init(down: true, code: 0x3B, mods: 2)).takesOver)
        #expect(!BrowserHostInput.key(try .init(down: true, code: 0x39, mods: 16)).takesOver)
        #expect(BrowserHostInput.key(try .init(down: true, code: 0, chars: "a", mods: 16)).takesOver)
        #expect(BrowserHostInput.mouse(try .init(phase: .down, x: 1, y: 1)).takesOver)
    }
}
