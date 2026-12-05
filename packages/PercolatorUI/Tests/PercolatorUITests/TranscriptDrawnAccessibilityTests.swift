#if os(macOS)
import AppKit
import Accessibility
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #741: drawn rows' accessibility (ADR 0014). Every row is a group of regions in reading order (a reply: one per prose
/// block), each link is a link element under the region it sits in (press opens it), a thought is a disclosure button
/// with its text an element only while expanded, and a message's regions carry its send date as custom content.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct TranscriptDrawnAccessibilityTests {
    typealias Status = TranscriptDrawnStatusTests
    typealias Links = TranscriptDrawnLinkTests

    static func regions(_ cell: TranscriptDrawnCell) -> [TranscriptDrawnCell.RegionElement] {
        cell.accessibilityRegions.compactMap { $0 as? TranscriptDrawnCell.RegionElement }
    }

    static func linkElements(_ cell: TranscriptDrawnCell) -> [TranscriptDrawnCell.LinkElement] {
        regions(cell).flatMap(\.linkElements)
    }

    static func text(_ element: NSAccessibilityElement) -> String? { element.accessibilityValue() as? String }

    // MARK: Prose

    @Test func aProseReplyReadsAsOneRegionPerBlockInOrder() throws {
        let reply = TranscriptRow.text(id: "r", text: "First paragraph.\n\n- one\n- two\n\nLast.", isStreaming: false)
        let (cell, _) = try Status.cell(reply)
        #expect(cell.accessibilityRole() == .group)
        let regions = Self.regions(cell)
        #expect(regions.count == 4)
        #expect(regions.allSatisfy { $0.accessibilityRole() == .staticText })
        #expect(regions.first.flatMap(Self.text) == "First paragraph.")
        #expect(regions.dropFirst().first.flatMap(Self.text)?.hasSuffix("one") == true)
        #expect(regions.last.flatMap(Self.text) == "Last.")
        let tops = regions.map(\.rectInCell.minY)
        #expect(tops == tops.sorted(), "reading order is top-down")
    }

    @Test func aRowWithoutRegionsReadsAsOneTextRegion() throws {
        let reply = try Status.layout(Links.reply)
        let layout = RowLayout(id: "bare", version: 0, context: reply.context, pieces: reply.pieces, height: reply.height)
        let cell = TranscriptDrawnCell(frame: NSRect(x: 0, y: 0, width: Status.width, height: layout.height))
        cell.show(layout)
        #expect(cell.accessibilityRole() == .group)
        #expect(Self.regions(cell).map { Self.text($0) } == ["See the docs for more."])
        #expect(Self.linkElements(cell).map(\.url) == [Links.url], "its links still read")
    }

    // MARK: Links

    @Test func aLinkIsALinkElementInsideItsRegionThatOpensOnPress() throws {
        let (cell, _) = try Status.cell(Links.reply)
        var opened: [(URL, Bool)] = []
        cell.openLink = { opened.append(($0, $1)) }
        let region = try #require(Self.regions(cell).first)
        let link = try #require(region.linkElements.first)
        #expect(region.linkElements.count == 1)
        #expect(link.accessibilityRole() == .link)
        #expect(link.accessibilityLabel() == "the docs")
        #expect(link.accessibilityURL() == Links.url)
        #expect(link.accessibilityIdentifier() == Links.url.absoluteString, "as a SwiftUI link run: its URL")
        #expect(link.rectInCell == (try Links.linkRect(cell)))
        #expect(region.rectInCell.contains(link.rectInCell))
        #expect(region.accessibilityChildren()?.count == 1)
        #expect(link.accessibilityPerformPress())
        #expect(opened.map(\.0) == [Links.url])
        #expect(opened.map(\.1) == [false])
    }

    @Test func aLinkWithoutAnOpenerIsNoPress() throws {
        let (cell, _) = try Status.cell(Links.reply)
        #expect(!(Self.linkElements(cell).first?.accessibilityPerformPress() ?? true))
    }

    @Test func aWrappedLinkIsOneElementAtItsFirstLine() throws {
        let words = (0..<60).map { "word\($0)" }.joined(separator: " ")
        let row = TranscriptRow.text(id: "w", text: "[\(words)](https://example.com/long) after.", isStreaming: false)
        let (cell, _) = try Status.cell(row)
        let rects = cell.shownLinks.map(\.rect)
        #expect(rects.count > 1, "the link wraps")
        let links = Self.linkElements(cell)
        #expect(links.count == 1)
        #expect(links.first?.accessibilityLabel() == words)
        #expect(links.first?.rectInCell == rects.first)
    }

    @Test func aFoldedAwayLinkIsNoElement() throws {
        let reply = try Status.layout(Links.reply)
        let piece = try #require(reply.pieces.first)
        var layout = RowLayout(id: "f", version: 0, context: reply.context, pieces: reply.pieces, height: reply.height,
                               regions: reply.regions)
        layout.folds = [Fold(key: "fold", expandsByDefault: false, start: piece.origin.y - 1,
                             end: piece.origin.y + piece.layout.height, toggle: .zero)]
        let cell = TranscriptDrawnCell(frame: NSRect(x: 0, y: 0, width: Status.width, height: layout.height))
        cell.show(layout, expansion: [:])
        #expect(Self.linkElements(cell).isEmpty)
        cell.show(layout, expansion: ["fold": true])
        #expect(Self.linkElements(cell).map(\.url) == [Links.url])
    }

    @Test func aWideTablesLinkIsAnElementAtItsScrolledOffset() throws {
        let (cell, _) = try Status.cell(Links.linkedTable)
        let far = URL(string: "https://example.com/far")!
        let links = Self.linkElements(cell).filter { $0.url == far }
        #expect(links.count == 2, "header and body row")
        #expect(links.first?.accessibilityLabel() == "far")
        let clip = try #require(TranscriptDrawnCodeTests.shownClips(cell).first)
        let before = try #require(links.first).rectInCell
        clip.contentView.scroll(to: NSPoint(x: 20, y: 0))
        clip.reflectScrolledClipView(clip.contentView)
        let after = try #require(Self.linkElements(cell).first { $0.url == far }).rectInCell
        #expect(abs(after.minX - (before.minX - 20)) < 0.5, "the frame follows the scroll")
    }

    @Test func aReusedCellDropsTheLastRowsLinks() throws {
        let (cell, _) = try Status.cell(Links.reply)
        #expect(!Self.linkElements(cell).isEmpty)
        cell.show(try Status.layout(.text(id: "plain", text: "No links here.", isStreaming: false)))
        #expect(Self.linkElements(cell).isEmpty)
        #expect(Self.regions(cell).map { Self.text($0) } == ["No links here."])
    }

    // MARK: File images

    /// As `InlineFileImage`: loading = no element, loaded = a button `inline-image-<path>` at the fitted picture (press
    /// opens the viewer), unreadable = `inline-image-unavailable` text.
    @Test func aFileImageIsAButtonOnceLoadedElseUnavailable() async throws {
        typealias Prose = TranscriptDrawnProseTests
        let png = try FilePresentationTests.png(width: 40, height: 30)
        let files = Prose.files { _ in png }
        let layout = try Prose.layout(Prose.imageReply())
        let cell = TranscriptDrawnCell(frame: NSRect(x: 0, y: 0, width: Status.width, height: layout.height))
        cell.files = files
        cell.show(layout)
        #expect(Self.regions(cell).map { Self.text($0) } == ["Look:"], "loading: the text only")
        #expect(await waitUntil { cell.thumbnail(for: "/tmp/a.png")?.isImage == true })
        let image = try #require(Self.regions(cell).first { $0.accessibilityIdentifier() == "inline-image-/tmp/a.png" })
        #expect(image.accessibilityRole() == .button)
        #expect(image.accessibilityLabel() == "shot")
        #expect(image.rectInCell == (try #require(cell.imageFrames.first)).rect)
        #expect(image.accessibilityPerformPress())
        #expect(files.viewing?.path == "/tmp/a.png")

        struct Unreadable: Error {}
        let broken = TranscriptDrawnCell(frame: NSRect(x: 0, y: 0, width: Status.width, height: layout.height))
        broken.files = Prose.files { _ in throw Unreadable() }
        broken.show(layout)
        #expect(await waitUntil { broken.thumbnail(for: "/tmp/a.png") == .unavailable })
        let unavailable = try #require(Self.regions(broken).first { $0.accessibilityIdentifier() == "inline-image-unavailable" })
        #expect(unavailable.accessibilityRole() == .staticText)
        #expect(Self.text(unavailable) == "Image unavailable")
        #expect(!unavailable.accessibilityPerformPress())
    }

    /// The hit test answers the innermost element: a tool's picture button, not the output text region around it (XCUITest
    /// clicks only what its hit test finds).
    @Test func aHitTestOnAToolPictureFindsItsButton() throws {
        typealias Layouts = ToolRowLayoutTests
        let data = try Layouts.png(width: 64, height: 32)
        let tool = Layouts.tool("Read", id: "p", input: .object(["file_path": .string("/s.png")]),
                                result: Layouts.result("pic", id: "p", images: [ToolResultImage(mimeType: "image/png", data: data,
                                                                                                width: 64, height: 32)]))
        let layout = try TranscriptDrawnToolTests.layout(.tool(tool))
        let cell = TranscriptDrawnToolTests.cell(layout, expansion: ["p": true])
        let window = NSWindow(contentRect: cell.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = cell
        let button = try #require(cell.accessibilityRegions.first { $0.accessibilityIdentifier() == "tool-picture-p-0" })
        let frame = button.accessibilityFrame()
        let hit = cell.accessibilityHitTest(CGPoint(x: frame.midX, y: frame.midY))
        #expect((hit as AnyObject?) === button)
    }

    // MARK: Thoughts

    @Test func aThoughtIsADisclosureWithItsTextShownOnlyExpanded() throws {
        let layout = try TranscriptDrawnProseTests.layout(TranscriptDrawnProseTests.thought, linkingFiles: false)
        let cell = TranscriptDrawnCell(frame: NSRect(x: 0, y: 0, width: Status.width, height: layout.height))
        var toggled: [String] = []
        cell.onToggle = { key, _ in toggled.append(key) }
        cell.show(layout)
        #expect(cell.accessibilityRole() == .group)
        var regions = Self.regions(cell)
        #expect(regions.count == 1)
        let toggle = try #require(regions.first)
        #expect(toggle.accessibilityRole() == .button)
        #expect(toggle.accessibilityLabel() == "Thought")
        #expect(toggle.accessibilityValue() as? String == "Collapsed")
        #expect(toggle.accessibilityPerformPress())
        #expect(toggled == ["t"])

        cell.show(layout, expanded: true)
        regions = Self.regions(cell)
        #expect(regions.count == 2)
        #expect(regions.first?.accessibilityValue() as? String == "Expanded")
        #expect(regions.last?.accessibilityRole() == .staticText)
        #expect(regions.last.flatMap(Self.text) == "I should read the file first.\n\nThen edit it.")
    }

    // MARK: Sent date

    static func sent(_ element: NSAccessibilityElement) -> [String: String] {
        let content = (element as? AXCustomContentProvider)?.accessibilityCustomContent ?? []
        return Dictionary(content.map { ($0.label, $0.value) }, uniquingKeysWith: { first, _ in first })
    }

    @Test func aMessagesRegionsCarryItsSendDate() throws {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let detail = MessageTimestamp.detail(date, locale: .autoupdatingCurrent, timeZone: .autoupdatingCurrent)
        let (cell, _) = try Status.cell(Links.reply)
        cell.messageActions = { [] }
        cell.sentAt = date
        let regions = Self.regions(cell)
        #expect(!regions.isEmpty)
        for region in regions { #expect(Self.sent(region) == ["Sent": detail]) }

        cell.sentAt = nil
        #expect(Self.regions(cell).allSatisfy { Self.sent($0).isEmpty })

        let (prompt, _) = try Status.cell(PromptRowLayoutTests.prompt("hi"))
        prompt.messageActions = { [] }
        prompt.sentAt = date
        let bubble = try #require(Self.regions(prompt).first { $0.textChild != nil })
        #expect(Self.sent(bubble) == ["Sent": detail])
        #expect(Self.sent(try #require(bubble.textChild)) == ["Sent": detail])
    }

    /// The table hands each drawn message row its send date (`MessageTarget.sentAt`); a thought has none.
    @Test func theTableGivesADrawnReplyItsSendDate() async throws {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let rows: [TranscriptRow] = [.text(id: "m#0", text: "Sent reply.", isStreaming: false, sentAt: date),
                                     TranscriptDrawnProseTests.thought]
        let (probe, _) = await TranscriptDrawnProseTests.probe(rows)
        let cells = TranscriptDrawnRowsTests.drawnCells(probe)
        let reply = try #require(cells["m#0"])
        #expect(reply.sentAt == date)
        #expect(Self.regions(reply).allSatisfy { Self.sent($0)["Sent"] != nil })
        #expect(try #require(cells["t"]).sentAt == nil)
    }

    @Test func aRowThatIsNoMessageHasNoSendDate() throws {
        let (cell, _) = try Status.cell(Links.reply)
        cell.sentAt = Date()
        #expect(Self.regions(cell).allSatisfy { Self.sent($0).isEmpty }, "no message actions: not a message row")
    }

    // MARK: On demand (#787)

    /// The layout-changed notifications a cell posted.
    @MainActor final class Posted {
        var count = 0

        func watch(_ cell: TranscriptDrawnCell) {
            cell.postAccessibility = { [self] element, notification in
                if element as AnyObject === cell, notification == .layoutChanged { count += 1 }
            }
        }
    }

    static func window(_ cell: TranscriptDrawnCell) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: Status.width, height: cell.frame.height),
                              styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(cell)
        return window
    }

    /// Showing, laying out, a strip report and a resize build nothing: nobody asked for the row's elements.
    @Test func placingARowBuildsNoElements() throws {
        let (cell, _) = try Status.cell(Links.reply)
        cell.messageActions = { [] }
        cell.layout()
        cell.stripReport = MessageStripReport(isShown: true, items: [])
        cell.setFrameSize(NSSize(width: Status.width + 40, height: cell.frame.height))
        cell.layout()
        #expect(cell.accessibilityBuilds == 0)
        #expect(cell.regionElements.isEmpty && cell.stripElement == nil)
    }

    /// The children are built when asked for, once per change: a second read of an unchanged row builds nothing.
    @Test func theChildrenAreBuiltWhenAskedForOncePerChange() throws {
        let (cell, _) = try Status.cell(Links.reply)
        let children = try #require(cell.accessibilityChildren())
        #expect(children.contains { $0 is TranscriptDrawnCell.RegionElement })
        #expect(cell.accessibilityBuilds == 1)
        _ = cell.accessibilityChildren()
        _ = cell.accessibilityRegions
        #expect(cell.accessibilityBuilds == 1, "unchanged: the cached elements")
        cell.placeSubviews()
        #expect(cell.accessibilityBuilds == 1, "a placement only invalidates")
        _ = cell.accessibilityChildren()
        #expect(cell.accessibilityBuilds == 2)
    }

    /// Every way in builds first: the visible and navigation-order children, a hit test.
    @Test func everyEntryPointBuilds() throws {
        let (visible, _) = try Status.cell(Links.reply)
        _ = visible.accessibilityVisibleChildren()
        #expect(visible.accessibilityBuilds == 1)
        let (ordered, _) = try Status.cell(Links.reply)
        _ = ordered.accessibilityChildrenInNavigationOrder()
        #expect(ordered.accessibilityBuilds == 1)

        let (cell, layout) = try Status.cell(Links.reply)
        let window = Self.window(cell)
        let region = try #require(cell.accessibleRegions(of: layout).first)
        let x = TranscriptDrawnCell.contentX(width: Double(cell.bounds.width))
        let inCell = CGRect(x: region.rect.midX + x, y: region.rect.midY, width: 0, height: 0)
        let point = window.convertToScreen(cell.convert(inCell, to: nil)).origin
        #expect(cell.accessibilityBuilds == 0)
        #expect(cell.accessibilityHitTest(point) is TranscriptDrawnCell.CellElement)
        #expect(cell.accessibilityBuilds == 1)
    }

    /// An element a client holds answers its frame as the row is now, without the children being read again.
    @Test func aHeldElementFramesAtTheRowAsItIsNow() throws {
        let (cell, _) = try Status.cell(Links.reply)
        let window = Self.window(cell)
        let element = try #require(Self.regions(cell).first)
        let before = element.accessibilityFrame()
        cell.setFrameSize(NSSize(width: Status.width + 40, height: cell.frame.height))
        cell.layout()
        let moved = TranscriptDrawnCell.contentX(width: Status.width + 40) - TranscriptDrawnCell.contentX(width: Status.width)
        #expect(moved != 0)
        #expect(abs(element.accessibilityFrame().minX - before.minX - moved) < 0.5)
        #expect(Self.regions(cell).first === element, "kept: VoiceOver's focus stays")
        _ = window
    }

    /// A change tells accessibility to read again only when a client read the row since the last change, and only in a
    /// window.
    @Test func aChangeIsPostedOnlyForARowThatWasRead() throws {
        let (cell, _) = try Status.cell(Links.reply)
        cell.messageActions = { [] }
        let posted = Posted()
        posted.watch(cell)
        let window = Self.window(cell)
        cell.placeSubviews()
        cell.stripReport = MessageStripReport(isShown: true, items: [])
        #expect(posted.count == 0, "never read: nobody to tell")
        _ = cell.accessibilityChildren()
        cell.stripReport = MessageStripReport(isShown: false, items: [])
        #expect(posted.count == 1)
        cell.placeSubviews()
        #expect(posted.count == 1, "not read since: told already")
        _ = cell.accessibilityChildren()
        cell.placeSubviews()
        #expect(posted.count == 2)
        _ = cell.accessibilityChildren()
        cell.removeFromSuperview()
        cell.placeSubviews()
        #expect(posted.count == 2, "out of a window: no client holds it")
        _ = window
    }

    /// Opening a transcript and scrolling it build no row's elements; reading one row builds that row only.
    @Test func openingAndScrollingATranscriptBuildNoElements() async throws {
        let model = TranscriptRenderTests.Model(TranscriptOpenBenchmark.rows(turns: 40), hasMore: false)
        let probe = try await TranscriptOpenCostTests.opened(model)
        let table = try #require(probe.table)
        func builds() -> Int { TranscriptDrawnRowsTests.drawnCells(probe).values.reduce(0) { $0 + $1.accessibilityBuilds } }
        #expect(!TranscriptDrawnRowsTests.drawnCells(probe).isEmpty)
        #expect(builds() == 0, "opened")
        await probe.scroll(to: table.bounds.height / 2)
        await probe.scrollToTop()
        #expect(!TranscriptDrawnRowsTests.drawnCells(probe).isEmpty)
        #expect(builds() == 0, "scrolled")
        let cell = try #require(TranscriptDrawnRowsTests.drawnCells(probe).values.first)
        #expect(cell.accessibilityChildren()?.isEmpty == false)
        #expect(builds() == 1)
    }
}
#endif
