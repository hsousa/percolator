import Foundation
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct ReferenceMatcherTests {
    let issue = ReferenceConfig(pattern: #"(?:^/\S+\s+|#)(?<id>\d+)\b"#, label: "#{id}", resolve: nil)
    let linear = ReferenceConfig(pattern: #"\b(?<id>ENG-\d+)\b"#, label: "{id}", resolve: nil)

    @Test func slashCommandWithANumberIsAReference() {
        let m = ReferenceMatcher.match("/ptr:issue 209", references: [issue])
        #expect(m?.id == "209" && m?.label == "#209" && m?.remainder == "/ptr:issue")
    }

    @Test func hashNumberInProseIsAReference() {
        #expect(ReferenceMatcher.match("fix #42 please", references: [issue])?.remainder == "fix please")
    }

    @Test func firstMatchingPatternWins() {
        #expect(ReferenceMatcher.match("ENG-7 and #9", references: [linear, issue])?.id == "ENG-7")
        #expect(ReferenceMatcher.match("ENG-7 and #9", references: [issue, linear])?.id == "9")
    }

    @Test func laterPatternIsTriedWhenTheFirstDoesNotMatch() {
        #expect(ReferenceMatcher.match("see ENG-12", references: [issue, linear])?.id == "ENG-12")
    }

    @Test func utf8IsNotALinearKey() {
        #expect(ReferenceMatcher.match("convert to UTF-8", references: [linear]) == nil)
    }

    /// The built-in reference (#582, used while `references` is unset): `/cmd <n>`, `/cmd #<n>` and `#<n>` are issues.
    @Test(arguments: [
        ("/ptr:issue 574", "574", "/ptr:issue"), ("/snt:issue #217", "217", "/snt:issue"), ("fix #42 please", "42", "fix please"),
    ])
    func theBuiltInReferenceMatchesIssueNumbers(prompt: String, id: String, remainder: String) {
        let m = ReferenceMatcher.match(prompt, references: ResolvedAutoName.builtInReferences)
        #expect(m?.id == id && m?.label == "#\(id)" && m?.remainder == remainder)
    }

    @Test(arguments: ["#7", "(#7) crash", "crash\n#7"])
    func theBuiltInReferenceFindsAHashNumberAfterNoWordCharacter(prompt: String) {
        #expect(ReferenceMatcher.match(prompt, references: ResolvedAutoName.builtInReferences)?.id == "7")
    }

    /// Not issues: a hex colour (no issue number starts with 0), a path's arguments, a URL fragment, a number glued to a word.
    @Test(arguments: [
        "/ptr:done", "/snt:issue ABC-123", "/ptr:issue fix the login crash", "217", "/ptr:issue 12abc", "use UTF-8",
        "Make the header background #000000", "/Users/me/app.swift 42 crashes", "see docs.html#3", "step#2 fails",
    ])
    func theBuiltInReferenceIgnoresOtherPrompts(prompt: String) {
        #expect(ReferenceMatcher.match(prompt, references: ResolvedAutoName.builtInReferences) == nil)
    }

    @Test func noReferencesConfiguredMatchesNothing() {
        #expect(ReferenceMatcher.match("#1", references: []) == nil)
    }

    @Test func noMatchIsNil() {
        #expect(ReferenceMatcher.match("fix the crash", references: [issue, linear]) == nil)
    }

    @Test func labelDefaultsToTheID() {
        let bare = ReferenceConfig(pattern: issue.pattern, label: nil, resolve: nil)
        #expect(ReferenceMatcher.match("#5", references: [bare])?.label == "5")
    }

    @Test func aLabelWithoutAPlaceholderIsTakenAsIs() {
        let fixed = ReferenceConfig(pattern: issue.pattern, label: "ticket", resolve: nil)
        #expect(ReferenceMatcher.match("#5", references: [fixed])?.label == "ticket")
    }

    @Test func anInvalidPatternIsSkipped() {
        let broken = ReferenceConfig(pattern: "(?<id>", label: nil, resolve: nil)
        #expect(ReferenceMatcher.match("#5", references: [broken, issue])?.id == "5")
        #expect(ReferenceMatcher.match("#5", references: [broken]) == nil)
    }

    @Test func aPatternWithoutAnIDGroupNeverMatches() {
        let noGroup = ReferenceConfig(pattern: #"#\d+"#, label: nil, resolve: nil)
        let otherName = ReferenceConfig(pattern: #"#(?<num>\d+)"#, label: nil, resolve: nil)
        #expect(ReferenceMatcher.match("#5", references: [noGroup]) == nil)
        #expect(ReferenceMatcher.match("#5", references: [otherName]) == nil)
        #expect(ReferenceMatcher.match("#5", references: [noGroup, issue])?.id == "5")
    }

    @Test func anIDGroupThatDidNotParticipateIsNoMatch() {
        let optional = ReferenceConfig(pattern: #"x(?<id>\d+)?"#, label: nil, resolve: nil)
        #expect(ReferenceMatcher.match("x", references: [optional]) == nil)
    }

    @Test func emptyAndWhitespacePromptsMatchNothing() {
        #expect(ReferenceMatcher.match("", references: [issue]) == nil)
        #expect(ReferenceMatcher.match("  \n ", references: [issue]) == nil)
    }

    @Test func unicodeAndEmojiAroundTheMatchSurvive() {
        let m = ReferenceMatcher.match("🔥 corrige #42 café ✅", references: [issue])
        #expect(m?.id == "42" && m?.remainder == "🔥 corrige café ✅")
    }

    @Test func remainderCollapsesWhitespaceAndNewlines() {
        let m = ReferenceMatcher.match("fix\n\n  the   crash   #7  ", references: [issue])
        #expect(m?.remainder == "fix the crash")
    }

    @Test func referenceOnlyPromptLeavesAnEmptyRemainder() {
        #expect(ReferenceMatcher.match("#5", references: [issue])?.remainder == "")
    }

    @Test func aHashNotDirectlyBeforeTheIDIsKept() {
        let loose = ReferenceConfig(pattern: #"issue (?<id>\d+)"#, label: nil, resolve: nil)
        #expect(ReferenceMatcher.match("C# issue 3 now", references: [loose])?.remainder == "C# issue now")
    }

    // Reference patterns come from a repo's `.percolator.json` and are not trust-gated: bound the work.

    @Test func aCatastrophicPatternReturnsPromptlyWithNoMatch() {
        let evil = ReferenceConfig(pattern: #"(?<id>(a+)+)$"#, label: nil, resolve: nil)
        let prompt = String(repeating: "a", count: 2000) + "!"
        let start = ContinuousClock.now
        let m = ReferenceMatcher.match(prompt, references: [evil])
        let elapsed = ContinuousClock.now - start
        #expect(m == nil)
        // Unbounded, `(a+)+$` on 2000 `a`s never finishes: well past this.
        #expect(elapsed < TestTiming.prompt)
    }

    @Test func aCatastrophicPatternSpendsTheBudgetSoLaterReferencesAreNotTried() {
        let evil = ReferenceConfig(pattern: #"(?<id>(a+)+)$"#, label: nil, resolve: nil)
        let prompt = String(repeating: "a", count: 2000) + "! #8"
        #expect(ReferenceMatcher.match(prompt, references: [evil, issue]) == nil)
    }

    @Test func manyCatastrophicPatternsShareOneBudget() {
        let evil = ReferenceConfig(pattern: #"(?<id>(a+)+)$"#, label: nil, resolve: nil)
        let prompt = String(repeating: "a", count: 2000) + "!"
        let start = ContinuousClock.now
        // A budget per pattern would take 128 x 250 ms = 32 s; the shared one ends after the first 250 ms.
        let m = ReferenceMatcher.match(prompt, references: Array(repeating: evil, count: 128) + [issue])
        #expect(m == nil)
        #expect(ContinuousClock.now - start < TestTiming.prompt)
    }

    @Test func onlyTheStartOfALongPromptIsMatched() {
        let prompt = String(repeating: "x", count: ReferenceMatcher.maxPromptLength + 10) + " #5"
        #expect(ReferenceMatcher.match(prompt, references: [issue]) == nil)
        #expect(ReferenceMatcher.match("#5 " + prompt, references: [issue])?.id == "5")
    }

    @Test func aMatchInsideTheCapKeepsTheRestOfTheLongPromptInTheRemainder() {
        let tail = String(repeating: "y", count: ReferenceMatcher.maxPromptLength * 2)
        let m = ReferenceMatcher.match("fix #5 " + tail, references: [issue])
        #expect(m?.remainder == "fix " + tail)
    }

    @Test func anOversizedIDIsNoMatch() {
        let greedy = ReferenceConfig(pattern: #"(?<id>\d+)"#, label: nil, resolve: nil)
        #expect(ReferenceMatcher.match(String(repeating: "7", count: 500), references: [greedy]) == nil)
    }
}
