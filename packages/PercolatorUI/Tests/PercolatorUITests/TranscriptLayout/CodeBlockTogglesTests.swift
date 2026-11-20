import CoreGraphics
import Foundation
import Testing
@testable import PercolatorUI

/// #859: a code block's Wrap and Preview/Source header toggles: defaults per fence language, per-block keys, both
/// states laid out (the fold geometry picks one), the a11y value.
@Suite(.timeLimit(.minutes(1))) @MainActor struct CodeBlockTogglesTests {
    static let wrapKey = CodeBlockOptions.key(row: "r", block: 0, .wrap)
    static let previewKey = CodeBlockOptions.key(row: "r", block: 0, .preview)
    static let longLine = String(repeating: "word ", count: 160)

    static func reply(_ text: String) -> RowLayout? { CodeTableLayoutTests.reply(text) }

    /// The text of the pieces drawn in `expansion` (not folded away).
    static func shownText(_ row: RowLayout, _ expansion: Expansion) -> String {
        let geometry = FoldGeometry(folds: row.folds, expansion: expansion)
        return row.pieces.filter { !geometry.hides(top: $0.origin.y, bottom: $0.origin.y + $0.layout.height) }
            .flatMap(\.layout.texts).map(\.layout.string.string).joined(separator: "\n")
    }

    // MARK: Defaults

    @Test(arguments: ["markdown", "md", "text", "txt", "plain", "plaintext", "MD", "Markdown"])
    func proseFencesWrapByDefault(language: String) {
        #expect(CodeBlockOptions.wrapsByDefault(language: language))
    }

    @Test(arguments: ["swift", "python", "json", "diff", "bash", ""])
    func codeFencesScrollByDefault(language: String) {
        #expect(!CodeBlockOptions.wrapsByDefault(language: language))
    }

    @Test func anUnlabelledFenceScrollsByDefault() {
        #expect(!CodeBlockOptions.wrapsByDefault(language: nil))
    }

    @Test func previewIsOfferedOnMarkdownFencesOnly() {
        #expect(CodeBlockOptions.offersPreview(language: "markdown"))
        #expect(CodeBlockOptions.offersPreview(language: "md"))
        #expect(CodeBlockOptions.offersPreview(language: "MD"))
        #expect(!CodeBlockOptions.offersPreview(language: "text"))
        #expect(!CodeBlockOptions.offersPreview(language: "swift"))
        #expect(!CodeBlockOptions.offersPreview(language: nil))
    }

    @Test func layoutFoldsCarryTheLanguageDefaults() throws {
        let prose = try #require(Self.reply(CodeTableLayoutTests.fence("hi", "text")))
        #expect(prose.folds.filter { $0.key == Self.wrapKey }.allSatisfy { $0.expandsByDefault })
        let code = try #require(Self.reply(CodeTableLayoutTests.fence("hi", "swift")))
        #expect(!code.folds.isEmpty)
        #expect(code.folds.filter { $0.key == Self.wrapKey }.allSatisfy { !$0.expandsByDefault })
        #expect(code.folds.allSatisfy { $0.key != Self.previewKey })
        let markdown = try #require(Self.reply(CodeTableLayoutTests.fence("# Hi", "md")))
        #expect(markdown.folds.contains { $0.key == Self.previewKey && !$0.expandsByDefault })
    }

    // MARK: Layout

    /// Wrapping a long line makes the block taller (it breaks at the row width); unwrapped it scrolls.
    @Test func wrapChangesTheLayoutHeight() throws {
        let row = try #require(Self.reply(CodeTableLayoutTests.fence(Self.longLine, "swift")))
        let scrolling = row.height([Self.wrapKey: false])
        let wrapped = row.height([Self.wrapKey: true])
        #expect(wrapped > scrolling)
        #expect(row.height([:]) == scrolling)
    }

    /// Wrapped: no clip slot (it fits the row); scrolling: one.
    @Test func aWrappedBlockHasNoClip() throws {
        let row = try #require(Self.reply(CodeTableLayoutTests.fence(Self.longLine, "swift")))
        let geometry = { (wrap: Bool) in FoldGeometry(folds: row.folds, expansion: [Self.wrapKey: wrap]) }
        func clips(_ wrap: Bool) -> Int {
            row.pieces.filter { !geometry(wrap).hides(top: $0.origin.y, bottom: $0.origin.y + $0.layout.height) }
                .reduce(0) { $0 + CodeTableLayoutTests.clips($1.layout).count }
        }
        #expect(clips(false) == 1)
        #expect(clips(true) == 0)
    }

    /// A block that fits is the same height either way.
    @Test func aShortBlockKeepsItsHeightWhenWrapped() throws {
        let row = try #require(Self.reply(CodeTableLayoutTests.fence("let a = 1", "swift")))
        #expect(row.height([Self.wrapKey: true]) == row.height([Self.wrapKey: false]))
    }

    @Test func previewChangesTheContentKind() throws {
        let row = try #require(Self.reply(CodeTableLayoutTests.fence("# Title\n\nSome **bold** text", "md")))
        let source = Self.shownText(row, [Self.previewKey: false])
        let preview = Self.shownText(row, [Self.previewKey: true])
        #expect(source.contains("# Title"))
        #expect(!preview.contains("# Title"))
        #expect(preview.contains("Title"))
        #expect(preview.contains("bold"))
        #expect(!preview.contains("**"))
        #expect(row.height([Self.previewKey: true]) != row.height([Self.previewKey: false]))
    }

    /// Previewing shows one block at a time: the source and its wrapped twin are folded away.
    @Test func previewShowsNoSourceVariants() throws {
        let row = try #require(Self.reply(CodeTableLayoutTests.fence("# Title", "md")))
        for wrap in [true, false] {
            let text = Self.shownText(row, [Self.previewKey: true, Self.wrapKey: wrap])
            #expect(!text.contains("# Title"))
            #expect(text.contains("Title"))
        }
    }

    /// Source shown: exactly one variant, whichever wrap state.
    @Test func sourceShowsOneVariant() throws {
        let row = try #require(Self.reply(CodeTableLayoutTests.fence("let a = 1", "swift")))
        for wrap in [true, false] {
            let text = Self.shownText(row, [Self.wrapKey: wrap])
            #expect(text.components(separatedBy: "let a = 1").count == 2)
        }
    }

    /// The preview lays out everything Markdown has: prose, nested code (plain mono), a table, a rule, an image's alt text.
    @Test func previewCoversEveryBlockKind() throws {
        let content = "Intro\n\n- one\n- two\n\n```swift\nlet nested = 1\n```\n\n| A | B |\n|---|---|\n| c | d |\n\n---\n\n![shot](/tmp/a.png)\n\n"
        let row = try #require(Self.reply("````md\n" + content + "````"))
        let preview = Self.shownText(row, [Self.previewKey: true])
        for word in ["Intro", "one", "two", "let nested = 1", "c", "d", "shot"] {
            #expect(preview.contains(word), "\(word) missing from the preview")
        }
        let geometry = FoldGeometry(folds: row.folds, expansion: [Self.previewKey: true])
        let rules = row.pieces.filter { piece in
            piece.layout.texts.isEmpty &&
            !geometry.hides(top: piece.origin.y, bottom: piece.origin.y + piece.layout.height)
                && piece.layout.decorations.contains { if case .rule = $0 { true } else { false } }
        }
        #expect(rules.count == 1, "rules: \(rules.count)")
    }

    // MARK: State

    /// Each block has its own keys; a re-layout (another builder, same text) names the same ones.
    @Test func blockKeysSurviveAReLayoutAndDifferPerBlock() throws {
        let text = CodeTableLayoutTests.fence("a", "swift") + "\n\nThen\n\n" + CodeTableLayoutTests.fence("b", "swift")
        let first = try #require(Self.reply(text))
        let second = try #require(Self.reply(text))
        let keys = { (row: RowLayout) in Set(row.folds.map(\.key)) }
        #expect(keys(first) == keys(second))
        #expect(keys(first) == [Self.wrapKey, CodeBlockOptions.key(row: "r", block: 2, .wrap)])
    }

    @Test func aToggledBlockLeavesItsNeighbourAlone() throws {
        let text = CodeTableLayoutTests.fence("a", "text") + "\n\nThen\n\n" + CodeTableLayoutTests.fence(Self.longLine, "text")
        let row = try #require(Self.reply(text))
        let second = CodeBlockOptions.key(row: "r", block: 2, .wrap)
        let unwrapped = row.height([second: false])
        #expect(row.height([second: true]) > unwrapped)
        #expect(row.height([Self.wrapKey: false]) == row.height([Self.wrapKey: true]))
    }

    @Test func rowStateKeepsAndPrunesBlockKeysWithTheirRow() {
        let state = TranscriptRowState()
        state.setExpanded(Self.wrapKey, true)
        state.setExpanded(Self.previewKey, true)
        #expect(TranscriptRowState.owner(ofKey: Self.wrapKey) == "r")
        #expect(TranscriptRowState.owner(ofKey: Self.previewKey) == "r")
        state.prune(keeping: ["r"])
        #expect(state.isExpanded(Self.wrapKey, default: false))
        #expect(state.isExpanded(Self.previewKey, default: false))
        state.prune(keeping: ["other"])
        #expect(!state.isExpanded(Self.wrapKey, default: false))
        #expect(!state.isExpanded(Self.previewKey, default: false))
    }

    @Test func aRowIdWithADashParsesBack() {
        let key = CodeBlockOptions.key(row: "a#code-1-wrap", block: 3, .preview)
        #expect(CodeBlockOptions.row(ofKey: key) == "a#code-1-wrap")
        #expect(CodeBlockOptions.row(ofKey: "plain") == nil)
        #expect(CodeBlockOptions.row(ofKey: "r#code-x-wrap") == nil)
    }

    // MARK: Accessibility

    @Test func theTogglesReadOnAndOff() throws {
        let row = try #require(Self.reply(CodeTableLayoutTests.fence("# Hi", "md")))
        let wrap = try #require(row.regions.first { $0.id == "code-block-wrap" })
        let preview = try #require(row.regions.first { $0.id == "code-block-preview" })
        #expect(wrap.kind == .toggle && wrap.key == Self.wrapKey && wrap.onOff)
        #expect(preview.kind == .toggle && preview.key == Self.previewKey && preview.onOff)
        #expect(AccessibleRegion.toggleValue(onOff: true, expanded: true) == "On")
        #expect(AccessibleRegion.toggleValue(onOff: true, expanded: false) == "Off")
        #expect(AccessibleRegion.toggleValue(onOff: false, expanded: true) == "Expanded")
        #expect(AccessibleRegion.toggleValue(onOff: false, expanded: false) == "Collapsed")
    }

    @Test func noPreviewControlOnCode() throws {
        let row = try #require(Self.reply(CodeTableLayoutTests.fence("let a = 1", "swift")))
        #expect(row.regions.contains { $0.id == "code-block-wrap" })
        #expect(!row.regions.contains { $0.id == "code-block-preview" })
    }

    /// A click on a block's Wrap button reaches a fold of its key (the cell toggles it).
    @Test func eachVariantsButtonsAreFoldToggles() throws {
        let row = try #require(Self.reply(CodeTableLayoutTests.fence("# Hi", "md")))
        for expansion in [[Self.previewKey: false], [Self.previewKey: true]] {
            let geometry = FoldGeometry(folds: row.folds, expansion: expansion)
            let live = row.folds.filter { !geometry.hides(top: $0.toggle.minY, bottom: $0.toggle.maxY) }
            #expect(live.contains { $0.key == Self.previewKey })
        }
        let scrolling = FoldGeometry(folds: row.folds, expansion: [Self.previewKey: false, Self.wrapKey: false])
        #expect(row.folds.contains { $0.key == Self.wrapKey && !scrolling.hides(top: $0.toggle.minY, bottom: $0.toggle.maxY) })
    }
}
