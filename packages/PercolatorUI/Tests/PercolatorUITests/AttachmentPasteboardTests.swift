import AppKit
import ImageIO
import PercolatorClient
import PercolatorProtocol
import Testing
import UniformTypeIdentifiers

@testable import PercolatorUI

@MainActor @Suite struct AttachmentPasteboardTests {
    static func board() -> (NSPasteboard, AttachmentPasteboard) {
        let name = "percolator-test-\(UUID().uuidString)"
        let pasteboard = NSPasteboard(name: NSPasteboard.Name(name))
        pasteboard.clearContents()
        return (pasteboard, AttachmentPasteboard.named(name))
    }

    @Test func fileURLsWinOverTheirString() {
        let (pasteboard, reader) = Self.board()
        pasteboard.writeObjects([URL(fileURLWithPath: "/tmp/a.txt") as NSURL, URL(fileURLWithPath: "/tmp/b.png") as NSURL])
        pasteboard.setString("a.txt", forType: .string)
        #expect(reader.sources() == [.file(URL(fileURLWithPath: "/tmp/a.txt")), .file(URL(fileURLWithPath: "/tmp/b.png"))])
        #expect(reader.hasAttachable)
        pasteboard.releaseGlobally()
    }

    @Test func pngDataBecomesAPastedImage() {
        let (pasteboard, reader) = Self.board()
        pasteboard.setData(Data([0x89, 0x50]), forType: .png)
        #expect(reader.sources() == [.data(Data([0x89, 0x50]), name: "Pasted Image.png", mimeType: "image/png")])
        #expect(reader.hasAttachable)
        pasteboard.releaseGlobally()
    }

    @Test func tiffOnlyKeepsTiff() {
        let (pasteboard, reader) = Self.board()
        pasteboard.setData(Data([1]), forType: .tiff)
        #expect(reader.sources() == [.data(Data([1]), name: "Pasted Image.tiff", mimeType: "image/tiff")])
        pasteboard.releaseGlobally()
    }

    @Test func plainTextAndWebURLsAreNotAttachable() {
        let (pasteboard, reader) = Self.board()
        pasteboard.writeObjects([URL(string: "https://example.com")! as NSURL])
        pasteboard.setString("hello", forType: .string)
        #expect(reader.sources().isEmpty)
        #expect(!reader.hasAttachable)
        pasteboard.releaseGlobally()
    }

    /// Text copied from a rich app often carries a picture of itself: text first on the item → the field pastes text.
    @Test func textWithAnImageOfItselfIsText() {
        let (pasteboard, reader) = Self.board()
        pasteboard.declareTypes([.string, .tiff], owner: nil)
        pasteboard.setString("hello", forType: .string)
        pasteboard.setData(Data([1]), forType: .tiff)
        #expect(reader.sources().isEmpty)
        #expect(!reader.hasAttachable)
        pasteboard.releaseGlobally()
    }

    /// An image first on the item attaches even when the copy also carries text (e.g. a browser's image with its URL).
    @Test func anImageFirstWinsOverItsText() {
        let (pasteboard, reader) = Self.board()
        pasteboard.declareTypes([.png, .string], owner: nil)
        pasteboard.setData(Data([2]), forType: .png)
        pasteboard.setString("caption", forType: .string)
        #expect(reader.sources() == [.data(Data([2]), name: "Pasted Image.png", mimeType: "image/png")])
        #expect(reader.hasAttachable)
        pasteboard.releaseGlobally()
    }

    @Test func anEmptyPasteboardHasNothing() {
        let (pasteboard, reader) = Self.board()
        #expect(reader.sources().isEmpty)
        #expect(!reader.hasAttachable)
        pasteboard.releaseGlobally()
    }
}

