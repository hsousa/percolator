import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct VMImageWireTests {
    static let state = VMImageState(
        tart: true, images: [VMImage(build: "27A1", name: "xcslot-golden-27A1", sizeBytes: 85)], currentBuild: "27A1",
        setup: VMImageProgress(step: "pulling", percent: 40), failure: "no", screenRunAt: Date(timeIntervalSince1970: 1)
    )

    private func decode(_ json: String) throws -> VMImageState {
        try PercolatorJSON.decoder().decode(VMImageState.self, from: Data(json.utf8))
    }

    private func roundTrip(_ envelope: Envelope) throws -> String {
        let data = try PercolatorJSON.encoder().encode(envelope)
        #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: data) == envelope)
        return String(decoding: data, as: UTF8.self)
    }

    @Test func requestsHaveTheirMethods() throws {
        let requests: [(Request, String)] = [
            (.vmImageStatus, "vmImage.status"), (.vmImageSetup, "vmImage.setup"), (.vmImageCancel, "vmImage.cancel"),
            (.vmImageDelete(VMImageDeleteParams(build: "27A1")), "vmImage.delete"),
        ]
        for (request, method) in requests {
            #expect(try roundTrip(.request(id: 1, request)).contains(#""method":"\#(method)""#))
        }
    }

    @Test func theResultAndEventCarryTheState() throws {
        #expect(try roundTrip(.response(id: 1, .vmImage(Self.state))).contains(#""vmImage""#))
        let event = Envelope.event(SequencedEvent(seq: 2, event: .vmImageUpdated(Self.state)))
        #expect(try roundTrip(event).contains(#""event":"vmImage.updated""#))
    }

    @Test func anEmptyOrHostileStateReadsAsUnknown() throws {
        #expect(try decode("{}") == VMImageState())
        let hostile = #"{"tart":"yes","images":3,"currentBuild":1,"setup":[],"failure":{},"screenRunAt":"never"}"#
        #expect(try decode(hostile) == VMImageState())
    }

    @Test func aBadImageDropsItselfAndABadPercentIsNone() throws {
        let state = try decode(#"{"images":[{"build":1},{"build":"A1","name":"n","sizeBytes":5}],"setup":{"percent":140},"new":1}"#)
        #expect(state.images == [VMImage(build: "A1", name: "n", sizeBytes: 5)])
        #expect(state.setup == VMImageProgress())
    }

    @Test func theSnapshotsStateIsOptionalAndNeverCostsTheWelcome() throws {
        let plain = #"{"projects":[],"sessions":[]"#
        let decoder = PercolatorJSON.decoder()
        #expect(try decoder.decode(Snapshot.self, from: Data((plain + "}").utf8)).vmImage == nil)
        #expect(try decoder.decode(Snapshot.self, from: Data((plain + #","vmImage":4}"#).utf8)).vmImage == nil)
        let snapshot = Snapshot(projects: [], sessions: [], vmImage: Self.state)
        #expect(try decoder.decode(Snapshot.self, from: PercolatorJSON.encoder().encode(snapshot)).vmImage == Self.state)
    }
}
