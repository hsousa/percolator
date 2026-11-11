import Foundation
import Testing
@testable import PercolatorProtocol

/// File preview tabs on the wire (88, #475, ADR 0004).
@Suite(.timeLimit(.minutes(1))) struct PreviewTabWireTests {
    static let host = HostID(rawValue: "h")
    static let session = SessionID(host: host, local: "s")
    static let tab = PreviewTabID(host: host, local: "p1")
    static let base = #"{"id":"h:s","projectID":"h:p","name":"n","workspace":{"root":{}},"status":"idle","agents":[],"createdAt":"1970-01-01T00:00:00.000Z","lastActivityAt":"1970-01-01T00:00:00.000Z""#

    private func json(_ value: some Encodable) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self)
    }

    private func session(_ tail: String) throws -> Session {
        try PercolatorJSON.decoder().decode(Session.self, from: Data((Self.base + tail + "}").utf8))
    }

    @Test func thePreviewSurfaceIsPinnedAndABadIDStaysUnknown() throws {
        #expect(try json(Surface.preview(Self.tab)) == #"{"id":"h:p1","kind":"preview"}"#)
        let decoded = try PercolatorJSON.decoder().decode(Surface.self, from: Data(#"{"id":"h:p1","kind":"preview"}"#.utf8))
        #expect(decoded == .preview(Self.tab))
        #expect(Surface.preview(Self.tab).id == "preview:h:p1")
        let bad = try PercolatorJSON.decoder().decode(Surface.self, from: Data(#"{"kind":"preview","id":"nohost"}"#.utf8))
        #expect(bad == .unknown(kind: "preview", id: "nohost"))
    }

    @Test func previewOpenAndItsAnswerArePinned() throws {
        let request = Envelope.request(id: 3, .previewOpen(PreviewOpenParams(sessionID: Self.session, path: "/tmp/a.md", region: .main)))
        #expect(try json(request) == #"{"id":3,"method":"preview.open","params":{"path":"/tmp/a.md","region":"main","sessionID":"h:s"},"type":"req"}"#)
        let bare = Envelope.request(id: 4, .previewOpen(PreviewOpenParams(sessionID: Self.session, path: "a.md")))
        #expect(try json(bare) == #"{"id":4,"method":"preview.open","params":{"path":"a.md","sessionID":"h:s"},"type":"req"}"#)
        let answer = Envelope.response(id: 3, .previewTab(PreviewTab(id: Self.tab, path: "a.md")))
        #expect(try json(answer) == #"{"id":3,"ok":true,"result":{"kind":"previewTab","value":{"id":"h:p1","path":"a.md"}},"type":"res"}"#)
        for envelope in [request, bare, answer] {
            #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: PercolatorJSON.encoder().encode(envelope)) == envelope)
        }
    }

    @Test func anOlderSessionHasNoPreviewTabsAndAGarbledListReadsNil() throws {
        #expect(try session("").previewTabs == nil)
        #expect(try session(#","previewTabs":7"#).previewTabs == nil)
        #expect(try session(#","previewTabs":[]"#).previewTabs == nil)
    }

    @Test func hostilePreviewTabsDropBadEntriesAndRepeatedIDs() throws {
        let tail = #","previewTabs":[{"id":"h:p1","path":"a.md"},{"id":"h:p1","path":"b.md"},{"id":"h:p2"},{"id":"h:p3","path":""},"#
            + #"{"id":"nohost","path":"c.md"},{"id":"h:p4","path":7},{"id":"h:p5","path":"/tmp/d.pdf"}]"#
        let decoded = try session(tail)
        #expect(decoded.previewTabs == [
            PreviewTab(id: Self.tab, path: "a.md"), PreviewTab(id: PreviewTabID(host: Self.host, local: "p5"), path: "/tmp/d.pdf"),
        ])
        #expect(try PercolatorJSON.decoder().decode(Session.self, from: PercolatorJSON.encoder().encode(decoded)) == decoded)
    }

    @Test func reconcilingDropsThePreviewSurfaceOfAGoneTab() throws {
        var old = try session(#","previewTabs":[{"id":"h:p1","path":"a.md"}]"#)
        var layout = old.effectiveLayout
        layout.side.append(.preview(Self.tab))
        old.layout = layout
        var new = old
        new.previewTabs = nil
        #expect(layout.reconciled(from: old, to: new).region(of: .preview(Self.tab)) == nil)
        #expect(layout.reconciled(from: old, to: old).region(of: .preview(Self.tab)) == .side)
    }
}
