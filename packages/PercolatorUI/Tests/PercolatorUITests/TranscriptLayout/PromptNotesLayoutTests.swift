import CoreGraphics
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #1645: a message made from page notes draws as a card in the prompt bubble, never its prompt text.
@Suite(.timeLimit(.minutes(1))) struct PromptNotesLayoutTests {
    static let raw = "Notes on a web page\nBEGIN PAGE TEXT abc"

    static func element(role: String = "button", label: String = "Sign up", html: String = "<button>Sign up</button>") -> PromptNoteTarget {
        .element(PageElement(selector: ["#signup"], tag: "button", role: role, label: label, html: html, styles: ["color: red"],
                             x: 0, y: 0, width: 1, height: 1))
    }

    static func view(_ url: String) -> PageView { PageView(url: url, width: 100, height: 100, scrollX: 0, scrollY: 0) }

    static let notes = PromptNotes(message: "Tidy the header", notes: [
        PromptNote(id: "a", text: "Make this blue", target: element(), view: view("http://localhost:3000/pricing"), image: 1),
        PromptNote(id: "b", text: "Too tall", target: .unknown("hologram"), view: view("http://localhost:3000/pricing")),
    ])

    static func message(_ notes: PromptNotes = notes, attachments: [PromptAttachment]? = [PromptRowLayoutTests.attachment(1)]) -> UserMessage {
        UserMessage(id: "p", text: raw, parentToolUseID: nil, attachments: attachments, notes: notes)
    }

    static func layout(_ notes: PromptNotes = notes, width: Double = 700) throws -> RowLayout {
        var context = PromptRowLayoutTests.context
        context.width = width
        return try PromptRowLayoutTests.layout(.prompt(message(notes)), context: context)
    }

    static func bubble(_ row: RowLayout) throws -> CGRect {
        try #require(row.backdrops.first { $0.kind == .fill(.bubble) }).rect
    }

    static func words(_ row: RowLayout, _ expansion: Expansion = [:]) -> [String] {
        row.pieces.filter { row.shows($0, in: expansion) }.flatMap(\.layout.texts).map(\.layout.string.string)
    }

    static func quoted(_ kind: String, _ words: String) -> String { "\(kind) “\(words)”" }

    /// The card shows the person's words and names; what the agent got shows only with the details open.
    @Test func theCardShowsTheNotesAndNeverThePrompt() throws {
        let row = try Self.layout()
        let closed = Self.words(row)
        #expect(closed == ["Tidy the header", "localhost:3000/pricing", "Make this blue", "\(Self.quoted("Button", "Sign up")) · #1", "Too tall", "Show details"])
        let open = Self.words(row, ["p#notes": true])
        for detail in ["#signup", "<button>Sign up</button>", "color: red"] {
            #expect(open.contains { $0.contains(detail) }, "\(detail)")
            #expect(!closed.contains { $0.contains(detail) }, "\(detail)")
        }
        #expect(open.last == "Hide details")
        #expect(!open.joined().contains("BEGIN PAGE TEXT"))
    }

    /// VoiceOver: the message, the address, the notes in order, then the toggle; an open note's details follow it.
    @Test func regionsReadInOrder() throws {
        let regions = try Self.layout().regions
        #expect(regions.map(\.text) == [
            "2 notes", "Tidy the header", "localhost:3000/pricing",
            "Note 1, \(Self.quoted("Button", "Sign up")): Make this blue. Screenshot 1",
            "Selector: #signup", "HTML: <button>Sign up</button>", "Styles: color: red",
            "Note 2: Too tall", "Hide details",
        ])
        #expect(regions.first?.kind == .container && regions.first?.id == "prompt-bubble-p")
        #expect(regions.last?.id == "prompt-details-p" && regions.last?.collapsedText == "Show details")
        let container = try #require(regions.first)
        #expect(regions.dropFirst().allSatisfy { container.rect.insetBy(dx: -0.5, dy: -0.5).contains($0.rect) }, "children of the bubble")
    }

    /// Closed, the row, its bubble and the tiles under it are shorter by what the details take; nothing overlaps.
    @Test func detailsFoldTheRow() throws {
        let row = try Self.layout()
        let closed = FoldGeometry(folds: row.folds, expansion: [:])
        #expect(closed.removed > 0)
        #expect(near(row.height([:]), row.height - closed.removed))
        #expect(near(row.height(["p#notes": true]), row.height))
        #expect(row.expansionKeys.map(\.key) == ["p#notes"])
        let bubble = closed.rect(try Self.bubble(row))
        let tiles = try #require(row.pieces.first { !PromptRowLayoutTests.attachmentRows(row).isEmpty && $0.layout.texts.isEmpty && $0.layout.height == PromptBubbleMetrics.attachmentRowHeight })
        #expect(near(closed.y(tiles.origin.y), bubble.maxY + PromptBubbleMetrics.attachmentRowSpacing))
    }

    /// The toggle is hit where its label shows, in both states.
    @Test func aPressOnTheLabelTogglesTheDetails() throws {
        let row = try Self.layout()
        let x = TranscriptRowPainter.contentX(width: 748)
        for expansion: Expansion in [[:], ["p#notes": true]] {
            let bubble = FoldGeometry(folds: row.folds, expansion: expansion).rect(try Self.bubble(row))
            func toggle(_ y: Double) -> TranscriptCellPlacement.Toggle? {
                TranscriptCellPlacement.toggle(at: CGPoint(x: x + bubble.minX + 20, y: y), in: row, expansion: expansion, rowExpanded: false, width: 748)
            }
            #expect(toggle(bubble.maxY - PromptBubbleMetrics.verticalPadding - 4) == .init(key: "p#notes", defaultValue: false))
            #expect(toggle(bubble.minY + 12) == nil)
        }
    }

    /// The bubble hugs against the trailing edge and never passes the bubble's widest, whatever the page wrote.
    @Test(arguments: [700.0, 342]) func theBubbleStaysInItsColumn(_ width: Double) throws {
        let long = String(repeating: "x", count: 1500)
        let row = try Self.layout(PromptNotes(notes: [
            PromptNote(id: "a", text: String(repeating: "word ", count: 100), target: Self.element(label: long, html: long),
                       view: Self.view("http://localhost/" + long)),
        ]), width: width)
        let bubble = try Self.bubble(row)
        #expect(abs(bubble.maxX - width) < 0.5)
        #expect(bubble.width <= width * PromptBubbleMetrics.widthFraction + 0.5)
        for placed in row.pieces {
            for text in placed.layout.texts {
                let right = placed.origin.x + text.origin.x + PromptLayout.inkWidth(text.layout)
                #expect(right <= bubble.maxX + 0.5, "\(text.layout.string.string.prefix(20))")
            }
        }
        #expect(try Self.bubble(Self.layout(width: width)).width < bubble.width || width < 400, "hugs short notes")
    }

    /// Notes of unknown kinds alone have nothing to disclose.
    @Test func unknownKindsShowTheirTextWithoutDetails() throws {
        let row = try Self.layout(PromptNotes(notes: [PromptNote(id: "a", text: "Look here", target: .unknown("hologram"))]))
        #expect(Self.words(row) == ["Look here"])
        #expect(row.folds.isEmpty)
        #expect(row.regions.map(\.text) == ["1 note", "Note 1: Look here"])
    }

    /// A long message clamps on its own, apart from the details.
    @Test func aLongMessageClampsOnItsOwn() throws {
        var notes = Self.notes
        notes.message = (1 ... 40).map { "line \($0)" }.joined(separator: "\n")
        let row = try Self.layout(notes)
        #expect(Set(row.expansionKeys.map(\.key)) == ["p#message", "p#notes"])
        #expect(row.regions.contains { $0.id == "prompt-show-more-p" && $0.key == "p#message" })
        #expect(row.height([:]) < row.height(["p#message": true]))
        #expect(row.height(["p#message": true]) < row.height)
    }

    /// Show more fits a bubble of short lines, and a selection over it doesn't copy its label.
    @Test func theClampsLabelFitsAndIsNeverCopied() throws {
        let row = try Self.layout(PromptNotes(message: (1 ... 40).map { _ in "a" }.joined(separator: "\n"),
                                              notes: [PromptNote(id: "a", text: "x", target: .unknown("y"))]))
        let bubble = try Self.bubble(row)
        let labels = row.pieces.filter { $0.shownWhen?.key == "p#message" }
        #expect(labels.count == 2)
        for label in labels {
            let text = try #require(label.layout.texts.first)
            #expect(label.origin.x + PromptLayout.inkWidth(text.layout) <= bubble.maxX - PromptBubbleMetrics.horizontalPadding + 0.5)
        }
        #expect(!row.selectableTexts.contains { $0.layout.string.string.hasPrefix("Show") })
    }

    /// Queued: the same card dimmed, its caption under it; the open details carry over once it is sent.
    @Test func aQueuedCardIsDimmedAndKeepsItsState() throws {
        let prompt = QueuedPrompt(id: "p", text: Self.raw, queuedAt: .distantPast, notes: Self.notes)
        let row = try PromptRowLayoutTests.layout(.queued(prompt, paused: true))
        #expect(row.id == "queued-p")
        #expect(row.expansionKeys.map(\.key) == ["p#notes"])
        #expect(row.backdrops.allSatisfy { $0.opacity == QueuedPromptView.opacity })
        #expect(row.pieces.dropLast().allSatisfy { $0.opacity == QueuedPromptView.opacity })
        #expect(row.pieces.last?.opacity == 1)
        #expect(Self.words(row).last == QueuedPromptView.caption(paused: true))
        #expect(row.regions.last?.id == "queued-caption-queued-p")
        #expect(row.fadesIn && !row.springsIn)
        #expect(near(row.height, try #require(row.regions.last).rect.maxY))
    }

    /// A long-press lifts the bubble as it shows, not the row.
    @Test func aCardLiftsItsBubble() throws {
        let row = try Self.layout()
        let x = TranscriptRowPainter.contentX(width: 748)
        let bubble = FoldGeometry(folds: row.folds, expansion: [:]).rect(try Self.bubble(row))
        #expect(TranscriptCellPlacement.lift(row, expansion: [:], width: 748).contains(
            .init(rect: bubble.offsetBy(dx: x, dy: 0), radius: PromptBubbleMetrics.cornerRadius)))
    }
}

