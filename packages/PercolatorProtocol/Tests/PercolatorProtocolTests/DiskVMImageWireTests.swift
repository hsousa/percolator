import Foundation
import Testing
@testable import PercolatorProtocol

/// Golden VM images on the disk wire (149, #1044).
@Suite(.timeLimit(.minutes(1))) struct DiskVMImageWireTests {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(json.utf8))
    }

    private static let usage = #"{"checkouts":[],"projectID":"h:p","scannedAt":"1970-01-01T00:00:00Z","volumes":[]"#

    @Test func anImageReclaimItemNamesItsBuild() throws {
        let item = DiskReclaimItem(kind: .vmImage, build: "27A1")
        let encoder = PercolatorJSON.encoder()
        encoder.outputFormatting = .sortedKeys
        #expect(String(decoding: try encoder.encode(item), as: UTF8.self) == #"{"build":"27A1","kind":"vmImage"}"#)
        #expect(try decode(DiskReclaimItem.self, #"{"build":"27A1","kind":"vmImage"}"#) == item)
    }

    @Test func anOlderAnswerHasNoImagesAndABadEntryDropsAlone() throws {
        #expect(try decode(DiskUsage.self, Self.usage + "}").vmImages == nil)
        #expect(try decode(DiskUsage.self, Self.usage + #","vmImages":3}"#).vmImages == nil)
        let mixed = Self.usage + #","vmImages":[{"build":1},{"build":"A1","name":"xcslot-golden-A1","sizeBytes":5}]}"#
        #expect(try decode(DiskUsage.self, mixed).vmImages == [
            DiskVMImage(build: "A1", name: "xcslot-golden-A1", sizeBytes: 5, current: nil)
        ])
    }

    @Test func aMalformedNotIgnoredFlagReadsAsNone() throws {
        let json = #"{"derivedDataBytes":0,"disposableBytes":0,"path":"/w","sessionIDs":[],"simulatorBytes":0,"worktreeBytes":0"#
        #expect(try decode(DiskCheckoutUsage.self, json + #","vmResultsNotIgnored":"yes"}"#).vmResultsNotIgnored == nil)
        #expect(try decode(DiskCheckoutUsage.self, json + #","vmResultsNotIgnored":true}"#).vmResultsNotIgnored == true)
    }
}
