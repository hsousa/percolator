#if os(macOS)
import AppKit
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #737: code blocks and tables in drawn cells (ADR 0014). Content wider than the row scrolls in a horizontal clip view
/// (a nested scroller the wheel router hands vertical gestures past); each code block has a native Copy button.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct TranscriptDrawnCodeTests {
    typealias Rows = TranscriptDrawnRowsTests
    typealias Prose = TranscriptDrawnProseTests
    typealias Tools = TranscriptDrawnToolTests
    typealias Probe = TranscriptRenderTests.Probe

    static let wideLine = String(repeating: "abcdefghij", count: 20)
    static let wide = TranscriptRow.text(id: "w", text: "Wide:\n\n```swift\nlet a = \"\(wideLine)\"\n```", isStreaming: false)
    static let narrow = TranscriptRow.text(id: "n", text: "```swift\nlet a = 1\n```\n\n```py\nprint(2)\n```",
                                           isStreaming: false)
    static let wideTable: TranscriptRow = {
        let words = (0..<12).map { "column-\($0)-unbreakable" }
        let header = "| " + words.joined(separator: " | ") + " |"
        return .text(id: "t", text: header + "\n|" + String(repeating: "---|", count: words.count) + "\n" + header,
                     isStreaming: false)
    }()

    final class Copied: @unchecked Sendable {
        var strings: [String] = []
    }

    static func shownClips(_ cell: TranscriptDrawnCell) -> [TranscriptClipView] { cell.clipViews.filter { !$0.isHidden } }
    static func shownCopies(_ cell: TranscriptDrawnCell) -> [TranscriptCopyCodeButton] { cell.copyButtons.filter { !$0.isHidden } }

    // MARK: Clip views

    /// A wide code block's code scrolls in a clip view at its slot (in the content column), its document as wide as the
    /// content; a wheel over it is a nested scroller that can't scroll vertically (the router sends it to the table).
    @Test func aWideCodeBlockScrollsInAClipView() throws {
        let layout = try Tools.layout(Self.wide)
        let cell = Tools.cell(layout)
        let clips = Self.shownClips(cell)
        try #require(clips.count == 1)
        let piece = try #require(layout.pieces.first { !CodeTableLayoutTests.clips($0.layout).isEmpty })
        let slot = try #require(CodeTableLayoutTests.clips(piece.layout).first)
        let x = TranscriptDrawnCell.contentX(width: Double(cell.bounds.width))
        #expect(clips[0].frame == slot.rect.offsetBy(dx: x + piece.origin.x, dy: piece.origin.y))
        #expect(Double(clips[0].documentView?.frame.width ?? 0) == slot.contentWidth)
        #expect(clips[0].documentView?.frame.height == slot.rect.height)

        let outer = NSScrollView(frame: NSRect(x: 0, y: 0, width: Tools.width, height: 400))
        let document = NSView(frame: NSRect(x: 0, y: 0, width: Tools.width, height: layout.height))
        outer.documentView = document
        document.addSubview(cell)
        #expect(TranscriptWheelRouter.hit(clips[0].documentView, in: outer) == .nestedScroller(scrollsVertically: false))
        #expect(TranscriptWheelRouter.hit(cell, in: outer) == .transcript)
    }

    /// A block that fits draws in the cell: no clip view; a reused cell hides the last row's.
    @Test func aBlockThatFitsHasNoClipView() throws {
        let cell = Tools.cell(try Tools.layout(Self.wide))
        #expect(Self.shownClips(cell).count == 1)
        cell.show(try Tools.layout(Self.narrow))
        #expect(Self.shownClips(cell).isEmpty)
        #expect(cell.clipViews.count == 1, "kept for the next wide row")
    }

    /// A clip keeps its offset while its row shows again (a layout pass, a toggle); another row starts at its start.
    @Test func aClipKeepsItsOffsetOnlyForItsRow() throws {
        let layout = try Tools.layout(Self.wide)
        let cell = Tools.cell(layout)
        let clip = try #require(Self.shownClips(cell).first)
        clip.contentView.scroll(to: NSPoint(x: 50, y: 0))
        cell.placeSubviews()
        #expect(clip.contentView.bounds.minX == 50)
        cell.show(try Tools.layout(.text(id: "w2", text: "```swift\nlet a = \"\(Self.wideLine)\"\n```", isStreaming: false)))
        #expect(clip.contentView.bounds.minX == 0)
    }

    /// Whatever the scroller preference (legacy scrollers take height), the clip shows its whole document and never
    /// scrolls vertically: a vertical wheel goes to the table (#550).
    @Test func aClipNeverScrollsVerticallyWhateverTheScrollerStyle() throws {
        let layout = try Tools.layout(Self.wide)
        let cell = Tools.cell(layout)
        let clip = try #require(Self.shownClips(cell).first)
        clip.scrollerStyle = .legacy
        clip.tile()
        #expect(clip.documentView?.frame.height ?? 0 <= clip.contentView.bounds.height + 0.5)
        let outer = NSScrollView(frame: NSRect(x: 0, y: 0, width: Tools.width, height: 400))
        outer.documentView = NSView(frame: NSRect(x: 0, y: 0, width: Tools.width, height: layout.height))
        outer.documentView?.addSubview(cell)
        #expect(TranscriptWheelRouter.hit(clip.documentView, in: outer) == .nestedScroller(scrollsVertically: false))
    }

    /// A streamed chunk (the same row, its code grown) keeps the offset the person scrolled to.
    @Test func aStreamedChunkKeepsTheClipsOffset() throws {
        let cell = Tools.cell(try Tools.layout(Self.wide))
        let clip = try #require(Self.shownClips(cell).first)
        clip.contentView.scroll(to: NSPoint(x: 50, y: 0))
        let grown = TranscriptRow.text(id: "w", text: "Wide:\n\n```swift\nlet a = \"\(Self.wideLine)\"\nlet b = 2\n```",
                                       isStreaming: true)
        cell.show(TranscriptLayoutBuilder.layout(grown, version: 2, context: Tools.context,
                                                               pieces: TranscriptPieceCache()))
        #expect(clip.contentView.bounds.minX == 50)
    }

    /// A table wider than the row scrolls the same way.
    @Test func aWideTableScrollsInAClipView() throws {
        let layout = try Tools.layout(Self.wideTable)
        let cell = Tools.cell(layout)
        let clip = try #require(Self.shownClips(cell).first)
        #expect(Double(clip.documentView?.frame.width ?? 0) > Double(clip.frame.width))
        #expect(Self.shownCopies(cell).isEmpty)
    }

    // MARK: Copy

    /// One Copy per block, where its slot is; a press writes that block's code and confirms (Copied) until the flash
    /// ends.
    @Test func copyWritesItsBlocksCodeAndConfirms() async throws {
        let layout = try Tools.layout(Self.narrow)
        let cell = Tools.cell(layout)
        let clock = ManualClock()
        cell.flashClock = clock
        let copied = Copied()
        cell.pasteboard = MessagePasteboard { copied.strings.append($0) }
        let copies = Self.shownCopies(cell)
        try #require(copies.count == 2)
        #expect(copies.allSatisfy { $0.accessibilityIdentifier() == "code-block-copy" })
        // XCUITest's `buttons`, with a value (an NSButton read as Other there and served none).
        #expect(copies.allSatisfy { $0.accessibilityRole() == .button && $0.isAccessibilityElement() })
        #expect(copies[0].accessibilityLabel() == String(localized: "Copy Code", bundle: .module))
        #expect(copies[1].frame.minY > copies[0].frame.maxY)
        copies[1].press()
        #expect(copied.strings == ["print(2)"])
        #expect(copies[1].accessibilityValue() as? String == String(localized: "Copied", bundle: .module))
        #expect(copies[0].accessibilityValue() as? String == "")
        // VoiceOver's press copies too.
        #expect(copies[0].accessibilityPerformPress())
        #expect(copied.strings == ["print(2)", "let a = 1"])
        await clock.waitForSleepers(2)
        clock.advance(by: ConfirmationFlash.duration)
        #expect(await waitUntil { copies[1].accessibilityValue() as? String == "" })
    }

    /// A reused cell's Copy copies its new row's code and drops the old confirmation.
    @Test func aReusedCopyCopiesTheNewCode() throws {
        let cell = Tools.cell(try Tools.layout(Self.narrow))
        cell.flashClock = ManualClock()
        let copied = Copied()
        cell.pasteboard = MessagePasteboard { copied.strings.append($0) }
        let first = try #require(Self.shownCopies(cell).first)
        first.press()
        cell.show(try Tools.layout(.text(id: "o", text: "```\nother\n```", isStreaming: false)))
        let copy = try #require(Self.shownCopies(cell).first)
        #expect(copy === first)
        #expect(copy.accessibilityValue() as? String == "")
        copy.press()
        #expect(copied.strings == ["let a = 1", "other"])
    }

    /// A confirmation never carries over: not to another row's block with the same code, not to a hidden button.
    @Test func aConfirmationEndsWithItsBlock() throws {
        let cell = Tools.cell(try Tools.layout(Self.narrow))
        cell.flashClock = ManualClock()
        let copy = try #require(Self.shownCopies(cell).first)
        copy.press()
        #expect(copy.copied)
        cell.show(try Tools.layout(.text(id: "same", text: "```swift\nlet a = 1\n```", isStreaming: false)))
        #expect(!copy.copied, "another row's block with the same code")
        copy.press()
        cell.show(try Tools.layout(.text(id: "none", text: "no code", isStreaming: false)))
        #expect(copy.isHidden && !copy.copied, "a hidden button")
    }

    // MARK: Drawing

    /// Each mark draws in its slot: a coloured logo, a template logo tinted (Rust), the generic symbol (unknown tag).
    @Test func languageMarksDrawInTheirSlots() throws {
        let row = TranscriptRow.text(id: "m", text: "```swift\na\n```\n\n```rust\nb\n```\n\n```cobol\nc\n```",
                                     isStreaming: false)
        let layout = try Tools.layout(row)
        let cell = Tools.cell(layout)
        let bitmap = try #require(cell.bitmapImageRepForCachingDisplay(in: cell.bounds))
        cell.cacheDisplay(in: cell.bounds, to: bitmap)
        let x = TranscriptDrawnCell.contentX(width: Double(cell.bounds.width))
        let scale = Double(bitmap.pixelsWide) / Double(cell.bounds.width)
        var inked = 0
        for placed in layout.pieces where cell.isShown(placed) {
            for case .languageMark(let rect, _) in placed.layout.decorations {
                let frame = rect.offsetBy(dx: x + placed.origin.x, dy: cell.geometry.y(placed.origin.y))
                let fill = bitmap.colorAt(x: Int(frame.minX * scale) - 2, y: Int(frame.midY * scale))
                let marked = stride(from: frame.minX, to: frame.maxX, by: 1).contains { px in
                    stride(from: frame.minY, to: frame.maxY, by: 1).contains { py in
                        bitmap.colorAt(x: Int(px * scale), y: Int(py * scale)) != fill
                    }
                }
                if marked { inked += 1 }
            }
        }
        #expect(inked == 3, "a mark drew nothing")
    }

    // MARK: Accessibility

    /// A code row reads as its regions (label, code) with its Copy buttons beside them.
    @Test func aCodeRowExposesItsLabelsCodeAndCopy() throws {
        let cell = Tools.cell(try Tools.layout(Self.narrow))
        let children = cell.accessibilityChildren() ?? []
        let ids = children.compactMap { child -> String? in
            (child as? NSAccessibilityElement)?.accessibilityIdentifier() ?? (child as? NSView)?.accessibilityIdentifier()
        }
        #expect(ids.filter { $0 == "code-block-language" }.count == 2)
        #expect(ids.filter { $0 == "code-block" }.count == 2)
        #expect(ids.filter { $0 == "code-block-copy" }.count == 2)
        let code = cell.accessibilityRegions.compactMap { $0 as? TranscriptDrawnCell.RegionElement }
            .filter { $0.region.id == "code-block" }.map { $0.accessibilityValue() as? String }
        #expect(code == ["let a = 1", "print(2)"])
    }

    // MARK: Table

    /// Replies with code and tables are drawn (no hosting root) at their layouts' heights, Copy writing through the
    /// surface's pasteboard.
    @Test func codeAndTableRepliesAreDrawn() async throws {
        let stores = TranscriptLayoutStores()
        let model = Rows.model(Rows.proseRows(2) + [Self.narrow, Self.wideTable], stores: stores)
        let copied = Copied()
        model.pasteboard = MessagePasteboard { copied.strings.append($0) }
        let probe = await Probe(model)
        let store = stores.store(for: Rows.agent)
        await Rows.settleLaidOut(probe, store)
        let coordinator = try #require(probe.coordinator)
        #expect(coordinator.showsNoHostingRoot, "no hosting root for code or tables")
        let layout = try #require(store.layout(for: Self.narrow, in: coordinator.layoutContext))
        #expect(abs(try Prose.rowHeight(probe, "n") - layout.height([:])) < 0.5)
        let cell = try #require(Rows.drawnCells(probe)["n"])
        Self.shownCopies(cell).first?.press()
        #expect(copied.strings == ["let a = 1"])
    }

    /// A click on Copy (pressed and released on it, as the cell takes clicks) copies that block and confirms; the Copy
    /// view itself takes no hit, so the table's click routing reaches the cell; pressed on it, released off it: nothing.
    @Test func aClickOnCopyCopiesThroughTheCell() throws {
        let cell = Tools.cell(try Tools.layout(Self.narrow))
        cell.flashClock = ManualClock()
        let copied = Copied()
        cell.pasteboard = MessagePasteboard { copied.strings.append($0) }
        let copy = try #require(Self.shownCopies(cell).last)
        let center = CGPoint(x: copy.frame.midX, y: copy.frame.midY)
        #expect(copy.hitTest(NSPoint(x: 2, y: 2)) == nil)
        #expect(cell.press(at: center) == .copy(1))
        #expect(cell.click(at: center))
        #expect(copied.strings == ["print(2)"])
        #expect(copy.copied)
        #expect(cell.press(at: CGPoint(x: center.x - 200, y: center.y)) != .copy(1))
    }

    // MARK: Wrap and Preview (#859)

    static let markdown = TranscriptRow.text(id: "m", text: "```md\n# Title\n\nSome text\n```", isStreaming: false)

    /// The wrap / preview toggle regions' centres and values in `cell`.
    private static func toggle(_ cell: TranscriptDrawnCell, _ id: String) -> (centre: CGPoint, value: String?)? {
        guard let element = cell.accessibilityRegions.compactMap({ $0 as? TranscriptDrawnCell.RegionElement })
            .first(where: { $0.region.id == id }) else { return nil }
        let frame = element.rectInCell
        return (CGPoint(x: frame.midX, y: frame.midY), element.accessibilityValue() as? String)
    }

    /// A click on a block's Wrap button toggles its key (default: the language's); its element reads On / Off.
    @Test func aClickOnWrapTogglesItAndReadsOnOff() throws {
        let layout = try Tools.layout(Self.markdown)
        let wrapKey = CodeBlockOptions.key(row: "m", block: 0, .wrap)
        let cell = Tools.cell(layout, expansion: [:])
        let on = try #require(Self.toggle(cell, "code-block-wrap"))
        #expect(on.value == "On", "a Markdown fence wraps by default")
        #expect(cell.press(at: on.centre) == .toggle(key: wrapKey, default: true))
        cell.show(layout, expansion: [wrapKey: false])
        let off = try #require(Self.toggle(cell, "code-block-wrap"))
        #expect(off.value == "Off")
        #expect(cell.press(at: off.centre) == .toggle(key: wrapKey, default: true))
    }

    /// Preview swaps the source for the rendered prose; its button (in the preview's header too) toggles back.
    @Test func previewSwapsTheSourceForProse() throws {
        let layout = try Tools.layout(Self.markdown)
        let previewKey = CodeBlockOptions.key(row: "m", block: 0, .preview)
        let cell = Tools.cell(layout, expansion: [:])
        let source = try #require(Self.toggle(cell, "code-block-preview"))
        #expect(source.value == "Off")
        #expect(cell.press(at: source.centre) == .toggle(key: previewKey, default: false))
        #expect(layout.pieces.filter(cell.isShown).flatMap(\.layout.texts).contains { $0.layout.string.string.contains("# Title") })
        cell.show(layout, expansion: [previewKey: true])
        let preview = try #require(Self.toggle(cell, "code-block-preview"))
        #expect(preview.value == "On")
        #expect(cell.press(at: preview.centre) == .toggle(key: previewKey, default: false))
        #expect(Self.toggle(cell, "code-block-wrap") == nil, "no Wrap while previewing")
        let texts = layout.pieces.filter(cell.isShown).flatMap(\.layout.texts).map(\.layout.string.string)
        #expect(texts.contains { $0.contains("Title") })
        #expect(!texts.contains { $0.contains("# Title") })
    }
}
#endif
