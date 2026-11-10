#if os(macOS)
import AppKit
import PercolatorClient
import UniformTypeIdentifiers

/// Reads what the composer can attach from a pasteboard: file URLs first (Finder copies also carry their names as text),
/// else image data (png, else tiff). Anything else (text, web links) is not attachable: the field pastes it. Tests use a
/// named pasteboard, never the person's.
struct AttachmentPasteboard {
    private let pasteboard: @MainActor () -> NSPasteboard

    static let system = AttachmentPasteboard { .general }
    static func named(_ name: String) -> AttachmentPasteboard { AttachmentPasteboard { NSPasteboard(name: NSPasteboard.Name(name)) } }

    // Computed: a `[_: Any]` dictionary isn't `Sendable`.
    private static var fileURLsOnly: [NSPasteboard.ReadingOptionKey: Any] { [.urlReadingFileURLsOnly: true] }

    @MainActor func sources() -> [UploadSource] {
        let board = pasteboard()
        let urls = (board.readObjects(forClasses: [NSURL.self], options: Self.fileURLsOnly) as? [URL]) ?? []
        if !urls.isEmpty { return urls.map { .file($0) } }
        guard Self.imageIsTheContent(board) else { return [] }
        if let png = board.data(forType: .png) { return [.data(png, name: "Pasted Image.png", mimeType: "image/png")] }
        if let tiff = board.data(forType: .tiff) { return [.data(tiff, name: "Pasted Image.tiff", mimeType: "image/tiff")] }
        return []
    }

    @MainActor var hasAttachable: Bool {
        let board = pasteboard()
        return board.canReadObject(forClasses: [NSURL.self], options: Self.fileURLsOnly)
            || (board.availableType(from: [.png, .tiff]) != nil && Self.imageIsTheContent(board))
    }

    /// Text copied from a rich app often carries a picture of itself too: the image counts only when the first item's
    /// preferred (first) type is an image, or the item has no text.
    @MainActor private static func imageIsTheContent(_ board: NSPasteboard) -> Bool {
        guard let types = board.pasteboardItems?.first?.types, let first = types.first else { return false }
        if UTType(first.rawValue)?.conforms(to: .image) == true { return true }
        return !types.contains(where: { [.string, .rtf, .rtfd, .html].contains($0) })
    }
}
#endif
