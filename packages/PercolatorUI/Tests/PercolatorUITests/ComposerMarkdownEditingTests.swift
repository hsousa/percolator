import Foundation
import Testing

@testable import PercolatorUI

/// Formatting shortcuts, list continuation and list indentation (#129) on display text. Notation: `|` = caret, `«…»` =
/// selection (in both the input and the expected result).
@Suite(.timeLimit(.minutes(1))) struct ComposerMarkdownEditingTests {
    private typealias Editing = ComposerMarkdownEditing

    private func parse(_ marked: String) -> (text: String, selection: Range<Int>) {
        var text = ""
        var lower = 0
        var upper = 0
        for character in marked {
            switch character {
            case "|":
                lower = text.utf16.count
                upper = lower
            case "«": lower = text.utf16.count
            case "»": upper = text.utf16.count
            default: text.append(character)
            }
        }
        return (text, lower..<upper)
    }

    private func render(_ text: String, _ selection: Range<Int>) -> String {
        let string = text as NSString
        let head = string.substring(to: selection.lowerBound)
        let tail = string.substring(from: selection.upperBound)
        if selection.isEmpty { return head + "|" + tail }
        return head + "«" + string.substring(with: NSRange(location: selection.lowerBound, length: selection.count)) + "»" + tail
    }

    private func result(_ edit: Editing.Edit?, on marked: String) -> String? {
        guard let edit else { return nil }
        return render(Editing.apply(edit, to: parse(marked).text), edit.selection)
    }

    private func format(_ format: Editing.Format, _ marked: String) -> String? {
        let input = parse(marked)
        return result(Editing.format(format, text: input.text, selection: input.selection), on: marked)
    }

    private func newLine(_ marked: String) -> String? {
        let input = parse(marked)
        return result(Editing.newLine(text: input.text, selection: input.selection), on: marked)
    }

    private func indent(_ marked: String) -> String? {
        let input = parse(marked)
        return result(Editing.indent(text: input.text, selection: input.selection), on: marked)
    }

    private func outdent(_ marked: String) -> String? {
        let input = parse(marked)
        return result(Editing.outdent(text: input.text, selection: input.selection), on: marked)
    }

    // MARK: Format

    @Test func formattingWrapsTheSelection() {
        #expect(format(.strong, "a «b» c") == "a **«b»** c")
        #expect(format(.emphasis, "«b»") == "*«b»*")
        #expect(format(.code, "«b»") == "`«b»`")
        #expect(format(.strike, "«b»") == "~~«b»~~")
    }

    @Test func formattingNothingInsertsAPairAroundTheCaret() {
        #expect(format(.strong, "a |") == "a **|**")
        #expect(format(.code, "|") == "`|`")
    }

    @Test func formattingTwiceUnwraps() {
        #expect(format(.strong, "a **«b»** c") == "a «b» c")
        #expect(format(.strong, "a «**b**» c") == "a «b» c")
        #expect(format(.strong, "**|**") == "|")
        #expect(format(.emphasis, "*«b»*") == "«b»")
        #expect(format(.code, "`«b»`") == "«b»")
        #expect(format(.strike, "~~«b»~~") == "«b»")
    }

    @Test func boldAndItalicTellTheirDelimitersApart() {
        #expect(format(.emphasis, "**«b»**") == "***«b»***")
        #expect(format(.emphasis, "***«b»***") == "**«b»**")
        #expect(format(.strong, "*«b»*") == "***«b»***")
        #expect(format(.strong, "***«b»***") == "*«b»*")
    }

    @Test func formattingSeveralLinesWrapsEachLine() {
        #expect(format(.strong, "«a\n\nb»") == "**«a**\n\n**b»**")
        #expect(format(.emphasis, "x«a\nb»y") == "x*«a*\n*b»*y")
    }

    @Test func codeOverSeveralLinesIsAFencedBlock() {
        #expect(format(.code, "«a\nb»") == "```\n«a\nb»\n```")
        #expect(format(.code, "x «a\nb» y") == "x \n```\n«a\nb»\n```\n y")
    }

    @Test func aLinkPutsTheCaretWhereTheURLGoes() {
        #expect(format(.link, "see «docs» now") == "see [docs](|) now")
        #expect(format(.link, "|") == "[|]()")
    }

    @Test func formattingKeepsAChipInside() {
        #expect(format(.strong, "«a\u{FFFC}b»") == "**«a\u{FFFC}b»**")
    }

    @Test func shortcutsMapToFormats() {
        #expect(Editing.shortcut(key: "b", command: true, shift: false, option: false, control: false) == .strong)
        #expect(Editing.shortcut(key: "i", command: true, shift: false, option: false, control: false) == .emphasis)
        #expect(Editing.shortcut(key: "e", command: true, shift: false, option: false, control: false) == .code)
        #expect(Editing.shortcut(key: "x", command: true, shift: true, option: false, control: false) == .strike)
        #expect(Editing.shortcut(key: "k", command: true, shift: false, option: false, control: false) == .link)
        #expect(Editing.shortcut(key: "B", command: true, shift: false, option: false, control: false) == .strong)
        #expect(Editing.shortcut(key: "b", command: false, shift: false, option: false, control: false) == nil)
        #expect(Editing.shortcut(key: "x", command: true, shift: false, option: false, control: false) == nil)
        #expect(Editing.shortcut(key: "e", command: true, shift: true, option: false, control: false) == nil)
        #expect(Editing.shortcut(key: "i", command: true, shift: false, option: true, control: false) == nil)
        #expect(Editing.shortcut(key: "b", command: true, shift: false, option: false, control: true) == nil)
    }

    // MARK: New line

    @Test func aNewLineOutsideAListIsPlain() {
        #expect(newLine("hello|") == nil)
        #expect(newLine("-not a list|") == nil)
    }

    @Test func aNewLineContinuesTheList() {
        #expect(newLine("- a|") == "- a\n- |")
        #expect(newLine("* a|") == "* a\n* |")
        #expect(newLine("  + a|") == "  + a\n  + |")
        #expect(newLine("3. a|") == "3. a\n4. |")
        #expect(newLine("9) a|") == "9) a\n10) |")
        #expect(newLine("> q|") == "> q\n> |")
        #expect(newLine("> - a|") == "> - a\n> - |")
    }

    @Test func aNewLineMidItemSplitsIt() {
        #expect(newLine("- ab|cd") == "- ab\n- |cd")
        #expect(newLine("1. a«bc»d") == "1. a\n2. |d")
    }

    @Test func aNewLineBeforeTheContentIsPlain() {
        #expect(newLine("|- a") == nil)
        #expect(newLine("-| a") == nil)
    }

    @Test func aNewLineOnAnEmptyItemEndsTheList() {
        #expect(newLine("- a\n- |") == "- a\n|")
        #expect(newLine("1. a\n2. |") == "1. a\n|")
        #expect(newLine("> q\n> |") == "> q\n|")
        #expect(newLine("> - a\n> - |") == "> - a\n> |")
    }

    @Test func aNewLineOnAnEmptyNestedItemOutdentsIt() {
        #expect(newLine("- a\n  - |") == "- a\n- |")
        #expect(newLine("1. a\n   1. |") == "1. a\n2. |")
    }

    // MARK: Indent

    @Test func indentingOutsideAListDoesNothing() {
        #expect(indent("hello|") == nil)
        #expect(outdent("hello|") == nil)
        #expect(indent("> q|") == nil)
    }

    @Test func indentingNestsUnderThePreviousItem() {
        #expect(indent("- a\n- b|") == "- a\n  - b|")
        #expect(indent("1. a\n2. b|") == "1. a\n   1. b|")
        #expect(indent("10. a\n11. b|") == "10. a\n    1. b|")
        #expect(indent("1. a\n- b|") == "1. a\n   - b|")
        #expect(indent("> - a\n> - b|") == "> - a\n>   - b|")
    }

    @Test func indentingContinuesTheNumberingOfTheNewLevel() {
        #expect(indent("1. a\n   1. b\n2. c|") == "1. a\n   1. b\n   2. c|")
    }

    @Test func theFirstItemOrAlreadyNestedChildStaysPut() {
        #expect(indent("- a|") == "- a|")
        #expect(indent("- a\n  - b\n  - c|") == "- a\n  - b\n    - c|")
        #expect(indent("- a\n  - b|") == "- a\n  - b|")
    }

    @Test func outdentingMovesToTheParentsLevel() {
        #expect(outdent("- a\n  - b|") == "- a\n- b|")
        #expect(outdent("1. a\n   1. b|") == "1. a\n2. b|")
        #expect(outdent("- a|") == "- a|")
        #expect(outdent("- a\n  - b\n    - c|") == "- a\n  - b\n  - c|")
    }

    @Test func indentingASelectionMovesEveryItemInIt() {
        #expect(indent("- a\n«- b\n- c»") == "- a\n«  - b\n  - c»")
        #expect(outdent("- a\n«  - b\n  - c»") == "- a\n«- b\n- c»")
    }

    @Test func anIndentedFirstItemOutdentsToTheMargin() {
        #expect(outdent("   3. a|") == "3. a|")
        #expect(outdent("x\n  - a|") == "x\n- a|")
    }

    @Test func aCaretInTheRemovedIndentLandsAtTheLineStart() {
        #expect(outdent("- a\n | - b") == "- a\n|- b")
    }

    @Test func theCaretStaysInItsText() {
        #expect(indent("- a\n- b|c") == "- a\n  - b|c")
        #expect(outdent("- a\n  - b|c") == "- a\n- b|c")
    }

    // MARK: Lines

    @Test func listLinesParseTheirParts() throws {
        let line = try #require(ComposerMarkdownEditing.ListLine(Array("> >   12) x".utf16)[...]))
        #expect(line.quote == 0..<4)
        #expect(line.indent == 4..<6)
        #expect(line.marker == 6..<9)
        #expect(line.number == 12)
        #expect(line.content == 10)
        #expect(ComposerMarkdownEditing.ListLine(Array("plain".utf16)[...]) == nil)
        let quote = try #require(ComposerMarkdownEditing.ListLine(Array("> q".utf16)[...]))
        #expect(quote.marker == nil)
        #expect(quote.content == 2)
    }
}
