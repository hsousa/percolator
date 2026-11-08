import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct TaskWireTests {
    static let agent = AgentID(host: HostID(rawValue: "h"), local: "a")

    @Test func taskRequestsRoundTripThroughTheEnvelope() throws {
        let requests: [Request] = [
            .taskOutput(TaskOutputParams(agentID: Self.agent, taskID: "b1", offset: 10)),
            .taskStop(TaskStopParams(agentID: Self.agent, taskID: "b1")),
        ]
        for request in requests {
            let data = try PercolatorJSON.encoder().encode(Envelope.request(id: 3, request))
            #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: data) == .request(id: 3, request))
        }
        #expect(requests.map(\.method) == ["task.output", "task.stop"])
    }

    @Test func theOffsetIsOptionalOnTheWire() throws {
        let json = #"{"type":"req","id":1,"method":"task.output","params":{"agentID":"h:a","taskID":"b1"}}"#
        let envelope = try PercolatorJSON.decoder().decode(Envelope.self, from: Data(json.utf8))
        #expect(envelope == .request(id: 1, .taskOutput(TaskOutputParams(agentID: Self.agent, taskID: "b1", offset: nil))))
    }

    @Test func theTaskOutputResultRoundTrips() throws {
        let output = TaskOutput(text: "line\n", nextOffset: 5, running: true, truncated: false)
        let data = try PercolatorJSON.encoder().encode(Envelope.response(id: 2, .taskOutput(output)))
        #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: data) == .response(id: 2, .taskOutput(output)))
    }
}
