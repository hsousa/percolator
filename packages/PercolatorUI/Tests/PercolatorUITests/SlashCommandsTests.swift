import Testing
@testable import PercolatorUI

@Suite struct SlashCommandsTests {
    static let commands = ["compact", "clear", "review", "init", "context"]

    @Test func theQueryIsTheWordAfterTheSlashOnly() {
        #expect(SlashCommands.query(in: "/co") == "co")
        #expect(SlashCommands.query(in: "/") == "")
        #expect(SlashCommands.query(in: "hello /co") == nil)
        #expect(SlashCommands.query(in: "/compact now") == nil)
        #expect(SlashCommands.query(in: "") == nil)
    }

    @Test func prefixMatchesComeBeforeSubstringMatches() {
        #expect(SlashCommands.matches(for: "co", in: Self.commands) == ["compact", "context"])
        #expect(SlashCommands.matches(for: "view", in: Self.commands) == ["review"])
        #expect(SlashCommands.matches(for: "", in: Self.commands) == ["clear", "compact", "context", "init", "review"])
        #expect(SlashCommands.matches(for: "zzz", in: Self.commands).isEmpty)
    }

    @Test func matchingIsCaseInsensitiveAndDeduplicated() {
        #expect(SlashCommands.matches(for: "CO", in: ["compact", "compact", "context"]) == ["compact", "context"])
    }

    @Test func completingReplacesTheSlashWord() {
        #expect(SlashCommands.completing("/co", with: "compact") == "/compact ")
    }
}
