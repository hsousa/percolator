import Foundation
import Testing
@testable import PercolatorProtocol

/// 82 (#271): `attachment.derive`, a screenshot's `imageSize`/`attachmentSource`, the `attachments.imageSize` project key.
@Suite(.timeLimit(.minutes(1))) struct ImageSizeWireTests {
    static let agent = AgentID(host: HostID(rawValue: "h"), local: "a")
    static let id = AttachmentID(hashing: Data("x".utf8))
    static let info = AttachmentInfo(id: id, name: "s.png", kind: .image, mimeType: "image/png", size: 3)

    private func json(_ value: some Encodable) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ raw: String) throws -> T {
        try PercolatorJSON.decoder().decode(T.self, from: Data(raw.utf8))
    }

    @Test func deriveIsARequestAnsweredWithAnAttachment() throws {
        let request = Request.attachmentDerive(AttachmentDeriveParams(agentID: Self.agent, id: Self.id, imageSize: .small))
        #expect(request.method == "attachment.derive")
        let envelope = Envelope.request(id: 1, request)
        #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: PercolatorJSON.encoder().encode(envelope)) == envelope)
        #expect(try json(AttachmentDeriveParams(agentID: Self.agent, id: Self.id, imageSize: .small))
            == #"{"agentID":"h:a","id":"\#(Self.id)","imageSize":"small"}"#)
        let raw = #"{"agentID":"h:a","id":"\#(Self.id)","imageSize":"huge"}"#
        #expect(try decode(AttachmentDeriveParams.self, raw).imageSize == .original)
        #expect(throws: DecodingError.self) { try decode(AttachmentDeriveParams.self, #"{"agentID":"h:a","id":"\#(Self.id)"}"#) }
    }

    @Test func screenshotParamsCarryTheSizeOnlyWhenSet() throws {
        let session = SessionID(host: HostID(rawValue: "h"), local: "s")
        let plain = SimulatorScreenshotParams(sessionID: session, udid: "U", attachTo: Self.agent)
        #expect(try !json(plain).contains("imageSize"))
        let sized = SimulatorScreenshotParams(sessionID: session, udid: "U", attachTo: Self.agent, imageSize: .medium)
        #expect(try json(sized).contains(#""imageSize":"medium""#))
        #expect(try decode(SimulatorScreenshotParams.self, json(sized)) == sized)
        #expect(try decode(SimulatorScreenshotParams.self, json(plain)).imageSize == nil)
    }

    @Test func screenshotAnswerSourceIsTolerant() throws {
        let shot = SimulatorScreenshot(png: Data([1]), attachmentID: Self.id, attachment: Self.info, attachmentSource: Self.info)
        #expect(try decode(SimulatorScreenshot.self, json(shot)) == shot)
        #expect(try !json(SimulatorScreenshot(png: Data([1]), attachmentID: nil)).contains("attachmentSource"))
        let malformed = #"{"png":"AQ==","attachmentSource":{"id":"nope"}}"#
        let decoded = try decode(SimulatorScreenshot.self, malformed)
        #expect(decoded.attachmentSource == nil)
        #expect(decoded.png == Data([1]))
    }

    @Test func theProjectKeyAndItsUserLayer() throws {
        #expect(ProjectSettingKey.imageSize.rawValue == "attachments.imageSize")
        var user = ProjectUserSettings()
        user[.imageSize] = .string("small")
        #expect(user.imageSize == "small")
        #expect(!user.isEmpty)
        #expect(try json(user) == #"{"imageSize":"small"}"#)
        #expect(try decode(ProjectUserSettings.self, ##"{"imageSize":5,"tint":"#fff"}"##) == ProjectUserSettings(tint: "#fff"))
        let settings = ProjectSettings(entries: [.imageSize: ProjectSettingEntry(user: .string("medium"))])
        #expect(settings.imageSize == .medium)
        #expect(ProjectSettings(entries: [.imageSize: ProjectSettingEntry(user: .string("huge"))]).imageSize == nil)
        #expect(ProjectSettings().imageSize == nil)
    }
}
