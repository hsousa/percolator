import CoreGraphics
import Foundation
import ImageIO
import PercolatorProtocol
import UniformTypeIdentifiers

/// A body drawn from eight PDFs: corners at their own size, edges (1 pt long) stretched between them.
struct ChromeSlices: Sendable, Hashable {
    let topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left: URL
}

/// The PDFs a chrome's body is drawn from.
enum ChromeArt: Sendable, Hashable {
    /// `images.composite`: the body drawn for one fixed screen size, nine-sliced to fit.
    case composite(URL)
    case slices(ChromeSlices)

    var pdfs: [URL] {
        switch self {
        case .composite(let url): [url]
        case .slices(let s): [s.topLeft, s.top, s.topRight, s.right, s.bottomRight, s.bottom, s.bottomLeft, s.left]
        }
    }
}

/// What a device frame image is drawn from (#351). Points, top-left origin; the PNG is `ChromeRasterizer.scale`x.
struct ChromeLayout: Sendable, Hashable {
    struct Button: Sendable, Hashable {
        let pdf: URL
        let rect: CGRect
        /// Drawn over the body (else under it, only the part sticking out shows).
        let onTop: Bool
    }

    let art: ChromeArt
    let canvas: CGSize
    /// Where the body goes.
    let body: CGRect
    /// Nine-slice caps on the composite (corner pieces kept unscaled, the bands between stretched).
    let capX: Double
    let capY: Double
    /// The screen opening (points, top-left origin) cleared to transparent after the body is drawn, so a client can layer
    /// the frame over the picture.
    let screen: CGRect
    let screenCornerRadius: Double
    /// Corners that differ; nil = all `screenCornerRadius`.
    var screenCornerRadii: SimulatorCornerRadii?
    let buttons: [Button]
}

protocol ChromeRasterizing: Sendable {
    /// The layout as a PNG with a transparent background; nil when a PDF can't be drawn.
    func png(_ layout: ChromeLayout) -> Data?
}

/// Draws a `ChromeLayout` with CoreGraphics. A composite PDF (verified on Xcode 27 chromes phone11/phone14/phone15) is
/// the whole body with an opaque black interior, sized for one screen (phone11: 436x908 = 400x872 + 18 bezel; phone14
/// 660x924 = a 0.936 scale of the Duo inner screen; phone15 514x706 = the Duo cover 466x678 exactly), so it is
/// nine-sliced to the device's own body size. Those chromes' per-edge slice PDFs are empty 118x64 stubs; chromes without a
/// composite draw the body from real slices (phone: 97x111 corners, 1 pt edges).
struct ChromeRasterizer: ChromeRasterizing {
    static let scale = 2
    /// A canvas (or composite) side past this many points is refused (a hostile manifest can't ask for a huge bitmap):
    /// 2048 pt = 4096 px at 2x, 64 MiB of RGBA; the largest real chrome canvas is ~1000 pt.
    static let maxCanvasPoints = 2048.0

    func png(_ layout: ChromeLayout) -> Data? {
        let scale = CGFloat(Self.scale)
        guard layout.canvas.width > 0, layout.canvas.height > 0,
              layout.canvas.width <= Self.maxCanvasPoints, layout.canvas.height <= Self.maxCanvasPoints else { return nil }
        let width = Int((layout.canvas.width * scale).rounded()), height = Int((layout.canvas.height * scale).rounded())
        guard let context = Self.bitmap(width: width, height: height) else { return nil }
        let canvasHeight = CGFloat(height)
        // Top-left point rect -> bottom-left pixel rect.
        func pixels(_ rect: CGRect) -> CGRect {
            CGRect(x: rect.minX * scale, y: canvasHeight - rect.maxY * scale, width: rect.width * scale, height: rect.height * scale)
        }
        for button in layout.buttons where !button.onTop {
            guard let page = Self.page(button.pdf) else { return nil }
            Self.draw(page, in: pixels(button.rect), context: context)
        }
        switch layout.art {
        case .composite(let url):
            guard let page = Self.page(url), let image = Self.rasterise(page, scale: scale) else { return nil }
            Self.nineSlice(image, into: pixels(layout.body), capX: Int((layout.capX * scale).rounded()),
                           capY: Int((layout.capY * scale).rounded()), context: context)
        case .slices(let slices):
            guard Self.draw(slices, body: layout.body, context: context, pixels: pixels) else { return nil }
        }
        Self.clearScreen(layout, in: context, pixels: pixels)
        for button in layout.buttons where button.onTop {
            guard let page = Self.page(button.pdf) else { return nil }
            Self.draw(page, in: pixels(button.rect), context: context)
        }
        guard let image = context.makeImage() else { return nil }
        return Self.encode(image)
    }

