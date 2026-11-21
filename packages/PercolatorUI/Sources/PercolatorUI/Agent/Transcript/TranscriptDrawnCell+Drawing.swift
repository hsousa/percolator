#if os(macOS)
import AppKit
import CoreText

/// A drawn cell's static drawing helpers (text, fills, borders, marks, symbols), shared with its clip views (#737).
extension TranscriptDrawnCell {
    /// Erases what was drawn in `rect` progressively, clear at its bottom (a clamped prompt's fade).
    static func fadeOut(_ rect: CGRect, in context: CGContext) {
        guard let gradient = CGGradient(colorSpace: CGColorSpaceCreateDeviceGray(), colorComponents: [0, 0, 0, 1],
                                        locations: [0, 1], count: 2) else { return }
        context.saveGState()
        context.clip(to: rect)
        context.setBlendMode(.destinationOut)
        context.drawLinearGradient(gradient, start: CGPoint(x: rect.midX, y: rect.minY),
                                   end: CGPoint(x: rect.midX, y: rect.maxY), options: [])
        context.restoreGState()
    }

    /// A clip slot's content (a clip view's document): its rules (a table's separators), then its texts.
    static func drawContent(_ piece: PieceLayout, at origin: CGPoint, dirty: CGRect, in context: CGContext) {
        context.setFillColor(ruleColor.cgColor)
        for case .rule(let rect) in piece.decorations {
            context.fill(rect.offsetBy(dx: origin.x, dy: origin.y))
        }
        for text in piece.texts {
            drawText(text.layout, at: CGPoint(x: origin.x + text.origin.x, y: origin.y + text.origin.y),
                     marker: text.role == .marker, dirty: dirty, in: context)
        }
    }

    /// `layout` at `origin`; only the lines crossing `dirty` (a long code block redraws what scrolls in).
    static func drawText(_ layout: TextLayout, at origin: CGPoint, marker: Bool, dirty: CGRect? = nil,
                         in context: CGContext) {
        if !layout.tokens.isEmpty {
            context.setFillColor(tokenColor.cgColor)
            layout.tokens.forEach { context.fill($0.offsetBy(dx: origin.x, dy: origin.y)) }
        }
        if !layout.chips.isEmpty {
            context.setFillColor(chipColor.cgColor)
            for chip in layout.chips {
                let rect = chip.offsetBy(dx: origin.x, dy: origin.y)
                context.addPath(CGPath(roundedRect: rect, cornerWidth: 3, cornerHeight: 3, transform: nil))
            }
            context.fillPath()
        }
        for line in layout.lines {
            if let dirty, origin.y + line.bottom < dirty.minY || origin.y + line.top > dirty.maxY { continue }
            context.textPosition = CGPoint(x: origin.x + line.origin.x, y: origin.y + line.origin.y)
            for case let run as CTRun in CTLineGetGlyphRuns(line.line) as NSArray {
                let attributes = CTRunGetAttributes(run) as NSDictionary
                let role = (attributes[NSAttributedString.Key.transcriptRole] as? Int).flatMap(TextRole.init) ?? .primary
                context.setFillColor(color(marker ? .secondary : role).cgColor)
                CTRunDraw(run, context, CFRange(location: 0, length: 0))
            }
        }
        for strike in layout.strikes {
            context.setFillColor(color(marker ? .secondary : strike.role).cgColor)
            context.fill(strike.rect.offsetBy(dx: origin.x, dy: origin.y))
        }
    }

    /// A 1 pt border inside `rect` (`strokeBorder`).
    static func stroke(_ rect: CGRect, radius: Double, color: NSColor, in context: CGContext) {
        let inset = max(radius - 0.5, 0)
        context.setStrokeColor(color.cgColor)
        context.setLineWidth(1)
        context.addPath(CGPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), cornerWidth: inset, cornerHeight: inset,
                               transform: nil))
        context.strokePath()
    }

    /// A code block's language mark fitted in `rect` (`CodeLanguageMark`): a logo in its colours, a template logo or a
    /// symbol tinted secondary.
    static func drawMark(_ mark: Languages.Mark, in rect: CGRect) {
        let image: NSImage?
        switch mark {
        case .asset(let name):
            image = markImage(name)
        case .symbol(let name):
            image = symbol(name, size: rect.height, color: .secondaryLabelColor)
        }
        guard let image, image.size.width > 0, image.size.height > 0 else { return }
        let scale = min(rect.width / image.size.width, rect.height / image.size.height)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        image.draw(in: CGRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width,
                              height: size.height),
                   from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    /// A language logo, a template one tinted secondary; made once per name.
    static func markImage(_ name: String) -> NSImage? {
        let key = "mark|\(name)"
        if let hit = symbols[key] { return hit }
        let image = CodeLanguageMark.bundledImage(name).map { $0.isTemplate ? tinted($0, .secondaryLabelColor) : $0 }
        symbols[key] = image
        return image
    }

    /// A template image in `color` (resolved when drawn: one image serves both appearances).
    static func tinted(_ image: NSImage, _ color: NSColor) -> NSImage {
        NSImage(size: image.size, flipped: false) { rect in
            image.draw(in: rect)
            color.set()
            rect.fill(using: .sourceAtop)
            return true
        }
    }

    static func fill(_ rect: CGRect, radius: Double, color: NSColor, in context: CGContext) {
        context.setFillColor(color.cgColor)
        if radius > 0 {
            context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
            context.fillPath()
        } else {
            context.fill(rect)
        }
    }

    static func draw(_ backdrop: RowLayout.Backdrop, in rect: CGRect, context: CGContext) {
        switch backdrop.kind {
        case .fill(let style):
            fill(rect, radius: backdrop.radius, color: color(style), in: context)
        case .border(let style):
            stroke(rect, radius: backdrop.radius, color: color(style), in: context)
        }
    }

    /// Configured symbols, made once per name, size and colour (palette colours resolve when drawn, per appearance).
    static var symbols: [String: NSImage] = [:]

    static func symbol(_ name: String, size: Double, color: NSColor, weight: NSFont.Weight = .regular) -> NSImage? {
        // The colour too: one symbol shows in several tints (a failed footer's red, a warning notice's orange).
        let key = "\(name)|\(size)|\(color)|\(weight.rawValue)"
        if let hit = symbols[key] { return hit }
        let configuration = NSImage.SymbolConfiguration(pointSize: size, weight: weight)
        guard let base = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
        else { return nil }
        // Tinted monochrome, not palette: a palette colours every layer alike, so a filled warning triangle lost its "!".
        let image = NSImage(size: base.size, flipped: false) { rect in
            base.draw(in: rect)
            color.setFill()
            rect.fill(using: .sourceIn)
            return true
        }
        symbols[key] = image
        return image
    }
}
#endif
