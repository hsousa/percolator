import Foundation
import Testing
@testable import PercolatorSimWorkerKit

private let feature = "com.apple.coredevice.feature.remote.hid.keyboard"

private func key(_ usage: UInt64, _ state: UInt64) -> XPCValue {
    .map([
        "featureIdentifier": .text(feature), "messageType": .text("IndigoKeyboardButtonEvent"), "isBarrier": .flag(false),
        "payload": .map(["usageCode": .unsigned(usage), "state": .unsigned(state)]),
    ])
}

private func down(_ usage: UInt64) -> KeyAction { KeyAction(usage: usage, down: true) }
private func up(_ usage: UInt64) -> KeyAction { KeyAction(usage: usage, down: false) }

@Suite(.timeLimit(.minutes(1))) struct KeyboardWireTests {
    @Test func pressAndReleaseMessages() {
        #expect(KeyboardWire.message(down(0x04)) == key(0x04, 1))
        #expect(KeyboardWire.message(up(0x28)) == key(0x28, 2))
    }

    @Test func plainStrokeIsDownUp() {
        #expect(KeyboardWire.actions(for: [KeyStroke(usage: 0x0B)]) == [down(0x0B), up(0x0B)])
    }

    @Test func shiftedStrokeWrapsLeftShift() {
        #expect(KeyboardWire.actions(for: [KeyStroke(usage: 0x0B, shift: true), KeyStroke(usage: 0x0C)]) == [
            down(0xE1), down(0x0B), up(0x0B), up(0xE1), down(0x0C), up(0x0C),
        ])
    }

    /// The verified live sequence "Hi 1!" (spike: typed into Safari's address field) on the wire.
    @Test func spikeSequenceOnTheWire() throws {
        let strokes = try TextOpArgs.strokes(["text": "Hi 1!"])
        let wire = KeyboardWire.actions(for: strokes).map(KeyboardWire.message)
        #expect(wire == [
            key(0xE1, 1), key(0x0B, 1), key(0x0B, 2), key(0xE1, 2),
            key(0x0C, 1), key(0x0C, 2),
            key(0x2C, 1), key(0x2C, 2),
            key(0x1E, 1), key(0x1E, 2),
            key(0xE1, 1), key(0x1E, 1), key(0x1E, 2), key(0xE1, 2),
        ])
    }

    @Test func releasesWhatIsStillHeldLastFirst() {
        #expect(KeyboardWire.releases(afterSending: [down(0xE1), down(0x04)]) == [up(0x04), up(0xE1)])
        #expect(KeyboardWire.releases(afterSending: [down(0xE1), down(0x04), up(0x04)]) == [up(0xE1)])
        #expect(KeyboardWire.releases(afterSending: [down(0x04), up(0x04)]).isEmpty)
        #expect(KeyboardWire.releases(afterSending: []).isEmpty)
    }
}

/// The failed-send glue (`KeyboardWire.send`): everything pressed so far, the failing action included, is released.
@Suite(.timeLimit(.minutes(1))) struct KeyboardFailedSendTests {
    private func down(_ usage: UInt64) -> KeyAction { KeyAction(usage: usage, down: true) }
    private func up(_ usage: UInt64) -> KeyAction { KeyAction(usage: usage, down: false) }

    /// "Hi": shift↓ H↓ H↑ shift↑ i↓ i↑.
    private let actions = KeyboardWire.actions(for: [KeyStroke(usage: 0x0B, shift: true), KeyStroke(usage: 0x0C)])

    private func run(failingAt position: Int?) -> (calls: [KeyAction], threw: Bool) {
        var calls: [KeyAction] = []
        var threw = false
        do throws(HIDError) {
            try KeyboardWire.send(actions) { action throws(HIDError) in
                calls.append(action)
                if calls.count - 1 == position { throw .sendFailed("scripted") }
            }
        } catch {
            threw = true
        }
        return (calls, threw)
    }

    @Test func successSendsEverythingOnce() {
        let result = run(failingAt: nil)
        #expect(result.calls == actions)
        #expect(!result.threw)
    }

    /// Failure at each position: the sends up to and including the failing one, then every key pressed in them
    /// (the failing one too: it may have been delivered) released, last pressed first.
    @Test(arguments: [
        (0, [KeyAction(usage: 0xE1, down: false)]),
        (1, [KeyAction(usage: 0x0B, down: false), KeyAction(usage: 0xE1, down: false)]),
        (2, [KeyAction(usage: 0xE1, down: false)]),
        (3, []),
        (4, [KeyAction(usage: 0x0C, down: false)]),
        (5, []),
    ] as [(Int, [KeyAction])])
    func failureReleasesEverythingPressedIncludingTheFailingOne(position: Int, releases: [KeyAction]) {
        let result = run(failingAt: position)
        #expect(result.threw)
        #expect(result.calls == Array(actions.prefix(position + 1)) + releases)
    }

    @Test func releasesFailingToSendAreIgnored() {
        var calls = 0
        do throws(HIDError) {
            try KeyboardWire.send(actions) { _ throws(HIDError) in
                calls += 1
                throw .sendFailed("always")
            }
            Issue.record("expected a throw")
        } catch {
            #expect(error == .sendFailed("always"))
        }
        #expect(calls == 2) // the failing shift↓, then its (failed) release
    }
}

