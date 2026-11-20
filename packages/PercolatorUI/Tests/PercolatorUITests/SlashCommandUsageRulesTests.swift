import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #824: which sends count as a run of a slash command (the popover ranks by these counts).
@Suite(.timeLimit(.minutes(1))) struct SlashCommandUsageRulesTests {
    static let known = ["compact", "ptr:issue"]

    private func used(_ text: String, known: [String] = Self.known, status: StatusBarModel? = StatusBarModelTests.model()) -> String? {
        let action = SlashCommandPlan.action(for: text, known: known, status: status, canOpenTerminal: true, canClear: true)
        return SlashCommandPlan.usedCommand(for: text, known: known, action: action)
    }

    @Test func aKnownProviderCommandCountsByItsName() {
        #expect(used("/compact") == "compact")
        #expect(used("/ptr:issue 824") == "ptr:issue", "its argument isn't part of the name")
    }

    @Test func nativeCommandsCountByTheirLowercasedName() {
        #expect(used("/clear") == "clear")
        #expect(used("/terminal") == "terminal")
        #expect(used("/MODEL") == "model", "a choice list shows: the command ran")
        #expect(used("/model opus") == "model")
        #expect(used("/effort high") == "effort")
        #expect(used("/model", status: nil) == "model", "sent as a prompt without the status bar: still the person's command")
    }

    @Test func aRejectedArgumentDoesNotCount() {
        #expect(used("/effort extreme") == nil)
    }

    @Test func textUnknownCommandsAndMidPromptCommandsDoNotCount() {
        #expect(used("hello") == nil)
        #expect(used("/usr/bin/env") == nil)
        #expect(used("/plugin") == nil, "unknown: sent after a notice")
        #expect(used("run /compact now") == nil)
        #expect(used("") == nil)
    }

    @Test func whileTheProviderHasNotListedItsCommandsOnlyNativeOnesCount() {
        #expect(used("/compact", known: []) == nil, "a typo can't be told from a command yet")
        #expect(used("/clear", known: []) == "clear")
    }

    @Test func providerNamesMatchExactly() {
        #expect(used("/Compact") == nil, "the router matches the provider's names exactly")
    }
}
