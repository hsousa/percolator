import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import PercolatorProtocol
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct AttachmentFileTests {
    static func png(width: Int = 4, height: Int = 4) -> Data {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        return data as Data
    }

    @Test(arguments: [
        ("shot.png", "shot.png"),
        ("../../etc/passwd", "etcpasswd"),
        ("a/b\\c:d", "abcd"),
        ("...hidden", "hidden"),
        ("..", "attachment"),
        ("", "attachment"),
        ("nul\u{0}in\nname", "nulinname"),
        ("a]b[c.txt", "a)b(c.txt"),
    ])
    func namesAreSanitised(raw: String, expected: String) {
        #expect(AttachmentFile.sanitisedName(raw) == expected)
    }

    @Test func longNamesAreCutTo255BytesKeepingTheExtension() {
        let name = AttachmentFile.sanitisedName(String(repeating: "é", count: 300) + ".png")
        #expect(name.utf8.count <= 255)
        #expect(name.hasSuffix(".png"))
        #expect(AttachmentFile.sanitisedName(name) == name)
    }

    @Test func combiningCharactersNearTheLimitAreCutByBytesKeepingTheExtension() {
        // "é" as e + U+0301 is 3 bytes and one Character; 84 of them is 252 bytes, so the extension doesn't fit uncut.
        for ext in ["png", "é", "e\u{301}x"] {
            let name = AttachmentFile.sanitisedName(String(repeating: "e\u{301}", count: 84) + "." + ext)
            #expect(name.utf8.count <= 255)
            #expect(name.hasSuffix("." + ext))
            #expect(AttachmentFile.sanitisedName(name) == name)
        }
    }

    @Test func mimeTypesAreBounded() {
        #expect(AttachmentFile.sanitisedMimeType("image/png") == "image/png")
        #expect(AttachmentFile.sanitisedMimeType(String(repeating: "x", count: 200)) == "application/octet-stream")
        #expect(AttachmentFile.sanitisedMimeType("") == "application/octet-stream")
        #expect(AttachmentFile.sanitisedMimeType("text/plain\n") == "application/octet-stream")
    }

    @Test func digestStreamsTheFile() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let url = temp.url.appending(path: "big")
        let data = Data((0..<(3 * (1 << 20) + 17)).map { UInt8(truncatingIfNeeded: $0) })
        try data.write(to: url)
        #expect(try AttachmentFile.digest(of: url) == AttachmentID(hashing: data))
    }

    @Test func imagesAreImagesAndEverythingElseIsAFile() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let png = temp.url.appending(path: "a.png")
        try Self.png().write(to: png)
        let text = temp.url.appending(path: "a.txt")
        try Data("hello".utf8).write(to: text)
        let empty = temp.url.appending(path: "empty")
        try Data().write(to: empty)
        let pdf = temp.url.appending(path: "a.pdf")
        let pdfData = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 10, height: 10)
        let pdfContext = CGContext(consumer: CGDataConsumer(data: pdfData)!, mediaBox: &box, nil)!
        pdfContext.beginPDFPage(nil); pdfContext.endPDFPage(); pdfContext.closePDF()
        try (pdfData as Data).write(to: pdf)
        #expect(AttachmentFile.kind(of: png) == .image)
        #expect(AttachmentFile.kind(of: text) == .file)
        #expect(AttachmentFile.kind(of: empty) == .file)
        #expect(AttachmentFile.kind(of: pdf) == .file)
    }

    static func jpeg() -> Data {
        let context = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        return data as Data
    }

    @Test func onlyDecodableImagesAreImages() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        func kind(_ data: Data, _ name: String) throws -> AttachmentKind {
            let url = temp.url.appending(path: name)
            try data.write(to: url)
            return AttachmentFile.kind(of: url)
        }
        // Binary that merely looks like a header (a ramp reads as TGA) must stay a file.
        #expect(try kind(Data((0..<256).map { UInt8($0) }), "ramp256") == .file)
        #expect(try kind(Data((0..<(1 << 20)).map { UInt8(truncatingIfNeeded: $0) }), "ramp1m") == .file)
        // A PNG signature and IHDR with no pixel data cannot be decoded.
        let full = Self.png(width: 1, height: 1)
        #expect(try kind(full.prefix(8 + 25), "headerOnly.png") == .file)
        #expect(try kind(full, "one.png") == .image)
        #expect(try kind(Self.jpeg(), "small.jpg") == .image)
    }
}
