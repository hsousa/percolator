import Foundation
import Testing
@testable import PercolatorProtocol

/// Project panel approval on the wire (203, #1417, ADR 0050): `panel.trust`, a view's pending `approval`, and the approved
/// hashes a project keeps but never sends.
@Suite(.timeLimit(.minutes(1))) struct PanelTrustWireTests {
    static let session = PanelWireTests.session
    static let tab = PanelWireTests.tab

    private func json(_ value: some Encodable) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ text: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(text.utf8))
    }

    @Test func panelTrustIsPinned() throws {
        let trust = Envelope.request(id: 7, .panelTrust(PanelTrustParams(sessionID: Self.session, panel: "prs", hash: "ab")))
        #expect(try json(trust) == #"{"id":7,"method":"panel.trust","params":{"hash":"ab","panel":"prs","sessionID":"h:s"},"type":"req"}"#)
        #expect(try decode(Envelope.self, try json(trust)) == trust)
        #expect(throws: (any Error).self) {
            try decode(Envelope.self, #"{"id":7,"method":"panel.trust","params":{"panel":"prs","sessionID":"h:s"},"type":"req"}"#)
        }
    }

    @Test func aViewWaitingForApprovalIsPinned() throws {
        let view = PanelView(sessionID: Self.session, tabID: Self.tab, approval: PanelApproval(panel: "prs", path: "/r/.percolator/panels/prs", hash: "ab", changed: true))
        let text = try json(view)
        #expect(text == #"{"approval":{"changed":true,"hash":"ab","panel":"prs","path":"/r/.percolator/panels/prs"},"running":false,"sessionID":"h:s","tabID":"h:pn1"}"#)
        #expect(try decode(PanelView.self, text) == view)
    }

    @Test func aMalformedApprovalReadsNilAndAMissingChangedFalse() throws {
        let garbled = try decode(PanelView.self, #"{"sessionID":"h:s","tabID":"h:pn1","running":false,"approval":{"panel":"p"}}"#)
        #expect(garbled.approval == nil)
        let older = try decode(PanelApproval.self, #"{"panel":"p","path":"/p","hash":"h"}"#)
        #expect(older == PanelApproval(panel: "p", path: "/p", hash: "h", changed: false))
        #expect(try decode(PanelApproval.self, #"{"panel":"p","path":"/p","hash":"h","changed":"y"}"#).changed == false)
    }

    @Test func approvedPanelsArePersistedButNeverOnTheWire() throws {
        let project = Project(id: ProjectID(host: HostID(rawValue: "h"), local: "p"), name: "p", path: "/p", isGitRepository: true, trustedPanels: ["prs": "ab"])
        #expect(!(try json(project)).contains("trustedPanels"))
        let encoder = PercolatorJSON.encoder()
        encoder.userInfo[.persistsLegacyProjectSettings] = true
        #expect(try PercolatorJSON.decoder().decode(Project.self, from: encoder.encode(project)).trustedPanels == ["prs": "ab"])
        let malformed = #"{"id":"h:p","name":"p","path":"/p","isGitRepository":true,"trustedPanels":["x"]}"#
        #expect(try decode(Project.self, malformed).trustedPanels == nil)
    }
}
