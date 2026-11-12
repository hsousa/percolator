import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct BrowserRemoteInputTests {
    private func decode(_ raw: String) throws -> BrowserRemoteInput {
        try PercolatorJSON.decoder().decode(BrowserRemoteInput.self, from: Data(raw.utf8))
    }

    private func key(
        type: BrowserRemoteInput.KeyType = .down, vk: Int = 1, code: String = "", key: String = "", text: String = "",
        modifiers: Int = 0, commands: [String] = []
    ) -> BrowserRemoteInput {
        .key(.init(type: type, vk: vk, code: code, key: key, text: text, modifiers: modifiers, commands: commands))
    }

    @Test func eachKindRoundTrips() throws {
        let all: [BrowserRemoteInput] = [
            .mouse(.init(type: .move, button: .none, x: 0, y: 1, clicks: 0, modifiers: 15)),
            .wheel(.init(x: 0.5, y: 0.5, dx: 0, dy: -0.1, modifiers: 0)),
            .key(.init(type: .down, vk: 65, code: "KeyA", key: "a", text: "a", modifiers: 0, commands: ["selectAll"])),
            .text("pasted"), .compose(.init(text: "にほ", start: 2, end: 2)), .copy, .cut,
        ]
        for input in all {
            #expect(try PercolatorJSON.decoder().decode(BrowserRemoteInput.self, from: PercolatorJSON.encoder().encode(input)) == input)
        }
    }

    @Test func wrongTypesAndUnknownKindsFailDecode() {
        #expect(throws: (any Error).self) { try decode(#"{"kind":"mouse","mouse":{"type":"down","button":"left","x":"0.5","y":0,"clicks":1,"modifiers":0}}"#) }
        #expect(throws: (any Error).self) { try decode(#"{"kind":"drag","drag":{}}"#) }
        #expect(throws: (any Error).self) { try decode(#"{"kind":"mouse"}"#) }
        #expect(throws: (any Error).self) { try decode(#"{"kind":"key","key":{"type":"press","vk":1,"code":"","key":"","text":"","modifiers":0,"commands":[]}}"#) }
    }

    @Test func garbageShapesFailDecode() {
        for raw in [
            "{}", "null", "[]", "\"copy\"", #"{"kind":null}"#, #"{"kind":5}"#, #"{"kind":"text"}"#, #"{"kind":"text","text":5}"#,
            #"{"kind":"wheel","wheel":{"x":0,"y":0,"dx":0,"dy":0}}"#,
            #"{"kind":"compose","compose":{"text":"a","start":"0","end":0}}"#,
            #"{"kind":"mouse","mouse":{"type":"down","button":"left","x":0,"y":0,"clicks":1.5,"modifiers":0}}"#,
            #"{"kind":"key","key":{"type":"down","vk":1,"code":"","key":"","text":"","modifiers":0}}"#,
        ] {
            #expect(throws: (any Error).self, "\(raw)") { try decode(raw) }
        }
    }

    @Test func payloadlessKindsIgnoreExtraKeys() throws {
        #expect(try decode(#"{"kind":"cut","junk":1}"#) == .cut)
    }

    @Test func hugeNumbersDecodeAndClampOrFailCleanly() throws {
        // An overflowing literal is refused by the JSON decoder (never a trap); a large finite one is clamped.
        #expect(throws: (any Error).self) { try decode(#"{"kind":"wheel","wheel":{"x":0,"y":0,"dx":1e999,"dy":0,"modifiers":0}}"#) }
        let big = try decode(#"{"kind":"mouse","mouse":{"type":"move","button":"none","x":1e300,"y":-1e300,"clicks":0,"modifiers":0}}"#)
        #expect(try big.validated() == .mouse(.init(type: .move, button: .none, x: 1, y: 0, clicks: 0, modifiers: 0)))
        let bigInt = #"{"kind":"key","key":{"type":"down","vk":99999999999999999999,"code":"","key":"","text":"","modifiers":0,"commands":[]}}"#
        #expect(throws: (any Error).self) { try decode(bigInt) }
    }

    @Test func validationClampsPositionsAndRefusesBadValues() throws {
        let clamped = try BrowserRemoteInput.mouse(.init(type: .down, button: .left, x: -3, y: 9, clicks: 1, modifiers: 0)).validated()
        #expect(clamped == .mouse(.init(type: .down, button: .left, x: 0, y: 1, clicks: 1, modifiers: 0)))
        let wheel = try BrowserRemoteInput.wheel(.init(x: 0.5, y: 0.5, dx: 99, dy: -99, modifiers: 0)).validated()
        #expect(wheel == .wheel(.init(x: 0.5, y: 0.5, dx: 10, dy: -10, modifiers: 0)))
        #expect(throws: BrowserRemoteInputError.notFinite) {
            try BrowserRemoteInput.mouse(.init(type: .down, button: .left, x: .nan, y: 0, clicks: 1, modifiers: 0)).validated()
        }
        #expect(throws: BrowserRemoteInputError.outOfRange("clicks")) {
            try BrowserRemoteInput.mouse(.init(type: .down, button: .left, x: 0, y: 0, clicks: 4, modifiers: 0)).validated()
        }
        #expect(throws: BrowserRemoteInputError.outOfRange("modifiers")) {
            try BrowserRemoteInput.wheel(.init(x: 0, y: 0, dx: 0, dy: 0, modifiers: 16)).validated()
        }
        #expect(throws: BrowserRemoteInputError.commandNotAllowed("copy")) {
            try BrowserRemoteInput.key(.init(type: .down, vk: 67, code: "KeyC", key: "c", text: "", modifiers: 4, commands: ["copy"])).validated()
        }
        #expect(throws: BrowserRemoteInputError.tooLong("text")) {
            try BrowserRemoteInput.key(.init(type: .char, vk: 0, code: "", key: "", text: String(repeating: "a", count: 17), modifiers: 0, commands: [])).validated()
        }
        #expect(throws: BrowserRemoteInputError.tooLong("text")) {
            try BrowserRemoteInput.text(String(repeating: "a", count: BrowserRemoteInput.maxTextBytes + 1)).validated()
        }
        #expect(throws: BrowserRemoteInputError.outOfRange("start")) {
            try BrowserRemoteInput.compose(.init(text: "ab", start: 2, end: 1)).validated()
        }
        #expect(throws: BrowserRemoteInputError.outOfRange("vk")) {
            try BrowserRemoteInput.key(.init(type: .up, vk: 256, code: "", key: "", text: "", modifiers: 0, commands: [])).validated()
        }
        #expect(throws: BrowserRemoteInputError.tooLong("code")) {
            try BrowserRemoteInput.key(.init(type: .up, vk: 1, code: String(repeating: "K", count: 33), key: "", text: "", modifiers: 0, commands: [])).validated()
        }
        #expect(throws: BrowserRemoteInputError.malformed("code")) {
            try BrowserRemoteInput.key(.init(type: .up, vk: 1, code: "Key\u{0}", key: "", text: "", modifiers: 0, commands: [])).validated()
        }
    }

    @Test func clicksMustFitTheType() throws {
        #expect(throws: BrowserRemoteInputError.outOfRange("clicks")) {
            try BrowserRemoteInput.mouse(.init(type: .down, button: .left, x: 0, y: 0, clicks: 0, modifiers: 0)).validated()
        }
        #expect(throws: BrowserRemoteInputError.outOfRange("button")) {
            try BrowserRemoteInput.mouse(.init(type: .down, button: .none, x: 0, y: 0, clicks: 1, modifiers: 0)).validated()
        }
        _ = try BrowserRemoteInput.mouse(.init(type: .move, button: .left, x: 0, y: 0, clicks: 0, modifiers: 0)).validated()
    }

    @Test func boundaryValuesAreAccepted() throws {
        for mods in [0, 15] {
            _ = try BrowserRemoteInput.wheel(.init(x: 0, y: 1, dx: 10, dy: -10, modifiers: mods)).validated()
        }
        #expect(throws: BrowserRemoteInputError.outOfRange("modifiers")) {
            try BrowserRemoteInput.wheel(.init(x: 0, y: 0, dx: 0, dy: 0, modifiers: -1)).validated()
        }
        for vk in [0, 255] { _ = try key(vk: vk).validated() }
        #expect(throws: BrowserRemoteInputError.outOfRange("vk")) { try key(vk: -1).validated() }
        // exactly the byte limits pass, one more fails.
        _ = try key(code: String(repeating: "K", count: 32), key: String(repeating: "k", count: 32),
                    text: String(repeating: "a", count: 16)).validated()
        #expect(throws: BrowserRemoteInputError.tooLong("key")) { try key(key: String(repeating: "k", count: 33)).validated() }
        _ = try BrowserRemoteInput.text(String(repeating: "a", count: BrowserRemoteInput.maxTextBytes)).validated()
        _ = try BrowserRemoteInput.text("").validated()
        // limits count UTF-8 bytes, not characters: 4 x 4-byte scalars = 16 pass, 5 do not.
        _ = try key(type: .char, text: String(repeating: "😀", count: 4)).validated()
        #expect(throws: BrowserRemoteInputError.tooLong("text")) {
            try key(type: .char, text: String(repeating: "😀", count: 5)).validated()
        }
        for cmd in ["selectAll", "undo", "redo"] { _ = try key(commands: [cmd]).validated() }
        #expect(throws: BrowserRemoteInputError.malformed("commands")) {
            try key(commands: ["undo", "undo"]).validated()
        }
        // a bounded unique list: exactly maxCommands distinct pass, one more fails.
        let many = ["moveLeft", "moveRight", "moveUp", "moveDown", "deleteBackward", "deleteForward", "selectAll", "undo", "redo"]
        _ = try key(commands: Array(many.prefix(BrowserRemoteInput.maxCommands))).validated()
        #expect(throws: BrowserRemoteInputError.tooLong("commands")) {
            try key(commands: Array(many.prefix(BrowserRemoteInput.maxCommands + 1))).validated()
        }
        #expect(BrowserRemoteInput.copy.isFocusFree)
        _ = try BrowserRemoteInput.copy.validated()
        _ = try BrowserRemoteInput.cut.validated()
    }

    @Test func composeSelectionUsesUTF16Units() throws {
        _ = try BrowserRemoteInput.compose(.init(text: "😀", start: 0, end: 2)).validated()
        #expect(throws: BrowserRemoteInputError.outOfRange("end")) {
            try BrowserRemoteInput.compose(.init(text: "😀", start: 0, end: 3)).validated()
        }
        #expect(throws: BrowserRemoteInputError.outOfRange("end")) {
            try BrowserRemoteInput.compose(.init(text: "a", start: 0, end: -1)).validated()
        }
        #expect(throws: BrowserRemoteInputError.outOfRange("start")) {
            try BrowserRemoteInput.compose(.init(text: "a", start: -1, end: 0)).validated()
        }
        #expect(throws: BrowserRemoteInputError.tooLong("text")) {
            try BrowserRemoteInput.compose(.init(text: String(repeating: "a", count: BrowserRemoteInput.maxComposeBytes + 1), start: 0, end: 0)).validated()
        }
        _ = try BrowserRemoteInput.compose(.init(text: "", start: 0, end: 0)).validated()
    }

    @Test func hostileControlCharactersAndNamesRefused() {
        for bad in ["a\u{7F}", "\n", "x\u{1B}"] {
            #expect(throws: BrowserRemoteInputError.malformed("key")) { try key(key: bad).validated() }
        }
        // the message of a refused command is truncated to the name limit
        #expect(throws: BrowserRemoteInputError.commandNotAllowed(String(repeating: "z", count: 32))) {
            try key(commands: [String(repeating: "z", count: 5000)]).validated()
        }
        #expect(BrowserRemoteInputError.notFinite.message.isEmpty == false)
    }

    @Test func mouseMoveWithButtonAndPositionsOnBoundariesKept() throws {
        #expect(try BrowserRemoteInput.mouse(.init(type: .up, button: .right, x: 1, y: 0, clicks: 3, modifiers: 0)).validated()
            == .mouse(.init(type: .up, button: .right, x: 1, y: 0, clicks: 3, modifiers: 0)))
        #expect(throws: BrowserRemoteInputError.notFinite) {
            try BrowserRemoteInput.mouse(.init(type: .move, button: .none, x: 0, y: .infinity, clicks: 0, modifiers: 0)).validated()
        }
        #expect(throws: BrowserRemoteInputError.notFinite) {
            try BrowserRemoteInput.wheel(.init(x: 0, y: 0, dx: .nan, dy: 0, modifiers: 0)).validated()
        }
        #expect(throws: BrowserRemoteInputError.outOfRange("clicks")) {
            try BrowserRemoteInput.mouse(.init(type: .move, button: .none, x: 0, y: 0, clicks: 1, modifiers: 0)).validated()
        }
    }

    /// Task 9b: the editing commands AppKit names for the keys the bare CDP key event does not edit (measured: ⌘-arrows,
    /// ⌘⌫), plus their neighbours; exact case; clipboard, text insertion (insertTab measured: types a tab instead of
    /// moving focus), kill-ring and unknown names refused.
    @Test func editingCommandsAllowedClipboardAndInsertionRefused() throws {
        for cmd in ["moveToLeftEndOfLine", "moveToRightEndOfLine", "moveToBeginningOfDocument", "moveToEndOfDocument",
                    "deleteToBeginningOfLine", "deleteBackward", "deleteWordBackward", "moveWordLeftAndModifySelection",
                    "moveToLeftEndOfLineAndModifySelection", "moveToEndOfDocumentAndModifySelection", "pageDown",
                    "scrollToBeginningOfDocument", "moveParagraphForwardAndModifySelection"] {
            _ = try key(commands: [cmd]).validated()
        }
        for bad in ["copy", "cut", "paste", "pasteAndMatchStyle", "pasteAsPlainText", "yank", "insertTab", "insertBacktab",
                    "insertNewline", "insertText", "transpose", "delete", "MoveLeft", "moveleft", "moveLeft:", " moveLeft",
                    "", "moveLeft,moveRight", "moveLeft\u{0}"] {
            #expect(throws: BrowserRemoteInputError.commandNotAllowed(String(bad.prefix(BrowserRemoteInput.maxNameBytes)))) {
                try key(commands: [bad]).validated()
            }
        }
        // one bad name among good ones refuses the whole key
        #expect(throws: BrowserRemoteInputError.commandNotAllowed("paste")) {
            try key(commands: ["moveLeft", "paste"]).validated()
        }
        #expect(throws: BrowserRemoteInputError.malformed("commands")) {
            try key(commands: ["moveLeft", "deleteBackward", "moveLeft"]).validated()
        }
        // every allowed name fits a host key name and holds no separator
        for cmd in BrowserRemoteInput.allowedCommands {
            #expect(cmd.utf8.count <= 64 && !cmd.contains(",") && cmd.allSatisfy { $0.isASCII && $0.isLetter })
        }
    }

    /// #545: a modifier key alone (DOM code → key name). Its code must carry its own key name, no text, no commands and
    /// be a down or up: else a key could claim a modifier code to reach the page without taking the tab over.
    @Test func modifierKeysMustBeExactlyTheirKey() throws {
        let pairs = [("ShiftLeft", "Shift"), ("ShiftRight", "Shift"), ("ControlLeft", "Control"), ("ControlRight", "Control"),
                     ("AltLeft", "Alt"), ("AltRight", "Alt"), ("MetaLeft", "Meta"), ("MetaRight", "Meta"), ("CapsLock", "CapsLock")]
        #expect(BrowserRemoteInput.modifierKeys == Dictionary(uniqueKeysWithValues: pairs))
        for (code, name) in pairs {
            for type in [BrowserRemoteInput.KeyType.down, .up] {
                let input = key(type: type, vk: 16, code: code, key: name, modifiers: type == .down ? 1 : 0)
                #expect(try input.validated() == input)
                guard case .key(let k) = input else { continue }
                #expect(k.isModifier, "\(code)")
            }
            #expect(throws: BrowserRemoteInputError.malformed("key")) { try key(code: code, key: "a").validated() }
            #expect(throws: BrowserRemoteInputError.malformed("key")) { try key(code: code, key: name, text: "a").validated() }
            #expect(throws: BrowserRemoteInputError.malformed("key")) {
                try key(code: code, key: name, commands: ["selectAll"]).validated()
            }
            #expect(throws: BrowserRemoteInputError.malformed("key")) { try key(type: .char, code: code, key: name).validated() }
        }
        // the key name alone on another code is an ordinary key (the code decides), and ordinary codes aren't modifiers
        guard case .key(let plain) = key(code: "KeyA", key: "Shift"), case .key(let unknown) = key(code: "Fn", key: "Fn") else {
            Issue.record("not keys")
            return
        }
        #expect(!plain.isModifier && !unknown.isModifier)
        #expect(throws: Never.self) { try key(code: "KeyA", key: "Shift").validated() }
    }

    /// One allowlist, two languages: the host's `kRemoteCommands` (helpers/browser-host/src/remote_input.cc) must name
    /// exactly `BrowserRemoteInput.allowedCommands`.
    @Test func hostAllowlistMatches() throws {
        let source = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("helpers/browser-host/src/remote_input.cc")
        let text = try #require(try? String(contentsOf: source, encoding: .utf8), "missing \(source.path)")
        let start = try #require(text.range(of: "kRemoteCommands[] = {"), "kRemoteCommands not found")
        let end = try #require(text.range(of: "};", range: start.upperBound..<text.endIndex))
        let body = text[start.upperBound..<end.lowerBound]
        let names = body.split(separator: "\"").enumerated().filter { $0.offset % 2 == 1 }.map { String($0.element) }
        #expect(names.count == Set(names).count, "duplicate names in kRemoteCommands")
        #expect(Set(names) == BrowserRemoteInput.allowedCommands,
                "host only: \(Set(names).subtracting(BrowserRemoteInput.allowedCommands).sorted()), Swift only: \(BrowserRemoteInput.allowedCommands.subtracting(names).sorted())")
    }
}
