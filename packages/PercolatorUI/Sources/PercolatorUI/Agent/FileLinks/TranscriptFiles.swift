import CoreGraphics
import Foundation
import Observation
import PercolatorProtocol
import SwiftUI

/// What a transcript needs for files (#477, ADR 0004): open a file's preview tab, read an image's bytes through the daemon,
/// the host's thumbnail cache, and the picture the viewer sheet shows. Identity-compared by the transcript table like
/// `LinkPreviewer`, so a host keeps one per agent surface (it carries the window and session a click resolves in).
@MainActor @Observable public final class TranscriptFiles {
    public let session: SessionID
    @ObservationIgnored public let thumbnails: TranscriptThumbnails
    /// Opens `path`'s preview tab (`WorkspaceActions.openPreview`); a refusal is the host's to show.
    @ObservationIgnored let open: @MainActor (String) -> Void
    /// The whole image or PDF at `path` (`DaemonStore.readImageBytes`).
    @ObservationIgnored let read: @MainActor (String) async throws -> Data
    /// What the viewer's Save… marks the saved file with (#536), asked at each save; `.none` for This Mac.
    @ObservationIgnored public let quarantine: @MainActor () -> FileQuarantine
    /// A clicked `file:` URL the transcript rules refuse (#521): the host's default-app gate (This Mac: plain documents
    /// only, it asks first); nil (a remote host, iOS): nothing opens.
    @ObservationIgnored let openLocal: (@MainActor (URL) -> Void)?
    /// The viewer sheet's picture; nil: no sheet.
    public var viewing: ImageViewerItem?
    /// Where the shown (or last shown) viewer zooms from and back into (#479): kept past the sheet's dismissal, which zooms
    /// back into it; nil: the sheet's own transition.
    public private(set) var zoomSource: ImageViewerItem.ZoomSource?
    /// A saved file that couldn't be marked (it was removed): the sheet's own alert (a window alert can't show over it).
    public var saveFailure: String?

    public init(
        session: SessionID, thumbnails: TranscriptThumbnails, open: @escaping @MainActor (String) -> Void,
        read: @escaping @MainActor (String) async throws -> Data,
        quarantine: @escaping @MainActor () -> FileQuarantine = { .none },
        openLocal: (@MainActor (URL) -> Void)? = nil
    ) {
        self.openLocal = openLocal
        self.session = session
        self.thumbnails = thumbnails
        self.open = open
        self.read = read
        self.quarantine = quarantine
    }

    /// The viewer's Save… finished: the file is quarantined (a remote host's); one that can't be is removed and
    /// `saveFailure` says so. A cancelled or failed export does nothing.
    func saved(_ result: Result<URL, any Error>) {
        guard case .success(let url) = result else { return }
        do {
            try quarantine().apply(to: url)
        } catch {
            saveFailure = ErrorMessage.text(for: error)
        }
    }

    /// Shows `source` in the viewer sheet, fitted to `window` (the clicked window, taken now: once the sheet is up the key
    /// window is the sheet itself), zooming out of `frame` (the tapped picture, window coordinates; iOS) when given.
    /// `siblings`: the images the viewer steps through.
    func view(_ source: ImageViewerItem.Source, siblings: ImageViewerItem.Siblings? = nil, window: CGSize? = PlatformServices.keyWindowSize, from frame: CGRect? = nil) {
        var item = ImageViewerItem(source: source, window: window, sourceFrame: frame)
        item.siblings = siblings
        zoomSource = frame.map { ImageViewerItem.ZoomSource(id: item.id, frame: $0) }
        viewing = item
    }

    /// The viewer's Open in sidebar: closes the sheet, opens the preview tab.
    func openInSidebar(_ path: String) {
        viewing = nil
        open(path)
    }

    /// A clicked file link.
    func openFile(_ path: String) {
        open(path)
    }

    /// A row's thumbnail of `path`, read once per (session, row, path) while cached; nil when it can't be shown.
    func thumbnail(row: String, path: String) async -> CGImage? {
        await thumbnails.thumbnail(for: TranscriptThumbnails.Key(session: session, row: row, path: path)) { [read] in try await read($0) }
    }
}

