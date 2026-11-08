import Testing

@testable import Percolator_Dev

@Suite(.timeLimit(.minutes(1))) struct TerminalFontFamilyChoicesTests {
    private let nothingResolves: (String) -> Bool = { _ in false }

    @Test func systemEntryIsFirstThenFamiliesSorted() {
        let model = TerminalFontFamilyChoices(families: ["Menlo", "Courier", "Monaco"], stored: nil)
        #expect(model.choices.map(\.title) == ["System Monospaced", "Courier", "Menlo", "Monaco"])
        #expect(model.choices.first?.id == "")
    }

    @Test func storedInstalledFamilyIsNotDuplicated() {
        let model = TerminalFontFamilyChoices(families: ["Menlo", "Monaco"], stored: "Menlo")
        #expect(model.choices.map(\.id) == ["", "Menlo", "Monaco"])
    }

    @Test func missingStoredFamilyIsRetainedLast() {
        let model = TerminalFontFamilyChoices(families: ["Menlo"], stored: "Gone Mono", resolves: nothingResolves)
        #expect(model.choices.map(\.id) == ["", "Menlo", "Gone Mono"])
        #expect(model.choices.last?.title == "Gone Mono (not installed)")
    }

    @Test func storedNameThatResolvesIsShownAsInstalled() {
        var asked: [String] = []
        let model = TerminalFontFamilyChoices(families: ["Menlo"], stored: "Courier-Bold") { asked.append($0); return true }
        #expect(model.choices.map(\.id) == ["", "Menlo", "Courier-Bold"])
        #expect(model.choices.last?.title == "Courier-Bold")
        #expect(asked == ["Courier-Bold"])
    }

    @Test func theDefaultResolverKnowsAPostScriptNameAndNotAMissingFont() {
        #expect(TerminalFontFamilyChoices.fontResolves("Courier-Bold"))
        #expect(!TerminalFontFamilyChoices.fontResolves("No Such Font Family 125"))
        let model = TerminalFontFamilyChoices(families: ["Menlo"], stored: "Courier-Bold")
        #expect(model.choices.last?.title == "Courier-Bold")
    }

    @Test func blankStoredFamilyAddsNothing() {
        #expect(TerminalFontFamilyChoices(families: ["Menlo"], stored: "  ").choices.count == 2)
        #expect(TerminalFontFamilyChoices(families: ["Menlo"], stored: "").choices.count == 2)
    }

    @Test func emptyListHasOnlyTheSystemEntry() {
        let model = TerminalFontFamilyChoices(families: [], stored: nil)
        #expect(model.choices == [.init(id: "", title: "System Monospaced")])
    }

    @Test func emptyListKeepsAStoredFamily() {
        let model = TerminalFontFamilyChoices(families: [], stored: "Fira Code", resolves: nothingResolves)
        #expect(model.choices.map(\.title) == ["System Monospaced", "Fira Code (not installed)"])
    }

    @Test func duplicatesCollapse() {
        let model = TerminalFontFamilyChoices(families: ["Menlo", "Menlo"], stored: nil)
        #expect(model.choices.count == 2)
    }

    @Test func nerdFontFamiliesAreListedWithoutTheFixedPitchTrait() {
        let families = ["Helvetica", "FiraCode Nerd Font", "Menlo", "Hack Nerd Font", "JetBrainsMono Nerd Font", "Menlo"]
        let listed = TerminalFontFamilyChoices.installedMonospacedFamilies(families: families) { $0 == "Menlo" }
        #expect(listed == ["FiraCode Nerd Font", "Menlo", "Hack Nerd Font", "JetBrainsMono Nerd Font"])
        let model = TerminalFontFamilyChoices(families: listed, stored: nil)
        #expect(model.choices.map(\.id) == ["", "FiraCode Nerd Font", "Hack Nerd Font", "JetBrainsMono Nerd Font", "Menlo"])
    }

    @Test func theInstalledListIsMonospacedAndNotEmpty() {
        let families = TerminalFontFamilyChoices.installedMonospacedFamilies()
        #expect(!families.isEmpty)
        #expect(families.contains("Menlo"))
        #expect(!families.contains("Helvetica"))
    }
}
