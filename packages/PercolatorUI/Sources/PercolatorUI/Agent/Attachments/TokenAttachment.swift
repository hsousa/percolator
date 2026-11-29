#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// How a chip in the composer field draws (#270), per attachment number: `.normal`, `.detached` (dimmed + ⚠, as the strip's
/// detached tile), `.missing`/`.failed` (warning symbol), plus an image's local preview as the chip's thumbnail.
struct ComposerChipStyle: Equatable {
    enum State: Equatable { case normal, detached, missing, failed }

    var state: State
    /// An image attachment's preview, drawn in place of the `photo` symbol (not for missing/failed chips).
    var thumbnail: CGImage?

    init(_ state: State = .normal, thumbnail: CGImage? = nil) {
        self.state = state
        self.thumbnail = thumbnail
    }

    static var normal: ComposerChipStyle { ComposerChipStyle(.normal) }
    static var detached: ComposerChipStyle { ComposerChipStyle(.detached) }
    static var missing: ComposerChipStyle { ComposerChipStyle(.missing) }
    static var failed: ComposerChipStyle { ComposerChipStyle(.failed) }

    /// Thumbnails compare by identity (one decoded image per preview).
    static func == (lhs: ComposerChipStyle, rhs: ComposerChipStyle) -> Bool {
        lhs.state == rhs.state && lhs.thumbnail === rhs.thumbnail
    }
}

/// One chip in the composer field (both twins): the attachment on a U+FFFC standing for the token `[Image #n]`/`[File #n]`.
/// The field's model text is rebuilt from these (`ComposerStorage`); a fresh instance per chip (two tokens with one number
/// are two chips). Draws through `image` + `bounds` (no attachment cell: a cell would drop the Mac view to TextKit 1).
final class TokenAttachment: NSTextAttachment {
    let token: ComposerTokenText.Token
    private(set) var style: ComposerChipStyle
    private let font: PlatformFont

    var number: Int { token.number }
    var isImage: Bool { token.isImage }

    init(token: ComposerTokenText.Token, style: ComposerChipStyle, font: PlatformFont) {
        self.token = token
        self.style = style
        self.font = font
        super.init(data: nil, ofType: nil)
        redraw()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// Redraws for `style`; false when it was already drawn so (the caller then skips a relayout).
    func apply(_ style: ComposerChipStyle) -> Bool {
        guard style != self.style else { return false }
        self.style = style
        redraw()
        return true
    }

    /// Draws the chip again (iOS: its picture resolved colours for the appearance it was drawn in).
    func redraw() {
        let chip = ComposerChipImage.image(for: token, style: style)
        image = chip
        bounds = CGRect(origin: CGPoint(x: 0, y: ComposerChipImage.baselineOffset(for: font)), size: chip.size)
    }
}
