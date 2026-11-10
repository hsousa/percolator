#if os(macOS)
import AppKit
import Foundation
import ImageIO
import PercolatorClient
import UniformTypeIdentifiers

/// One dropped thing: a file (by its original URL, which the upload reads later) or image bytes (e.g. from a browser).
enum AttachmentDropItem: Equatable {
    case file(URL)
    case image(Data)

    /// What a drag carries for the composer, decided from its types alone (no bytes read while it moves).
    enum Kind: Equatable {
        case files, images, none
    }

    /// What a drop gives: the items in drop order, and whether it also carried folders (or bundles), which never attach.
    struct Dropped: Equatable {
        var items: [AttachmentDropItem]
        var skippedFolders: Bool
    }

    /// Every image type AppKit reads (`NSImage.imageTypes`) but documents (pdf, eps: those attach as files), plus png and
    /// tiff; the drop target registers these and file URLs, and `kind` and `dropped` read the same set.
    static let imageTypes: [NSPasteboard.PasteboardType] = {
        let excluded: Set<String> = [UTType.pdf.identifier, "com.adobe.encapsulated-postscript"]
        let read = NSImage.imageTypes.filter { UTType($0)?.conforms(to: .image) == true && !excluded.contains($0) }
        var types: [NSPasteboard.PasteboardType] = [.png, .tiff]
        for type in read.map({ NSPasteboard.PasteboardType(rawValue: $0) }) where !types.contains(type) { types.append(type) }
        return types
    }()

    private static let richText: Set<NSPasteboard.PasteboardType> = [.rtf, .rtfd, .init(UTType.flatRTFD.identifier)]
    private static var fileURLsOnly: [NSPasteboard.ReadingOptionKey: Any] { [.urlReadingFileURLsOnly: true] }

    /// File URLs (a Finder drag also carries their names as text) win; else image bytes, when every item that is rich text
    /// has an image type before its rich text (a browser's image drag may add rtfd after the image; a text selection with a
    /// picture of itself puts the text first: that stays the field's) and some item has an image type.
    @MainActor static func kind(on board: NSPasteboard) -> Kind {
        if board.canReadObject(forClasses: [NSURL.self], options: fileURLsOnly) { return .files }
        let items = board.pasteboardItems ?? []
        guard items.allSatisfy({ !isRichTextFirst($0.types) }),
              items.contains(where: { imageType(in: $0.types) != nil }) else { return .none }
        return .images
    }

    /// The drop's items, read once at perform: its file URLs (folders and bundles left out, `skippedFolders`), else each
    /// item's bytes of its first image type.
    @MainActor static func dropped(on board: NSPasteboard) -> Dropped {
        switch kind(on: board) {
        case .files:
            let urls = (board.readObjects(forClasses: [NSURL.self], options: fileURLsOnly) as? [URL]) ?? []
            let files = urls.filter { !isFolder($0) }
            return Dropped(items: files.map { .file($0) }, skippedFolders: files.count < urls.count)
        case .images:
            let items: [AttachmentDropItem] = (board.pasteboardItems ?? []).compactMap { item in
                imageType(in: item.types).flatMap { item.data(forType: $0) }.map { .image($0) }
            }
            return Dropped(items: items, skippedFolders: false)
        case .none:
            return Dropped(items: [], skippedFolders: false)
        }
    }

    /// A folder or a bundle (an app, a package): the daemon uploads single files only.
    static func isFolder(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        return url.hasDirectoryPath || values?.isDirectory == true || values?.isPackage == true
    }

    private static func imageType(in types: [NSPasteboard.PasteboardType]) -> NSPasteboard.PasteboardType? {
        types.first { imageTypes.contains($0) }
    }

    private static func isRichTextFirst(_ types: [NSPasteboard.PasteboardType]) -> Bool {
        guard let rich = types.firstIndex(where: { richText.contains($0) }) else { return false }
        guard let image = types.firstIndex(where: { imageTypes.contains($0) }) else { return true }
        return rich < image
    }

    /// What to upload, in drop order. Image bytes are named by the type ImageIO reads from them ("Dropped Image.jpeg"),
    /// png when it can't tell.
    static func sources(_ items: [AttachmentDropItem]) -> [UploadSource] {
        items.map { item in
            switch item {
            case .file(let url): return .file(url)
            case .image(let data):
                let type = CGImageSourceCreateWithData(data as CFData, nil)
                    .flatMap { CGImageSourceGetType($0) }.flatMap { UTType($0 as String) }
                guard let type, let ext = type.preferredFilenameExtension, let mime = type.preferredMIMEType else {
                    return .data(data, name: "Dropped Image.png", mimeType: "image/png")
                }
                return .data(data, name: "Dropped Image.\(ext)", mimeType: mime)
            }
        }
    }
}
#endif
