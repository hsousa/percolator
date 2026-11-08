import CryptoKit
import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct AttachmentWireTests {
    static let agent = AgentID(host: HostID(rawValue: "h"), local: "a")
    static let hex = String(repeating: "ab", count: 32)
    static var id: AttachmentID { AttachmentID(rawValue: hex)! }
    static var info: AttachmentInfo { AttachmentInfo(id: id, name: "shot.png", kind: .image, mimeType: "image/png", size: 42) }

    static func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(json.utf8))
    }

    static func roundTrip<T: Codable & Equatable>(_ value: T) throws -> T {
        try PercolatorJSON.decoder().decode(T.self, from: PercolatorJSON.encoder().encode(value))
    }

    @Test func idAcceptsOnly64LowercaseHex() {
        #expect(AttachmentID(rawValue: Self.hex) != nil)
        #expect(AttachmentID(rawValue: Self.hex.uppercased()) == nil)
        #expect(AttachmentID(rawValue: String(Self.hex.dropLast())) == nil)
        #expect(AttachmentID(rawValue: Self.hex + "a") == nil)
        #expect(AttachmentID(rawValue: String(repeating: "g", count: 64)) == nil)
        #expect(AttachmentID(rawValue: "") == nil)
        #expect(AttachmentID(rawValue: "../" + String(Self.hex.dropFirst(3))) == nil)
    }

    @Test func idHashesWithSHA256() {
        let data = Data("hello".utf8)
        #expect(AttachmentID(hashing: data).rawValue == "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824")
        #expect(AttachmentID(digest: SHA256.hash(data: data)) == AttachmentID(hashing: data))
    }

    @Test func invalidIDFailsDecode() {
        #expect(throws: DecodingError.self) { try Self.decode(AttachmentID.self, #""ABC""#) }
        #expect(throws: DecodingError.self) { try Self.decode(AttachmentID.self, "7") }
    }

    @Test func unknownKindDecodesAsFile() throws {
        #expect(try Self.decode(AttachmentKind.self, #""video""#) == .file)
        #expect(try Self.decode(AttachmentKind.self, #""image""#) == .image)
    }

    @Test func infoAndPromptAttachmentRoundTrip() throws {
        #expect(try Self.roundTrip(Self.info) == Self.info)
        let bare = PromptAttachment(number: 3, id: Self.id)
        #expect(try Self.roundTrip(bare) == bare)
        let filled = PromptAttachment(number: 3, id: Self.id, info: Self.info)
        #expect(try Self.roundTrip(filled) == filled)
    }

    @Test func limitsAreTheSpecValues() {
        #expect(AttachmentLimits.maxFileBytes == 512 * 1024 * 1024)
        #expect(AttachmentLimits.maxPerPrompt == 20)
        #expect(AttachmentLimits.chunkBytes == 1024 * 1024)
        #expect(AttachmentLimits.maxReadBytes == 8 * 1024 * 1024)
        #expect(AttachmentLimits.maxNameBytes == 255)
        #expect(AttachmentLimits.maxMimeTypeBytes == 127)
    }

    @Test func attachmentDataAnswerFitsAFrameAtTheReadLimit() throws {
        let data = Data(count: Int(AttachmentLimits.maxReadBytes))
        let envelope = Envelope.response(id: 1, .attachmentData(AttachmentData(info: Self.info, data: data)))
        #expect(FrameCodec.fits(try envelope.frame()))
    }

    @Test func requestsRoundTripWithTheirMethods() throws {
        let requests: [(Request, String)] = [
            (.attachmentBegin(AttachmentBeginParams(agentID: Self.agent, name: "a.png", mimeType: "image/png", size: 9)), "attachment.begin"),
            (.attachmentFinish(AttachmentUploadTarget(uploadID: 7)), "attachment.finish"),
            (.attachmentCancel(AttachmentUploadTarget(uploadID: 7)), "attachment.cancel"),
            (.attachmentRead(AttachmentReadParams(agentID: Self.agent, id: Self.id)), "attachment.read"),
        ]
        for (request, method) in requests {
            #expect(request.method == method)
            let data = try PercolatorJSON.encoder().encode(Envelope.request(id: 1, request))
            #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: data) == .request(id: 1, request))
        }
    }

    @Test func responsesRoundTrip() throws {
        let responses: [Response] = [
            .attachmentUpload(AttachmentUpload(uploadID: 4)),
            .attachment(Self.info),
            .attachmentData(AttachmentData(info: Self.info, data: Data([1, 2, 3]))),
        ]
        for response in responses {
            let data = try PercolatorJSON.encoder().encode(Envelope.response(id: 2, response))
            #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: data) == .response(id: 2, response))
        }
    }

    @Test func newErrorCodesRoundTrip() throws {
        for code in [ProtocolError.Code.attachmentTooLarge, .attachmentNotFound] {
            #expect(try Self.roundTrip(ProtocolError(code: code, message: "m")).code == code)
        }
    }

    @Test func promptParamsWithoutAttachmentsDecodeFromAnOlderClient() throws {
        let params = try Self.decode(AgentPromptParams.self, #"{"agentID":"h:a","text":"hi"}"#)
        #expect(params.attachments == nil)
        let full = AgentPromptParams(agentID: Self.agent, text: "", attachments: [PromptAttachment(number: 1, id: Self.id)])
        #expect(try Self.roundTrip(full) == full)
    }

    @Test func promptParamsWithAMalformedAttachmentFailDecode() {
        // Requests are strict: the daemon answers invalidRequest rather than sending a prompt without its attachment.
        #expect(throws: DecodingError.self) {
            try Self.decode(AgentPromptParams.self, #"{"agentID":"h:a","text":"hi","attachments":[{"number":1,"id":"nope"}]}"#)
        }
    }

    @Test func userMessageAttachmentsAreOptionalAndTolerant() throws {
        let old = try Self.decode(UserMessage.self, #"{"id":"u","text":"t"}"#)
        #expect(old.attachments == nil)
        // Token numbers ride with each attachment (a gap: #1 was removed from the draft before sending).
        let message = UserMessage(id: "u", text: "t", parentToolUseID: nil, attachments: [
            PromptAttachment(number: 2, id: Self.id, info: Self.info), PromptAttachment(number: 3, id: Self.id, info: Self.info),
        ])
        #expect(try Self.roundTrip(message) == message)
        // A hostile list never drops the message: bad entries go, good ones stay.
        let info = #"{"id":"\#(Self.hex)","name":"a","kind":"image","mimeType":"image/png","size":1}"#
        let json = #"{"id":"u","text":"t","attachments":[{"number":1,"id":"bad"},{"id":"\#(Self.hex)"},{"number":4,"id":"\#(Self.hex)","info":\#(info)}]}"#
        let decoded = try Self.decode(UserMessage.self, json)
        #expect(decoded.attachments?.map(\.number) == [4])
        #expect(decoded.attachments?.first?.info?.name == "a")
        #expect(try Self.decode(UserMessage.self, #"{"id":"u","text":"t","attachments":"x"}"#).attachments == nil)
    }

    @Test func sessionCreateHasNoAttachments() throws {
        let project = ProjectID(host: HostID(rawValue: "h"), local: "p")
        let json = try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(SessionCreateParams(projectID: project, name: "n", workspace: .root, prompt: "p"))) as? [String: Any]
        #expect(json?["attachments"] == nil)
    }

    @Test func queuedPromptAttachmentsAreTolerantAndCapped() throws {
        let date = Date(timeIntervalSince1970: 0)
        let prompt = QueuedPrompt(id: "q", text: "t", queuedAt: date, attachments: [PromptAttachment(number: 1, id: Self.id, info: Self.info)])
        #expect(try Self.roundTrip(prompt) == prompt)
        #expect(try Self.decode(QueuedPrompt.self, #"{"id":"q","text":"t","queuedAt":"1970-01-01T00:00:00Z"}"#).attachments == nil)
        let bad = #"{"id":"q","text":"t","queuedAt":"1970-01-01T00:00:00Z","attachments":[{"number":1,"id":"x"},{"number":2,"id":"\#(Self.hex)"}]}"#
        #expect(try Self.decode(QueuedPrompt.self, bad).attachments?.map(\.number) == [2])
        let many = (1...30).map { #"{"number":\#($0),"id":"\#(Self.hex)"}"# }.joined(separator: ",")
        let capped = #"{"id":"q","text":"t","queuedAt":"1970-01-01T00:00:00Z","attachments":[\#(many)]}"#
        #expect(try Self.decode(QueuedPrompt.self, capped).attachments?.count == AttachmentLimits.maxPerPrompt)
    }

    @Test func lossyAttachmentsDropNonPositiveNumbersAndKeepTheFirstPerNumber() throws {
        let a = String(repeating: "a", count: 64), b = String(repeating: "b", count: 64)
        let list = #"[{"number":0,"id":"\#(a)"},{"number":-2,"id":"\#(a)"},{"number":3,"id":"\#(a)"},{"number":3,"id":"\#(b)"},{"number":4,"id":"\#(b)"}]"#
        let message = try Self.decode(UserMessage.self, #"{"id":"u","text":"t","attachments":\#(list)}"#)
        #expect(message.attachments?.map(\.number) == [3, 4])
        #expect(message.attachments?.first?.id.rawValue == a)
        let queued = try Self.decode(QueuedPrompt.self, #"{"id":"q","text":"t","queuedAt":"1970-01-01T00:00:00Z","attachments":\#(list)}"#)
        #expect(queued.attachments?.map(\.number) == [3, 4])
    }

    @Test func aBadInfoDegradesToNilKeepingTheEntry() throws {
        let json = #"{"number":2,"id":"\#(Self.hex)","info":{"id":"nope","name":5}}"#
        let decoded = try Self.decode(PromptAttachment.self, json)
        #expect(decoded.number == 2)
        #expect(decoded.id == Self.id)
        #expect(decoded.info == nil)
        let message = try Self.decode(UserMessage.self, #"{"id":"u","text":"t","attachments":[\#(json)]}"#)
        #expect(message.attachments?.count == 1)
        #expect(message.attachments?.first?.info == nil)
    }

    @Test func queueTakenCarriesAttachments() throws {
        #expect(try Self.decode(QueueTaken.self, #"{"text":"t"}"#).attachments == nil)
        let taken = QueueTaken(text: "t", attachments: [PromptAttachment(number: 1, id: Self.id, info: Self.info)])
        #expect(try Self.roundTrip(taken) == taken)
    }
}
