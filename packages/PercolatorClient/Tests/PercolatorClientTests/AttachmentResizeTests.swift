import CoreGraphics
import Foundation
import ImageIO
import PercolatorProtocol
import Testing
import UniformTypeIdentifiers

@testable import PercolatorClient

/// #271: images resized before upload, measured at every preset, re-sent at another size; the draft's per-item size.
@MainActor @Suite(.timeLimit(.minutes(1))) struct AttachmentResizeTests {
    static let agent = AgentID(host: HostID(rawValue: "t"), local: "a")

    static func png(_ width: Int, _ height: Int) -> Data {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(red: 0.3, green: 0.4, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        _ = CGImageDestinationFinalize(destination)
        return data as Data
    }

    static func sent(_ transport: FakeAttachmentTransport, upload: UInt32) -> Data {
        transport.recorded.withLock { $0.chunks.filter { $0.uploadID == upload }.reduce(Data()) { $0 + $1.bytes } }
    }

    private func ready(_ uploads: AttachmentUploads, _ token: UploadToken) async -> AttachmentInfo? {
        await poll {
            switch uploads.states[token] {
            case .ready?, .failed?: true
            default: false
            }
        }
        if case .ready(let info)? = uploads.states[token] { return info }
        return nil
    }

    @Test func anImageIsMeasuredAtEveryPresetAndSentAtItsOwn() async throws {
        let transport = FakeAttachmentTransport()
        let uploads = AttachmentUploads(agent: Self.agent, transport: { transport })
        let original = Self.png(3000, 2000)
        let token = uploads.start(.data(original, name: "shot.png", mimeType: "image/png"), imageSize: .small)
        #expect(uploads.presets[token] == .small)
        let info = try #require(await ready(uploads, token))
        let sent = Self.sent(transport, upload: 1)
        #expect(ImageResizer.probe(.data(sent)) == ImageResizer.Probe(width: 1024, height: 683, resizable: true))
        #expect(info.size == Int64(sent.count))
        #expect(transport.recorded.withLock { $0.begins.first?.name } == "shot.png")
        let image = try #require(uploads.images[token])
        #expect(image.original == UploadImage.Size(width: 3000, height: 2000, bytes: Int64(original.count)))
        #expect(Set(image.resized.keys) == [.large, .medium, .small])
        #expect(image.size(for: .medium).width == 1568 && image.size(for: .small).bytes == Int64(sent.count))
        #expect(image.size(for: .original) == image.original)
        // The other presets' bytes are measured once the upload is done (the menu's labels).
        await poll { uploads.images[token]?.resized.values.allSatisfy { $0.bytes != nil } == true }
        #expect((uploads.images[token]?.size(for: .large).bytes ?? 0) > Int64(sent.count))
    }

    /// The first run only reads the header: pixel sizes for every preset, bytes for none before an encode.
    @Test func aProbeKnowsEveryPresetsPixelsWithoutEncoding() async throws {
        let image = try #require(await AttachmentUploads.probe(.data(Self.png(3000, 2000), name: "a.png", mimeType: "image/png")))
        #expect(image.resized.mapValues(\.width) == [.large: 2048, .medium: 1568, .small: 1024])
        #expect(image.resized.values.allSatisfy { $0.bytes == nil })
        #expect(await AttachmentUploads.probe(.data(Data("x".utf8), name: "a.png", mimeType: "image/png")) == nil)
        #expect(await AttachmentUploads.probe(.data(Data("x".utf8), name: "a.txt", mimeType: "text/plain")) == nil)
    }

    /// #1074: what the tile says is sent is what is sent.
    @Test func aFailedEncodeSendsTheOriginalAndForgetsThePresetsMeasure() async throws {
        let transport = FakeAttachmentTransport()
        let uploads = AttachmentUploads(agent: Self.agent, transport: { transport })
        uploads.resizer = { _, _ in nil }
        let original = Self.png(3000, 2000)
        let token = uploads.start(.data(original, name: "shot.png", mimeType: "image/png"), imageSize: .small)
        _ = try #require(await ready(uploads, token))
        #expect(Self.sent(transport, upload: 1) == original)
        let image = try #require(uploads.images[token])
        #expect(image.size(for: .small) == image.original)
    }

    @Test func resizingSendsItAgainFromTheSource() async throws {
        let transport = FakeAttachmentTransport()
        let uploads = AttachmentUploads(agent: Self.agent, transport: { transport })
        let original = Self.png(3000, 2000)
        let token = uploads.start(.data(original, name: "shot.png", mimeType: "image/png"), imageSize: .small)
        let first = try #require(await ready(uploads, token))
        #expect(uploads.resize(token, to: .original))
        #expect(uploads.states[token] == .uploading(0))
        let second = try #require(await ready(uploads, token))
        #expect(second.id != first.id)
        #expect(Self.sent(transport, upload: 2) == original)
        #expect(uploads.presets[token] == .original)
    }

    @Test func aResizeInFlightCancelsTheOldUploadAndOnlyTheNewOneLands() async throws {
        let transport = FakeAttachmentTransport()
        let uploads = AttachmentUploads(agent: Self.agent, transport: { transport })
        transport.holdChunks.withLock { $0 = true }
        let token = uploads.start(.data(Self.png(3000, 2000), name: "s.png", mimeType: "image/png"), imageSize: .large)
        await poll { transport.recorded.withLock { !$0.begins.isEmpty } }
        uploads.resize(token, to: .small)
        transport.holdChunks.withLock { $0 = false }
        let info = try #require(await ready(uploads, token))
        await poll { transport.recorded.withLock { $0.cancels.contains(1) } }
        #expect(ImageResizer.probe(.data(Self.sent(transport, upload: 2)))?.width == 1024)
        #expect(info.size == Int64(Self.sent(transport, upload: 2).count))
        #expect(transport.recorded.withLock { $0.finishes } == [2])
    }

    @Test func filesAndGoneSourcesAreNotResized() async throws {
        let transport = FakeAttachmentTransport()
        let uploads = AttachmentUploads(agent: Self.agent, transport: { transport })
        let text = Data("plain".utf8)
        let token = uploads.start(.data(text, name: "a.txt", mimeType: "text/plain"), imageSize: .small)
        _ = try #require(await ready(uploads, token))
        #expect(uploads.images[token] == nil)
        #expect(Self.sent(transport, upload: 1) == text)
        uploads.forget(token)
        #expect(!uploads.resize(token, to: .medium))
        #expect(uploads.presets[token] == nil)
        // An image already within every preset is measured but sent as it is.
        let small = Self.png(600, 400)
        let other = uploads.start(.data(small, name: "s.png", mimeType: "image/png"), imageSize: .small)
        _ = try #require(await ready(uploads, other))
        #expect(Self.sent(transport, upload: 2) == small)
        #expect(uploads.images[other]?.resized.isEmpty == true)
    }

    @Test func theProjectOverridesTheClientsSize() {
        #expect(ImageSizePolicy.effective(client: .large, project: nil) == .large)
        #expect(ImageSizePolicy.effective(client: .large, project: ProjectSettings()) == .large)
        let project = ProjectSettings(entries: [.imageSize: ProjectSettingEntry(shared: .string("small"))])
        #expect(ImageSizePolicy.effective(client: .original, project: project) == .small)
    }

    @Test func aDraftItemKeepsItsSizeAndSourceAndAFailedResizeRestoresIt() throws {
        var attachments = ComposerAttachments()
        let info = AttachmentInfo(id: AttachmentID(hashing: Data("a".utf8)), name: "s.png", kind: .image, mimeType: "image/png", size: 9)
        let file = attachments.add(name: "a.txt", kind: .file, size: 1, token: UploadToken(), imageSize: .small).item
        #expect(file?.imageSize == nil)
        _ = attachments.restore([PromptAttachment(number: 1, id: info.id, info: info)], text: "[Image #1]")
        let number = try #require(attachments.items.last?.number)
        let began = attachments.beginResize(number, to: .medium)
        let before = try #require(began)
        #expect(attachments.item(number)?.state == .uploading(0) && attachments.item(number)?.info == nil)
        attachments.endResize(number, preset: .medium, info: nil, before: before)
        #expect(attachments.item(number) == before)
        attachments.beginResize(number, to: .small)
        attachments.endResize(number, preset: .medium, info: info, before: before) // a stale answer
        #expect(attachments.item(number)?.state == .uploading(0))
        let small = AttachmentInfo(id: AttachmentID(hashing: Data("s".utf8)), name: "s.png", kind: .image, mimeType: "image/png", size: 3)
        attachments.endResize(number, preset: .small, info: small, before: before)
        #expect(attachments.item(number)?.info == small && attachments.item(number)?.size == 3)
    }

    @Test func sizeAndSourcePersistWithTheDraft() throws {
        var attachments = ComposerAttachments()
        let info = AttachmentInfo(id: AttachmentID(hashing: Data("a".utf8)), name: "s.png", kind: .image, mimeType: "image/png", size: 9)
        _ = attachments.restore([PromptAttachment(number: 1, id: info.id, info: info)], text: "[Image #1]")
        let number = try #require(attachments.items.first?.number)
        attachments.setSource(number, AttachmentID(hashing: Data("src".utf8)), imageSize: .medium)
        let decoded = try JSONDecoder().decode(ComposerAttachments.self, from: JSONEncoder().encode(attachments))
        #expect(decoded.item(number)?.imageSize == .medium)
        #expect(decoded.item(number)?.sourceID == AttachmentID(hashing: Data("src".utf8)))
        // Drafts written before #271 decode with neither.
        let old = #"{"items":[{"number":1,"info":{"id":"\#(info.id)","name":"s.png","kind":"image","mimeType":"image/png","size":9}}],"nextNumber":2}"#
        let legacy = try JSONDecoder().decode(ComposerAttachments.self, from: Data(old.utf8))
        #expect(legacy.item(1)?.imageSize == nil && legacy.item(1)?.sourceID == nil && legacy.item(1)?.info == info)
    }
}