@Suite(.timeLimit(.minutes(1))) struct KeyboardLayoutTests {
    @Test(arguments: [
        ("a", 0x04, false), ("z", 0x1D, false), ("A", 0x04, true), ("Z", 0x1D, true),
        ("1", 0x1E, false), ("9", 0x26, false), ("0", 0x27, false), ("!", 0x1E, true), (")", 0x27, true),
        (" ", 0x2C, false), ("\t", 0x2B, false), ("\n", 0x28, false), ("\r\n", 0x28, false),
        ("-", 0x2D, false), ("_", 0x2D, true), ("=", 0x2E, false), ("+", 0x2E, true), ("[", 0x2F, false),
        ("}", 0x30, true), ("\\", 0x31, false), ("|", 0x31, true), (";", 0x33, false), (":", 0x33, true),
        ("'", 0x34, false), ("\"", 0x34, true), ("`", 0x35, false), ("~", 0x35, true), (",", 0x36, false),
        ("<", 0x36, true), (".", 0x37, false), (">", 0x37, true), ("/", 0x38, false), ("?", 0x38, true),
        ("@", 0x1F, true), ("#", 0x20, true), ("$", 0x21, true), ("%", 0x22, true), ("^", 0x23, true),
        ("&", 0x24, true), ("*", 0x25, true), ("(", 0x26, true),
    ] as [(Character, UInt64, Bool)])
    func usLayout(character: Character, usage: UInt64, shift: Bool) {
        #expect(KeyboardLayout.stroke(for: character) == KeyStroke(usage: usage, shift: shift))
    }

    @Test(arguments: ["é", "😀", "\u{7F}", "\u{1B}", "ß"] as [Character])
    func outsideTheLayoutHasNoStroke(character: Character) {
        #expect(KeyboardLayout.stroke(for: character) == nil)
    }

    @Test func everyPrintableASCIIMaps() {
        for code in 0x20...0x7E {
            #expect(KeyboardLayout.stroke(for: Character(UnicodeScalar(UInt8(code)))) != nil, "\(code)")
        }
    }

    @Test(arguments: [
        (KeyboardKey.return, 0x28), (.escape, 0x29), (.delete, 0x2A), (.tab, 0x2B), (.space, 0x2C),
        (.right, 0x4F), (.left, 0x50), (.down, 0x51), (.up, 0x52),
    ] as [(KeyboardKey, UInt64)])
    func namedKeys(key: KeyboardKey, usage: UInt64) {
        #expect(key.usage == usage)
    }

    @Test func allowListIsExactlyTheNineKeys() {
        #expect(Set(KeyboardKey.allCases.map(\.rawValue)) ==
            ["return", "delete", "tab", "escape", "space", "left", "right", "up", "down"])
    }
}

@Suite(.timeLimit(.minutes(1))) struct TextOpArgsTests {
    private func message(_ args: [String: String]) -> String? {
        do throws(HIDOpArgs.Invalid) {
            _ = try TextOpArgs.strokes(args)
            return nil
        } catch {
            return error.message
        }
    }

    @Test func textThenKeysInOrder() throws {
        #expect(try TextOpArgs.strokes(["text": "a", "keys": "return, delete,up"]) ==
            [KeyStroke(usage: 0x04), KeyStroke(usage: 0x28), KeyStroke(usage: 0x2A), KeyStroke(usage: 0x52)])
    }

    @Test func keysAloneAreEnough() throws {
        #expect(try TextOpArgs.strokes(["text": "", "keys": "escape"]) == [KeyStroke(usage: 0x29)])
        #expect(try TextOpArgs.strokes(["keys": "tab"]) == [KeyStroke(usage: 0x2B)])
    }

    @Test func limits() {
        #expect(message(["text": String(repeating: "a", count: 1000)]) == nil)
        #expect(message(["text": String(repeating: "a", count: 1001)]) == "invalid text")
        #expect(message(["text": ""]) == "invalid text")
        #expect(message([:]) == "invalid text")
        #expect(message(["text": "", "keys": ""]) == "invalid text")
    }

    @Test func unmappableTextIsInvalid() {
        #expect(message(["text": "café"]) == "invalid text")
    }

    @Test func badKeys() {
        #expect(message(["text": "a", "keys": "enter"]) == "invalid key")
        #expect(message(["text": "a", "keys": "return,,space"]) == "invalid key")
        #expect(message(["text": "a", "keys": "RETURN"]) == "invalid key")
    }

    @Test func keysAreCappedAtOneHundredItems() throws {
        let hundred = Array(repeating: "tab", count: 100).joined(separator: ",")
        #expect(message(["keys": hundred]) == nil)
        #expect(try TextOpArgs.strokes(["keys": hundred]).count == 100)
        #expect(message(["keys": hundred + ",tab"]) == "invalid key")
        #expect(message(["text": "a", "keys": hundred + ",tab"]) == "invalid key")
        #expect(TextOpArgs.maxStrokes == 1100)
    }

    @Test func textIsCheckedBeforeKeys() {
        #expect(message(["text": "é", "keys": "bogus"]) == "invalid text")
    }
}

