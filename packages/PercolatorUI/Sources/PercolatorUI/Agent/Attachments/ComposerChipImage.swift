#if os(macOS)
import AppKit

/// The picture of one composer chip (#270): an 18 pt rounded capsule holding a 14 pt thumbnail or kind symbol (`photo`/`doc`)
/// and `#n`. Detached: the whole chip at 0.45 alpha with a ⚠ before `#n` (as `AttachmentTile`'s detached style); missing or
/// failed: the warning symbol in place of the icon, red label. Colours are dynamic, resolved when drawn (light/dark).
enum ComposerChipImage {
    static let height: CGFloat = 18
    static let iconSide: CGFloat = 14
    static let detachedAlpha: CGFloat = 0.45
    static let cornerRadius: CGFloat = 5
    private static let leading: CGFloat = 3
    private static let gap: CGFloat = 3
    private static let trailing: CGFloat = 6
    private static let warningSide: CGFloat = 11

    /// The chip's y offset from the baseline: centred on the cap height so it sits with the text around it.
    static func baselineOffset(for font: NSFont) -> CGFloat {
        ((font.capHeight - height) / 2).rounded()
    }

    /// The symbol drawn as the icon, nil when a thumbnail is.
    static func iconSymbol(for token: ComposerTokenText.Token, style: ComposerChipStyle) -> String? {
        switch style.state {
        case .missing, .failed: return AttachmentTile.warningSymbol
        case .normal, .detached:
            if token.isImage, style.thumbnail != nil { return nil }
            return token.isImage ? "photo" : "doc"
        }
    }

    static func image(for token: ComposerTokenText.Token, style: ComposerChipStyle) -> NSImage {
        let label = "#\(token.number)"
        let isError = style.state == .missing || style.state == .failed
        let isDetached = style.state == .detached
        let labelFont = NSFont.systemFont(ofSize: 11, weight: .medium)
        let labelSize = (label as NSString).size(withAttributes: [.font: labelFont])
        let warningWidth = isDetached ? warningSide + 2 : 0
        let width = (leading + iconSide + gap + warningWidth + labelSize.width + trailing).rounded(.up)
        let size = NSSize(width: width, height: height)
        let symbol = iconSymbol(for: token, style: style)
        let thumbnail = symbol == nil ? style.thumbnail : nil
        let image = NSImage(size: size, flipped: false) { rect in
            draw(in: rect, label: label, labelFont: labelFont, labelSize: labelSize, symbol: symbol, thumbnail: thumbnail,
                 isError: isError, isDetached: isDetached)
            return true
        }
        image.accessibilityDescription = token.isImage
            ? String(localized: "Image #\(token.number)", bundle: .module)
            : String(localized: "File #\(token.number)", bundle: .module)
        return image
    }

    private static func draw(
        in rect: NSRect, label: String, labelFont: NSFont, labelSize: NSSize, symbol: String?, thumbnail: CGImage?,
        isError: Bool, isDetached: Bool
    ) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        defer { context.restoreGState() }
        if isDetached {
            context.setAlpha(detachedAlpha)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
        }
        NSColor.labelColor.withAlphaComponent(0.1).setFill()
        NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius).fill()

        let iconRect = NSRect(x: leading, y: (rect.height - iconSide) / 2, width: iconSide, height: iconSide)
        if let thumbnail {
            drawThumbnail(thumbnail, in: iconRect, context: context)
        } else if let symbol {
            drawSymbol(symbol, in: iconRect, pointSize: 11, color: isError ? .systemRed : .secondaryLabelColor)
        }
        var x = iconRect.maxX + gap
        if isDetached {
            let warning = NSRect(x: x, y: (rect.height - warningSide) / 2, width: warningSide, height: warningSide)
            drawSymbol(AttachmentTile.warningSymbol, in: warning, pointSize: 9, color: .secondaryLabelColor)
            x = warning.maxX + 2
        }
        let labelColor: NSColor = isError ? .systemRed : (isDetached ? .secondaryLabelColor : .controlAccentColor)
        (label as NSString).draw(
            at: NSPoint(x: x, y: ((rect.height - labelSize.height) / 2).rounded()),
            withAttributes: [.font: labelFont, .foregroundColor: labelColor])
        if isDetached { context.endTransparencyLayer() }
    }

    /// Aspect fill, clipped to a rounded square.
    private static func drawThumbnail(_ image: CGImage, in rect: NSRect, context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        context.addPath(CGPath(roundedRect: rect, cornerWidth: 3, cornerHeight: 3, transform: nil))
        context.clip()
        let scale = max(rect.width / CGFloat(max(image.width, 1)), rect.height / CGFloat(max(image.height, 1)))
        let drawn = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: rect.midX - drawn.width / 2, y: rect.midY - drawn.height / 2, width: drawn.width, height: drawn.height))
    }

    private static func drawSymbol(_ name: String, in rect: NSRect, pointSize: CGFloat, color: NSColor) {
        let configuration = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .medium)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(configuration) else { return }
        let scale = min(rect.width / max(symbol.size.width, 1), rect.height / max(symbol.size.height, 1), 1)
        let size = NSSize(width: symbol.size.width * scale, height: symbol.size.height * scale)
        symbol.draw(in: NSRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height))
    }
}
#endif
