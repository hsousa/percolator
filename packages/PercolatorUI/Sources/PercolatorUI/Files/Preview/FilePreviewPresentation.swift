import CoreGraphics
import Foundation
import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// What a preview tab shows (#476, ADR 0004): the renderer for a file (extension × magic bytes), the placeholder and its
/// reason, the toolbar's buttons and the scroll rules. Pure, so they are tested.
public enum FilePreviewPresentation {
    /// The renderer a file gets.
    public enum Kind: Equatable, Sendable {
        case markdown, pdf, image, media, text, other
    }

    static let markdownExtensions: Set<String> = ["md", "markdown", "mdown", "mkd", "mkdn", "mdx"]
    /// Extensions the daemon reads as an image or PDF (`FileReader`): past `FileChunk.maxFileBytes` it answers `binary`.
    static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "tif", "tiff", "bmp", "svg"]
    /// Extensions the daemon reads as video or audio (Core `MediaKind`, #1572).
    static let videoExtensions: Set<String> = ["mp4", "m4v", "mov", "qt", "webm", "mkv"]
    static let audioExtensions: Set<String> = [
        "m4a", "m4b", "mp3", "aac", "wav", "wave", "aif", "aiff", "aifc", "caf", "flac", "ogg", "oga", "opus",
    ]

    public static func fileExtension(_ path: String) -> String {
        let name = path.split(separator: "/").last.map(String.init) ?? path
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return "" }
        return name[name.index(after: dot)...].lowercased()
    }

    public static func name(_ path: String) -> String {
        path.split(separator: "/").last.map(String.init) ?? path
    }

    /// Bytes decide over the extension (a `.png` holding a PDF is a PDF); text by extension (markdown or code/text).
    public static func kind(path: String, content: FilePreviewSession.Content) -> Kind {
        switch content {
        case .text: markdownExtensions.contains(fileExtension(path)) ? .markdown : .text
        case let .bytes(data, type, _): kind(magic: data, type: type)
        case .media: .media
        case .binary, .tooLarge: .other
        }
    }

    /// The renderer of a file the editor holds (#1170: its buffer is text): Markdown by extension, else text.
    public static func editedKind(path: String) -> Kind {
        markdownExtensions.contains(fileExtension(path)) ? .markdown : .text
    }

    /// The bytes' kind by signature, else the daemon's MIME type.
    static func kind(magic data: Data, type: String) -> Kind {
        let head = [UInt8](data.prefix(16))
        func starts(_ bytes: [UInt8], at offset: Int = 0) -> Bool {
            head.count >= offset + bytes.count && Array(head[offset ..< offset + bytes.count]) == bytes
        }
        if starts(Array("%PDF-".utf8)) { return .pdf }
        let images: [([UInt8], Int)] = [
            ([0x89, 0x50, 0x4E, 0x47], 0), ([0xFF, 0xD8, 0xFF], 0), (Array("GIF8".utf8), 0), (Array("WEBP".utf8), 8),
            (Array("ftyp".utf8), 4), ([0x49, 0x49, 0x2A, 0x00], 0), ([0x4D, 0x4D, 0x00, 0x2A], 0), (Array("BM".utf8), 0),
        ]
        if images.contains(where: { starts($0.0, at: $0.1) }) { return .image }
        if type == "application/pdf" { return .pdf }
        return type.hasPrefix("image/") ? .image : .other
    }

    /// The tab's icon: by extension (the tab has no content to look at).
    public static func symbol(forPath path: String) -> String {
        let ext = fileExtension(path)
        if markdownExtensions.contains(ext) { return "doc.richtext" }
        if ext == "pdf" { return "doc.text.image" }
        if imageExtensions.contains(ext) { return "photo" }
        if videoExtensions.contains(ext) { return "film" }
        if audioExtensions.contains(ext) { return "waveform" }
        if Languages.canonical(DiffPresentation.language(forPath: path)) != nil { return "chevron.left.forwardslash.chevron.right" }
        return "doc.text"
    }

    // MARK: Body

    /// A centred message in place of the file's content.
    struct Placeholder: Equatable {
        enum Reason: String, Equatable { case binary, tooLarge = "too-large", notFound = "not-found", refused, failed, unplayable }

        let reason: Reason
        let title: LocalizedStringKey
        let symbol: String
        let description: String?
        let retry: Bool

        var id: String { "preview-placeholder-" + reason.rawValue }
    }

    enum Body: Equatable {
        case loading
        case markdown(String, truncated: Bool)
        case text(String, truncated: Bool)
        case pdf(Data)
        case image(Data, size: Int64)
        case media(MediaFile)
        case placeholder(Placeholder)
    }

    static func body(path: String, content: FilePreviewSession.Content?, failure: ProtocolError?) -> Body {
        if let failure { return .placeholder(placeholder(for: failure)) }
        guard let content else { return .loading }
        switch (kind(path: path, content: content), content) {
        case let (.markdown, .text(text, truncated, _)): return .markdown(text, truncated: truncated)
        case let (_, .text(text, truncated, _)): return .text(text, truncated: truncated)
        case let (.pdf, .bytes(data, _, _)): return .pdf(data)
        case let (.image, .bytes(data, _, size)): return .image(data, size: size)
        case let (_, .media(file)): return .media(file)
        case let (_, .tooLarge(size)): return .placeholder(tooLarge(size: size))
        case let (_, .binary(size)) where size > Int64(FileChunk.maxFileBytes) && isImageOrPDF(path):
            return .placeholder(tooLarge(size: size))
        default: return .placeholder(binary(size: content.size))
        }
    }

    /// A preview tab opens the file's editor too (#1170): anything but an image, PDF, video or audio by extension (the
    /// daemon answers read-only for what it can't hold).
    public static func opensEditor(path: String) -> Bool {
        let ext = fileExtension(path)
        return !isImageOrPDF(path) && !videoExtensions.contains(ext) && !audioExtensions.contains(ext)
    }

    static func isImageOrPDF(_ path: String) -> Bool {
        let ext = fileExtension(path)
        return ext == "pdf" || imageExtensions.contains(ext)
    }

    static func binary(size: Int64) -> Placeholder {
        Placeholder(reason: .binary, title: "No Preview", symbol: "doc.zipper", description: FilePresentation.binaryText(size: size), retry: false)
    }

    /// Audio or video this device's player can't open, or whose reads failed. Retry: a lost read may work now.
    static func unplayable(_ file: MediaFile) -> Placeholder {
        let audio = file.type.hasPrefix("audio/")
        return Placeholder(
            reason: .unplayable, title: "Can't Play This File", symbol: audio ? "waveform.slash" : "video.slash",
            description: FilePresentation.sizeText(file.size), retry: true
        )
    }

    static func tooLarge(size: Int64) -> Placeholder {
        Placeholder(
            reason: .tooLarge, title: "Too Large to Preview", symbol: "externaldrive.badge.exclamationmark",
            description: String(
                localized: "\(FilePresentation.sizeText(size)), over the \(FilePresentation.sizeText(Int64(FileChunk.maxFileBytes))) preview limit.",
                bundle: #bundle
            ),
            retry: false
        )
    }

    static func placeholder(for failure: ProtocolError) -> Placeholder {
        switch failure.code {
        case .notFound:
            // Retry: the file may be there by now (the follow reloads on creation too).
            Placeholder(
                reason: .notFound, title: "File Not Found", symbol: "questionmark.folder",
                description: String(localized: "Nothing is at this path.", bundle: #bundle), retry: true
            )
        case .outsideWorkspace, .permissionDenied:
            Placeholder(
                reason: .refused, title: "Can't Show This File", symbol: "lock",
                description: refusalText(failure), retry: failure.code == .permissionDenied
            )
        default:
            Placeholder(reason: .failed, title: "Can't Show This File", symbol: "exclamationmark.triangle", description: failure.message, retry: true)
        }
    }

    static func refusalText(_ failure: ProtocolError) -> String {
        failure.code == .outsideWorkspace
            ? String(localized: "This session can only preview its own files and files its agents used.", bundle: #bundle)
            : FilePresentation.failureText(code: failure.code, message: failure.message)
    }

    // MARK: Toolbar

    /// The buttons a preview's toolbar offers.
    public struct Toolbar: Equatable, Sendable {
        public let name: String
        public let path: String
        /// Rendered markdown ⇄ its source.
        public let sourceToggle: Bool
        /// The file is on this Mac: hand it to its default app.
        public let openInDefaultApp: Bool
        /// A remote file on a host that saves (the Mac): write the fetched bytes where the person picks.
        public let save: Bool
        /// A workspace file: select it in the session's Files tab.
        public let revealInFiles: Bool
        /// A host that shares files (iOS, #479, no Open in Default App there): the file's bytes to the share sheet, in
        /// place of Save…; not for a preview that failed or is gone.
        public let share: Bool
    }

    /// `path` is the tab's stored path (workspace-relative for a workspace file, else absolute). A preview that failed or
    /// whose file is gone (`unavailable`) offers no Open in Default App (#522) and no Share. `sharesFiles`: the host shares
    /// instead of saving (iOS, #479).
    public static func toolbar(
        path: String, kind: Kind?, onThisMac: Bool, unavailable: Bool = false, sharesFiles: Bool = false
    ) -> Toolbar {
        Toolbar(
            name: name(path), path: path, sourceToggle: kind == .markdown, openInDefaultApp: onThisMac && !unavailable,
            save: !onThisMac && !sharesFiles, revealInFiles: isWorkspacePath(path), share: sharesFiles && !unavailable
        )
    }

    /// The daemon reads `~/…` as the home folder; `~draft.md` is a workspace file.
    public static func isWorkspacePath(_ path: String) -> Bool { !path.hasPrefix("/") && !path.hasPrefix("~/") }

    /// The file's absolute path on its host: a workspace-relative path under `workspaceRoot` (nil while the root is
    /// unknown), an absolute one as stored.
    public static func absolutePath(stored path: String, workspaceRoot: String?) -> String? {
        guard isWorkspacePath(path) else { return path }
        guard let workspaceRoot else { return nil }
        return URL(filePath: workspaceRoot, directoryHint: .isDirectory).appending(path: path).path(percentEncoded: false)
    }

    // MARK: File | Changes (#1158)

    /// What a preview tab of a changed file shows: the file, or its diff.
    public enum Mode: Hashable, Sendable {
        case file, changes
    }

    /// The Changes body: the shared diff card (hunks, an image's before/after), else why the daemon sent no hunks.
    public enum ChangesBody: Equatable, Sendable {
        case card, binarySize, tooLarge
    }

    /// The file's entry in its session's diff, when the tab offers File | Changes: only a workspace file the diff lists
    /// (absolute and `~/` files are outside the workspace, whatever the diff holds).
    public static func changes(path: String, summary: DiffSummary?) -> DiffFileSummary? {
        guard isWorkspacePath(path) else { return nil }
        return summary?.files.first { $0.path == path }
    }

    /// The mode drawn: Changes only while the file has some (the surface then puts the asked mode back to File).
    public static func shownMode(_ requested: Mode, changes: DiffFileSummary?) -> Mode {
        changes == nil ? .file : requested
    }

    /// Mirrors the Diff tab's cards (`DiffCollapseRule`): too large has no hunks, a non-image binary only its size.
    public static func changesBody(_ file: DiffFileSummary) -> ChangesBody {
        if file.tooLarge { return .tooLarge }
        if file.isBinary && !DiffBlobPresentation.isImage(path: file.path) { return .binarySize }
        return .card
    }

    // MARK: Image

    /// The image fitted (never enlarged past its pixel size) and centred in `area` less `inset` on each side: the zoom's
    /// content at fit (`SimulatorZoom`). Zero for a degenerate size.
    static func fittedRect(imageSize: CGSize, area: CGSize, inset: CGFloat) -> CGRect {
        let room = CGSize(width: area.width - 2 * inset, height: area.height - 2 * inset)
        guard imageSize.width > 0, imageSize.height > 0, room.width > 0, room.height > 0 else { return .zero }
        let scale = min(1, room.width / imageSize.width, room.height / imageSize.height)
        let size = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        return CGRect(x: (area.width - size.width) / 2, y: (area.height - size.height) / 2, width: size.width, height: size.height)
    }

    // MARK: Live

    /// A reload keeps the scroll position, clamped to the new content (a shorter file ends at its last screen).
    static func keptOffset(_ offset: CGFloat, contentHeight: CGFloat, viewportHeight: CGFloat) -> CGFloat {
        min(max(0, offset), max(0, contentHeight - viewportHeight))
    }

    /// A reloaded PDF stays on the page it showed, or its last page when it has fewer now.
    static func keptPage(_ page: Int?, pageCount: Int) -> Int {
        guard pageCount > 0 else { return 0 }
        return min(max(0, page ?? 0), pageCount - 1)
    }

    /// Where a reloaded file plays on: the time it showed, or the start when the new one ends before it.
    static func keptTime(_ seconds: Double, duration: Double) -> Double {
        guard seconds.isFinite, duration.isFinite, seconds > 0, seconds < duration else { return 0 }
        return seconds
    }

    /// Under the toolbar while the follow isn't running.
    static func notLiveText(_ phase: FilePreviewSession.Phase) -> String? {
        switch phase {
        case .loading, .live: nil
        case .reconnecting: String(localized: "Reconnecting…", bundle: #bundle)
        case .notLive(let reason): String(localized: "Not following changes: \(reason)", bundle: #bundle)
        }
    }
}
