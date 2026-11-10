import Foundation
import PercolatorClient
import PercolatorProtocol

/// A strip image's Size menu (#271): each preset with what it sends (pixels and bytes for an upload this run measured,
/// the long edge for a stored image the daemon resizes), the current one checked. Pure: the strip only draws it.
struct AttachmentSizeMenu: Equatable {
    struct Option: Equatable, Identifiable {
        let preset: ImageSizePreset
        let label: String
        var id: ImageSizePreset { preset }
    }

    /// The order the menu lists them in.
    static let order: [ImageSizePreset] = [.large, .medium, .small, .original]

    let current: ImageSizePreset
    let options: [Option]
    /// False: the source is gone (a relaunch, a queued message's Edit); the menu says so and offers nothing.
    let available: Bool

    /// nil for files and items without a size (stored before #271).
    static func make(item: ComposerAttachments.Item, image: UploadImage?, canResize: Bool) -> AttachmentSizeMenu? {
        guard item.kind == .image, let current = item.imageSize else { return nil }
        let options = order.map { preset in Option(preset: preset, label: label(preset, image: image)) }
        return AttachmentSizeMenu(current: current, options: options, available: canResize)
    }

    static func name(_ preset: ImageSizePreset) -> String {
        switch preset {
        case .original: String(localized: "Original", bundle: .module)
        case .large: String(localized: "Large", bundle: .module)
        case .medium: String(localized: "Medium", bundle: .module)
        case .small: String(localized: "Small", bundle: .module)
        }
    }

    /// "Large — 2048 × 1330 · 610 KB" for a measured upload (no bytes until encoded), else "Large — 2048 px" (or "Original").
    static func label(_ preset: ImageSizePreset, image: UploadImage?) -> String {
        if let size = image?.size(for: preset) {
            let pixels = "\(name(preset)) — \(size.width) × \(size.height)"
            return size.bytes.map { pixels + " · " + ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? pixels
        }
        return preset.longEdge.map { "\(name(preset)) — \($0) px" } ?? name(preset)
    }

    static var unavailableNote: String {
        String(localized: "Original no longer available", bundle: .module)
    }
}
