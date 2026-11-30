import CoreGraphics
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #985: what both drawn hosts share for a row's links and its menu (the Mac's right-click, iOS's long-press): the links
/// as drawn (folds and clips applied), the hit at a point (a wide table's clip at its scrolled offset), and the menu's
/// items (Open Link / Copy Link over a link, then the row's `MessageActions` in their order).
@MainActor
@Suite(.timeLimit(.minutes(1))) struct TranscriptRowMenuTests {
    static let url = URL(string: "https://example.com/docs")!
    static let width = 760.0
    static let context = TranscriptLayoutContext(width: 700, bodySize: TranscriptType.defaultBodySize, linkingFiles: false,
                                                 actionStrip: TranscriptColumn.messageStrip)
    static let reply = TranscriptRow.text(id: "m#0", text: "See [the docs](https://example.com/docs) for more.", isStreaming: false)

    @MainActor final class Recorder {
        var calls: [String] = []
    }

    static func layout(_ row: TranscriptRow) -> RowLayout {
        TranscriptLayoutBuilder.layout(row, version: TranscriptItem.row(row).contentVersion, context: context,
                                       pieces: TranscriptPieceCache())
    }

    static func link(_ rect: CGRect, _ url: String) -> ShownLink {
        ShownLink(rect: rect, url: URL(string: url)!, text: "x", range: NSRange(location: 0, length: 1))
    }

    // MARK: Links as drawn

    @Test func aReplysLinksSitInTheContentColumn() throws {
        let layout = Self.layout(Self.reply)
        let inRow = layout.links(geometry: FoldGeometry(folds: [], expansion: [:]), isShown: { _ in true })
        let shown = TranscriptRowLinks.shown(layout, expansion: [:], width: Self.width)
        let x = TranscriptRowPainter.contentX(width: Self.width)
        #expect(shown.map(\.url) == [Self.url])
        #expect(shown.map(\.rect) == inRow.map { $0.rect.offsetBy(dx: x, dy: 0) })
    }

    @Test func aFoldedAwayPieceHasNoLinksAndIsNeverHit() throws {
        let reply = Self.layout(Self.reply)
        let piece = try #require(reply.pieces.first)
        var layout = RowLayout(id: "f", version: 0, context: reply.context, pieces: reply.pieces, height: reply.height)
        layout.folds = [Fold(key: "fold", expandsByDefault: false, start: piece.origin.y - 1,
                             end: piece.origin.y + piece.layout.height, toggle: .zero)]
        let open = TranscriptRowLinks.shown(layout, expansion: ["fold": true], width: Self.width)
        let rect = try #require(open.first).rect
        #expect(TranscriptRowLinks.shown(layout, expansion: [:], width: Self.width).isEmpty)
        let folded = TranscriptRowLinks.shown(layout, expansion: [:], width: Self.width)
        #expect(TranscriptRowLinks.url(at: CGPoint(x: rect.midX, y: rect.midY), links: folded, clips: []) == nil)
        #expect(TranscriptRowLinks.url(at: CGPoint(x: rect.midX, y: rect.midY), links: open, clips: []) == Self.url)
    }

    @Test func aLinkIsHitOnlyInsideItsRect() {
        let links = [Self.link(CGRect(x: 10, y: 10, width: 50, height: 16), "https://a.example")]
        #expect(TranscriptRowLinks.url(at: CGPoint(x: 30, y: 18), links: links, clips: [])?.absoluteString == "https://a.example")
        #expect(TranscriptRowLinks.url(at: CGPoint(x: 70, y: 18), links: links, clips: []) == nil)
    }

    /// A finger (iOS, `touchSlop`) hits a link it lands just beside; the nearest link wins; a mouse (no slop) never does.
    @Test func aTouchBesideALinkHitsTheNearestWithinTheSlop() {
        let links = [Self.link(CGRect(x: 10, y: 10, width: 50, height: 16), "https://a.example"),
                     Self.link(CGRect(x: 10, y: 40, width: 50, height: 16), "https://b.example")]
        let slop = TranscriptRowLinks.touchSlop
        #expect(TranscriptRowLinks.url(at: CGPoint(x: 30, y: 30), links: links, clips: []) == nil, "no slop: between them")
        #expect(TranscriptRowLinks.url(at: CGPoint(x: 30, y: 29), links: links, clips: [], slop: slop)?.absoluteString
            == "https://a.example")
        #expect(TranscriptRowLinks.url(at: CGPoint(x: 30, y: 35), links: links, clips: [], slop: slop)?.absoluteString
            == "https://b.example")
        #expect(TranscriptRowLinks.url(at: CGPoint(x: 30, y: 10 - slop - 1), links: links, clips: [], slop: slop) == nil,
                "past the slop")
        let clip = TranscriptRowLinks.Clip(frame: CGRect(x: 100, y: 100, width: 200, height: 40), offset: 0,
                                           links: [Self.link(CGRect(x: 50, y: 10, width: 40, height: 16), "https://far.example")])
        #expect(TranscriptRowLinks.url(at: CGPoint(x: 145, y: 105), links: [], clips: [clip], slop: slop)?.absoluteString
            == "https://far.example", "inside a clip too")
    }

    /// A wide table's clip: its links are in its content's coordinates, scrolled by `offset`; a point inside the clip
    /// never falls through to the row's links under it.
    @Test func aClipsLinksAreHitAtItsScrolledOffsetAndShadowTheRow() {
        let clip = TranscriptRowLinks.Clip(frame: CGRect(x: 100, y: 40, width: 200, height: 30), offset: 20,
                                           links: [Self.link(CGRect(x: 50, y: 5, width: 40, height: 16), "https://far.example")])
        let under = [Self.link(CGRect(x: 100, y: 40, width: 200, height: 30), "https://under.example")]
        // Content x 50...90 shows at clip x 30...70, cell x 130...170.
        #expect(TranscriptRowLinks.url(at: CGPoint(x: 150, y: 52), links: under, clips: [clip])?.absoluteString
            == "https://far.example")
        #expect(TranscriptRowLinks.url(at: CGPoint(x: 185, y: 52), links: under, clips: [clip]) == nil, "past the scrolled link")
        #expect(TranscriptRowLinks.url(at: CGPoint(x: 150, y: 90), links: under, clips: [clip]) == nil, "below the clip")
    }

    // MARK: Menu

    func context(_ recorder: Recorder) -> MessageActionContext {
        MessageActionContext(
            pasteboard: MessagePasteboard { recorder.calls.append("copy:\($0)") },
            queue: QueueActions(sendNow: { recorder.calls.append("send-now:\($0)") }, cancel: { recorder.calls.append("cancel:\($0)") },
                                edit: { recorder.calls.append("edit:\($0)") }, canEdit: true, locked: nil, revision: 0))
    }

    static let rows: [TranscriptRow] = [
        reply,
        .prompt(UserMessage(id: "p1", text: "hello", parentToolUseID: nil)),
        .queued(QueuedPrompt(id: "q1", text: "then", queuedAt: Date(timeIntervalSince1970: 1_800_000_000)), paused: false),
        .tool(ToolRow(id: "k", name: "Bash", input: .object([:]), result: nil, children: [])),
    ]

    @Test func overALinkOpenAndCopyComeFirstThenTheRowsActionsInOrder() {
        let recorder = Recorder()
        for row in Self.rows {
            let expected = MessageTarget(row: row).map { MessageActions.actions(for: $0, context: context(recorder)) } ?? []
            let menu = TranscriptRowMenu(row: row, link: Self.url, opensLinks: true, context: context(recorder))
            #expect(menu.sections.map { $0.map(\.id) } == [["open-link", "copy-link"]] + (expected.isEmpty ? [] : [expected.map(\.id)]),
                    "\(row.id)")
            #expect(menu.title == LinkDestination.text(forTranscriptLink: Self.url))
            let plain = TranscriptRowMenu(row: row, link: nil, opensLinks: true, context: context(recorder))
            #expect(plain.sections.map { $0.map(\.id) } == (expected.isEmpty ? [] : [expected.map(\.id)]), "\(row.id)")
            #expect(plain.title == nil)
            #expect(plain.isEmpty == expected.isEmpty)
        }
    }

    @Test func aRowsCopyIsItsWholeMessage() throws {
        let recorder = Recorder()
        let menu = TranscriptRowMenu(row: Self.rows[1], link: nil, opensLinks: true, context: context(recorder))
        let copy = try #require(menu.sections.first?.first)
        #expect(copy.id == "copy")
        copy.perform(openLink: { _ in recorder.calls.append("open") }, pasteboard: context(recorder).pasteboard)
        #expect(recorder.calls == ["copy:hello"])
    }

    @Test func theLinkItemsOpenAndCopyTheLink() throws {
        let recorder = Recorder()
        let menu = TranscriptRowMenu(row: Self.rows[3], link: Self.url, opensLinks: true, context: context(recorder))
        let items = try #require(menu.sections.first)
        for item in items {
            item.perform(openLink: { recorder.calls.append("open:\($0.absoluteString)") }, pasteboard: context(recorder).pasteboard)
        }
        #expect(recorder.calls == ["open:\(Self.url.absoluteString)", "copy:\(Self.url.absoluteString)"])
    }

    @Test func withoutAnOpenerOnlyCopyLinkIsOffered() {
        let menu = TranscriptRowMenu(row: Self.rows[3], link: Self.url, opensLinks: false, context: MessageActionContext())
        #expect(menu.sections.map { $0.map(\.id) } == [["copy-link"]])
    }

    @Test func aFileLinkCopiesItsPathAndNamesItInTheTitle() throws {
        let url = try #require(TranscriptFileLinks.url(forPath: "Sources/App.swift"))
        #expect(TranscriptRowMenu.copiedText(for: url) == "Sources/App.swift")
        #expect(TranscriptRowMenu.copiedText(for: Self.url) == Self.url.absoluteString)
        #expect(TranscriptRowMenu(row: nil, link: url, opensLinks: true, context: MessageActionContext()).title == "Sources/App.swift")
    }

    @Test func aDisabledActionStaysDisabledAndIdsAreTheStrips() throws {
        let locked = MessageActionContext(queue: QueueActions(sendNow: { _ in }, cancel: { _ in }, edit: { _ in }, canEdit: false,
                                                              locked: nil, revision: 0))
        let menu = TranscriptRowMenu(row: Self.rows[2], link: Self.url, opensLinks: true, context: locked)
        let edit = try #require(menu.sections.last?.first { $0.id == "edit" })
        #expect(!edit.isEnabled)
        #expect(menu.sections.first?.allSatisfy(\.isEnabled) == true)
        #expect(edit.accessibilityID(rowID: "queued-q1") == "message-action-edit-queued-q1")
        #expect(menu.sections.first?.map { $0.accessibilityID(rowID: "r") } == ["transcript-link-open", "transcript-link-copy"])
    }
}
