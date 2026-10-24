import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI

/// Renders text as a QR code (CoreImage's `CIQRCodeGenerator`, error correction M), for the pair-a-device sheet.
public enum QRCode {
    /// Pixels per module in the rendered bitmap.
    public static let moduleScale = 8
    /// Blank modules around the code (the QR spec asks for four).
    public static let quietZone = 4

    /// A black-on-white bitmap, modules scaled by whole pixels with no smoothing and a quiet zone around it; `nil` for
    /// empty text or text too long for a QR code. Deterministic: the same text always gives the same size and pixels.
    public static func image(for text: String) -> CGImage? {
        guard !text.isEmpty, let data = text.data(using: .utf8) else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = data
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let modules = Int(output.extent.width)
        guard modules > 0, Int(output.extent.height) == modules,
              let code = CIContext(options: [.useSoftwareRenderer: true]).createCGImage(output, from: output.extent)
        else { return nil }
        let side = (modules + 2 * quietZone) * moduleScale
        guard let context = CGContext(
            data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else { return nil }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        context.interpolationQuality = .none
        let inset = quietZone * moduleScale
        context.draw(code, in: CGRect(x: inset, y: inset, width: modules * moduleScale, height: modules * moduleScale))
        return context.makeImage()
    }

    /// `image(for:)` as a SwiftUI image (decorative: the caller labels it), `nil` when there is none.
    public static func swiftUIImage(for text: String) -> Image? {
        image(for: text).map { Image(decorative: $0, scale: 1) }
    }
}
