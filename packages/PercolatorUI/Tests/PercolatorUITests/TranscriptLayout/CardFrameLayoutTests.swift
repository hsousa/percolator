import CoreGraphics
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #1441: the card archetype (`CardFrame`, `TranscriptStyle.Card`) as the task, compaction and subagent cards draw it:
/// an Outlined frame (no fill, hairline, radius), a header band when the card has a header, rows inset by the card
/// padding, each a line (same slot, glyph and gap as lines outside cards).
@MainActor @Suite(.timeLimit(.minutes(1))) struct CardFrameLayoutTests {
    /// A style whose card values are none of the defaults: what a layout draws must follow it.
    nonisolated static let odd: TranscriptStyle = {
        var style = TranscriptStyle.mac
        style.card.cornerRadius = 7
        style.card.padding = 5
        style.card.hairlineOpacity = 0.3
        style.card.bandOpacity = 0.2
        style.card.minWidth = 300
        style.card.maxWidth = 460
        return style
    }()

    nonisolated static let styles: [TranscriptStyle] = [.mac, .touch, odd]

    enum Kind: CaseIterable { case todos, compaction, subagent }

    static func context(_ style: TranscriptStyle, width: Double = 700) -> TranscriptLayoutContext {
        TranscriptLayoutContext(width: width, bodySize: style.designBodySize, linkingFiles: false, style: style)
    }

    static let tasks = [
        TodoPlacementTests.item("Read the issue", .completed),
        TodoPlacementTests.item("Write the test", .inProgress),
        TodoPlacementTests.item("Implement", .pending),
    ]

    static let subagent = ToolRow(
        id: "s", name: "Task", input: .object(["description": .string("Look")]), result: nil,
        children: [.tool(ToolRow(id: "t", name: "Bash", input: .object(["command": .string("ls")]), result: nil, children: []))])

    static func row(_ kind: Kind) -> TranscriptRow {
        switch kind {
        case .todos: .todos(TodoCard(items: tasks, isLive: true))
        case .compaction: .activity(TurnActivity(status: .compacting, startedAt: Date(timeIntervalSince1970: 0)))
        case .subagent: .tool(subagent)
        }
    }

    static func layout(_ row: TranscriptRow, _ context: TranscriptLayoutContext) -> RowLayout {
        TranscriptLayoutBuilder.layout(row, version: 1, context: context, pieces: TranscriptPieceCache())
    }

    /// Each text's x in the row.
    static func textXs(_ row: RowLayout) -> [Double] {
        row.pieces.flatMap { placed in placed.layout.texts.map { placed.origin.x + $0.origin.x } }
    }

    static func frame(_ row: RowLayout) throws -> RowLayout.Backdrop {
        try #require(row.backdrops.first { if case .border = $0.kind { true } else { false } })
    }

    static func band(_ row: RowLayout) -> RowLayout.Backdrop? {
        row.backdrops.first { $0.clip != nil }
    }

    // MARK: Frame

    /// Outlined: one hairline border at the card radius, no fill under the card; the band (cards with a header) is the
    /// only fill, clipped to the frame.
    @Test(arguments: styles) func theFrameComesFromTheStyle(style: TranscriptStyle) throws {
        let card = style.card
        for kind in Kind.allCases {
            let row = Self.layout(Self.row(kind), Self.context(style))
            let frame = try Self.frame(row)
            #expect(frame.kind == .border(.label(opacity: card.hairlineOpacity)), "\(kind)")
            #expect(frame.radius == Double(card.cornerRadius), "\(kind) \(frame.radius) \(card.cornerRadius)")
            #expect(frame.rect.minX == 0 && frame.rect.minY == 0 && abs(frame.rect.maxY - row.height) < 0.001, "\(kind)")
            let fills = row.backdrops.filter { if case .fill = $0.kind { $0.rect.minY == 0 } else { false } }
            if kind == .compaction {
                #expect(fills.isEmpty && Self.band(row) == nil)
            } else {
                let band = try #require(Self.band(row), "\(kind)")
                #expect(fills.count == 1, "\(kind)")
                #expect(band.kind == .fill(.label(opacity: card.bandOpacity)), "\(kind)")
                #expect(band.clip == frame.rect && band.radius == Double(card.cornerRadius), "\(kind)")
                #expect(band.rect.minY == 0 && band.rect.width == frame.rect.width, "\(kind)")
            }
        }
    }

    /// The band is the header: the fold starts under it, so a collapsed card is the band alone (rounded all round).
    @Test(arguments: [Kind.todos, .subagent]) func aCollapsedCardIsItsBand(kind: Kind) throws {
        let row = Self.layout(Self.row(kind), Self.context(.mac))
        let band = try #require(Self.band(row))
        let fold = try #require(row.folds.first)
        #expect(abs(fold.start - band.rect.maxY) < 0.001)
        let key = try #require(row.expansionKeys.first).key
        #expect(abs(row.height([key: false]) - band.rect.maxY) < 0.001)
        #expect(row.regions.first?.rect.maxY ?? 0 <= band.rect.maxY + 0.001)
    }

    /// iOS' long-press lifts the whole card, its frame's rect and radius (folded or not), never its rows' span.
    @Test(arguments: Kind.allCases) func aLongPressLiftsTheCard(kind: Kind) throws {
        let row = Self.layout(Self.row(kind), Self.context(.touch))
        let frame = try Self.frame(row)
        let x = TranscriptRowPainter.contentX(width: 748)
        let expansions: [Expansion] = [[:]] + row.expansionKeys.map { [$0.key: false] }
        for expansion in expansions {
            let lift = try #require(TranscriptCellPlacement.lift(row, expansion: expansion, width: 748).first)
            let height = row.height(expansion)
            #expect(lift.rect == CGRect(x: x, y: 0, width: frame.rect.width, height: height), "\(kind) \(expansion)")
            #expect(lift.radius == frame.radius, "\(kind)")
        }
    }

    // MARK: Rows

    /// Every card's rows are lines inset by the card padding: text at padding + slot + gap (the header's too).
    @Test(arguments: styles) func cardRowsTextStartsAtPaddingSlotGap(style: TranscriptStyle) throws {
        let context = Self.context(style)
        let expected = Double(context.rowStyle.card.padding + context.rowStyle.line.markSlot + context.rowStyle.line.gap)
        for kind in Kind.allCases {
            let row = Self.layout(Self.row(kind), context)
            if kind == .subagent {
                // The header's name (its summary and trailing follow it).
                let name = try #require(row.pieces.first { $0.layout.texts.first?.layout.string.string == "Subagent" })
                #expect(abs(name.origin.x + (name.layout.texts.first?.origin.x ?? 0) - expected) < 0.001)
            } else {
                // Task and compaction cards hold only leading text.
                let xs = Self.textXs(row)
                #expect(!xs.isEmpty && xs.allSatisfy { abs($0 - expected) < 0.001 }, "\(kind): \(xs)")
            }
        }
        // The subagent's nested row: its own line's text, at the same x.
        let subagent = Self.layout(Self.row(.subagent), context)
        let nested = try #require(subagent.pieces.first { $0.layout.texts.contains { $0.layout.string.string == "ls" } })
        let text = try #require(nested.layout.texts.first { $0.layout.string.string == "ls" })
        #expect(abs(nested.origin.x + text.origin.x - expected) < 0.001)
    }

    /// Every mark of a card is the line's: a symbol at the glyph size in the slot, and the running task's spinner at the
    /// glyph size too (never bigger than the symbols).
    @Test(arguments: styles) func taskMarksAreAllOneSize(style: TranscriptStyle) throws {
        let line = Self.context(style).rowStyle.line
        let row = Self.layout(Self.row(.todos), Self.context(style))
        let symbols = StatusRowLayoutTests.symbols(row)
        #expect(symbols.count == 3)   // header, done, pending
        for symbol in symbols {
            #expect(symbol.pointSize == Double(line.glyphSize), "\(symbol.name)")
            #expect(symbol.rect.width == Double(line.markSlot) && symbol.rect.height == Double(line.markSlot), "\(symbol.name)")
        }
        let spinners = row.pieces.flatMap(\.layout.decorations).compactMap { if case .spinner(let rect) = $0 { rect } else { nil } }
        let spinner = try #require(spinners.first)
        #expect(spinner.width == Double(line.glyphSize) && spinner.height == Double(line.glyphSize))
        // Centred in the slot, as the symbols are.
        #expect(abs(spinner.midX - Double(line.markSlot) / 2) < 0.001)
    }

    /// The compaction card leads with its line mark too.
    @Test func theCompactionCardHasALineMark() throws {
        let style = TranscriptStyle.mac
        let row = Self.layout(Self.row(.compaction), Self.context(style))
        let mark = try #require(StatusRowLayoutTests.symbols(row).first)
        #expect(mark.pointSize == Double(style.line.glyphSize) && mark.rect.width == Double(style.line.markSlot))
    }

    // MARK: Width

    /// Task and compaction cards hug their words between the card's min and max (the column caps them); a subagent's
    /// card takes the column.
    @Test(arguments: [TranscriptStyle.mac, odd]) func widthsAreTheCards(style: TranscriptStyle) throws {
        let card = style.card
        let short = Self.layout(.todos(TodoCard(items: [TodoPlacementTests.item("Fix it", .pending)], isLive: false)),
                                Self.context(style))
        #expect(abs(try Self.frame(short).rect.width - card.minWidth) < 0.5)
        let long = Self.layout(.todos(TodoCard(items: [TodoPlacementTests.item(String(repeating: "word ", count: 80), .pending)],
                                               isLive: false)), Self.context(style))
        #expect(abs(try Self.frame(long).rect.width - card.maxWidth) < 0.5)
        let compaction = Self.layout(Self.row(.compaction), Self.context(style))
        #expect(try Self.frame(compaction).rect.width >= card.minWidth - 0.5)
        #expect(abs(try Self.frame(Self.layout(Self.row(.subagent), Self.context(style))).rect.width - 700) < 0.5)
        // A narrow column caps every card.
        for kind in Kind.allCases {
            #expect(abs(try Self.frame(Self.layout(Self.row(kind), Self.context(style, width: 200))).rect.width - 200) < 0.5)
        }
    }

    // MARK: Nesting

    /// A subagent inside a subagent: its card, band clip included, moves with it.
    @Test func aNestedCardsBandFollowsItsFrame() throws {
        let inner = ToolRow(id: "i", name: "Task", input: .object(["description": .string("Inner")]), result: nil,
                            children: Self.subagent.children)
        let outer = ToolRow(id: "o", name: "Task", input: .object(["description": .string("Outer")]), result: nil,
                            children: [.tool(inner)])
        let row = Self.layout(.tool(outer), Self.context(.mac))
        // Card frames: borders without a content block's code fill under them (the nested Bash's raw input).
        let blocks = Set(row.backdrops.filter { $0.kind == .fill(.code) }.map { [$0.rect.minX, $0.rect.minY, $0.rect.width] })
        let frames = row.backdrops.filter {
            if case .border = $0.kind { !blocks.contains([$0.rect.minX, $0.rect.minY, $0.rect.width]) } else { false }
        }
        let bands = row.backdrops.filter { $0.clip != nil }
        #expect(frames.count == 2 && bands.count == 2)
        let nestedFrame = try #require(frames.first { $0.rect.minX > 0 })
        #expect(bands.contains { $0.clip == nestedFrame.rect && $0.rect.minY == nestedFrame.rect.minY })
    }
}
