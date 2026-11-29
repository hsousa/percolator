#if os(iOS)
import UIKit

/// The UIKit twin of the chip picture (`ComposerChipImage`, #1075): same geometry and states, drawn with UIKit. The image is
/// drawn for the current trait collection; the field redraws its chips when the appearance changes.
extension ComposerChipImage {
    /// No accessibility label on the picture: the field reports its model text (`[Image #n]`) as its value.
    static func image(for token: ComposerTokenText.Token, style: ComposerChipStyle) -> UIImage {
        let label = "#\(token.number)"
        let isError = style.state == .missing || style.state == .failed
        let isDetached = style.state == .detached
        let labelFont = UIFont.systemFont(ofSize: labelPointSize, weight: .medium)
        let labelSize = (label as NSString).size(withAttributes: [.font: labelFont])
        let size = CGSize(width: width(labelWidth: labelSize.width, isDetached: isDetached), height: height)
        let symbol = iconSymbol(for: token, style: style)
        let thumbnail = symbol == nil ? style.thumbnail : nil
        return UIGraphicsImageRenderer(size: size).image { renderer in
            let context = renderer.cgContext
            let rect = CGRect(origin: .zero, size: size)
            if isDetached {
                context.setAlpha(detachedAlpha)
                context.beginTransparencyLayer(auxiliaryInfo: nil)
            }
            UIColor.label.withAlphaComponent(0.1).setFill()
            UIBezierPath(roundedRect: rect, cornerRadius: cornerRadius).fill()
            let iconRect = CGRect(x: leading, y: (rect.height - iconSide) / 2, width: iconSide, height: iconSide)
            if let thumbnail {
                drawThumbnail(thumbnail, in: iconRect, context: context)
            } else if let symbol {
                drawSymbol(symbol, in: iconRect, pointSize: 11, color: isError ? .systemRed : .secondaryLabel)
            }
            var x = iconRect.maxX + gap
            if isDetached {
                let warning = CGRect(x: x, y: (rect.height - warningSide) / 2, width: warningSide, height: warningSide)
                drawSymbol(AttachmentTile.warningSymbol, in: warning, pointSize: 9, color: .secondaryLabel)
                x = warning.maxX + 2
            }
            let labelColor: UIColor = isError ? .systemRed : (isDetached ? .secondaryLabel : .tintColor)
            (label as NSString).draw(
                at: CGPoint(x: x, y: ((rect.height - labelSize.height) / 2).rounded()),
                withAttributes: [.font: labelFont, .foregroundColor: labelColor])
            if isDetached { context.endTransparencyLayer() }
        }
    }

    /// Aspect fill, clipped to a rounded square (UIKit's context is flipped: the image is drawn through `UIImage`).
    private static func drawThumbnail(_ image: CGImage, in rect: CGRect, context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        UIBezierPath(roundedRect: rect, cornerRadius: 3).addClip()
        let scale = max(rect.width / CGFloat(max(image.width, 1)), rect.height / CGFloat(max(image.height, 1)))
        let drawn = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        context.interpolationQuality = .high
        UIImage(cgImage: image).draw(in: CGRect(
            x: rect.midX - drawn.width / 2, y: rect.midY - drawn.height / 2, width: drawn.width, height: drawn.height))
    }

    private static func drawSymbol(_ name: String, in rect: CGRect, pointSize: CGFloat, color: UIColor) {
        let configuration = UIImage.SymbolConfiguration(pointSize: pointSize, weight: .medium)
        guard let symbol = UIImage(systemName: name, withConfiguration: configuration)?
            .withTintColor(color, renderingMode: .alwaysOriginal) else { return }
        let scale = min(rect.width / max(symbol.size.width, 1), rect.height / max(symbol.size.height, 1), 1)
        let size = CGSize(width: symbol.size.width * scale, height: symbol.size.height * scale)
        symbol.draw(in: CGRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height))
    }
}
#endif
