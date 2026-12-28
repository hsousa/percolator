import Foundation
import PercolatorProtocol
@testable import PercolatorSimWorkerKit
import Testing
@testable import PercolatorCore

/// The worker kit duplicates the daemon's two wire structs (it may not import Core); these pin them together.
@Suite(.timeLimit(.minutes(1))) struct WorkerWireCompatibilityTests {
    @Test func coreDecodesTheWorkersReply() throws {
        let reply = WorkerReply(id: 9, ok: false, message: "unknown op", result: ["capabilities": "hid", "xcode": "/x"])
        let decoded = try JSONDecoder().decode(SimWorkerReply.self, from: JSONEncoder().encode(reply))
        #expect(decoded.id == 9)
        #expect(decoded.ok == false)
        #expect(decoded.message == "unknown op")
        #expect(decoded.result == ["capabilities": "hid", "xcode": "/x"])
    }

    @Test func coreDecodesAReplyWithoutOptionals() throws {
        let decoded = try JSONDecoder().decode(SimWorkerReply.self, from: JSONEncoder().encode(WorkerReply.success(1)))
        #expect(decoded.ok)
        #expect(decoded.message == nil)
        #expect(decoded.result == nil)
    }

    @Test func theWorkerDecodesCoresRequest() throws {
        var request = SimWorkerRequest(op: "touch", args: ["phase": "down", "x": "0.500000"])
        request.id = 4
        request.udid = "A1"
        let decoded = try JSONDecoder().decode(WorkerRequest.self, from: JSONEncoder().encode(request))
        #expect(decoded == WorkerRequest(id: 4, op: "touch", udid: "A1", args: ["phase": "down", "x": "0.500000"]))
    }

    /// `simulator.button` forwards the wire name as the worker's `button {name}` (#1371): every wire button is one the
    /// worker can press, and nothing more.
    @Test func everyWireButtonIsAWorkerButton() {
        #expect(Set(SimulatorButton.allCases.map(\.rawValue)) == Set(HIDButton.allCases.map(\.rawValue)))
    }

    /// `uiTree` (#291): the daemon reads the worker's own reply encoding (elements as a JSON string).
    @Test func coreReadsTheWorkersUITree() throws {
        let snapshot = UITreeSnapshot(width: 874, height: 402, elements: [
            UIElementSnapshot(role: "Button", label: "Back / Home", value: nil, identifier: "nav.back", x: 0.0125, y: 0.5, w: 0.25, h: 0.1, enabled: true),
            UIElementSnapshot(role: "TextField", label: nil, value: "héllo \"x\"", x: 0, y: 0, w: 1, h: 1, enabled: false),
        ], app: "My\nApp")
        let tree = try SimulatorService.uiTree(from: snapshot.result)
        #expect(tree == SimulatorUITree(width: 874, height: 402, elements: [
            SimulatorUIElement(role: "Button", label: "Back / Home", identifier: "nav.back", x: 0.0125, y: 0.5, w: 0.25, h: 0.1, enabled: true),
            SimulatorUIElement(role: "TextField", value: "héllo \"x\"", x: 0, y: 0, w: 1, h: 1, enabled: false),
        ], app: "My App"))
        let bare = try SimulatorService.uiTree(from: UITreeSnapshot(width: 1, height: 2, elements: []).result)
        #expect(bare.elements.isEmpty && bare.app == nil)
    }

    /// `text` (#291): every text/keys pair the daemon accepts is one the worker accepts, in the daemon's argument shape.
    @Test func theWorkerAcceptsTheDaemonsTextArguments() throws {
        let accepted: [(String, [String])] = [
            ("Hi 1! ~`[]{}\\|;:'\",<.>/?\n\t", []), ("", ["return"]), ("x", Array(SimulatorService.textKeys).sorted()),
            (String(repeating: "a", count: SimulatorService.maxTextCharacters), Array(repeating: "up", count: SimulatorService.maxTextKeys)),
        ]
        for (text, keys) in accepted {
            try SimulatorService.validateText(text, keys: keys)
            var args = ["text": text]
            if !keys.isEmpty { args["keys"] = keys.joined(separator: ",") }
            #expect(try TextOpArgs.strokes(args).count == text.count + keys.count)
        }
    }

    /// `pose` events (#350): the worker's own encoding is what the daemon decodes, and it is never mistaken for a reply.
    @Test func coreDecodesTheWorkersPoseEvent() throws {
        let data = try WorkerLoop.makeEncoder().encode(WorkerPoseEvent(degrees: 90, screen: "inner", angle: 180))
        guard case .event(let event)? = SimWorkerLine.decode(data) else {
            Issue.record("not decoded as an event")
            return
        }
        #expect(event == SimWorkerEvent(event: "pose", degrees: 90, screen: "inner", angle: 180))
        #expect((try? JSONDecoder().decode(SimWorkerReply.self, from: data)) == nil)
    }

    @Test func aReplyIsStillAReplyAndGarbageIsNothing() throws {
        let reply = try JSONEncoder().encode(WorkerReply.success(3, ["angle": "0.000"]))
        guard case .reply(let decoded)? = SimWorkerLine.decode(reply) else {
            Issue.record("not decoded as a reply")
            return
        }
        #expect(decoded.id == 3)
        #expect(SimWorkerLine.decode(Data("not json".utf8)) == nil)
        #expect(SimWorkerLine.decode(Data(#"{"foo":1}"#.utf8)) == nil)
        #expect(SimWorkerLine.decode(Data(#"{"event":"pose","degrees":"x"}"#.utf8)) == nil)
        #expect(SimWorkerLine.decode(Data(#"{"event":"","degrees":0}"#.utf8)) == nil)
    }

    @Test func theFoldRecordTakesAnEventsFieldsAndRefusesHostileOnes() {
        var record = SimulatorFoldRecord(hinge: 180, innerLit: true, pictureDegrees: 90)
        record.apply(SimWorkerEvent(event: "pose", degrees: 270, screen: "cover", angle: -0.0))
        #expect(record == SimulatorFoldRecord(hinge: 0, innerLit: false, pictureDegrees: 270))
        record.apply(SimWorkerEvent(event: "pose", degrees: 45, screen: "weird", angle: 181))
        #expect(record == SimulatorFoldRecord(hinge: 0, innerLit: false, pictureDegrees: 270))
        record.apply(SimWorkerEvent(event: "pose", degrees: nil, screen: nil, angle: .nan))
        #expect(record == SimulatorFoldRecord(hinge: 0, innerLit: false, pictureDegrees: 270))
    }
}
