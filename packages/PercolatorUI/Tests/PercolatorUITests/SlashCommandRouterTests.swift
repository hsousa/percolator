import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct SlashCommandRouterTests {
    static let known = ["compact", "review", "plugin:cmd", "model"]

    func route(_ text: String) -> SlashRoute { SlashCommandRouter.route(text, known: Self.known) }

    @Test func eachNativeCommandRoutesWithoutAnArgument() {
        #expect(route("/model") == .native(.model(nil)))
        #expect(route("/effort") == .native(.effort(nil)))
        #expect(route("/permissions") == .native(.permissions(nil)))
        #expect(route("/terminal") == .native(.terminal))
        #expect(route("/clear") == .native(.clear))
        #expect(route("/archive") == .native(.archive))
        #expect(route("/diff") == .native(.diff))
        #expect(route("/fork") == .native(.fork))
        #expect(route("/rename") == .native(.rename(nil)))
    }

    @Test func renameTakesTheRestAsTheTitleAndTheOthersIgnoreTrailingText() {
        #expect(route("/rename  Fix the login  bug ") == .native(.rename("Fix the login  bug")))
        #expect(route("/RENAME x") == .native(.rename("x")))
        #expect(route("/archive now") == .native(.archive))
        #expect(route("/diff src") == .native(.diff))
        #expect(route("/fork here") == .native(.fork))
    }

    @Test func argumentsAreTrimmedAndKeepTheirInnerSpaces() {
        #expect(route("/model haiku") == .native(.model("haiku")))
        #expect(route("/model   Sonnet 4.5  ") == .native(.model("Sonnet 4.5")))
        #expect(route("/effort high\n") == .native(.effort("high")))
        #expect(route("/permissions accept edits") == .native(.permissions("accept edits")))
        #expect(route("/model ") == .native(.model(nil)))
    }

    @Test func terminalAndClearIgnoreTrailingText() {
        #expect(route("/clear now please") == .native(.clear))
        #expect(route("/terminal x") == .native(.terminal))
    }

    @Test func nativeNamesMatchCaseInsensitivelyAndBeatClaudesOwnList() {
        #expect(route("/MODEL opus") == .native(.model("opus")))
        // claude lists `model` too: the composer's own wins.
        #expect(route("/model") == .native(.model(nil)))
    }

    @Test func aCommandClaudeListsPassesThroughWithItsArguments() {
        #expect(route("/compact") == .passThrough)
        #expect(route("/review 123") == .passThrough)
        #expect(route("/plugin:cmd a b") == .passThrough)
        #expect(route("/compact\nmore text") == .passThrough)
    }

    @Test func anyOtherSlashWordIsUnknownWithItsName() {
        #expect(route("/plugin") == .unknown("plugin"))
        #expect(route("/Compact") == .unknown("Compact"))
        #expect(route("/foo bar baz") == .unknown("foo"))
    }

    /// Before claude has reported any command (the agent never ran, or `info` is unknown) nothing can be called unknown.
    @Test func withNoKnownCommandsANonNativeWordPassesThroughWithoutANotice() {
        #expect(SlashCommandRouter.route("/plugin", known: []) == .passThrough)
        #expect(SlashCommandRouter.route("/foo bar", known: []) == .passThrough)
        #expect(SlashCommandRouter.route("/model opus", known: []) == .native(.model("opus")))
        #expect(SlashCommandRouter.route("/clear", known: []) == .native(.clear))
        #expect(SlashCommandRouter.route("/usr/bin", known: []) == .notACommand)
        #expect(SlashCommandRouter.route("hello", known: []) == .notACommand)
    }

    @Test func textThatIsNotACommandIsNotRouted() {
        #expect(route("hello") == .notACommand)
        #expect(route("") == .notACommand)
        #expect(route("/") == .notACommand)
        #expect(route("/ model") == .notACommand)
        #expect(route(" /model opus") == .notACommand)          // a leading space makes it prose
        #expect(route("hello /model") == .notACommand)
        #expect(route("/usr/bin/env ls") == .notACommand)         // a path
        #expect(route("/usr/bin") == .notACommand)
        #expect(route("/1abc") == .notACommand)
        #expect(route("//comment") == .notACommand)
    }

    @Test func availableNamesFollowWhatTheComposerCanDo() {
        #expect(SlashCommandRouter.availableNames(hasStatus: true, canOpenTerminal: true, canClear: true)
            == ["clear", "effort", "model", "permissions", "terminal"])
        #expect(SlashCommandRouter.availableNames(hasStatus: false, canOpenTerminal: true, canClear: false) == ["terminal"])
        #expect(SlashCommandRouter.availableNames(hasStatus: false, canOpenTerminal: false, canClear: false).isEmpty)
    }

    @Test func sessionCommandsAreListedOnlyWithTheirHooks() {
        #expect(SlashCommandRouter.availableNames(
            hasStatus: true, canOpenTerminal: true, canClear: true, sessionCommands: .all)
            == ["archive", "clear", "diff", "effort", "fork", "model", "permissions", "rename", "terminal"])
        #expect(SlashCommandRouter.availableNames(
            hasStatus: false, canOpenTerminal: false, canClear: false, sessionCommands: [.diff, .rename]) == ["diff", "rename"])
        #expect(SlashCommandRouter.availableNames(
            hasStatus: false, canOpenTerminal: false, canClear: false, sessionCommands: [.archive]) == ["archive"])
        #expect(SlashCommandRouter.availableNames(
            hasStatus: false, canOpenTerminal: false, canClear: false, sessionCommands: [.fork]) == ["fork"])
    }

    @Test func builtInNamesStayAlphabetical() {
        #expect(ComposerCommands.builtIn == ComposerCommands.builtIn.sorted())
        #expect(Set(ComposerCommands.builtIn).isSuperset(of: ["archive", "diff", "fork", "rename"]))
    }
}
