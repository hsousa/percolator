import CoreGraphics
import Foundation
import ImageIO
@testable import PercolatorCore

/// A scratch repo for the icon tests: small files with arbitrary bytes (the rules look at type and size, not content).
/// `name` puts the repo in a folder of that name (the finder matches files named after the repo directory).
struct IconFixture {
    let temp: TempDir
    let root: URL

    init(name: String? = nil) throws {
        temp = try TempDir()
        if let name {
            root = temp.url.appending(path: name, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        } else {
            root = temp.url
        }
    }

    @discardableResult
    func write(_ path: String, bytes: Int = 8, text: String? = nil) throws -> URL {
        try write(path, data: text.map { Data($0.utf8) } ?? Data(repeating: 0x41, count: bytes))
    }

    @discardableResult
    func write(_ path: String, data: Data) throws -> URL {
        let url = root.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        return url
    }

    /// An Icon Composer bundle at `path`: `icon.json` and `Assets/<name>` files.
    func writeBundle(_ path: String, json: String, assets: [String: Data]) throws {
        try write("\(path)/icon.json", text: json)
        for (name, data) in assets { try write("\(path)/Assets/\(name)", data: data) }
    }

    func link(_ path: String, to destination: String) throws {
        let url = root.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: url.path, withDestinationPath: destination)
    }

    func remove() { temp.remove() }

    // MARK: Images

    typealias RGBA = (r: UInt8, g: UInt8, b: UInt8, a: UInt8)

    /// A real PNG of one sRGB color.
    static func png(width: Int = 8, height: Int = 8, color: RGBA = (255, 0, 0, 255)) -> Data {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(
            colorSpace: space,
            components: [CGFloat(color.r) / 255, CGFloat(color.g) / 255, CGFloat(color.b) / 255, CGFloat(color.a) / 255])!)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return encode(context.makeImage()!)
    }

    /// A PNG of random pixels (compresses badly: large output).
    static func noisePNG(side: Int) -> Data {
        var generator = SystemRandomNumberGenerator()
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        for index in bytes.indices { bytes[index] = index % 4 == 3 ? 255 : UInt8.random(in: 0...255, using: &generator) }
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let provider = CGDataProvider(data: Data(bytes) as CFData)!
        let image = CGImage(
            width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4, space: space,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: provider, decode: nil,
            shouldInterpolate: false, intent: .defaultIntent)!
        return encode(image)
    }

    private static func encode(_ image: CGImage) -> Data {
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
        return data as Data
    }

    /// Pixel size of an encoded image.
    static func size(of data: Data) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        return (image.width, image.height)
    }

    /// The sRGB RGBA (premultiplied) of the pixel at `x`, `y` (top-left origin) of an encoded image.
    static func pixel(of data: Data, x: Int, y: Int) -> [UInt8]? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        guard drawn else { return nil }
        let offset = (y * image.width + x) * 4
        return Array(bytes[offset..<offset + 4])
    }
}
