import Foundation
import Testing
@testable import PercolatorProtocol

/// 273 (#1734): `disk.skipped`, what cleanup rules match but never delete.
@Suite(.timeLimit(.minutes(1))) struct DiskSkippedWireTests {
    private func golden(_ envelope: Envelope, _ json: String) throws {
        #expect(String(decoding: try PercolatorJSON.encoder().encode(envelope), as: UTF8.self) == json)
        #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: Data(json.utf8)) == envelope)
    }

    @Test func goldens() throws {
        try golden(
            .request(id: 1, .diskSkipped(DiskSkippedParams(projectID: ProjectID(host: HostID(rawValue: "mac"), local: "p")))),
            #"{"id":1,"method":"disk.skipped","params":{"projectID":"mac:p"},"type":"req"}"#)
        try golden(
            .response(id: 1, .diskSkipped(DiskSkipped(paths: [".env.local", "b"]))),
            #"{"id":1,"ok":true,"result":{"kind":"diskSkipped","value":{"paths":[".env.local","b"],"total":2}},"type":"res"}"#)
        // Can't tell is not "nothing".
        try golden(
            .response(id: 1, .diskSkipped(DiskSkipped(paths: nil))),
            #"{"id":1,"ok":true,"result":{"kind":"diskSkipped","value":{"total":0}},"type":"res"}"#)
        #expect(ProtocolFeature.all.first { $0.method == "disk.skipped" }?.since == 273)
    }

    @Test func aLongListIsCutButCounted() {
        let skipped = DiskSkipped(paths: (0..<150).map(String.init))
        #expect(skipped.paths?.count == DiskSkipped.maxPaths && skipped.total == 150)
    }
}
