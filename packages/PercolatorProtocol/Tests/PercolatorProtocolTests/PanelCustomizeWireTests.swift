import Foundation
import Testing
@testable import PercolatorProtocol

/// Customize a bundled panel on the wire (224, #1430).
@Suite(.timeLimit(.minutes(1))) struct PanelCustomizeWireTests {
    private func json(_ value: some Encodable) throws -> String {
        let encoder = PercolatorJSON.encoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ text: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(text.utf8))
    }

    @Test func requestsArePinnedAndGatedForOlderPeers() throws {
        let named = PanelBundledParams(panel: "prs")
        let pinned: [(Request, String, String)] = [
            (.panelCustomize(named), "panel.customize", #"{"panel":"prs"}"#),
            (.panelCompare(named), "panel.compare", #"{"panel":"prs"}"#),
            (.panelKeepCustomized(PanelKeepCustomizedParams(panel: "prs", version: "ab")), "panel.keepCustomized", #"{"panel":"prs","version":"ab"}"#),
            (.panelResetToBundled(named), "panel.resetToBundled", #"{"panel":"prs"}"#),
        ]
        for (request, method, params) in pinned {
            let envelope = Envelope.request(id: 3, request)
            #expect(try json(envelope) == #"{"id":3,"method":"\#(method)","params":\#(params),"type":"req"}"#)
            #expect(try decode(Envelope.self, json(envelope)) == envelope)
            #expect(!ProtocolFeature.isSupported(method: method, byPeer: 223) && ProtocolFeature.isSupported(method: method, byPeer: 224))
        }
    }

    @Test func aComparisonRoundTrips() throws {
        let hunk = DiffHunk(header: "@@ -1 +1 @@", oldStart: 1, oldCount: 1, newStart: 1, newCount: 1, lines: [
            DiffHunkLine(kind: .removed, oldNumber: 1, newNumber: nil, text: "a"), DiffHunkLine(kind: .added, oldNumber: nil, newNumber: 1, text: "b"),
        ])
        let comparison = PanelComparison(panel: "prs", version: "ab", files: [
            PanelFileChange(path: "a.js", status: .modified, hunks: [hunk]), PanelFileChange(path: "x.png", status: .added, isBinary: true),
        ])
        #expect(comparison.files.map(\.id) == ["a.js", "x.png"])
        let response = Envelope.response(id: 4, .panelComparison(comparison))
        #expect(try json(response).contains(#""result":{"kind":"panelComparison","value":{"files":["#))
        #expect(try decode(Envelope.self, json(response)) == response)
    }

    @Test func customizationIsOptionalAndAnUnknownOneReadsNil() throws {
        for state in PanelCustomization.allCases {
            let info = PanelInfo(name: "x", source: .host, folder: "/f", customization: state)
            #expect(try decode(PanelInfo.self, json(info)) == info)
        }
        #expect(try decode(PanelInfo.self, #"{"name":"x","folder":"/f","customization":"later"}"#).customization == nil)
        let bare = try json(PanelInfo(name: "x", source: .host, folder: "/f"))
        #expect(!bare.contains("customization"))
        let view = try decode(PanelView.self, #"{"sessionID":"h:s","tabID":"h:t","customization":7}"#)
        #expect(view.customization == nil)
        #expect(try decode(PanelView.self, #"{"sessionID":"h:s","tabID":"h:t","customization":"outdated"}"#).customization == .outdated)
    }
}
