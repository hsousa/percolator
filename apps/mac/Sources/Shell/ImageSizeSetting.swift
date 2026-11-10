import Foundation
import PercolatorProtocol

/// Settings > General > Attachments (#271): the size this Mac sends new images at, unless the project sets
/// `attachments.imageSize`. Stored as the preset's raw value; unreadable → `ImageSizePreset.standard`.
enum ImageSizeSetting {
    static let storageKey = "attachmentImageSize"

    static func preset(stored: String?) -> ImageSizePreset { ImageSizePreset(setting: stored) ?? .standard }

    static func current(_ defaults: UserDefaults = .standard) -> ImageSizePreset {
        preset(stored: defaults.string(forKey: storageKey))
    }
}

/// The image size pickers' rows (General pane, project Settings): Original, then largest first.
enum ImageSizeChoices {
    struct Choice {
        let preset: ImageSizePreset
        let title: String
    }

    static let all: [Choice] = [ImageSizePreset.original, .large, .medium, .small].map { Choice(preset: $0, title: title($0)) }

    static func title(_ preset: ImageSizePreset) -> String {
        switch preset {
        case .original: String(localized: "Original")
        case .large: String(localized: "Large (2048 px)")
        case .medium: String(localized: "Medium (1568 px)")
        case .small: String(localized: "Small (1024 px)")
        }
    }
}
