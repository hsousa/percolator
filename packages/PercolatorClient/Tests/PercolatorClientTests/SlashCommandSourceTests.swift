import Testing
@testable import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct SlashCommandSourceTests {
    @Test func theAgentsListAndTheProjectsAreUnitedInOrderWithoutDuplicates() {
        let known = SlashCommandSource.known(live: ["b", "a"], project: ["a", "c", "b", "d"], host: ["h"])
        #expect(known == ["b", "a", "c", "d"])
    }

    @Test func theAgentsListAloneIsKnown() {
        #expect(SlashCommandSource.known(live: ["a"], project: [], host: ["h"]) == ["a"])
    }

    @Test func theProjectsListAloneIsKnown() {
        #expect(SlashCommandSource.known(live: [], project: ["b"], host: ["h"]) == ["b"])
    }

    @Test func theHostsListOnlyWhenTheAgentsAndTheProjectsAreEmpty() {
        #expect(SlashCommandSource.known(live: [], project: [], host: ["h"]) == ["h"])
    }

    @Test func aMissingProjectListFallsBackToTheHosts() {
        #expect(SlashCommandSource.known(live: [], project: nil, host: ["h"]) == ["h"])
    }

    @Test func aMissingProjectListKeepsTheAgents() {
        #expect(SlashCommandSource.known(live: ["a"], project: nil, host: ["h"]) == ["a"])
    }

    @Test func nothingKnownIsEmpty() {
        #expect(SlashCommandSource.known(live: [], project: nil, host: []) == [])
    }
}
