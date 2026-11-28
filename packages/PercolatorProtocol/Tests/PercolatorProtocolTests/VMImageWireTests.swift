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
            (.vmImageStatus, "vmImage.status"), (.vmImageSetup(VMImageSetupParams()), "vmImage.setup"), (.vmImageCancel, "vmImage.cancel"),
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

    // 153 (#1067)

    @Test func setupParamsGolden() throws {
        let full = Envelope.request(id: 1, .vmImageSetup(VMImageSetupParams(xcode: "27.2", source: "r:27.1", update: true)))
        #expect(try roundTrip(full).contains(#""params":{"source":"r:27.1","update":true,"xcode":"27.2"}"#))
        // `update` false and nil fields are omitted.
        #expect(try roundTrip(.request(id: 1, .vmImageSetup(VMImageSetupParams()))).contains(#""params":{}"#))
    }

    @Test func aSetupWithoutParamsCreatesForTheActiveXcode() throws {
        let json = #"{"type":"req","id":1,"method":"vmImage.setup"}"#
        let envelope = try PercolatorJSON.decoder().decode(Envelope.self, from: Data(json.utf8))
        #expect(envelope == .request(id: 1, .vmImageSetup(VMImageSetupParams())))
    }

    @Test func malformedSetupParamsFailTheRequest() {
        for params in [#"{"xcode":1}"#, #"{"source":[]}"#, #"{"update":"yes"}"#] {
            let json = #"{"type":"req","id":1,"method":"vmImage.setup","params":\#(params)}"#
            #expect(throws: (any Error).self) { try PercolatorJSON.decoder().decode(Envelope.self, from: Data(json.utf8)) }
        }
    }

    @Test func theSourceNeededAndTheSetupsXcodeRoundTrip() throws {
        let needed = VMImageSourceNeeded(
            xcode: "27D5", xcodeVersion: "27.3", xcodeBuild: "27D5", tag: "27.3", repository: "ghcr.io/c/x", tags: ["27", "27.1"])
        let state = VMImageState(setup: VMImageProgress(step: "s", xcode: "27D5"), sourceNeeded: needed)
        let data = try PercolatorJSON.encoder().encode(state)
        #expect(try PercolatorJSON.decoder().decode(VMImageState.self, from: data) == state)
        #expect(needed.source(tag: "27.1") == "ghcr.io/c/x:27.1")
    }

    @Test func aHostileSourceNeededReadsAsNone() throws {
        #expect(try decode(#"{"sourceNeeded":{"xcodeBuild":1,"repository":"r"}}"#).sourceNeeded == nil)
        #expect(try decode(#"{"sourceNeeded":{"xcodeBuild":"B"}}"#).sourceNeeded == nil)
        let lossy = try decode(#"{"sourceNeeded":{"xcodeBuild":"B","repository":"r","tags":[1,"27"],"tag":3,"xcodeVersion":[]},"setup":{"xcode":2}}"#)
        #expect(lossy.sourceNeeded == VMImageSourceNeeded(xcodeVersion: "", xcodeBuild: "B", repository: "r", tags: ["27"]))
        #expect(lossy.setup == VMImageProgress())
    }
}
