import CoreGraphics

/// What a drawn row paints from the platform's images (#983): SF Symbols, code language marks, the note of an image that
/// can't be shown. The painter calls these in the row's (flipped) coordinates; each host draws them its own way (macOS:
/// `AppKitTranscriptSymbols`, NSImage; iOS: #984).
@MainActor protocol TranscriptSymbols {
    /// The symbol `name` at `size` points in `tint`, centred in `rect`.
    func drawSymbol(_ name: String, size: Double, tint: SymbolSlot.Tint, centredIn rect: CGRect, in context: CGContext)
    /// A code block's language mark fitted in `rect` (a logo in its colours, a template logo or a symbol secondary).
    func drawMark(_ mark: Languages.Mark, in rect: CGRect, context: CGContext)
    /// "Image unavailable" with its symbol, its line `height` tall at the top of `rect`.
    func drawImageUnavailable(in rect: CGRect, height: Double, context: CGContext)
}

/// A file image's thumbnail as a drawn row has it.
enum TranscriptThumbnail: Equatable {
    case loading
    case image(CGImage)
    /// Unreadable, or nothing to read it through: "Image unavailable" inside the slot.
    case unavailable

    var isImage: Bool { if case .image = self { true } else { false } }
}

/// A reply's file image as a drawn cell exposes it to accessibility (iOS, #479; the Mac's `configureImage`).
struct InlineImageAccessibility: Equatable {
    let id: String
    let label: String?
    let value: String?
    let isButton: Bool

    init(id: String, label: String?, value: String?, isButton: Bool) {
        self.id = id
        self.label = label
        self.value = value
        self.isButton = isButton
    }

    /// Loaded = a button named as the image (opens the viewer), unreadable = a note; nil while it loads (no element).
    init?(slot: InlineImageSlot, thumbnail: TranscriptThumbnail?) {
        switch thumbnail {
        case .image:
            self.init(id: "inline-image-\(slot.path ?? "")", label: slot.name, value: nil, isButton: true)
        case .unavailable:
            self.init(id: "inline-image-unavailable", label: nil, value: String(localized: "Image unavailable", bundle: .module), isButton: false)
        case .loading, nil:
            return nil
        }
    }
}
