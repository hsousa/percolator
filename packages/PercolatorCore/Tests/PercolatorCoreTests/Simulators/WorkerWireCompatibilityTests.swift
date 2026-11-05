import Foundation
import PercolatorSimWorkerKit
import Testing
@testable import PercolatorCore

/// The worker kit duplicates the daemon's two wire structs (it may not import Core); these pin them together.
struct WorkerWireCompatibilityTests {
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
}
