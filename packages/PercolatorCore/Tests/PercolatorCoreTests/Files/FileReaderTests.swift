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

    @Test func anImageOverEightMiBIsOversizedWithItsType() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        var data = Self.png
        data.append(Data(count: FileContent.maxImageBytes))
        let url = try write(data, "huge.png", in: temp)
        #expect(try FileReader.content(at: url, path: "huge.png") == .oversized(type: "image/png", size: Int64(data.count)))
    }

    @Test func anImageOverTheLimitIsOversizedWithItsFullSizeWithoutBeingRead() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let size = FileContent.maxImageBytes + 1
        let url = try write(Self.png + Data(count: size - Self.png.count), "huge2.png", in: temp)
        #expect(try FileReader.content(at: url, path: "huge2.png") == .oversized(type: "image/png", size: Int64(size)))
    }

    /// Sparse: a 64 MiB file costs no disk.
    private func sparse(_ head: Data, size: Int, _ name: String, in temp: TempDir) throws -> URL {
        let url = try write(head, name, in: temp)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(size))
        try handle.close()
        return url
    }

    @Test func aPDFAtTheChunkedLimitIsOversizedAndOneByteOverIsBinary() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let head = Data("%PDF-1.7\n".utf8)
        let atLimit = try sparse(head, size: FileChunk.maxFileBytes, "a.pdf", in: temp)
        #expect(try FileReader.content(at: atLimit, path: "a.pdf") == .oversized(type: "application/pdf", size: Int64(FileChunk.maxFileBytes)))
        let over = try sparse(head, size: FileChunk.maxFileBytes + 1, "b.pdf", in: temp)
        #expect(try FileReader.content(at: over, path: "b.pdf") == .binary(size: Int64(FileChunk.maxFileBytes + 1)))
    }

    // MARK: Media (#1572)

    static let mp4 = Data("\u{0}\u{0}\u{0}\u{18}ftypisom\u{0}\u{0}\u{2}\u{0}".utf8)

    /// `text` at `offset`, zeros before it and two after.
    private static func head(_ text: String, at offset: Int = 0, then more: String = "") -> Data {
        var data = Data(count: offset)
        data.append(Data(text.utf8))
        if !more.isEmpty {
            data.append(Data([1, 0, 0, 0]))
            data.append(Data(more.utf8))
        }
        data.append(Data(count: 2))
        return data
    }

    struct MediaCase: Sendable {
        let name: String
        let bytes: Data
        let type: String
    }

    static let mediaCases: [MediaCase] = [
        MediaCase(name: "a.mp4", bytes: mp4, type: "video/mp4"),
        MediaCase(name: "a.M4V", bytes: mp4, type: "video/x-m4v"),
        MediaCase(name: "a.mov", bytes: head("wide", at: 4), type: "video/quicktime"),
        MediaCase(name: "a.m4a", bytes: mp4, type: "audio/mp4"),
        MediaCase(name: "tagged.mp3", bytes: head("ID3"), type: "audio/mpeg"),
        MediaCase(name: "bare.mp3", bytes: Data([0xFF, 0xFB, 0x90, 0]), type: "audio/mpeg"),
        MediaCase(name: "a.aac", bytes: Data([0xFF, 0xF1, 0x50, 0]), type: "audio/aac"),
        MediaCase(name: "a.wav", bytes: head("RIFF", then: "WAVE"), type: "audio/wav"),
        MediaCase(name: "a.aiff", bytes: head("FORM", then: "AIFC"), type: "audio/aiff"),
        MediaCase(name: "a.caf", bytes: head("caff"), type: "audio/x-caf"),
        MediaCase(name: "a.flac", bytes: head("fLaC"), type: "audio/flac"),
        MediaCase(name: "a.webm", bytes: Data([0x1A, 0x45, 0xDF, 0xA3, 0]), type: "video/webm"),
        MediaCase(name: "a.mkv", bytes: Data([0x1A, 0x45, 0xDF, 0xA3, 0]), type: "video/x-matroska"),
        MediaCase(name: "a.opus", bytes: head("OggS"), type: "audio/ogg"),
    ]

    @Test(arguments: mediaCases)
    func mediaIsRecognisedByExtensionAndMagicBytes(media: MediaCase) throws {
        let (name, bytes, type) = (media.name, media.bytes, media.type)
        let temp = try TempDir()
        defer { temp.remove() }
        let url = try write(bytes, name, in: temp)
        let version = try FileReader.range(at: url, path: name, offset: 0, length: 1).version
        #expect(try FileReader.content(at: url, path: name) == .media(type: type, size: Int64(bytes.count), version: version))
    }

    @Test func aMediaExtensionOverOtherBytesKeepsItsOwnKind() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let text = try write(Data("not a video".utf8), "a.mp4", in: temp)
        #expect(try FileReader.content(at: text, path: "a.mp4") == .text("not a video", truncated: false, size: 11))
        let empty = try write(Data(), "empty.mp3", in: temp)
        #expect(try FileReader.content(at: empty, path: "empty.mp3") == .text("", truncated: false, size: 0))
        let renamed = try write(Self.mp4, "a.dat", in: temp)
        #expect(try FileReader.content(at: renamed, path: "a.dat") == .binary(size: Int64(Self.mp4.count)))
        let script = try write(Data("let a: number = 1".utf8), "a.ts", in: temp)
        #expect(try FileReader.content(at: script, path: "a.ts") == .text("let a: number = 1", truncated: false, size: 17))
    }

    /// Over the chunked limit media still answers its ranges (a player reads parts), other files stay refused: also ones
    /// only named like media.
    @Test func mediaOverTheChunkedLimitIsReadInRanges() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let size = FileChunk.maxFileBytes + 10
        let video = try sparse(Self.mp4, size: size, "a.mp4", in: temp)
        guard case .media("video/mp4", Int64(size), _) = try FileReader.content(at: video, path: "a.mp4") else {
            Issue.record("expected media")
            return
        }
        let end = try FileReader.range(at: video, path: "a.mp4", offset: size - 4, length: 100)
        #expect(end.data == Data(count: 4))
        #expect(end.total == Int64(size))
        #expect(rangeCode(video, length: FileChunk.maxLength + 1) == .invalidRequest)
        let fake = try sparse(Data("nope".utf8), size: size, "b.mp4", in: temp)
        #expect(rangeCode(fake) == .fileTooLarge)
    }

    // MARK: Ranges (#474)

    private func rangeCode(_ url: URL, offset: Int = 0, length: Int = 1) -> ProtocolError.Code? {
        do {
            _ = try FileReader.range(at: url, path: url.lastPathComponent, offset: offset, length: length)
            return nil
        } catch let error as ProtocolError {
            return error.code
        } catch {
            return .internalError
        }
    }

    @Test func rangesReadTheFirstMiddleAndLastChunkWithTheTotal() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let url = try write(Data(0 ..< 10), "a.bin", in: temp)
        let first = try FileReader.range(at: url, path: "a.bin", offset: 0, length: 4)
        #expect(first.data == Data([0, 1, 2, 3]))
        #expect(first.total == 10)
        #expect(try FileReader.range(at: url, path: "a.bin", offset: 4, length: 4).data == Data([4, 5, 6, 7]))
        let last = try FileReader.range(at: url, path: "a.bin", offset: 8, length: 4)
        #expect(last.data == Data([8, 9]))
        #expect(try FileReader.range(at: url, path: "a.bin", offset: 10, length: 4).data.isEmpty)
        #expect(try FileReader.range(at: url, path: "a.bin", offset: 99, length: 4).data.isEmpty)
        #expect(first.version == last.version)
    }

    @Test func aRangeLengthOutsideOneToTheCapOrANegativeOffsetIsInvalid() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let url = try write(Data(0 ..< 10), "a.bin", in: temp)
        #expect(rangeCode(url, length: 0) == .invalidRequest)
        #expect(rangeCode(url, length: FileChunk.maxLength + 1) == .invalidRequest)
        #expect(rangeCode(url, offset: -1) == .invalidRequest)
        #expect(rangeCode(url, length: FileChunk.maxLength) == nil)
    }

    @Test func theVersionChangesWhenTheFileChangesOrIsReplaced() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let url = try write(Data(0 ..< 10), "a.bin", in: temp)
        let before = try FileReader.range(at: url, path: "a.bin", offset: 0, length: 4)
        // Grows in place: size differs.
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data([10]))
        try handle.close()
        let grown = try FileReader.range(at: url, path: "a.bin", offset: 0, length: 4)
        #expect(grown.total == 11)
        #expect(grown.version != before.version)
        // Replaced by a rename (an atomic save) of the same size: another inode.
        let other = try write(Data(0 ..< 11), "b.bin", in: temp)
        #expect(rename(other.path, url.path) == 0)
        let replaced = try FileReader.range(at: url, path: "a.bin", offset: 0, length: 4)
        #expect(replaced.version != grown.version)
    }

    @Test func aFileOverTheChunkedLimitIsTooLargeAtExactlyItIsRead() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let atLimit = try sparse(Data([1]), size: FileChunk.maxFileBytes, "a.bin", in: temp)
        #expect(rangeCode(atLimit) == nil)
        let over = try sparse(Data([1]), size: FileChunk.maxFileBytes + 1, "b.bin", in: temp)
        #expect(rangeCode(over) == .fileTooLarge)
    }

    @Test(.timeLimit(.minutes(1)))
    func aRangeOfAFolderFIFOMissingFileOrSymlinkIsRefusedWithoutBlocking() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let fifo = temp.url.appending(path: "pipe")
        #expect(mkfifo(fifo.path, 0o644) == 0)
        #expect(rangeCode(fifo) == .invalidRequest)
        #expect(rangeCode(temp.url) == .invalidRequest)
        #expect(rangeCode(temp.url.appending(path: "missing")) == .notFound)
        let target = try write(Data([1]), "t.bin", in: temp)
        let link = temp.url.appending(path: "link.bin")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        #expect(rangeCode(link) == .notFound)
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