/// What the viewer sheet shows.
public struct ImageViewerItem: Identifiable, Equatable {
    public enum Source: Equatable, Sendable {
        /// A file read through the daemon when the sheet opens (an inline image).
        case file(String)
        /// Bytes already here (a tool result's picture), with the file it came from when known.
        case picture(Data, path: String?)
        /// A file read like `file`, with the row's thumbnail for when it can't be (a generated image's original, #1310).
        case saved(path: String, thumbnail: Data)

        /// The bytes the viewer shows.
        nonisolated(nonsending) func data(read: nonisolated(nonsending) (String) async throws -> Data) async throws -> Data {
            switch self {
            case .picture(let data, _): return data
            case .file(let path): return try await read(path)
            case .saved(let path, let thumbnail):
                do { return try await read(path) } catch { return thumbnail }
            }
        }
    }

    public let id = UUID()
    public internal(set) var source: Source
    /// The images it steps through (a turn's gallery, #1522), `source` among them; nil: one alone.
    public internal(set) var siblings: Siblings?
    /// The window the sheet is fitted to, as it was when clicked; nil: `ImageViewerLayout.defaultWindow`.
    public var window: CGSize?
    /// The tapped picture in window coordinates, the viewer zooms out of it (iOS); nil: no zoom.
    public var sourceFrame: CGRect?

    /// A gallery's images and which one shows.
    public struct Siblings: Equatable, Sendable {
        public let sources: [Source]
        public let index: Int
    }

    /// The same viewer on the image `offset` places on; nil past either end or without others.
    func stepped(by offset: Int) -> ImageViewerItem? {
        guard let siblings, siblings.sources.indices.contains(siblings.index + offset) else { return nil }
        var item = self
        item.source = siblings.sources[siblings.index + offset]
        item.siblings = Siblings(sources: siblings.sources, index: siblings.index + offset)
        return item
    }

    /// A zoom transition's source: the item it opened and where.
    public struct ZoomSource: Equatable {
        public let id: UUID
        public let frame: CGRect
    }

    init(source: Source, window: CGSize?, sourceFrame: CGRect? = nil) {
        self.source = source
        self.window = window
        self.sourceFrame = sourceFrame
    }

    /// The file Open in sidebar opens; nil hides it.
    public var path: String? {
        switch source {
        case .file(let path): path
        case .picture(_, let path): path
        case .saved(let path, _): path
        }
    }

    public var name: String {
        path.map { ($0 as NSString).lastPathComponent } ?? String(localized: "Picture", bundle: #bundle)
    }
}

/// Decoded inline-image thumbnails of one host (`HostScope.transcriptThumbnails`), LRU by count and bytes. Keyed by
/// session, row and path: an earlier message keeps the picture it showed, a later one naming the same path reads it again
/// (there is no mtime on the wire). One read per key at a time, finished and kept even when the row that asked stopped
/// waiting (scrolled away). Failures aren't cached: the row tries again when it is hosted again.
@MainActor public final class TranscriptThumbnails {
    public struct Key: Hashable, Sendable {
        public let session: SessionID
        public let row: String
        public let path: String
    }

    /// Long edge of a decoded thumbnail, pixels: `InlineImageMetrics.thumbnailHeight` (180 pt) at 2x, with room for a wide
    /// picture's width.
    nonisolated static let maxPixels = 720
    let capacity: Int
    let maxBytes: Int
    private var entries: [Key: CGImage] = [:]
    private var order: [Key] = []
    private var bytes = 0
    private var loading: [Key: Task<CGImage?, Never>] = [:]

    public init(capacity: Int = 64, maxBytes: Int = 48 << 20) {
        self.capacity = max(1, capacity)
        self.maxBytes = max(1, maxBytes)
    }

    /// The cached thumbnail, marked recently used.
    func cached(_ key: Key) -> CGImage? {
        guard let image = entries[key] else { return nil }
        touch(key)
        return image
    }

