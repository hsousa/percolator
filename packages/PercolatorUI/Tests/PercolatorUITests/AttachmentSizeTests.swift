import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import PercolatorClient
import PercolatorProtocol
import Testing

@testable import PercolatorUI

/// #271: the strip's Size menu (pure) and the draft's resize of a stored image (daemon-derived) and of an upload.
@MainActor @Suite(.timeLimit(.minutes(1))) struct AttachmentSizeTests {
    nonisolated static let agent = AgentID(host: HostID(rawValue: "h"), local: "a")
    nonisolated static let shot = AttachmentInfo(id: AttachmentID(hashing: Data("large".utf8)), name: "Shot.png", kind: .image, mimeType: "image/png", size: 600_000)
    nonisolated static let small = AttachmentInfo(id: AttachmentID(hashing: Data("small".utf8)), name: "Shot.png", kind: .image, mimeType: "image/png", size: 180_000)
    nonisolated static let source = AttachmentID(hashing: Data("full".utf8))

    static func item(kind: AttachmentKind = .image, imageSize: ImageSizePreset? = .large) -> ComposerAttachments.Item {
        var attachments = ComposerAttachments()
        var info = shot
        info.kind = kind
        attachments.restore([PromptAttachment(number: 1, id: info.id, info: info)], text: "[Image #1]")
        if let imageSize { attachments.setSource(1, source, imageSize: imageSize) }
        return attachments.items[0]
    }

    @Test func theMenuListsEveryPresetWithWhatItSends() throws {
        let image = UploadImage(
            original: .init(width: 3024, height: 1964, bytes: 2_100_000),
            resized: [.large: .init(width: 2048, height: 1330, bytes: 610_000), .small: .init(width: 1024, height: 665, bytes: 180_000)])
        let menu = try #require(AttachmentSizeMenu.make(item: Self.item(), image: image, canResize: true))
        #expect(menu.current == .large && menu.available)
        #expect(menu.options.map(\.preset) == [.large, .medium, .small, .original])
        #expect(menu.options[0].label.hasPrefix("Large — 2048 × 1330 · "))
        // Medium leaves this image as it is: the original's size.
        #expect(menu.options[1].label.hasPrefix("Medium — 3024 × 1964 · "))
        #expect(menu.options[3].label.hasPrefix("Original — 3024 × 1964 · "))
    }

    @Test func withoutMeasuredSizesTheMenuNamesTheEdge() throws {
        let menu = try #require(AttachmentSizeMenu.make(item: Self.item(), image: nil, canResize: false))
        #expect(menu.options.map(\.label) == ["Large — 2048 px", "Medium — 1568 px", "Small — 1024 px", "Original"])
        #expect(!menu.available)
        #expect(AttachmentSizeMenu.make(item: Self.item(kind: .file), image: nil, canResize: true) == nil)
        #expect(AttachmentSizeMenu.make(item: Self.item(imageSize: nil), image: nil, canResize: true) == nil)
    }

    @Test func theTooltipNamesTheSize() {
        let chip = AttachmentChip(item: Self.item(imageSize: .medium), placement: .placed)
        #expect(chip.tooltip.split(separator: "\n").contains("Medium"))
    }

    private func draft(_ host: DraftHost, derive: (@MainActor (AttachmentID, ImageSizePreset) async throws -> AttachmentInfo)?) -> ComposerDraft {
        var hooks = host.hooks
        hooks.derive = derive
        let uploads = AttachmentUploads(agent: Self.agent, transport: { GatedAttachmentTransport() })
        return ComposerDraft(text: "", attachments: ComposerAttachments(), uploads: uploads, hooks: hooks)
    }

    @Test func aStoredShotIsDerivedAtAnotherSizeAndKeepsItsSource() async throws {
        let host = DraftHost()
        var asked: [(AttachmentID, ImageSizePreset)] = []
        let draft = draft(host) { id, preset in
            asked.append((id, preset))
            return Self.small
        }
        #expect(draft.attachStored(StoredAttachment(info: Self.shot, source: Self.source, imageSize: .large)) == nil)
        let number = try #require(draft.attachments.items.first?.number)
        #expect(draft.canResize(number))
        draft.resize(number, to: .small)
        #expect(draft.attachments.item(number)?.state == .uploading(0))
        await expectEventually("derived") { draft.attachments.item(number)?.info == Self.small }
        #expect(asked.map(\.0) == [Self.source] && asked.map(\.1) == [.small])
        let item = try #require(draft.attachments.item(number))
        #expect(item.imageSize == .small && item.sourceID == Self.source && item.state == .ready)
        #expect(host.persisted.last?.item(number)?.info == Self.small)
        // The same size again asks nothing.
        draft.resize(number, to: .small)
        #expect(asked.count == 1)
    }

    @Test func aFailedDeriveLeavesTheItemAsItWas() async throws {
        let host = DraftHost()
        let draft = draft(host) { _, _ in throw ProtocolError(code: .attachmentNotFound, message: "No attachment x") }
        draft.attachStored(StoredAttachment(info: Self.shot, source: Self.source, imageSize: .large))
        let number = try #require(draft.attachments.items.first?.number)
        let before = draft.attachments.item(number)
        draft.resize(number, to: .small)
        await expectEventually("restored") { draft.attachments.item(number)?.state == .ready }
        #expect(draft.attachments.item(number) == before)
    }

    @Test func itemsWithoutASourceCantBeResized() throws {
        let host = DraftHost()
        let withDerive = draft(host) { _, _ in Self.small }
        withDerive.attachStored(Self.shot) // an older daemon: no source
        let plain = try #require(withDerive.attachments.items.first?.number)
        #expect(!withDerive.canResize(plain))
        withDerive.resize(plain, to: .small)
        #expect(withDerive.attachments.item(plain)?.state == .ready)
        // A source but no derive hook (a host that can't): no menu actions either.
        let noDerive = draft(host, derive: nil)
        noDerive.attachStored(StoredAttachment(info: Self.shot, source: Self.source, imageSize: .large))
        #expect(!noDerive.canResize(try #require(noDerive.attachments.items.first?.number)))
        #expect(!noDerive.canResize(99))
    }

    /// Finishes every upload at once with an info made from its bytes.
    final class InstantTransport: AttachmentTransport {
        func beginAttachment(agent: AgentID, name: String, mimeType: String, size: Int64) async throws -> UInt32 { 1 }
        func sendAttachmentChunk(_ chunk: UploadChunk) async throws {}
        func finishAttachment(_ uploadID: UInt32) async throws -> AttachmentInfo { AttachmentSizeTests.small }
        func cancelAttachment(_ uploadID: UInt32) async throws {}
        func readAttachment(agent: AgentID, id: AttachmentID) async throws -> AttachmentData { throw CancellationError() }
        func deriveAttachment(agent: AgentID, id: AttachmentID, imageSize: ImageSizePreset) async throws -> AttachmentInfo {
            throw CancellationError()
        }
    }

    @Test func anUploadIsSentAgainAtTheNewSize() async throws {
        let host = DraftHost()
        var hooks = host.hooks
        hooks.imageSize = { .large }
        let transport = InstantTransport()
        let uploads = AttachmentUploads(agent: Self.agent, transport: { transport })
        let draft = ComposerDraft(text: "", attachments: ComposerAttachments(), uploads: uploads, hooks: hooks)
        let png = UploadSource.data(Self.png(3000, 2000), name: "a.png", mimeType: "image/png")
        _ = draft.attach([ComposerAttachmentFlow.described(png)], text: "", selection: nil)
        let number = try #require(draft.attachments.items.first?.number)
        await expectEventually("uploaded") { draft.attachments.item(number)?.state == .ready }
        #expect(draft.attachments.item(number)?.imageSize == .large)
        draft.resize(number, to: .small)
        #expect(draft.attachments.item(number)?.imageSize == .small)
        let token = try #require(draft.attachments.item(number)?.token)
        #expect(uploads.presets[token] == .small)
        await expectEventually("uploaded again") { draft.attachments.item(number)?.state == .ready }
        #expect(draft.attachments.item(number)?.info == Self.small)
        #expect(!AttachmentSizeMenu.unavailableNote.isEmpty)
        #expect(AttachmentSizeMenu.make(item: Self.item(), image: nil, canResize: true)?.options.map(\.id) == AttachmentSizeMenu.order)
    }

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

    /// An "image" ImageIO can't read, or one within every preset, uploads as it is and offers no size.
    @Test func anUploadWithNothingToResizeOffersNoSize() async throws {
        let host = DraftHost()
        var hooks = host.hooks
        hooks.imageSize = { .large }
        let uploads = AttachmentUploads(agent: Self.agent, transport: { InstantTransport() })
        let draft = ComposerDraft(text: "", attachments: ComposerAttachments(), uploads: uploads, hooks: hooks)
        let broken = UploadSource.data(Data([1]), name: "a.png", mimeType: "image/png")
        let tiny = UploadSource.data(Self.png(40, 30), name: "b.png", mimeType: "image/png")
        _ = draft.attach([ComposerAttachmentFlow.described(broken), ComposerAttachmentFlow.described(tiny)], text: "", selection: nil)
        let numbers = draft.attachments.items.map(\.number)
        await expectEventually("uploaded") { draft.attachments.items.allSatisfy { $0.state == .ready } }
        #expect(draft.attachments.items.map(\.imageSize) == [nil, nil])
        #expect(!numbers.contains { draft.canResize($0) })
    }

    /// Two picks in a row on a stored shot, the second failing: back to the size it last settled at, never stuck uploading.
    @Test func aFailedSecondPickGoesBackToTheLastSettledItem() async throws {
        let host = DraftHost()
        let gate = AsyncStream<Void>.makeStream()
        let draft = draft(host) { _, preset in
            if preset == .medium {
                for await _ in gate.stream { break } // held until the second pick has gone out
                return Self.small
            }
            throw ProtocolError(code: .internalError, message: "No")
        }
        draft.attachStored(StoredAttachment(info: Self.shot, source: Self.source, imageSize: .large))
        let number = try #require(draft.attachments.items.first?.number)
        let settled = draft.attachments.item(number)
        draft.resize(number, to: .medium)
        draft.resize(number, to: .small)
        gate.continuation.yield()
        await expectEventually("restored") { draft.attachments.item(number)?.state == .ready }
        #expect(draft.attachments.item(number) == settled)
    }

    @Test func newUploadsTakeTheHooksSize() throws {
        let host = DraftHost()
        var hooks = host.hooks
        hooks.imageSize = { .medium }
        let uploads = AttachmentUploads(agent: Self.agent, transport: { GatedAttachmentTransport() })
        let draft = ComposerDraft(text: "", attachments: ComposerAttachments(), uploads: uploads, hooks: hooks)
        let png = UploadSource.data(Data([1]), name: "a.png", mimeType: "image/png")
        let txt = UploadSource.data(Data([1]), name: "a.txt", mimeType: "text/plain")
        _ = draft.attach([ComposerAttachmentFlow.described(png), ComposerAttachmentFlow.described(txt)], text: "", selection: nil)
        let items = draft.attachments.items
        #expect(items.map(\.imageSize) == [.medium, nil])
        let token = try #require(items.first?.token)
        #expect(uploads.presets[token] == .medium)
        #expect(draft.canResize(items[0].number) && !draft.canResize(items[1].number))
        for token in items.compactMap(\.token) { uploads.cancel(token) }
    }
}
