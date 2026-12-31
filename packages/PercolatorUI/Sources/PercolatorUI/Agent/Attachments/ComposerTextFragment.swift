import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// A paragraph of the composer's field: the chips behind its inline code (#1712), in the replies' chip look (`ChipRects`),
/// then its text. Both fields (#1075); TextKit's own background colour has square corners and fills the whole line height.
final class ComposerTextFragment: NSTextLayoutFragment {
    /// One chip per code span and line, in the fragment's coordinates.
    var codeChips: [CGRect] {
        textLineFragments.flatMap { line in
            var chips: [CGRect] = []
            line.attributedString.enumerateAttribute(.composerCodeSpan, in: line.characterRange) { value, range, _ in
                guard value != nil, let font = line.attributedString.attribute(.font, at: range.location, effectiveRange: nil) as? PlatformFont
                else { return }
                let start = line.locationForCharacter(at: range.location).x, end = line.locationForCharacter(at: NSMaxRange(range)).x
                let baseline = line.typographicBounds.minY + line.glyphOrigin.y
                chips.append(CGRect(x: line.typographicBounds.minX + min(start, end), y: baseline - font.ascender, width: abs(end - start),
                                    height: font.ascender - font.descender).insetBy(dx: 0, dy: -ChipRects.verticalPadding))
            }
            return chips
        }
    }

    override var renderingSurfaceBounds: CGRect {
        codeChips.reduce(super.renderingSurfaceBounds) { $0.union($1) }
    }

    override func draw(at point: CGPoint, in context: CGContext) {
        let chips = codeChips
        if !chips.isEmpty {
            context.saveGState()
            context.setFillColor(Self.chipColour)
            for chip in chips {
                let rect = chip.offsetBy(dx: point.x, dy: point.y)
                let radius = ChipRects.drawnCornerRadius(rect)
                context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
            }
            context.fillPath()
            context.restoreGState()
        }
        super.draw(at: point, in: context)
    }

    /// In the appearance being drawn.
    private static var chipColour: CGColor {
        #if os(macOS)
        AppKitTranscriptColours.color(.chip).cgColor
        #else
        UIKitTranscriptColours.color(.chip).cgColor
        #endif
    }
}

/// Makes the fields' paragraphs `ComposerTextFragment`s (a layout manager holds its delegate weakly: the field keeps this).
final class ComposerTextFragments: NSObject, NSTextLayoutManagerDelegate {
    func textLayoutManager(_ textLayoutManager: NSTextLayoutManager, textLayoutFragmentFor location: any NSTextLocation,
                           in textElement: NSTextElement) -> NSTextLayoutFragment {
        ComposerTextFragment(textElement: textElement, range: textElement.elementRange)
    }
}
