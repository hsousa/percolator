#if os(macOS)
import AppKit
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #739: links in drawn rows (ADR 0014). The layout knows where each link is drawn (folds applied, cut where a fold cuts
/// its piece); a press and release on one opens it through the cell's opener with the ⌘ state, the pointing hand covers
/// exactly those rects, and a right-click offers Open Link / Copy Link, then the message's actions.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct TranscriptDrawnLinkTests {
    typealias Status = TranscriptDrawnStatusTests
    typealias Code = TranscriptDrawnCodeTests

    static let url = URL(string: "https://example.com/docs")!
    static let reply = TranscriptRow.text(id: "reply", text: "See [the docs](https://example.com/docs) for more.", isStreaming: false)
    static let linkedTable: TranscriptRow = {
        let words = (0..<10).map { "column-\($0)-unbreakable" }
        let header = "| [far](https://example.com/far) | " + words.joined(separator: " | ") + " |"
        return .text(id: "t", text: header + "\n|" + String(repeating: "---|", count: words.count + 1) + "\n" + header,
                     isStreaming: false)
    }()

    final class Opened {
        var links: [(URL, Bool)] = []
    }

    static func centre(_ rect: CGRect) -> CGPoint { CGPoint(x: rect.midX, y: rect.midY) }

    /// The reply's one link, in cell coordinates.
    static func linkRect(_ cell: TranscriptDrawnCell) throws -> CGRect {
        try #require(cell.shownLinks.first { $0.url == url }).rect
    }

    // MARK: Hit-testing

    @Test func aReplysLinkIsHitWhereItIsDrawn() throws {
        let (cell, layout) = try Status.cell(Self.reply)
        let links = layout.links(geometry: FoldGeometry(folds: [], expansion: [:]), isShown: { _ in true })
        #expect(links.map(\.url) == [Self.url])
        let rect = try Self.linkRect(cell)
        let x = TranscriptDrawnCell.contentX(width: Double(cell.bounds.width))
        #expect(rect == links[0].rect.offsetBy(dx: x, dy: 0), "cell rects = layout rects in the content column")
        #expect(cell.link(at: Self.centre(rect)) == Self.url)
        #expect(cell.link(at: CGPoint(x: rect.maxX + 40, y: rect.midY)) == nil, "the words after the link")
        #expect(cell.linkCursorRects == [rect], "the pointing hand over the link only")
    }

    @Test func aLinkInAFoldedAwayPieceIsNeitherHitNorPointed() throws {
        let reply = try Status.layout(Self.reply)
        let piece = try #require(reply.pieces.first)
        var layout = RowLayout(id: "f", version: 0, context: reply.context, pieces: reply.pieces, height: reply.height)
        layout.folds = [Fold(key: "fold", expandsByDefault: false, start: piece.origin.y - 1,
                             end: piece.origin.y + piece.layout.height, toggle: .zero)]
        let cell = TranscriptDrawnCell(frame: NSRect(x: 0, y: 0, width: Status.width, height: layout.height))
        cell.show(layout, expansion: [:])
        #expect(cell.shownLinks.isEmpty)
        #expect(cell.linkCursorRects.isEmpty)
        cell.show(layout, expansion: ["fold": true])
        #expect(cell.shownLinks.map(\.url) == [Self.url])
    }

    @Test func aFoldCuttingAPieceCutsItsLinksToWhatShows() throws {
        let reply = try Status.layout(Self.reply)
        let piece = try #require(reply.pieces.first)
        let full = try #require(piece.layout.links.first).rect
        let cutAt = piece.origin.y + full.midY
        var layout = RowLayout(id: "c", version: 0, context: reply.context, pieces: reply.pieces, height: reply.height)
        layout.folds = [Fold(key: "fold", expandsByDefault: false, start: cutAt, end: reply.height, toggle: .zero)]
        let geometry = FoldGeometry(folds: layout.folds, expansion: [:])
        let links = layout.links(geometry: geometry, isShown: { _ in true })
        let link = try #require(links.first)
        #expect(link.rect.maxY <= cutAt + 0.001, "nothing past the cut")
        #expect(link.rect.minY == piece.origin.y + full.minY)
    }

    /// A wide table scrolls in its clip view: its links are hit at the scrolled offset.
    @Test func aLinkInAScrolledClipIsHitAtItsOffset() throws {
        let (cell, _) = try Status.cell(Self.linkedTable)
        let clip = try #require(Code.shownClips(cell).first)
        let slot = try #require(clip.slot)
        let link = try #require(slot.content.links.first { $0.url.absoluteString == "https://example.com/far" })
        clip.contentView.scroll(to: NSPoint(x: 20, y: 0))
        clip.reflectScrolledClipView(clip.contentView)
        let point = CGPoint(x: clip.frame.minX + link.rect.midX - 20, y: clip.frame.minY + link.rect.midY)
        #expect(cell.link(at: point)?.absoluteString == "https://example.com/far")
        #expect(cell.link(at: CGPoint(x: point.x + link.rect.width, y: point.y)) == nil, "past the scrolled link")
        #expect(clip.linkCursorRects == slot.content.links.map(\.rect), "the clip's content points at its links itself")
        #expect(clip.linkCursorRects.contains(link.rect))
    }

    /// A click inside a wide table's clip view reaches the cell (its document forwards the mouse): the link opens.
    @Test func aClickInAClipViewOpensItsLink() throws {
        let (cell, _) = try Status.cell(Self.linkedTable)
        let window = NSWindow(contentRect: cell.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = cell
        let opened = Opened()
        cell.openLink = { opened.links.append(($0, $1)) }
        let clip = try #require(Code.shownClips(cell).first)
        let document = try #require(clip.documentView)
        let link = try #require(clip.slot?.content.links.first)
        let inCell = cell.convert(CGPoint(x: link.rect.midX, y: link.rect.midY), from: document)
        let location = cell.convert(inCell, to: nil)
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: 0,
                                            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                                            pressure: 1))
        }
        document.mouseDown(with: try event(.leftMouseDown))
        document.mouseUp(with: try event(.leftMouseUp))
        #expect(opened.links.map(\.0.absoluteString) == ["https://example.com/far"])
    }

    // MARK: Clicks

    @Test func pressAndReleaseOnALinkOpensItWithTheCommandState() throws {
        let (cell, _) = try Status.cell(Self.reply)
        let opened = Opened()
        cell.openLink = { opened.links.append(($0, $1)) }
        let point = Self.centre(try Self.linkRect(cell))
        #expect(cell.press(at: point) == .link(Self.url))
        #expect(cell.click(at: point, commandDown: true))
        #expect(cell.click(at: point))
        #expect(opened.links.map(\.0) == [Self.url, Self.url])
        #expect(opened.links.map(\.1) == [true, false])
        #expect(!cell.click(at: CGPoint(x: 1, y: 1)), "blank space: nothing")
    }

    /// A loaded file image opens the viewer (`InlineFileImage`'s button): over the fitted picture only, not while it loads.
    @Test func aLoadedFileImageOpensTheViewerOnClick() async throws {
        typealias Prose = TranscriptDrawnProseTests
        let png = try FilePresentationTests.png(width: 40, height: 30)
        let files = Prose.files { _ in png }
        let layout = try Prose.layout(Prose.imageReply())
        let cell = TranscriptDrawnCell(frame: NSRect(x: 0, y: 0, width: Status.width, height: layout.height))
        cell.files = files
        cell.show(layout)
        #expect(cell.imageFrames.isEmpty, "loading: no button")
        #expect(await waitUntil { cell.thumbnail(for: "/tmp/a.png")?.isImage == true })
        let frame = try #require(cell.imageFrames.first)
        #expect(frame.path == "/tmp/a.png")
        #expect(cell.press(at: Self.centre(frame.rect)) == .image("/tmp/a.png"))
        #expect(cell.press(at: CGPoint(x: frame.rect.maxX + 30, y: frame.rect.midY)) == nil, "beside the fitted picture")
        #expect(cell.click(at: Self.centre(frame.rect)))
        #expect(files.viewing?.path == "/tmp/a.png")
    }

    @Test func aLinkWithoutAnOpenerIsNoPress() throws {
        let (cell, _) = try Status.cell(Self.reply)
        #expect(cell.press(at: Self.centre(try Self.linkRect(cell))) == nil, "the table keeps the mouse-down")
    }

    // MARK: Context menu and accessibility actions

    @Test func rightClickOnALinkOffersOpenAndCopyThenTheMessagesActions() throws {
        let (cell, _) = try Status.cell(Self.reply)
        let opened = Opened()
        let copied = Code.Copied()
        var performed = 0
        cell.openLink = { opened.links.append(($0, $1)) }
        cell.pasteboard = MessagePasteboard { copied.strings.append($0) }
        cell.messageActions = {
            [MessageAction(id: "copy", title: "Copy", detail: "", symbol: "doc.on.doc", perform: { performed += 1 })]
        }
        let menu = try #require(cell.contextMenu(at: Self.centre(try Self.linkRect(cell))))
        let titles = menu.items.map { $0.isSeparatorItem ? "-" : $0.title }
        #expect(titles == ["Open Link", "Copy Link", "-", "Copy"])
        TranscriptDrawnCell.MenuAction.perform(menu.items[0])
        TranscriptDrawnCell.MenuAction.perform(menu.items[1])
        TranscriptDrawnCell.MenuAction.perform(menu.items[3])
        #expect(opened.links.map(\.0) == [Self.url])
        #expect(opened.links.map(\.1) == [false])
        #expect(copied.strings == [Self.url.absoluteString])
        #expect(performed == 1)

        let elsewhere = try #require(cell.contextMenu(at: CGPoint(x: 2, y: 2)))
        #expect(elsewhere.items.map(\.title) == ["Copy"])
    }

    @Test func aFileLinkCopiesItsPath() throws {
        let url = try #require(TranscriptFileLinks.url(forPath: "Sources/App.swift"))
        #expect(TranscriptDrawnCell.copiedText(for: url) == "Sources/App.swift")
        #expect(TranscriptDrawnCell.copiedText(for: Self.url) == Self.url.absoluteString)
    }

    @Test func aDisabledActionIsADisabledItemAndNoMenuWithoutAnything() throws {
        let (cell, _) = try Status.cell(Self.reply)
        #expect(cell.contextMenu(at: CGPoint(x: 2, y: 2)) == nil, "no link, no actions: the default menu")
        cell.messageActions = {
            [MessageAction(id: "edit", title: "Edit", detail: "", symbol: "pencil", isEnabled: false, perform: {})]
        }
        let menu = try #require(cell.contextMenu(at: CGPoint(x: 2, y: 2)))
        #expect(menu.items.first?.isEnabled == false)
    }

    /// A prompt row is an accessibility group of regions (VoiceOver lands on the bubble, not the cell): each region
    /// element offers the message's actions too.
    @Test func aPromptsRegionsOfferTheMessagesActions() throws {
        let (cell, _) = try Status.cell(PromptRowLayoutTests.prompt("hi"))
        cell.messageActions = {
            [MessageAction(id: "copy", title: "Copy", detail: "", symbol: "doc.on.doc", perform: {})]
        }
        let regions = cell.accessibilityRegions
        #expect(!regions.isEmpty)
        for region in regions {
            #expect(region.accessibilityCustomActions()?.map(\.name) == ["Copy"])
            let child = (region as? TranscriptDrawnCell.RegionElement)?.textChild
            if let child { #expect(child.accessibilityCustomActions()?.map(\.name) == ["Copy"]) }
        }
    }

    /// A double-click on a link opens it once (the second click of the pair is no new press).
    @Test func aDoubleClickOpensALinkOnce() throws {
        let (cell, _) = try Status.cell(Self.reply)
        let window = NSWindow(contentRect: cell.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = cell
        let opened = Opened()
        cell.openLink = { opened.links.append(($0, $1)) }
        let location = cell.convert(Self.centre(try Self.linkRect(cell)), to: nil)
        func event(_ type: NSEvent.EventType, clicks: Int) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: 0,
                                            windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                            clickCount: clicks, pressure: 1))
        }
        cell.mouseDown(with: try event(.leftMouseDown, clicks: 1))
        cell.mouseUp(with: try event(.leftMouseUp, clicks: 1))
        cell.mouseDown(with: try event(.leftMouseDown, clicks: 2))
        cell.mouseUp(with: try event(.leftMouseUp, clicks: 2))
        #expect(opened.links.count == 1)
    }

    /// A file image in a piece a fold cuts is clicked only where it shows.
    @Test func aCutImageIsClickedOnlyWhereItShows() async throws {
        typealias Prose = TranscriptDrawnProseTests
        let png = try FilePresentationTests.png(width: 40, height: 30)
        let reply = try Prose.layout(Prose.imageReply())
        let image = try #require(reply.pieces.first { $0.layout.decorations.contains { if case .image = $0 { true } else { false } } })
        let cutAt = image.origin.y + 10
        var layout = RowLayout(id: reply.id, version: 0, context: reply.context, pieces: reply.pieces, height: reply.height)
        layout.folds = [Fold(key: "fold", expandsByDefault: false, start: cutAt, end: reply.height, toggle: .zero)]
        let cell = TranscriptDrawnCell(frame: NSRect(x: 0, y: 0, width: Status.width, height: layout.height))
        cell.files = Prose.files { _ in png }
        cell.show(layout, expansion: [:])
        #expect(await waitUntil { cell.thumbnail(for: "/tmp/a.png")?.isImage == true })
        let frame = try #require(cell.imageFrames.first).rect
        #expect(frame.maxY <= cutAt + 0.001, "nothing past the cut")
    }

    @Test func theMessagesActionsAreAccessibilityActionsOnTheRow() throws {
        let (cell, _) = try Status.cell(Self.reply)
        #expect(cell.accessibilityCustomActions()?.isEmpty ?? true)
        var performed: [String] = []
        cell.messageActions = {
            [MessageAction(id: "copy", title: "Copy", detail: "", symbol: "doc.on.doc", perform: { performed.append("copy") }),
             MessageAction(id: "fork", title: "Fork from Here", detail: "", symbol: "arrow.triangle.branch",
                           perform: { performed.append("fork") })]
        }
        let actions = try #require(cell.accessibilityCustomActions())
        #expect(actions.map(\.name) == ["Copy", "Fork from Here"])
        _ = actions[1].handler?()
        #expect(performed == ["fork"])
    }
}
#endif