    /// Corners at their own size in the body's corners, each edge stretched between its two. False when a PDF can't be
    /// drawn.
    private static func draw(_ slices: ChromeSlices, body: CGRect, context: CGContext, pixels: (CGRect) -> CGRect) -> Bool {
        let urls = ChromeArt.slices(slices).pdfs
        let pages = urls.compactMap(page)
        let sizes = pages.compactMap(size(of:))
        guard sizes.count == urls.count else { return false }
        let (topLeft, top, topRight, right) = (sizes[0], sizes[1], sizes[2], sizes[3])
        let (bottomRight, bottom, bottomLeft, left) = (sizes[4], sizes[5], sizes[6], sizes[7])
        // Same order as `pdfs`: clockwise from the top left, top-left origin.
        let rects = [
            CGRect(origin: body.origin, size: topLeft),
            CGRect(x: body.minX + topLeft.width, y: body.minY,
                   width: body.width - topLeft.width - topRight.width, height: top.height),
            CGRect(x: body.maxX - topRight.width, y: body.minY, width: topRight.width, height: topRight.height),
            CGRect(x: body.maxX - right.width, y: body.minY + topRight.height,
                   width: right.width, height: body.height - topRight.height - bottomRight.height),
            CGRect(x: body.maxX - bottomRight.width, y: body.maxY - bottomRight.height,
                   width: bottomRight.width, height: bottomRight.height),
            CGRect(x: body.minX + bottomLeft.width, y: body.maxY - bottom.height,
                   width: body.width - bottomLeft.width - bottomRight.width, height: bottom.height),
            CGRect(x: body.minX, y: body.maxY - bottomLeft.height, width: bottomLeft.width, height: bottomLeft.height),
            CGRect(x: body.minX, y: body.minY + topLeft.height,
                   width: left.width, height: body.height - topLeft.height - bottomLeft.height),
        ]
        // `size` is checked, not `width`/`height`: those are never negative.
        for (page, rect) in zip(pages, rects) where rect.size.width > 0 && rect.size.height > 0 {
            // The real pieces paint past their media box (a corner holds the whole body's outline).
            context.saveGState()
            context.clip(to: pixels(rect))
            draw(page, in: pixels(rect), context: context)
            context.restoreGState()
        }
        return true
    }

