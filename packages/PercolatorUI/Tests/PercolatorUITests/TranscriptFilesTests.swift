#if os(macOS)
import AppKit
import CoreGraphics
import SwiftUI
import Foundation
import PercolatorProtocol
import Testing
import UniformTypeIdentifiers
@testable import PercolatorUI

/// Inline transcript images (#477): thumbnails fetched through the daemon and cached per (session, row, path); the viewer
/// sheet's size; what a click opens.
@MainActor @Suite(.timeLimit(.minutes(1))) struct TranscriptFilesTests {
    @MainActor final class Reads {
        var paths: [String] = []
        var failing: Set<String> = []
        let data = ToolResultPicturesTests.jpeg(width: 64, height: 40)

        func read(_ path: String) async throws -> Data {
            paths.append(path)
            if failing.contains(path) { throw ProtocolError(code: .notFound, message: "gone") }
            return data
        }
    }

    static let session = SessionID(host: HostID(rawValue: "h"), local: "s")
    static let other = SessionID(host: HostID(rawValue: "h"), local: "t")

    private func key(_ path: String, row: String = "r1", session: SessionID = session) -> TranscriptThumbnails.Key {
        TranscriptThumbnails.Key(session: session, row: row, path: path)
    }

    @Test func aThumbnailIsReadOnceAndDecodedSmall() async {
        let reads = Reads()
        let cache = TranscriptThumbnails()
        let first = await cache.thumbnail(for: key("a.png"), read: reads.read)
        let second = await cache.thumbnail(for: key("a.png"), read: reads.read)
        #expect(first?.width == 64)
        #expect(second === first)
        #expect(reads.paths == ["a.png"])
        #expect(cache.cached(key("a.png")) === first)
    }

    @Test func anotherRowPathOrSessionReadsAgain() async {
        let reads = Reads()
        let cache = TranscriptThumbnails()
        _ = await cache.thumbnail(for: key("a.png"), read: reads.read)
        _ = await cache.thumbnail(for: key("a.png", row: "r2"), read: reads.read)
        _ = await cache.thumbnail(for: key("b.png"), read: reads.read)
        _ = await cache.thumbnail(for: key("a.png", session: Self.other), read: reads.read)
        #expect(reads.paths == ["a.png", "a.png", "b.png", "a.png"])
    }

    @Test func failuresAndUndecodableBytesAreNotCached() async {
        let reads = Reads()
        reads.failing = ["gone.png"]
        let cache = TranscriptThumbnails()
        #expect(await cache.thumbnail(for: key("gone.png"), read: reads.read) == nil)
        #expect(await cache.thumbnail(for: key("gone.png"), read: reads.read) == nil)
        #expect(reads.paths == ["gone.png", "gone.png"])
        #expect(await cache.thumbnail(for: key("junk"), read: { _ in Data([1, 2, 3]) }) == nil)
        #expect(cache.cached(key("junk")) == nil)
    }

    @Test func theLeastRecentlyUsedEntryIsDroppedPastCapacity() async {
        let reads = Reads()
        let cache = TranscriptThumbnails(capacity: 2)
        _ = await cache.thumbnail(for: key("a.png"), read: reads.read)
        _ = await cache.thumbnail(for: key("b.png"), read: reads.read)
        _ = cache.cached(key("a.png"))
        _ = await cache.thumbnail(for: key("c.png"), read: reads.read)
        #expect(cache.cached(key("a.png")) != nil)
        #expect(cache.cached(key("b.png")) == nil)
        #expect(cache.cached(key("c.png")) != nil)
    }

    @Test func viewingAFileOrAPictureSetsTheSheetItem() {
        var opened: [String] = []
        let files = TranscriptFiles(session: Self.session, thumbnails: TranscriptThumbnails(), open: { opened.append($0) }, read: { _ in Data() })
        files.view(.file("shots/a.png"))
        #expect(files.viewing?.source == .file("shots/a.png"))
        #expect(files.viewing?.path == "shots/a.png")
        #expect(files.viewing?.name == "a.png")
        let picture = Data([1, 2])
        files.view(.picture(picture, path: nil))
        #expect(files.viewing?.path == nil)
        files.view(.picture(picture, path: "/tmp/b.png"))
        #expect(files.viewing?.path == "/tmp/b.png")
        files.openInSidebar("/tmp/b.png")
        #expect(opened == ["/tmp/b.png"])
        #expect(files.viewing == nil, "Open in sidebar closes the sheet")
    }

    @Test func aSavedPictureIsQuarantinedAndOneThatCantBeIsRemovedAndReported() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "viewer-save-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let saved = folder.appending(path: "a.png")
        try Data([1]).write(to: saved)
        var quarantine = FileQuarantine(origin: URL(string: "wss://studio.example.com")!)
        let files = TranscriptFiles(
            session: Self.session, thumbnails: TranscriptThumbnails(), open: { _ in }, read: { _ in Data() },
            quarantine: { quarantine })

        files.saved(.success(saved))
        #expect(FileQuarantineTests.hasQuarantine(saved))
        #expect(files.saveFailure == nil)

        struct Refused: Error {}
        let second = folder.appending(path: "b.png")
        try Data([1]).write(to: second)
        quarantine = FileQuarantine(origin: URL(string: "wss://studio.example.com")!) { _, _ in throw Refused() }
        files.saved(.success(second))
        #expect(!FileManager.default.fileExists(atPath: second.path))
        #expect(files.saveFailure == FileQuarantine.Failure(name: "b.png").errorDescription)

        files.saveFailure = nil
        files.saved(.failure(Refused()))
        #expect(files.saveFailure == nil, "a cancelled or failed export marks and reports nothing")
    }

    @Test func aPictureSavedFromThisMacIsNotQuarantined() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "viewer-save-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let saved = folder.appending(path: "a.png")
        try Data([1]).write(to: saved)
        let files = TranscriptFiles(session: Self.session, thumbnails: TranscriptThumbnails(), open: { _ in }, read: { _ in Data() })
        files.saved(.success(saved))
        #expect(!FileQuarantineTests.hasQuarantine(saved))
    }

    /// A read that waits for `release()`; counts its calls.
    @MainActor final class GatedRead {
        var calls = 0
        private var waiting: [CheckedContinuation<Void, Never>] = []
        let data = ToolResultPicturesTests.jpeg(width: 64, height: 40)

        func read(_ path: String) async throws -> Data {
            calls += 1
            await withCheckedContinuation { waiting.append($0) }
            return data
        }

        func release() {
            waiting.forEach { $0.resume() }
            waiting = []
        }
    }

    @Test func concurrentAsksShareOneRead() async {
        let gate = GatedRead()
        let cache = TranscriptThumbnails()
        async let first = cache.thumbnail(for: key("a.png"), read: gate.read)
        async let second = cache.thumbnail(for: key("a.png"), read: gate.read)
        #expect(await HostFixtures.eventually { gate.calls == 1 })
        gate.release()
        let (a, b) = await (first, second)
        #expect(a != nil && a === b)
        #expect(gate.calls == 1)
    }

    /// A row scrolled away stops waiting; the read still finishes and is kept for when it comes back.
    @Test func aReadOutlivesTheRowThatAsked() async {
        let gate = GatedRead()
        let cache = TranscriptThumbnails()
        let asking = Task { await cache.thumbnail(for: key("a.png"), read: gate.read) }
        #expect(await HostFixtures.eventually { gate.calls == 1 })
        asking.cancel()
        gate.release()
        #expect(await HostFixtures.eventually { cache.cached(key("a.png")) != nil })
        _ = await asking.value
        #expect(gate.calls == 1)
    }

    @Test func theCacheIsBoundedByBytes() async {
        let reads = Reads()
        // One 64x40 thumbnail is at least 64 * 4 * 40 bytes: room for one only.
        let cache = TranscriptThumbnails(capacity: 64, maxBytes: 64 * 4 * 40 + 1)
        _ = await cache.thumbnail(for: key("a.png"), read: reads.read)
        _ = await cache.thumbnail(for: key("b.png"), read: reads.read)
        #expect(cache.cached(key("a.png")) == nil)
        #expect(cache.cached(key("b.png")) != nil, "the newest stays even alone over the budget")
    }

    @Test func theViewerIsFittedToTheWindowAsItWasWhenClicked() {
        let files = TranscriptFiles(session: Self.session, thumbnails: TranscriptThumbnails(), open: { _ in }, read: { _ in Data() })
        files.view(.file("a.png"), window: CGSize(width: 1200, height: 900))
        #expect(files.viewing?.window == CGSize(width: 1200, height: 900))
        files.view(.file("a.png"), window: nil)
        #expect(files.viewing?.window == nil)
    }

    /// #479: the viewer zooms out of the tapped picture and back into it, so the source outlives the sheet; a picture
    /// opened from nowhere (no frame) zooms from nothing.
    @Test func theViewerZoomsFromThePictureTappedAndBackIntoIt() throws {
        let files = TranscriptFiles(session: Self.session, thumbnails: TranscriptThumbnails(), open: { _ in }, read: { _ in Data() })
        let frame = CGRect(x: 20, y: 300, width: 160, height: 120)
        files.view(.file("a.png"), window: nil, from: frame)
        let item = try #require(files.viewing)
        #expect(item.sourceFrame == frame)
        #expect(files.zoomSource == ImageViewerItem.ZoomSource(id: item.id, frame: frame))
        files.viewing = nil
        #expect(files.zoomSource?.id == item.id, "kept while the sheet zooms back")
        files.view(.file("b.png"), window: nil)
        #expect(files.viewing?.sourceFrame == nil)
        #expect(files.zoomSource == nil)
    }

    @Test func theViewerChromeSavesOnTheMacAndSharesOnTouch() {
        let mac = ImageViewerChrome(path: "shots/a.png", touch: false)
        #expect(mac.saves && !mac.shares && !mac.fillsScreen)
        #expect(mac.openTitle == "Open in Sidebar")
        let touch = ImageViewerChrome(path: "shots/a.png", touch: true)
        #expect(!touch.saves && touch.shares && touch.fillsScreen)
        #expect(touch.openTitle == "Open in Tab")
        #expect(ImageViewerChrome(path: nil, touch: true).openTitle == nil, "no path: nothing to open")
    }

    // MARK: Hosted

    /// A view in an offscreen window; `until` lays it out while polling (no wall-clock deadline: the suite's limit bounds
    /// it), `staysFalse(within:)` lays it out while asserting something does NOT happen, `height` is its fitting height.
    @MainActor final class Hosted {
        let hosting: NSHostingView<AnyView>
        let window: NSWindow

        init(_ view: some View, width: Double = 600) {
            hosting = NSHostingView(rootView: AnyView(view.frame(width: width)))
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 800), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = hosting
        }

        var height: Double {
            hosting.layoutSubtreeIfNeeded()
            return Double(hosting.fittingSize.height)
        }

        func until(_ condition: @MainActor () -> Bool) async -> Bool {
            await HostFixtures.eventually {
                hosting.layoutSubtreeIfNeeded()
                return condition()
            }
        }

        func staysFalse(within window: Duration, _ condition: @MainActor () -> Bool) async -> Bool {
            await PercolatorUITests.staysFalse(for: window) {
                hosting.layoutSubtreeIfNeeded()
                return condition()
            }
        }

        isolated deinit { window.close() }
    }

    private func files(_ reads: Reads) -> TranscriptFiles {
        TranscriptFiles(session: Self.session, thumbnails: TranscriptThumbnails(), open: { _ in }, read: reads.read)
    }

    @Test func aFinishedMessagesFileImageIsReadAndDrawnAtTheThumbnailHeight() async throws {
        let reads = Reads()
        let files = files(reads)
        let hosted = Hosted(
            MarkdownBlock(text: "Look:\n\n![The shot](shots/a.png)", isStreaming: false, fileRow: "r1").environment(\.transcriptFiles, files))
        #expect(await hosted.until { files.thumbnails.cached(.init(session: Self.session, row: "r1", path: "shots/a.png")) != nil })
        #expect(await hosted.until { hosted.height >= InlineImageMetrics.thumbnailHeight })
        #expect(reads.paths == ["shots/a.png"])
    }

    @Test func anUnreadableImageIsACompactLine() async throws {
        let reads = Reads()
        reads.failing = ["gone.png"]
        let hosted = Hosted(MarkdownBlock(text: "![gone](gone.png)", isStreaming: false, fileRow: "r1").environment(\.transcriptFiles, files(reads)))
        #expect(await hosted.until { !reads.paths.isEmpty && hosted.height < InlineImageMetrics.thumbnailHeight / 2 })
        #expect(reads.paths == ["gone.png"])
    }

    @Test func withoutFilesOrARowNothingIsRead() async throws {
        let reads = Reads()
        let views = [
            Hosted(MarkdownBlock(text: "![a](a.png)", isStreaming: false, fileRow: "r1")),
            Hosted(MarkdownBlock(text: "![a](a.png)", isStreaming: false).environment(\.transcriptFiles, files(reads))),
            Hosted(MarkdownBlock(text: "![a](a.png)", isStreaming: true, fileRow: "r1").environment(\.transcriptFiles, files(reads)))
        ]
        // Asserting that nothing happens: a bounded wait.
        for view in views { #expect(await view.staysFalse(within: .milliseconds(300)) { !reads.paths.isEmpty }) }
    }

    @Test func theViewerReadsAFileFreshAndShowsAPictureAsItIs() async throws {
        let reads = Reads()
        let files = files(reads)
        let window = CGSize(width: 1000, height: 800)
        let file = Hosted(ImageViewerSheet(item: ImageViewerItem(source: .file("a.png"), window: window), files: files), width: 1000)
        #expect(await file.until { reads.paths == ["a.png"] })
        #expect(await file.until { file.height >= 40 + ImageViewerLayout.toolbarHeight })
        let picture = Hosted(ImageViewerSheet(item: ImageViewerItem(source: .picture(reads.data, path: nil), window: window), files: files))
        #expect(await picture.staysFalse(within: .milliseconds(300)) { reads.paths.count > 1 }, "a picture already here is not read")
        reads.failing = ["gone.png"]
        let gone = Hosted(ImageViewerSheet(item: ImageViewerItem(source: .file("gone.png"), window: window), files: files))
        #expect(await gone.until { reads.paths == ["a.png", "gone.png"] })
    }

    @Test func aToolResultPictureWithFilesStillDrawsAndNamesItsFile() async throws {
        let picture = ToolResultImage(mimeType: "image/jpeg", data: Self.pictureData, width: 64, height: 40)
        let tool = ToolRow(
            id: "t", name: "Read", input: .object(["file_path": .string("/tmp/a.jpg")]),
            result: ToolResult(toolUseID: "t", content: "", isError: false, truncated: false, images: [picture]), children: [])
        let hosted = Hosted(ToolBody(tool: tool).environment(\.transcriptFiles, files(Reads())))
        #expect(await hosted.until { hosted.height >= 40 })
        #expect(ToolFile.path(of: tool) == "/tmp/a.jpg")
        #expect(ToolFile.path(of: ToolRow(id: "u", name: "Bash", input: .object([:]), result: nil, children: [])) == nil)
    }

    static let pictureData = ToolResultPicturesTests.jpeg(width: 64, height: 40)

    // MARK: Viewer size

    @Test func aSmallPictureShowsAtItsSizeWithTheToolbar() {
        let size = ImageViewerLayout.sheetSize(imagePixels: CGSize(width: 400, height: 300), window: CGSize(width: 1400, height: 900))
        #expect(size == CGSize(width: 400, height: 300 + ImageViewerLayout.toolbarHeight))
    }

    @Test func aLargePictureFitsTheWindowKeepingItsAspect() {
        let size = ImageViewerLayout.sheetSize(imagePixels: CGSize(width: 4000, height: 2000), window: CGSize(width: 1000, height: 800))
        let picture = CGSize(width: size.width, height: size.height - ImageViewerLayout.toolbarHeight)
        #expect(picture.width <= 1000 * ImageViewerLayout.windowFraction)
        #expect(abs(picture.width / picture.height - 2) < 0.01)
        let tall = ImageViewerLayout.sheetSize(imagePixels: CGSize(width: 1000, height: 5000), window: CGSize(width: 1000, height: 800))
        #expect(tall.height <= 800 * ImageViewerLayout.windowFraction + 0.5)
    }

    @Test func pixelSizeReadsTheHeaderAndJunkHasNone() {
        #expect(ImageViewerLayout.pixelSize(of: ToolResultPicturesTests.jpeg(width: 64, height: 40)) == CGSize(width: 64, height: 40))
        #expect(ImageViewerLayout.pixelSize(of: Data([1, 2, 3])) == nil)
        #expect(ImageViewerLayout.type(of: ToolResultPicturesTests.jpeg(width: 8, height: 8)) == .jpeg)
    }

    @Test func aTinyOrUnknownPictureGetsTheMinimumAndNoWindowUsesTheDefault() {
        let tiny = ImageViewerLayout.sheetSize(imagePixels: CGSize(width: 10, height: 10), window: CGSize(width: 1000, height: 800))
        #expect(tiny.width == ImageViewerLayout.minimum.width)
        #expect(abs(tiny.height - (ImageViewerLayout.minimum.height + ImageViewerLayout.toolbarHeight)) < 0.001)
        let unknown = ImageViewerLayout.sheetSize(imagePixels: nil, window: nil)
        #expect(unknown.width >= ImageViewerLayout.minimum.width)
        let huge = ImageViewerLayout.sheetSize(imagePixels: CGSize(width: 9000, height: 9000), window: nil)
        #expect(huge.height <= ImageViewerLayout.defaultWindow.height)
    }
}
#endif
