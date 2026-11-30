import Foundation
import PercolatorClient
import UniformTypeIdentifiers

/// Upload sources from item providers (iOS paste and the photo picker).
enum AttachmentItemProviders {
    struct Loaded: Sendable {
        var sources: [UploadSource] = []
        /// Providers that couldn't be read.
        var failed = 0
    }

    /// How the providers came: names an image's bytes.
    enum Origin {
        case pasted, dropped
    }

    /// The providers a paste or drop attaches, in order (`AttachmentPasteRule`): text, links and private data aren't.
    static func attachable(_ providers: [NSItemProvider]) -> [NSItemProvider] {
        providers.filter { AttachmentPasteRule.attachableType($0.registeredTypeIdentifiers) != nil }
    }

    /// Each attachable provider in order: an image as its bytes ("Pasted Image.<ext>" / "Dropped Image.<ext>"), anything else
    /// as a copy in `files`.
    @MainActor static func load(_ providers: [NSItemProvider], into files: ImportedFiles, as origin: Origin = .pasted) async -> Loaded {
        var loaded = Loaded()
        for provider in providers {
            guard let type = AttachmentPasteRule.attachableType(provider.registeredTypeIdentifiers) else { continue }
            let source = type.conforms(to: .image)
                ? await image(provider, type: type, origin: origin) : await file(provider, type: type, into: files)
            if let source { loaded.sources.append(source) } else { loaded.failed += 1 }
        }
        return loaded
    }

    @MainActor private static func image(_ provider: NSItemProvider, type: UTType, origin: Origin) async -> UploadSource? {
        let stem = switch origin {
        case .pasted: String(localized: "Pasted Image", bundle: #bundle)
        case .dropped: String(localized: "Dropped Image", bundle: #bundle)
        }
        return await withCheckedContinuation { continuation in
            _ = provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { @Sendable data, _ in
                continuation.resume(returning: data.map { .data($0, name: named(stem, type), mimeType: mimeType(type)) })
            }
        }
    }

    /// The provider's file is readable only inside the callback: copied there.
    @MainActor private static func file(_ provider: NSItemProvider, type: UTType, into files: ImportedFiles) async -> UploadSource? {
        await withCheckedContinuation { continuation in
            _ = provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { @Sendable url, _ in
                continuation.resume(returning: url.flatMap { try? files.copy($0) }.map { .file($0) })
            }
        }
    }

    /// A picked or captured picture's bytes as a source: "Photo.<ext>", numbered from the second one.
    static func photo(_ data: Data, type: UTType?, index: Int) -> UploadSource {
        let type = type ?? .jpeg
        let stem = String(localized: "Photo", bundle: #bundle)
        return .data(data, name: named(index == 0 ? stem : "\(stem) \(index + 1)", type), mimeType: mimeType(type))
    }

    private static func named(_ stem: String, _ type: UTType) -> String {
        type.preferredFilenameExtension.map { "\(stem).\($0)" } ?? stem
    }

    private static func mimeType(_ type: UTType) -> String { type.preferredMIMEType ?? "application/octet-stream" }

    /// Why `count` attachments are missing; nil for none.
    static func failureNotice(_ count: Int) -> String? {
        switch count {
        case ...0: nil
        case 1: String(localized: "An attachment couldn't be read", bundle: #bundle)
        default: String(localized: "\(count) attachments couldn't be read", bundle: #bundle)
        }
    }
}