    func thumbnail(for key: Key, read: @escaping @MainActor (String) async throws -> Data) async -> CGImage? {
        if let image = cached(key) { return image }
        if let running = loading[key] { return await running.value }
        let task = Task { [weak self] () -> CGImage? in
            defer { self?.loading[key] = nil }
            guard let data = try? await read(key.path),
                  let image = await HighlightedText.cancellable({ FilePresentation.decodeImage(data, maxPixels: Self.maxPixels) }) ?? nil
            else { return nil }
            self?.store(image, for: key)
            return image
        }
        loading[key] = task
        return await task.value
    }

    private func store(_ image: CGImage, for key: Key) {
        if let old = entries.updateValue(image, forKey: key) { bytes -= Self.cost(old) }
        bytes += Self.cost(image)
        touch(key)
        while order.count > 1, order.count > capacity || bytes > maxBytes {
            let dropped = order.removeFirst()
            if let image = entries.removeValue(forKey: dropped) { bytes -= Self.cost(image) }
        }
    }

    private static func cost(_ image: CGImage) -> Int { image.bytesPerRow * image.height }

    private func touch(_ key: Key) {
        order.removeAll { $0 == key }
        order.append(key)
    }
}

/// The viewer sheet's size: the picture at its pixel size fitted into a share of the window, plus the toolbar.
enum ImageViewerLayout {
    static let toolbarHeight = 44.0
    static let windowFraction = 0.9
    /// The picture area's smallest size.
    static let minimum = CGSize(width: 360, height: 240)
    /// Stand-in when the window isn't known.
    static let defaultWindow = CGSize(width: 900, height: 700)

    static func sheetSize(imagePixels: CGSize?, window: CGSize?) -> CGSize {
        let window = window.flatMap { $0.width > 0 && $0.height > 0 ? $0 : nil } ?? defaultWindow
        let available = CGSize(
            width: max(minimum.width, window.width * windowFraction),
            height: max(minimum.height, window.height * windowFraction - toolbarHeight))
        var picture = available
        if let pixels = imagePixels, pixels.width > 0, pixels.height > 0 {
            let scale = min(1, available.width / pixels.width, available.height / pixels.height)
            picture = CGSize(width: max(minimum.width, (pixels.width * scale).rounded()), height: max(minimum.height, (pixels.height * scale).rounded()))
        }
        return CGSize(width: picture.width, height: picture.height + toolbarHeight)
    }
}

/// The viewer's chrome per platform (#479): the Mac saves and fits a sheet to the window; touch shares (no Save panel,
/// no default app) and fills the screen, and its Open names a tab (no sidebar there).
struct ImageViewerChrome: Equatable {
    let saves: Bool
    let shares: Bool
    let fillsScreen: Bool
    /// Open's title; nil without a path (nothing to open).
    let openTitle: String?

    init(path: String?, touch: Bool) {
        saves = !touch
        shares = touch
        fillsScreen = touch
        openTitle = path == nil ? nil : touch
            ? String(localized: "Open in Tab", bundle: #bundle) : String(localized: "Open in Sidebar", bundle: #bundle)
    }

    /// This platform's.
    static func here(path: String?) -> ImageViewerChrome {
        #if os(iOS)
        ImageViewerChrome(path: path, touch: true)
        #else
        ImageViewerChrome(path: path, touch: false)
        #endif
    }
}

/// Inline image metrics shared by `InlineFileImage` and the drawn image slot.
enum InlineImageMetrics {
    /// Height an inline image thumbnail draws at (its width follows the picture, up to the column).
    static let thumbnailHeight = 180.0
    /// The compact line a picture that couldn't be read shows instead.
    static let unavailableHeight = 20.0
}

private struct TranscriptFilesKey: EnvironmentKey { static let defaultValue: TranscriptFiles? = nil }

extension EnvironmentValues {
    /// The host's transcript file handling; nil: file links pass through, images show their caption.
    public var transcriptFiles: TranscriptFiles? {
        get { self[TranscriptFilesKey.self] }
        set { self[TranscriptFilesKey.self] = newValue }
    }
}