/// #1645: a queued prompt's flags are keyed by the prompt's id, so they carry over once it is sent.
@MainActor @Suite(.timeLimit(.minutes(1))) struct QueuedPromptRowStateTests {
    @Test func aQueuedPromptsFlagsLiveWithItsRowAndCarryOver() {
        let state = TranscriptRowState()
        let queued = TranscriptRow.queued(QueuedPrompt(id: "q", text: "x", queuedAt: .distantPast), paused: false)
        #expect(TranscriptRowState.ids(in: [queued]) == ["queued-q", "q"])
        for key in ["q", "q#notes", "q#message"] {
            #expect(TranscriptRowState.owner(ofKey: key) == "q")
            state.setExpanded(key, true)
        }
        state.prune(keeping: TranscriptRowState.ids(in: [queued]))
        state.prune(keeping: TranscriptRowState.ids(in: [.prompt(UserMessage(id: "q", text: "x", parentToolUseID: nil))]))
        for key in ["q", "q#notes", "q#message"] { #expect(state.isExpanded(key, default: false)) }
        state.prune(keeping: [])
        #expect(!state.isExpanded("q#notes", default: false))
    }
}

/// #1645: what a notes card says, without drawing it.
@Suite(.timeLimit(.minutes(1))) struct PromptNotesCardTests {
    static func card(_ notes: [PromptNote], message: String? = nil, pictures: Set<Int> = []) -> PromptNotesCard {
        PromptNotesCard(PromptNotes(message: message, notes: notes), pictures: pictures)
    }

    static func name(role: String = "", tag: String = "div", label: String = "", text: String = "", foreign: Bool = false) -> String? {
        card([PromptNote(id: "n", text: "x", target: .element(PageElement(
            selector: [], tag: tag, role: role, label: label, text: text, x: 0, y: 0, width: 1, height: 1, isForeignFrame: foreign)))]).notes.first?.name
    }

    @Test func anElementIsNamedByItsRoleAndWords() {
        #expect(Self.name(role: "button", tag: "button", label: "Sign up", text: "Go") == "Button “Sign up”")
        #expect(Self.name(role: "heading", tag: "h2", text: "Plans") == "Heading “Plans”")
        #expect(Self.name(text: "Plans") == "div “Plans”")
        #expect(Self.name() == "div")
        #expect(Self.name(tag: "") == "Element")
        #expect(Self.name(role: "button", tag: "iframe", label: "Pay", foreign: true) == "Frame of another site")
    }

    /// The page can't turn the reading direction, break the line or fill the card with its name.
    @Test func aHostileNameIsCleanedAndCut() throws {
        #expect(Self.name(role: "button", label: "a\u{202E}b\nc")?.contains { $0 == "\u{202E}" || $0.isNewline } == false)
        let long = try #require(Self.name(role: "button", label: String(repeating: "x", count: 90)))
        #expect(long == "Button “\(String(repeating: "x", count: PromptNotesCard.maxNameWords))…”")
    }

    /// Notes in a row on one page share its address; going back to a page says it again; numbers run through.
    @Test func notesGroupUnderTheirPageInOrder() {
        let view = { (url: String) in PromptNotesLayoutTests.view(url) }
        let card = Self.card([
            PromptNote(id: "a", text: "1", target: .unknown("x"), view: view("https://a.test/")),
            PromptNote(id: "b", text: "2", target: .unknown("x"), view: view("https://a.test/")),
            PromptNote(id: "c", text: "3", target: .unknown("x"), view: view("http://b.test/p")),
            PromptNote(id: "d", text: "4", target: .unknown("x"), view: view("")),
            PromptNote(id: "e", text: "5", target: .unknown("x"), view: view("https://a.test/")),
        ])
        #expect(card.sections.map(\.title) == ["a.test", "b.test/p", nil, "a.test"])
        #expect(card.sections.map { $0.notes.map(\.number) } == [[1, 2], [3], [4], [5]])
        #expect(!card.hasDetails)
    }

    /// A screenshot is named only when its tile is there.
    @Test func aPictureIsNamedOnlyWithItsTile() {
        let note = PromptNote(id: "a", text: "1", target: .unknown("x"), image: 2)
        #expect(Self.card([note], pictures: [2]).notes.first?.caption == "#2")
        #expect(Self.card([note], pictures: [1]).notes.first?.caption == nil)
    }

    /// A note without words is its element; a blank message is none.
    @Test func emptyWordsLeaveNoHoles() {
        let card = Self.card([PromptNote(id: "a", text: "", target: PromptNotesLayoutTests.element())], message: " \n")
        #expect(card.message == nil)
        #expect(card.copyText == "1. Button “Sign up”")
        #expect(card.notes.first?.accessibilityLabel == "Note 1, Button “Sign up”")
    }
}

#if os(macOS)
/// #1645: the SwiftUI twin shows what the drawn card does, in each state.
@MainActor @Suite(.timeLimit(.minutes(1))) struct PromptNotesCardViewTests {
    @Test func theHostedCardTakesTheDrawnCardsHeight() throws {
        var notes = PromptNotesLayoutTests.notes
        notes.message = (1 ... 40).map { "line \($0)" }.joined(separator: "\n")
        let row = TranscriptRow.prompt(PromptNotesLayoutTests.message(notes))
        let width = 764.0
        var context = PromptRowLayoutTests.context
        context.width = TranscriptColumn.contentWidth(forColumn: width)
        context.bodySize = TranscriptType.defaultBodySize
        let drawn = try PromptRowLayoutTests.layout(row, context: context)
        for expansion: Expansion in [[:], ["p#notes": true], ["p#message": true]] {
            let state = TranscriptRowState()
            for key in expansion.keys { state.setExpanded(key, true) }
            // The hosted row holds its action strip; the drawn one's lies in the gap below.
            let hosted = SwiftUIRowHeight.height(row, width: width, rowState: state) - MessageActions.stripHeight
            // SwiftUI rounds each text line up; a missing gap or line spacing is far more.
            #expect(abs(hosted - drawn.height(expansion)) < drawn.height(expansion) * 0.06, "\(expansion.keys): hosted \(hosted), drawn \(drawn.height(expansion))")
        }
    }
}
#endif
