import CoreGraphics
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct QRCodeTests {
    static let link = "percolator://pair?v=1&k=" + String(repeating: "AbCd-_", count: 30) + "&u=ws%3A%2F%2F192.168.1.20%3A7420"

    private func pixels(_ image: CGImage) -> [UInt8] {
        var buffer = [UInt8](repeating: 0, count: image.width * image.height)
        let context = CGContext(
            data: &buffer, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
        )
        context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return buffer
    }

    @Test func aLongLinkRenders() throws {
        #expect(Self.link.utf8.count > 200)
        let image = try #require(QRCode.image(for: Self.link))
        #expect(image.width == image.height)
        #expect(image.width % QRCode.moduleScale == 0)
    }

    @Test func emptyTextHasNoImage() {
        #expect(QRCode.image(for: "") == nil)
        #expect(QRCode.swiftUIImage(for: "") == nil)
    }

    @Test func tooMuchTextHasNoImage() {
        #expect(QRCode.image(for: String(repeating: "x", count: 5000)) == nil)
    }

    @Test func theSameTextGivesTheSameBitmap() throws {
        let one = try #require(QRCode.image(for: Self.link))
        let two = try #require(QRCode.image(for: Self.link))
        #expect(one.width == two.width && pixels(one) == pixels(two))
    }

    @Test func differentTextGivesADifferentBitmap() throws {
        let one = try #require(QRCode.image(for: Self.link))
        let two = try #require(QRCode.image(for: Self.link + "x"))
        #expect(one.width != two.width || pixels(one) != pixels(two))
    }

    @Test func theQuietZoneIsWhiteAndTheCodeHasDarkModules() throws {
        let image = try #require(QRCode.image(for: Self.link))
        let data = pixels(image)
        let edge = QRCode.quietZone * QRCode.moduleScale
        for row in 0..<edge { #expect(data[row * image.width..<(row + 1) * image.width].allSatisfy { $0 == 255 }) }
        #expect(data.contains { $0 < 64 })
    }
}
