import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct LinkPreviewWireTests {
    @Test func requestRoundTrips() throws {
        let request = Request.linkPreview(LinkPreviewParams(url: "https://github.com/a/b/issues/1"))
        #expect(request.method == "link.preview")
        let data = try PercolatorJSON.encoder().encode(Envelope.request(id: 1, request))
        #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: data) == .request(id: 1, request))
    }

    @Test func previewRoundTripsWithEveryField() throws {
        let preview = LinkPreview(
            url: "https://github.com/a/b/pull/2", kind: .githubPullRequest, title: "Fix it", subtitle: "a/b", detail: "Body",
            number: 2, state: .merged, author: "octo", date: Date(timeIntervalSince1970: 1_700_000_000),
            fetchedAt: Date(timeIntervalSince1970: 1_700_000_100)
        )
        let envelope = Envelope.response(id: 2, .linkPreview(preview))
        let data = try PercolatorJSON.encoder().encode(envelope)
        #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: data) == envelope)
    }

    @Test func unknownKindDecodesAsGeneric() throws {
        let json = #"{"url":"u","kind":"linearIssue","title":"t","fetchedAt":"1970-01-01T00:00:00Z"}"#
        #expect(try PercolatorJSON.decoder().decode(LinkPreview.self, from: Data(json.utf8)).kind == .generic)
    }

    @Test func unknownStateDecodesAsNil() throws {
        let json = #"{"url":"u","kind":"githubIssue","title":"t","state":"locked","fetchedAt":"1970-01-01T00:00:00Z"}"#
        #expect(try PercolatorJSON.decoder().decode(LinkPreview.self, from: Data(json.utf8)).state == nil)
    }

    @Test func missingOptionalsDecode() throws {
        let json = #"{"url":"u","kind":"generic","title":"t","fetchedAt":"1970-01-01T00:00:00Z"}"#
        let preview = try PercolatorJSON.decoder().decode(LinkPreview.self, from: Data(json.utf8))
        #expect(preview.subtitle == nil && preview.number == nil && preview.date == nil)
    }

    @Test func previewUnavailableCodeRoundTrips() throws {
        let error = ProtocolError(code: .previewUnavailable, message: "x")
        let data = try PercolatorJSON.encoder().encode(error)
        #expect(try PercolatorJSON.decoder().decode(ProtocolError.self, from: data).code == .previewUnavailable)
    }

    @Test func bareKindDecodesUnknownStringAsGeneric() throws {
        let decoder = PercolatorJSON.decoder()
        #expect(try decoder.decode(LinkPreviewKind.self, from: Data(#""linearIssue""#.utf8)) == .generic)
        #expect(try decoder.decode(LinkPreviewKind.self, from: Data(#""githubRepo""#.utf8)) == .githubRepo)
    }
}