    /// Punches the screen opening (rounded rect, each corner its own radius) out of the drawn body.
    private static func clearScreen(_ layout: ChromeLayout, in context: CGContext, pixels: (CGRect) -> CGRect) {
        let rect = pixels(layout.screen)
        guard rect.width > 0, rect.height > 0 else { return }
        func radius(_ points: Double) -> CGFloat {
            min(max(0, CGFloat(points) * CGFloat(scale)), rect.width / 2, rect.height / 2)
        }
        let uniform = layout.screenCornerRadius
        let corners = layout.screenCornerRadii
            ?? SimulatorCornerRadii(topLeft: uniform, topRight: uniform, bottomLeft: uniform, bottomRight: uniform)
        // Bottom-left origin: the top corners are at `maxY`.
        let path = CGMutablePath()
        path.move(to: CGPoint(x: rect.midX, y: rect.maxY))
        path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.maxY), tangent2End: CGPoint(x: rect.maxX, y: rect.midY),
                    radius: radius(corners.topRight))
        path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.minY), tangent2End: CGPoint(x: rect.midX, y: rect.minY),
                    radius: radius(corners.bottomRight))
        path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.minY), tangent2End: CGPoint(x: rect.minX, y: rect.midY),
                    radius: radius(corners.bottomLeft))
        path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.maxY), tangent2End: CGPoint(x: rect.midX, y: rect.maxY),
                    radius: radius(corners.topLeft))
        path.closeSubpath()
        context.saveGState()
        context.setBlendMode(.clear)
        context.addPath(path)
        context.fillPath()
        context.restoreGState()
    }

    /// The first page of the PDF at `url`; nil when unreadable.
    static func page(_ url: URL) -> CGPDFPage? {
        guard let document = CGPDFDocument(url as CFURL), let page = document.page(at: 1) else { return nil }
        return page
    }

    /// The page's media box size with its rotation applied (phone14's button PDFs are rotated 270); nil when empty.
    static func size(of page: CGPDFPage) -> CGSize? {
        let box = page.getBoxRect(.mediaBox)
        guard box.width > 0, box.height > 0, box.width.isFinite, box.height.isFinite else { return nil }
        return page.rotationAngle % 180 != 0 ? CGSize(width: box.height, height: box.width) : box.size
    }

    private static func rasterise(_ page: CGPDFPage, scale: CGFloat) -> CGImage? {
        guard let size = size(of: page), size.width <= maxCanvasPoints, size.height <= maxCanvasPoints,
              let context = bitmap(width: Int((size.width * scale).rounded()), height: Int((size.height * scale).rounded()))
        else { return nil }
        draw(page, in: CGRect(x: 0, y: 0, width: CGFloat(context.width), height: CGFloat(context.height)), context: context)
        return context.makeImage()
    }

    /// Draws the page (rotation applied) stretched to `rect` (pixels, bottom-left origin).
    private static func draw(_ page: CGPDFPage, in rect: CGRect, context: CGContext) {
        guard let size = size(of: page) else { return }
        context.saveGState()
        context.translateBy(x: rect.minX, y: rect.minY)
        context.scaleBy(x: rect.width / size.width, y: rect.height / size.height)
        // At scale 1 into the page's own size: only the rotation and the box origin (getDrawingTransform never enlarges).
        context.concatenate(page.getDrawingTransform(.mediaBox, rect: CGRect(origin: .zero, size: size), rotate: 0, preserveAspectRatio: true))
        context.drawPDFPage(page)
        context.restoreGState()
    }

    /// `image` drawn into `rect` (pixels, bottom-left) with its `capX`/`capY` pixel borders unscaled and the bands between
    /// stretched; caps are clamped to under half the image and the destination.
    private static func nineSlice(_ image: CGImage, into rect: CGRect, capX: Int, capY: Int, context: CGContext) {
        let sourceWidth = image.width, sourceHeight = image.height
        let destination = rect.integral
        let capX = max(0, min(capX, sourceWidth / 2 - 1, Int(destination.width) / 2 - 1))
        let capY = max(0, min(capY, sourceHeight / 2 - 1, Int(destination.height) / 2 - 1))
        // Source columns/rows (top-left, as CGImage cropping wants) and destination ones (bottom-left).
        let sourceXs = [0, capX, sourceWidth - capX, sourceWidth]
        let sourceYs = [0, capY, sourceHeight - capY, sourceHeight]
        let destXs = [destination.minX, destination.minX + CGFloat(capX), destination.maxX - CGFloat(capX), destination.maxX]
        let destYs = [destination.maxY, destination.maxY - CGFloat(capY), destination.minY + CGFloat(capY), destination.minY]
        context.interpolationQuality = .none
        for row in 0..<3 {
            for column in 0..<3 {
                let source = CGRect(x: sourceXs[column], y: sourceYs[row], width: sourceXs[column + 1] - sourceXs[column],
                                    height: sourceYs[row + 1] - sourceYs[row])
                let target = CGRect(x: destXs[column], y: destYs[row + 1], width: destXs[column + 1] - destXs[column],
                                    height: destYs[row] - destYs[row + 1])
                guard source.width > 0, source.height > 0, target.width > 0, target.height > 0,
                      let piece = image.cropping(to: source) else { continue }
                context.draw(piece, in: target)
            }
        }
        context.interpolationQuality = .high
    }

    private static func bitmap(width: Int, height: Int) -> CGContext? {
        guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        return context
    }

    private static func encode(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}