@MainActor @Suite struct ComposerPasteMonitorTests {
    static func key(_ characters: String, _ flags: NSEvent.ModifierFlags) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 9)!
    }

    /// A text field as AppKit's field editor sees it: its delegate (Swift doesn't declare NSTextField's conformance).
    final class Field: NSTextField, NSTextViewDelegate {}

    /// The pieces of a window around the composer's field: the field, its field editor, the monitor laid over the field.
    static func scene() -> (field: Field, editor: NSTextView, monitor: NSView, other: Field) {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 400))
        let field = Field(frame: NSRect(x: 10, y: 10, width: 200, height: 20))
        let monitor = NSView(frame: field.frame)
        let other = Field(frame: NSRect(x: 10, y: 300, width: 200, height: 20))
        for view in [field, monitor, other] { root.addSubview(view) }
        let editor = NSTextView()
        editor.isFieldEditor = true
        editor.delegate = field
        return (field, editor, monitor, other)
    }

    @Test func onlyTheComposersOwnFieldEditorTakesThePaste() {
        let (_, editor, monitor, other) = Self.scene()
        #expect(ComposerPasteMonitor.takesPaste(firstResponder: editor, monitor: monitor))
        editor.delegate = other // another text field in the window (the Files filter)
        #expect(!ComposerPasteMonitor.takesPaste(firstResponder: editor, monitor: monitor))
        // A terminal or any other view first: its paste is its own.
        #expect(!ComposerPasteMonitor.takesPaste(firstResponder: NSView(), monitor: monitor))
        #expect(!ComposerPasteMonitor.takesPaste(firstResponder: nil, monitor: monitor))
        let plain = NSTextView()
        #expect(!ComposerPasteMonitor.takesPaste(firstResponder: plain, monitor: monitor))
    }

    /// While an input method composes (marked text), ⌘V is the field's.
    @Test func markedTextPassesThrough() {
        let (_, editor, monitor, _) = Self.scene()
        editor.setMarkedText("か", selectedRange: NSRange(location: 0, length: 1), replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(editor.hasMarkedText())
        #expect(!ComposerPasteMonitor.takesPaste(firstResponder: editor, monitor: monitor))
    }

    /// Only ⌘V is taken (caps lock doesn't matter); ⌥⇧⌘V (Paste and Match Style) and a bare V go to the field.
    @Test func onlyCommandVIsAPaste() {
        #expect(ComposerPasteMonitor.isPaste(Self.key("v", .command)))
        #expect(ComposerPasteMonitor.isPaste(Self.key("v", [.command, .capsLock])))
        #expect(!ComposerPasteMonitor.isPaste(Self.key("v", [.command, .shift, .option])))
        #expect(!ComposerPasteMonitor.isPaste(Self.key("v", [])))
        #expect(!ComposerPasteMonitor.isPaste(Self.key("c", .command)))
    }
}

@Suite struct AttachmentThumbnailOriginTests {
    static let info = AttachmentInfo(id: AttachmentID(hashing: Data([1])), name: "a.png", kind: .image, mimeType: "image/png", size: 10)

    /// The local original (picked file, pasted bytes) when the composer still has it; the host's bytes only for a restored
    /// or remote-only item.
    @Test func theLocalSourceWinsOverTheStoredBytes() {
        let file = UploadSource.file(URL(fileURLWithPath: "/tmp/a.png"))
        let data = UploadSource.data(Data([1]), name: "a.png", mimeType: "image/png")
        #expect(AttachmentThumbnail.origin(kind: .image, source: file, info: Self.info) == .local(file))
        #expect(AttachmentThumbnail.origin(kind: .image, source: data, info: nil) == .local(data))
        #expect(AttachmentThumbnail.origin(kind: .image, source: nil, info: Self.info) == .stored(Self.info))
        #expect(AttachmentThumbnail.origin(kind: .image, source: nil, info: nil) == .icon)
        #expect(AttachmentThumbnail.origin(kind: .file, source: file, info: Self.info) == .icon)
        var big = Self.info
        big.size = AttachmentLimits.maxReadBytes + 1
        #expect(AttachmentThumbnail.origin(kind: .image, source: nil, info: big) == .icon)
    }
}

@Suite struct AttachmentDropItemTests {
    static func png() -> Data {
        let context = CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        return data as Data
    }

    /// Dropped things attach in the order they were dropped.
    @Test func dropOrderIsKept() {
        let first = URL(fileURLWithPath: "/tmp/one.pdf"), last = URL(fileURLWithPath: "/tmp/two.txt")
        let image = Self.png()
        let sources = AttachmentDropItem.sources([.file(first), .image(image), .file(last)])
        #expect(sources == [.file(first), .data(image, name: "Dropped Image.png", mimeType: "image/png"), .file(last)])
    }

    @Test func droppedImageBytesAreNamedByTheirType() {
        var jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0])
        jpeg.append(Data(repeating: 0, count: 32))
        let sniffed = AttachmentDropItem.sources([.image(jpeg)])
        #expect(sniffed == [.data(jpeg, name: "Dropped Image.jpeg", mimeType: "image/jpeg")])
        // Bytes ImageIO can't place keep the png name (the daemon decides what they are).
        #expect(AttachmentDropItem.sources([.image(Data([1, 2, 3]))]) == [.data(Data([1, 2, 3]), name: "Dropped Image.png", mimeType: "image/png")])
    }
}
