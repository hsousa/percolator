import Darwin
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct FileReaderTests {
    static let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13])

    private func write(_ data: Data, _ name: String, in temp: TempDir) throws -> URL {
        let url = temp.url.appending(path: name)
        try data.write(to: url)
        return url
    }

    private func code(_ url: URL) -> ProtocolError.Code? {
        do {
            _ = try FileReader.content(at: url, path: url.lastPathComponent)
            return nil
        } catch let error as ProtocolError {
            return error.code
        } catch {
            return .internalError
        }
    }

    @Test func smallUTF8IsTextWithItsSize() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let url = try write(Data("let a = 1\n".utf8), "a.swift", in: temp)
        #expect(try FileReader.content(at: url, path: "a.swift") == .text("let a = 1\n", truncated: false, size: 10))
    }

    @Test func anEmptyFileIsEmptyText() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let url = try write(Data(), "empty.txt", in: temp)
        #expect(try FileReader.content(at: url, path: "empty.txt") == .text("", truncated: false, size: 0))
    }

    @Test func textOverOneMiBIsCutAtACharacterBoundaryAndMarkedTruncated() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        // "é" is two bytes: an odd-length prefix of ASCII puts one across the 1 MiB cut.
        let body = String(repeating: "a", count: FileContent.maxTextBytes - 1) + String(repeating: "é", count: 10)
        let url = try write(Data(body.utf8), "big.txt", in: temp)
        guard case let .text(text, truncated, size) = try FileReader.content(at: url, path: "big.txt") else {
            Issue.record("expected text")
            return
        }
        #expect(truncated)
        #expect(size == Int64(body.utf8.count))
        #expect(text.utf8.count == FileContent.maxTextBytes - 1)
    }

    @Test func textExactlyOneMiBIsNotTruncated() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let url = try write(Data(repeating: 0x61, count: FileContent.maxTextBytes), "exact.txt", in: temp)
        guard case let .text(text, truncated, size) = try FileReader.content(at: url, path: "exact.txt") else {
            Issue.record("expected text")
            return
        }
        #expect(!truncated)
        #expect(size == Int64(FileContent.maxTextBytes))
        #expect(text.utf8.count == FileContent.maxTextBytes)
    }

    @Test func invalidUTF8AndANULAreBinary() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let invalid = try write(Data([0x61, 0xFF, 0xFE, 0x62]), "bad.txt", in: temp)
        #expect(try FileReader.content(at: invalid, path: "bad.txt") == .binary(size: 4))
        var nul = Data("abc".utf8)
        nul.append(0)
        let withNUL = try write(nul, "nul.txt", in: temp)
        #expect(try FileReader.content(at: withNUL, path: "nul.txt") == .binary(size: 4))
    }

    @Test func anImageIsRecognisedByExtensionAndMagicBytes() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let image = try write(Self.png, "logo.PNG", in: temp)
        #expect(try FileReader.content(at: image, path: "logo.PNG") == .image(Self.png, type: "image/png", size: Int64(Self.png.count)))
        // The right magic under another extension is not an image (and has a NUL: binary).
        let renamed = try write(Self.png, "logo.dat", in: temp)
        #expect(try FileReader.content(at: renamed, path: "logo.dat") == .binary(size: Int64(Self.png.count)))
        // An image extension over text is text.
        let fake = try write(Data("not a png".utf8), "fake.png", in: temp)
        #expect(try FileReader.content(at: fake, path: "fake.png") == .text("not a png", truncated: false, size: 9))
        let svg = try write(Data(#"<?xml version="1.0"?><svg xmlns="http://www.w3.org/2000/svg"/>"#.utf8), "i.svg", in: temp)
        guard case .image(_, "image/svg+xml", _) = try FileReader.content(at: svg, path: "i.svg") else {
            Issue.record("expected an svg image")
            return
        }
    }

    @Test func anImageOverEightMiBIsBinary() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        var data = Self.png
        data.append(Data(count: FileContent.maxImageBytes))
        let url = try write(data, "huge.png", in: temp)
        #expect(try FileReader.content(at: url, path: "huge.png") == .binary(size: Int64(data.count)))
    }

    @Test func anImageOverTheLimitIsBinaryWithItsFullSizeWithoutBeingRead() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let size = FileContent.maxImageBytes + 1
        let url = try write(Self.png + Data(count: size - Self.png.count), "huge2.png", in: temp)
        #expect(try FileReader.content(at: url, path: "huge2.png") == .binary(size: Int64(size)))
    }

    @Test func anSVGWithoutAnSVGTagIsText() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let url = try write(Data("just some words".utf8), "plain.svg", in: temp)
        #expect(try FileReader.content(at: url, path: "plain.svg") == .text("just some words", truncated: false, size: 15))
    }

    @Test func wrongMagicIsNotAnImage() {
        #expect(!FileReader.ImageKind.webp.matches(Data("RIFF\u{0}\u{0}\u{0}\u{0}WAVEfmt ".utf8)))
        #expect(!FileReader.ImageKind.heic.matches(Data([0, 0, 0, 24]) + Data("ftypmp42".utf8)))
        #expect(!FileReader.ImageKind.heic.matches(Data([0, 0, 0, 24]) + Data("moovheic".utf8)))
        #expect(!FileReader.ImageKind.jpeg.matches(Data([0xFF, 0xD8, 0x00, 0xE0])))
        #expect(FileReader.ImageKind.gif.matches(Data("GIF87a".utf8)))
    }

    @Test func magicBytesOfEveryImageKind() {
        #expect(FileReader.ImageKind.jpeg.matches(Data([0xFF, 0xD8, 0xFF, 0xE0])))
        #expect(FileReader.ImageKind.gif.matches(Data("GIF89a".utf8)))
        #expect(FileReader.ImageKind.webp.matches(Data("RIFF\u{0}\u{0}\u{0}\u{0}WEBPVP8 ".utf8)))
        #expect(FileReader.ImageKind.heic.matches(Data([0, 0, 0, 24]) + Data("ftypheic".utf8)))
        #expect(FileReader.ImageKind.pdf.matches(Data("%PDF-1.7".utf8)))
        #expect(!FileReader.ImageKind.pdf.matches(Data("%PS".utf8)))
        #expect(FileReader.ImageKind(extension: "JPG") == .jpeg)
        #expect(FileReader.ImageKind(extension: "heif") == .heic)
        #expect(FileReader.ImageKind(extension: "txt") == nil)
    }

    @Test func aFolderIsInvalidAMissingFileNotFoundAndAnUnreadableOnePermissionDenied() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        #expect(code(temp.url) == .invalidRequest)
        #expect(code(temp.url.appending(path: "nope")) == .notFound)
        let locked = try write(Data("x".utf8), "locked.txt", in: temp)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: locked.path) }
        #expect(code(locked) == .permissionDenied)
    }

    @Test func aBrokenLinkIsNotFound() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let link = temp.url.appending(path: "dangling")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "nope")
        #expect(code(link) == .notFound)
    }

    @Test func aFinalComponentSymlinkToAValidFileIsNotFollowed() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        _ = try write(Data("x".utf8), "real.txt", in: temp)
        let link = temp.url.appending(path: "link.txt")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "real.txt")
        #expect(code(link) == .notFound)
    }

    @Test func aSymlinkInAnIntermediateComponentIsNotFollowed() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let real = temp.url.appending(path: "realdir")
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: false)
        try Data("x".utf8).write(to: real.appending(path: "file.txt"))
        try FileManager.default.createSymbolicLink(atPath: temp.url.appending(path: "link").path, withDestinationPath: "realdir")
        #expect(code(temp.url.appending(path: "realdir/file.txt")) == nil)
        #expect(code(temp.url.appending(path: "link/file.txt")) == .notFound)
    }

    @Test(.timeLimit(.minutes(1)))
    func aFIFOIsBinaryAndNeverBlocks() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let fifo = temp.url.appending(path: "pipe")
        #expect(mkfifo(fifo.path, 0o644) == 0)
        #expect(try FileReader.content(at: fifo, path: "pipe") == .binary(size: 0))
    }
}
