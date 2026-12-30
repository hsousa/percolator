import Foundation
import PercolatorClient
import PercolatorProtocol

/// The size a remote image shows at in a column wide enough (ADR 0071): what its author asked for, never more than its own
/// pixels, in its own proportions once they are known.
enum PanelImageSize {
    /// Nil: neither the author nor the picture says enough yet.
    static func shown(width: Double?, height: Double?, pixels: CGSize?) -> CGSize? {
        guard let pixels, pixels.width > 0, pixels.height > 0 else {
            guard let width, let height else { return nil }
            return CGSize(width: width, height: height)
        }
        let asked = width ?? height.map { $0 * pixels.width / pixels.height } ?? pixels.width
        let shown = min(asked, pixels.width)
        return CGSize(width: shown, height: shown * pixels.height / pixels.width)
    }

    /// `size` in a column `column` wide: smaller when it doesn't fit.
    static func fitted(_ size: CGSize, column: Double) -> CGSize {
        guard size.width > column, size.width > 0 else { return size }
        return CGSize(width: column, height: column * size.height / size.width)
    }
}

/// Words of a remote image's place.
enum PanelImageText {
    static var failed: String { String(localized: "Couldn't load the image", bundle: #bundle) }
    static var tryAgain: String { String(localized: "Try Again", bundle: #bundle) }
    static var openInBrowser: String { String(localized: "Open in Browser", bundle: #bundle) }
    static var copyAddress: String { String(localized: "Copy Image Address", bundle: #bundle) }
    static var view: String { String(localized: "View Image", bundle: #bundle) }
    static var play: String { String(localized: "Play Animation", bundle: #bundle) }
    static var pause: String { String(localized: "Pause Animation", bundle: #bundle) }
    static var refused: String { String(localized: "Only images at an https address load here.", bundle: #bundle) }

    static func allow(_ host: String) -> String { String(localized: "Always Load from \(host)", bundle: #bundle) }
    static func name(alt: String?, host: String) -> String { alt ?? String(localized: "Image from \(host)", bundle: #bundle) }

    /// What the place says under its first line; nil: nothing more to say.
    static func reason(_ shown: PanelTabModel.ShownImage) -> String? {
        switch shown {
        case .failed(let message): message
        case .refused(let message): message ?? refused
        case .notAllowed, .loading, .loaded: nil
        }
    }
}
