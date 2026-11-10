import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import PercolatorProtocol
@testable import PercolatorCore

/// #271: `attachment.derive` resizes a stored image into a new unsent entry; anything it can't resize answers the source.
@Suite(.timeLimit(.minutes(1))) struct AttachmentDeriveTests {
    static let host = HostID(rawValue: "h")
    static let project = ProjectID(host: host, local: "p")
    static let session = SessionID(host: host, local: "s")
    static let agent = AgentID(host: host, local: "a")

    /// A `width` x `height` opaque image encoded as `type`.
    static func image(_ width: Int, _ height: Int, type: UTType = .png) -> Data {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(red: 0.1, green: 0.6, blue: 0.3, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        _ = CGImageDestinationFinalize(destination)
        return data as Data
    }

    private func service(_ temp: TempDir) throws -> AttachmentService {
        let paths = PercolatorPaths(root: temp.url)
        try FileManager.default.createDirectory(at: paths.projectDirectory(Self.project), withIntermediateDirectories: true)
        return AttachmentService(store: AttachmentStore(paths: paths, host: Self.host), locate: { _ in (Self.project, Self.session) })
    }

    @Test func aDerivedImageIsANewUnsentEntryBesideTheSource() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let service = try service(temp)
        let source = try await service.ingest(data: Self.image(3000, 2000), name: "Shot.png", mimeType: "image/png", agent: Self.agent)
        let small = try await service.derive(AttachmentDeriveParams(agentID: Self.agent, id: source.id, imageSize: .small))
        #expect(small.id != source.id)
        #expect(small.name == "Shot.png" && small.kind == .image && small.mimeType == "image/png")
        let read = try await service.read(AttachmentReadParams(agentID: Self.agent, id: small.id))
        #expect(ImageResizer.probe(.data(read.data)) == ImageResizer.Probe(width: 1024, height: 683, resizable: true))
        let location = try service.store.location(project: Self.project, agent: Self.agent)
        let index = await service.store.index(in: location)
        #expect(index[small.id] != nil && index[source.id] != nil)
        // Again: the same bytes, so the same entry.
        #expect(try await service.derive(AttachmentDeriveParams(agentID: Self.agent, id: source.id, imageSize: .small)).id == small.id)
    }

    @Test func aPresetThatChangesNothingAnswersTheSource() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let service = try service(temp)
        let source = try await service.ingest(data: Self.image(800, 600), name: "s.png", mimeType: "image/png", agent: Self.agent)
        for preset in [ImageSizePreset.original, .large, .medium] {
            #expect(try await service.derive(AttachmentDeriveParams(agentID: Self.agent, id: source.id, imageSize: preset)) == source)
        }
        let file = try await service.ingest(data: Data("text".utf8), name: "a.txt", mimeType: "text/plain", agent: Self.agent)
        #expect(try await service.derive(AttachmentDeriveParams(agentID: Self.agent, id: file.id, imageSize: .small)) == file)
    }

    @Test func anOtherFormatTakesItsNewTypesExtension() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let service = try service(temp)
        let source = try await service.ingest(data: Self.image(3000, 2000, type: .tiff), name: "scan.tiff", mimeType: "image/tiff", agent: Self.agent)
        let small = try await service.derive(AttachmentDeriveParams(agentID: Self.agent, id: source.id, imageSize: .small))
        #expect(small.name == "scan.jpeg" && small.mimeType == "image/jpeg")
        #expect(ImageResizer.fileName("a.jpg", for: "image/jpeg") == "a.jpg")
        #expect(ImageResizer.fileName("noext", for: "image/png") == "noext.png")
        #expect(ImageResizer.fileName("a.png", for: "application/x-unknown-thing") == "a.png")
    }

    /// A stored file that no longer reads as an image (replaced, half gone) is not answered as the derived copy.
    @Test func anUnreadableSourceIsNotFound() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let service = try service(temp)
        let source = try await service.ingest(data: Self.image(3000, 2000), name: "s.png", mimeType: "image/png", agent: Self.agent)
        let location = try service.store.location(project: Self.project, agent: Self.agent)
        let file = try #require(await service.store.fileURL(source.id, in: location))
        try Data("garbage".utf8).write(to: file)
        await #expect {
            _ = try await service.derive(AttachmentDeriveParams(agentID: Self.agent, id: source.id, imageSize: .small))
        } throws: { ($0 as? ProtocolError)?.code == .attachmentNotFound }
    }

    /// The server's store-work helper only takes reads and derives; anything else answers `invalidRequest`.
    @Test func storeWorkRefusesOtherRequests() async {
        let work = await DaemonServer.storeWork(.sub(.session(Self.session)), attachments: nil, kind: .local, topics: [])
        guard case .failure(let error) = await work() else { Issue.record("not refused"); return }
        #expect(error.code == .invalidRequest)
    }

    @Test func anUnknownIdIsNotFound() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let service = try service(temp)
        let missing = AttachmentID(hashing: Data("gone".utf8))
        await #expect {
            _ = try await service.derive(AttachmentDeriveParams(agentID: Self.agent, id: missing, imageSize: .small))
        } throws: { ($0 as? ProtocolError)?.code == .attachmentNotFound }
    }
}
