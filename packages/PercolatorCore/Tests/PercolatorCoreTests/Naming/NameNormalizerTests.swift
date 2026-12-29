import Foundation
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct NameNormalizerTests {
    private func match(_ id: String, _ label: String, remainder: String) -> ReferenceMatch {
        ReferenceMatch(id: id, label: label, reference: .init(pattern: "", label: nil, resolve: nil), remainder: remainder)
    }

    private func envelope(result: String, isError: Bool = false) -> Data {
        let object: [String: Any] = ["type": "result", "is_error": isError, "result": result]
        return (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
    }

    // MARK: parse

    @Test func parsesTheResultEnvelope() {
        let data = Data(#"{"type":"result","is_error":false,"result":"```json\n{\"title\": \"Fix keychain launch crash.\", \"branch\": \"Fix/Keychain Launch_Crash\"}\n```"}"#.utf8)
        #expect(NameNormalizer.parse(oneShotOutput: data) == GeneratedName(title: "Fix keychain launch crash", branch: "fix-keychain-launch-crash"))
    }

    @Test func parsesBareJSONAndSurroundingProse() {
        let bare = envelope(result: #"{"title":"Add Dark Mode","branch":"add-dark-mode"}"#)
        let prose = envelope(result: "Sure! Here you go: {\"title\":\"Add Dark Mode\",\"branch\":\"add-dark-mode\"} Hope it helps.")
        let expected = GeneratedName(title: "Add Dark Mode", branch: "add-dark-mode")
        #expect(NameNormalizer.parse(oneShotOutput: bare) == expected)
        #expect(NameNormalizer.parse(oneShotOutput: prose) == expected)
    }

    @Test func isErrorIsAFailure() {
        #expect(NameNormalizer.parse(oneShotOutput: Data(#"{"is_error":true,"result":"{\"title\":\"A\",\"branch\":\"a\"}"}"#.utf8)) == nil)
    }

    @Test func aMissingIsErrorIsAccepted() {
        let data = Data(#"{"result":"{\"title\":\"A b\",\"branch\":\"a\"}"}"#.utf8)
        #expect(NameNormalizer.parse(oneShotOutput: data) == GeneratedName(title: "A b", branch: "a"))
    }

    @Test func junkIsAFailure() {
        #expect(NameNormalizer.parse(oneShotOutput: Data("not json".utf8)) == nil)
        #expect(NameNormalizer.parse(oneShotOutput: Data()) == nil)
        #expect(NameNormalizer.parse(oneShotOutput: Data("[1,2]".utf8)) == nil)
        #expect(NameNormalizer.parse(oneShotOutput: Data([0xFF, 0xFE, 0x00])) == nil)
    }

    @Test func missingInnerObjectIsAFailure() {
        #expect(NameNormalizer.parse(oneShotOutput: Data(#"{"is_error":false,"result":"Sure! Here you go"}"#.utf8)) == nil)
        #expect(NameNormalizer.parse(oneShotOutput: Data(#"{"is_error":false}"#.utf8)) == nil)
    }

    @Test func malformedOrIncompleteInnerObjectsAreFailures() {
        #expect(NameNormalizer.parse(oneShotOutput: envelope(result: "{not json}")) == nil)
        #expect(NameNormalizer.parse(oneShotOutput: envelope(result: #"{"title":"Only Title"}"#)) == nil)
        #expect(NameNormalizer.parse(oneShotOutput: envelope(result: #"{"title":1,"branch":"a"}"#)) == nil)
        #expect(NameNormalizer.parse(oneShotOutput: envelope(result: "} {")) == nil)
    }

    @Test func aFieldThatNormalizesToNothingIsAFailure() {
        #expect(NameNormalizer.parse(oneShotOutput: envelope(result: #"{"title":"Fine","branch":"!!!"}"#)) == nil)
        #expect(NameNormalizer.parse(oneShotOutput: envelope(result: #"{"title":"  ","branch":"fine"}"#)) == nil)
    }

    @Test func overLongOutputIsCut() {
        let long = String(repeating: "word ", count: 100)
        let data = envelope(result: "{\"title\":\"\(long)\",\"branch\":\"\(long)\"}")
        let name = NameNormalizer.parse(oneShotOutput: data)
        #expect((name?.title.count ?? 100) <= 60)
        #expect((name?.branch.count ?? 100) <= 40)
    }

    @Test func quotedAndFencedTitlesAreCleaned() {
        let data = envelope(result: "```\n{\"title\": \"\u{201C}Fix `Login` Bug!\u{201D}\", \"branch\": \"fix-login\"}\n```")
        #expect(NameNormalizer.parse(oneShotOutput: data) == GeneratedName(title: "Fix Login Bug", branch: "fix-login"))
    }

    // MARK: branch

    @Test func branchDropsDotsSlashesAndLeadingDashes() {
        #expect(NameNormalizer.branch("--../a..b//c--") == "a-b-c")
    }

    @Test func branchIsCutTo40WithoutATrailingDash() {
        let b = NameNormalizer.branch(String(repeating: "abc-", count: 20))!
        #expect(b.count <= 40 && !b.hasSuffix("-"))
        let exact = NameNormalizer.branch(String(repeating: "a", count: 39) + "-bbbb")
        #expect(exact == String(repeating: "a", count: 39))
    }

    @Test func emptyBranchIsNil() {
        #expect(NameNormalizer.branch("!!!") == nil)
        #expect(NameNormalizer.branch("") == nil)
        #expect(NameNormalizer.branch("   ") == nil)
        #expect(NameNormalizer.branch("---") == nil)
    }

    @Test func branchIsAlwaysSafeForGit() {
        for raw in ["feat/x", "a b", "x.lock", "a~b^c:d?e*f[g", "@{x}", "-rf", ".hidden", "a\\b", "x..y", "ünï-cödé", "🔥 fire", "A_B", "a--b---c"] {
            let b = NameNormalizer.branch(raw)
            if let b {
                #expect(b.allSatisfy { $0.isASCII && ($0.isLowercase || $0.isNumber || $0 == "-") }, "\(raw) -> \(b)")
                #expect(!b.hasPrefix("-") && !b.hasSuffix("-") && !b.contains("--"), "\(raw) -> \(b)")
                #expect(!b.contains(".") && !b.hasSuffix("lock.") && b.count <= 40)
            }
        }
        #expect(NameNormalizer.branch("x.lock") == "x-lock")
        #expect(NameNormalizer.branch("Feat/Add_Thing v2") == "feat-add-thing-v2")
        #expect(NameNormalizer.branch("🔥 fire") == "fire")
        #expect(NameNormalizer.branch("日本語") == nil)
    }

    // MARK: title

    @Test func titleStripsQuotesAndTrailingPunctuationAndCaps() {
        #expect(NameNormalizer.title(#""speed up   transcript scrolling!""#) == "Speed up transcript scrolling")
        #expect(NameNormalizer.title(String(repeating: "word ", count: 30))!.count <= 60)
        #expect(NameNormalizer.title("  ") == nil)
    }

    @Test func titleKeepsUserCasingOfInnerWords() {
        #expect(NameNormalizer.title("fix WebSocket reconnect") == "Fix WebSocket reconnect")
        #expect(NameNormalizer.title("Group Projects by Folder") == "Group Projects by Folder")
        #expect(NameNormalizer.title("group projects by folder") == "Group projects by folder")
    }

    @Test func titleEdgeCases() {
        #expect(NameNormalizer.title("") == nil)
        #expect(NameNormalizer.title("...") == nil)
        #expect(NameNormalizer.title("\"\"") == nil)
        #expect(NameNormalizer.title("`fix` it?!?") == "Fix it")
        #expect(NameNormalizer.title("it's \u{2018}quoted\u{2019} \u{201C}text\u{201D}.") == "It's quoted text")
        #expect(NameNormalizer.title("line one\nline   two\t!") == "Line one line two")
        #expect(NameNormalizer.title("éclair fix") == "Éclair fix")
        #expect(NameNormalizer.title("🔥 fix it") == "🔥 Fix it")
    }

    @Test func titleKeepsInWordApostrophesAndStripsSurroundingQuotes() {
        #expect(NameNormalizer.title("Don't drop the socket") == "Don't drop the socket")
        #expect(NameNormalizer.title("don\u{2019}t drop it") == "Don\u{2019}t drop it")
        #expect(NameNormalizer.title("'Fix the user's sync'") == "Fix the user's sync")
        #expect(NameNormalizer.title("\u{2018}Fix sync\u{2019}") == "Fix sync")
        #expect(NameNormalizer.title("\"Fix\" the `build`") == "Fix the build")
        #expect(NameNormalizer.title("' '") == nil)
    }

    @Test func titleIsCutOnAWordBoundaryAtOrUnder60() {
        let t = NameNormalizer.title(String(repeating: "abcdefgh ", count: 20))!
        #expect(t.count <= 60 && !t.hasSuffix(" "))
        #expect(t.split(separator: " ").first == "Abcdefgh")
        #expect(t.split(separator: " ").dropFirst().allSatisfy { $0 == "abcdefgh" })
    }

    @Test func punctuationLeftByTheWordBoundaryCutIsTrimmed() {
        let lead = String(repeating: "a", count: 54)
        #expect(NameNormalizer.title("\(lead) Done. More words") == lead.prefix(1).uppercased() + lead.dropFirst() + " Done")
    }

    @Test func aSingleHugeWordIsHardCut() {
        #expect(NameNormalizer.title(String(repeating: "x", count: 200))?.count == 60)
    }

    // MARK: placeholders

    @Test func placeholderWithAReferenceAndOnlyACommandIsIssueLabel() {
        let m = match("209", "#209", remainder: "/ptr:issue")
        #expect(NameNormalizer.placeholderName(prompt: "/ptr:issue 209", match: m) == "Issue #209")
        #expect(NameNormalizer.placeholderBranchSlug(prompt: "/ptr:issue 209", match: m) == "209-issue")
    }

    @Test func placeholderWithAReferenceInProse() {
        let m = match("42", "#42", remainder: "fix the crash")
        #expect(NameNormalizer.placeholderName(prompt: "fix #42 the crash", match: m) == "fix the crash (#42)")
        #expect(NameNormalizer.placeholderBranchSlug(prompt: "fix #42 the crash", match: m) == "42-fix-the-crash")
    }

    // MARK: attachment tokens

    private static let withScreenshot = "Help me fill these out [Image #1]"

    @Test func anAttachmentTokenIsNoReference() {
        #expect(builtIn(Self.withScreenshot) == nil)
        #expect(builtIn("summarize [File #12]") == nil)
        // A real reference beside one still counts, and neither stays in the remainder.
        #expect(builtIn("[Image #1] fix #42 here")?.id == "42")
        #expect(builtIn("[Image #1] fix #42 here")?.remainder == "fix here")
    }

    @Test func placeholdersLeaveAttachmentTokensOut() {
        #expect(NameNormalizer.placeholderName(prompt: "[Image #1] fix the header", match: nil) == "fix the header")
        #expect(NameNormalizer.placeholderBranchSlug(prompt: "fix [File #2] the header", match: nil) == "fix-the-header")
        #expect(NameNormalizer.placeholderName(prompt: "[Image #1]", match: nil) == "New Session")
        #expect(NameNormalizer.isPlaceholderBranch("fix-the-header", prompt: "[Image #1] fix the header"))
    }

    @Test func anAttachmentAfterACommandsArgumentIsNoInstruction() {
        let prompt = "/ptr:issue 596 [Image #1]"
        #expect(NameNormalizer.commandInstructions(prompt: prompt, match: builtIn(prompt)) == "")
    }

    // MARK: command instructions (#835)

    static let instructed = "/ptr:issue 596. Proceed with your best recommendation, if there are no showstoppers at the end run /ptr:done"

    private func builtIn(_ prompt: String) -> ReferenceMatch? {
        ReferenceMatcher.match(prompt, references: ResolvedAutoName.builtInReferences)
    }

    @Test func instructionsAfterACommandsIssueArgument() {
        for (prompt, expected) in [
            (Self.instructed, "Proceed with your best recommendation, if there are no showstoppers at the end run /ptr:done"),
            ("/ptr:issue 596", ""),
            ("/ptr:issue #596, then run /ptr:done", "then run /ptr:done"),
            ("/ptr:issue 596 fix only the iOS part", "fix only the iOS part"),
        ] {
            #expect(NameNormalizer.commandInstructions(prompt: prompt, match: builtIn(prompt)) == expected, "\(prompt)")
        }
    }

    @Test func aReferenceOutsideTheCommandsArgumentHasNoInstructions() {
        for prompt in ["fix #2 in the parser", "/ptr:issue fix #2 now", "#596", "/ptr:done"] {
            #expect(NameNormalizer.commandInstructions(prompt: prompt, match: builtIn(prompt)) == nil, "\(prompt)")
        }
        // A configured reference is the person's own: never instructions.
        let configured = match("596", "#596", remainder: "/ptr:issue . Proceed")
        #expect(NameNormalizer.commandInstructions(prompt: "/ptr:issue 596. Proceed", match: configured) == nil)
    }

    /// A sentence that only asks for an issue is about that issue, like `/ptr:issue 50`.
    @Test(arguments: [
        ("implement #50", ""),
        ("investigate issue #45", ""),
        ("Can you take a look at #45, please?", ""),
        ("let’s fix #50 and run /ptr:done", ""),
        ("#50 please", ""),
        ("implement #50. Proceed with your best guess", "Proceed with your best guess"),
        ("fix #50, then update the docs", "then update the docs"),
        ("fix #50\nkeep the API", "keep the API"),
    ])
    func aRequestForAnIssueIsAboutTheIssue(prompt: String, instructions: String) throws {
        let m = try #require(builtIn(prompt))
        #expect(NameNormalizer.commandInstructions(prompt: prompt, match: m) == instructions)
        #expect(NameNormalizer.placeholderName(prompt: prompt, match: m) == "Issue #\(m.id)")
    }

    @Test(arguments: [
        "rename tab #2 in the sidebar", "fix #42 the crash", "fix #2, the tab is too wide", "the tab from #2 is broken. Fix it",
        "look at the two latest issues I created in montra (for issues #50 and #45)",
    ])
    func aSentenceWithASubjectIsNotOnlyARequest(prompt: String) {
        #expect(NameNormalizer.commandInstructions(prompt: prompt, match: builtIn(prompt)) == nil)
    }

    @Test func aNameCopiedFromThePromptsExamplesIsRefused() {
        #expect(!NameNormalizer.isAcceptableName("Explore Transcript Lag", subject: "investigate issue"))
        #expect(NameNormalizer.isAcceptableName("Transcript Scroll Performance", subject: "why is scrolling the transcript slow?"))
    }

    @Test func placeholderOfACommandWithInstructionsIsTheIssueLabel() throws {
        let m = try #require(builtIn(Self.instructed))
        #expect(NameNormalizer.placeholderName(prompt: Self.instructed, match: m) == "Issue #596")
        #expect(NameNormalizer.placeholderBranchSlug(prompt: Self.instructed, match: m) == "596-issue")
        #expect(NameNormalizer.isPlaceholderBranch("596-issue", prompt: Self.instructed))
    }

    @Test func withoutCommandInstructionsKeepsTheCommandAndArgument() {
        #expect(NameNormalizer.withoutCommandInstructions(Self.instructed) == "/ptr:issue 596.")
        #expect(NameNormalizer.withoutCommandInstructions("implement #50. Proceed with your recommendation") == "implement #50")
        #expect(NameNormalizer.withoutCommandInstructions("fix the parser") == "fix the parser")
        #expect(NameNormalizer.withoutCommandInstructions("/ptr:issue 596") == "/ptr:issue 596")
    }

    @Test func aNameOfInstructionWordsTheSubjectNeverUsesIsRefused() {
        let issue = "Build queue rows: hover actions"
        #expect(!NameNormalizer.isAcceptableName("Proceed With Recommendation", subject: issue))
        #expect(!NameNormalizer.isAcceptableName("Fix Showstoppers", subject: issue))
        #expect(!NameNormalizer.isAcceptableName("Monitor CI Status", subject: issue))
        #expect(NameNormalizer.isAcceptableName("Add Queue Row Hover Actions", subject: issue))
        // The person's own subject may use them.
        #expect(NameNormalizer.isAcceptableName("Add Recommendation Engine", subject: "build a recommendation engine"))
        #expect(NameNormalizer.isAcceptableName("Fix CI Flake", subject: "fix the CI flake"))
    }

    @Test func aRetitleOfTheCommandsInstructionsIsRefused() {
        #expect(!NameNormalizer.isAcceptableRetitle("Proceed With Recommendation", personMessages: [Self.instructed]))
        #expect(NameNormalizer.isAcceptableRetitle("Add Queue Row Hover Actions", personMessages: [Self.instructed]))
        // Said in a later message of the person's own: allowed.
        #expect(NameNormalizer.isAcceptableRetitle("Tune Recommendation Ranking", personMessages: [Self.instructed, "the recommendation ranking is off"]))
    }

    @Test func placeholderWithoutAReferenceIsTheExcerpt() {
        #expect(NameNormalizer.placeholderName(prompt: "Fix the login crash", match: nil) == "Fix the login crash")
        #expect(NameNormalizer.placeholderBranchSlug(prompt: "Fix the login crash", match: nil) == "fix-the-login-crash")
    }

    /// A prompt that is a slash command never shows raw (#1344): the command in words, with an issue-like argument, or
    /// what the person wrote after it. The branch slug stays the prompt's (`isPlaceholderBranch` recognises it).
    @Test(arguments: [
        ("/snt:testflight", "Testflight"),
        ("/ptr:release-note", "Release Note"),
        ("/simulator_cleanup ", "Simulator Cleanup"),
        ("/snt:testflight [Image #1]", "Testflight"),
        ("/snt:issue ABC-123", "Issue ABC-123"),
        ("/deploy the staging box", "the staging box"),
        ("/deploy\nthe staging box", "the staging box"),
        ("/Users/me/notes.txt is broken", "/Users/me/notes.txt is broken"),
        ("/ is the root", "/ is the root"),
        ("/-- what", "/-- what"),
        ("/tmp is filling up the disk", "/tmp is filling up the disk"),
        ("/etc", "/etc"),
    ])
    func placeholderOfASlashCommandIsNeverRaw(prompt: String, name: String) {
        #expect(NameNormalizer.placeholderName(prompt: prompt, match: nil) == name)
    }

    @Test func placeholderWithNothingUsableFallsBack() {
        #expect(NameNormalizer.placeholderName(prompt: "  ", match: nil) == "New Session")
        #expect(NameNormalizer.placeholderBranchSlug(prompt: "  ", match: nil) == "new-session")
        #expect(NameNormalizer.placeholderBranchSlug(prompt: "🔥🔥", match: nil) == "session")
    }

    @Test(arguments: [
        ("Work on #42: Login fails on iPad\nhttps://github.com/me/app/issues/42", "Login fails on iPad (#42)", "42-login-fails-on-ipad"),
        ("#42: Login fails", "Login fails (#42)", "42-login-fails"),
    ])
    func placeholderOfAnIssuePromptIsTheIssueTitle(prompt: String, name: String, slug: String) throws {
        let m = try #require(ReferenceMatcher.match(prompt, references: ResolvedAutoName.builtInReferences))
        #expect(NameNormalizer.placeholderName(prompt: prompt, match: m) == name)
        #expect(NameNormalizer.placeholderBranchSlug(prompt: prompt, match: m) == slug)
    }

    @Test func placeholderBranchSlugIsBoundedAndWithoutTheEllipsis() {
        let slug = NameNormalizer.placeholderBranchSlug(prompt: "one two three four five six seven eight nine ten", match: nil)
        #expect(slug == "one-two-three-four-five-six")
        let m = match("ENG-1", "ENG-1", remainder: String(repeating: "word ", count: 30))
        let withRef = NameNormalizer.placeholderBranchSlug(prompt: "", match: m)
        #expect(withRef.count <= 40 && withRef.hasPrefix("eng-1-word") && !withRef.hasSuffix("-"))
    }

    @Test func placeholderWithALabelNotStartingWithAHashIsJustTheLabel() {
        let m = match("ENG-7", "ENG-7", remainder: "/ptr:issue")
        #expect(NameNormalizer.placeholderName(prompt: "/ptr:issue ENG-7", match: m) == "ENG-7")
        #expect(NameNormalizer.placeholderBranchSlug(prompt: "/ptr:issue ENG-7", match: m) == "eng-7-issue")
    }

    @Test func placeholderDropsALeadingCommandButKeepsTheRest() {
        let m = match("9", "#9", remainder: "/ptr:issue take a look")
        #expect(NameNormalizer.placeholderName(prompt: "/ptr:issue 9 take a look", match: m) == "take a look (#9)")
    }

    @Test func placeholderWithAnEmptyRemainderIsTheLabelToo() {
        let m = match("5", "#5", remainder: "")
        #expect(NameNormalizer.placeholderName(prompt: "#5", match: m) == "Issue #5")
    }

    // MARK: final names

    @Test func finalNamesCarryTheReference() {
        let m = match("ENG-7", "ENG-7", remainder: "")
        #expect(NameNormalizer.finalTitle("Fix Login", match: m) == "Fix Login (ENG-7)")
        #expect(NameNormalizer.finalBranch("fix-login", match: m) == "eng-7-fix-login")
        #expect(NameNormalizer.finalBranch("eng-7-fix-login", match: m) == "eng-7-fix-login")
    }

    @Test func finalNamesAreUnchangedWithoutAReference() {
        #expect(NameNormalizer.finalTitle("Fix Login", match: nil) == "Fix Login")
        #expect(NameNormalizer.finalBranch("fix-login", match: nil) == "fix-login")
    }

    @Test func finalTitleIsNotDoubled() {
        let m = match("209", "#209", remainder: "")
        #expect(NameNormalizer.finalTitle("Fix Login (#209)", match: m) == "Fix Login (#209)")
    }

    @Test func finalBranchSanitizesAnOddID() {
        let m = match("A/B C", "A/B C", remainder: "")
        #expect(NameNormalizer.finalBranch("fix", match: m) == "a-b-c-fix")
        let unusable = match("???", "???", remainder: "")
        #expect(NameNormalizer.finalBranch("fix", match: unusable) == "fix")
    }

    @Test func finalBranchOfJustTheIDPrefixIsNotDoubled() {
        let m = match("42", "#42", remainder: "")
        #expect(NameNormalizer.finalBranch("42-fix-it", match: m) == "42-fix-it")
        #expect(NameNormalizer.finalBranch("fix-it", match: m) == "42-fix-it")
    }
}