@Suite(.timeLimit(.minutes(1))) struct TextOpTests {
    private func table(_ provider: FakeHIDProvider) -> WorkerOpTable {
        WorkerOpTable(developerDir: "/dev", loader: { nil }).withHID(provider)
    }

    @Test func sendsOneKeysEvent() async {
        let provider = FakeHIDProvider()
        let reply = await table(provider).handle(WorkerRequest(id: 4, op: "text", udid: hidUDID, args: ["text": "Hi", "keys": "return"]))
        #expect(reply == .success(4))
        #expect(provider.transport.events == [.keys([KeyStroke(usage: 0x0B, shift: true), KeyStroke(usage: 0x0C),
                                                     KeyStroke(usage: 0x28)])])
    }

    @Test func argsAreValidatedBeforeTheCapability() async {
        let ops = table(FakeHIDProvider(keyboard: false))
        #expect(await ops.handle(WorkerRequest(id: 1, op: "text", udid: hidUDID, args: [:])) == .failure(1, "invalid text"))
        #expect(await ops.handle(WorkerRequest(id: 2, op: "text", udid: hidUDID, args: ["text": "a", "keys": "x"])) ==
            .failure(2, "invalid key"))
        #expect(await ops.handle(WorkerRequest(id: 3, op: "text", udid: hidUDID, args: ["text": "a"])) ==
            .failure(3, "keyboard unavailable"))
    }

    @Test func transportErrorsAreReported() async {
        let provider = FakeHIDProvider(transport: FakeTransport(failing: { _ in true }))
        let reply = await table(provider).handle(WorkerRequest(id: 1, op: "text", udid: hidUDID, args: ["text": "a"]))
        #expect(reply == .failure(1, "hid send failed: scripted"))
    }

    @Test func helloAdvertisesKeyboardWithHID() async {
        let hello = await table(FakeHIDProvider()).handle(WorkerRequest(id: 1, op: "hello"))
        #expect(hello.result?["capabilities"] == "hid,keyboard,rotation")
        let without = await table(FakeHIDProvider(keyboard: false)).handle(WorkerRequest(id: 1, op: "hello"))
        #expect(without.result?["capabilities"] == "hid,rotation")
        #expect(without.result?["reason.keyboard"] == WorkerOpTable.keyboardUnavailableReason)
    }

    @Test func capabilityNamesIncludeKeyboard() {
        #expect(Capabilities.names.contains("keyboard"))
        #expect(Capabilities.names.contains("accessibility"))
    }

    /// Base plus a per-stroke allowance: 1000 characters fit.
    @Test func textDeadlineGrowsWithLength() {
        let deadlines = HIDDeadlines.standard
        let short = deadlines.timeout(for: .keys([KeyStroke(usage: 4)]))
        let long = deadlines.timeout(for: .keys(Array(repeating: KeyStroke(usage: 4, shift: true), count: 1000)))
        #expect(short == deadlines.text + deadlines.keystroke)
        #expect(long == deadlines.text + deadlines.keystroke * 1000)
        #expect(long <= .seconds(40))
    }

    @Test func deadlineAtTheStrokeCapIsBounded() {
        let deadlines = HIDDeadlines.standard
        let all = deadlines.timeout(for: .keys(Array(repeating: KeyStroke(usage: 4), count: TextOpArgs.maxStrokes)))
        #expect(all == deadlines.text + deadlines.keystroke * 1100)
        #expect(all <= .seconds(33))
    }

    @Test func keysAreNotDigitizerMessages() {
        #expect(DigitizerWire.message(for: .keys([KeyStroke(usage: 4)])).isEmpty)
    }
}
