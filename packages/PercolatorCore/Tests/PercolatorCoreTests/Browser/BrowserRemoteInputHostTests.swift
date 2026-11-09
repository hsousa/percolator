import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// `BrowserRemoteInput.hostArgs()` (#317): the host `remoteinput` arg sets. Keep these rows equal to the host's
/// `units_tests.cc` `TestRemoteInput` arg maps (both AGENTS.md say so).
@Suite(.timeLimit(.minutes(1))) struct BrowserRemoteInputHostTests {
    @Test func argsPerKind() {
        #expect(BrowserRemoteInput.mouse(.init(type: .down, button: .left, x: 0.5, y: 0, clicks: 1, modifiers: 4)).hostArgs()
            == ["type": "mouse", "phase": "down", "button": "left", "x": "0.5", "y": "0", "clicks": "1", "mods": "4"])
        #expect(BrowserRemoteInput.mouse(.init(type: .move, button: .none, x: 0.6, y: 1, clicks: 0, modifiers: 0)).hostArgs()
            == ["type": "mouse", "phase": "move", "button": "none", "x": "0.6", "y": "1", "clicks": "0", "mods": "0"])
        #expect(BrowserRemoteInput.wheel(.init(x: 0, y: 1, dx: -0.0, dy: -0.5, modifiers: 0)).hostArgs()
            == ["type": "wheel", "x": "0", "y": "1", "dx": "0", "dy": "-0.5", "mods": "0"])
        #expect(BrowserRemoteInput.key(.init(type: .down, vk: 65, code: "KeyA", key: "a", text: "a", modifiers: 0, commands: [])).hostArgs()
            == ["type": "key", "phase": "down", "vk": "65", "code": "KeyA", "key": "a", "text": "a", "mods": "0", "commands": ""])
        #expect(BrowserRemoteInput.key(.init(type: .down, vk: 65, code: "KeyA", key: "a", text: "", modifiers: 8, commands: ["selectAll", "undo"]))
            .hostArgs()["commands"] == "selectAll,undo")
        // = host TestRemoteInput's moveToLeftEndOfLineAndModifySelection row (⇧⌘←: wire mods 9).
        #expect(BrowserRemoteInput.key(.init(type: .down, vk: 37, code: "ArrowLeft", key: "ArrowLeft", text: "", modifiers: 9,
                                             commands: ["moveToLeftEndOfLineAndModifySelection"])).hostArgs()
            == ["type": "key", "phase": "down", "vk": "37", "code": "ArrowLeft", "key": "ArrowLeft", "text": "", "mods": "9",
                "commands": "moveToLeftEndOfLineAndModifySelection"])
        #expect(BrowserRemoteInput.text("pasted").hostArgs() == ["type": "text", "text": "pasted"])
        #expect(BrowserRemoteInput.compose(.init(text: "ab", start: 1, end: 2)).hostArgs()
            == ["type": "compose", "text": "ab", "start": "1", "end": "2"])
        #expect(BrowserRemoteInput.copy.hostArgs() == ["type": "copy"])
        #expect(BrowserRemoteInput.cut.hostArgs() == ["type": "cut"])
    }

    /// Tiny fractions are decimal text the host's `NumArg` reads; clamped values come from `validated()`.
    @Test func numbersAreDecimalAndValidatedFirst() throws {
        let tiny = BrowserRemoteInput.mouse(.init(type: .move, button: .none, x: 1e-5, y: 0.25, clicks: 0, modifiers: 0)).hostArgs()
        #expect(Double(tiny["x"] ?? "") == 1e-5 && tiny["x"]?.contains("e") == false)
        let clamped = try BrowserRemoteInput.wheel(.init(x: -3, y: 7, dx: 99, dy: -99, modifiers: 0)).validated().hostArgs()
        #expect(clamped == ["type": "wheel", "x": "0", "y": "1", "dx": "10", "dy": "-10", "mods": "0"])
        let request = BrowserHostRequest.remoteInput(tab: "b", .copy)
        #expect(request.op == "remoteinput" && request.tab == "b" && request.args == ["type": "copy"])
    }

    @Test func selectionIsCutAtAUTF8Boundary() {
        let small = BrowserSelection(hostText: "héllo")
        #expect(small.text == "héllo")
        let big = String(repeating: "a", count: BrowserSelection.maxBytes - 1) + "é" + "b"
        let cut = BrowserSelection(hostText: big)
        #expect(cut.text.utf8.count == BrowserSelection.maxBytes - 1, "é (2 bytes) doesn't fit: cut before it")
        #expect(BrowserSelection(hostText: String(repeating: "a", count: BrowserSelection.maxBytes)).text.utf8.count == BrowserSelection.maxBytes)
    }

    @Test func copyIsTheOnlyNonTakeover() {
        #expect(!BrowserRemoteInput.copy.takesOver && BrowserRemoteInput.cut.takesOver && BrowserRemoteInput.text("a").takesOver)
        #expect(BrowserRemoteInput.copy.readsSelection && BrowserRemoteInput.cut.readsSelection && !BrowserRemoteInput.text("a").readsSelection)
    }
}
