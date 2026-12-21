import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #1515: the words shown instead of an empty project list.
@Suite(.timeLimit(.minutes(1))) struct DatabaseProblemPresentationTests {
    private func shown(_ reason: DatabaseProblem.Reason, _ detail: String? = nil) -> DatabaseProblemPresentation {
        DatabaseProblemPresentation(DatabaseProblem(reason: reason, detail: detail), hostName: "Studio")
    }

    @Test func aFailedOpenSaysWhyAndThatNothingIsSaved() {
        let text = shown(.openFailed, "database is locked")
        #expect(text.title == "Couldn't Load Projects")
        #expect(text.message == "Percolator's database on Studio couldn't be opened (database is locked). Nothing was deleted, but nothing is saved until the daemon restarts.")
        #expect(shown(.openFailed).message.contains("couldn't be opened. Nothing"))
    }

    @Test func aNewerDatabaseAsksForAnUpdate() {
        #expect(shown(.newerSchema).title == "Update Percolator to See Projects")
        #expect(shown(.newerSchema).message.contains("until Percolator is updated there"))
    }

    @Test func anEmptyStartNamesTheKeptFile() {
        #expect(shown(.startedEmpty, "/b/corrupt.sqlite").message.hasSuffix("started empty. The damaged file is kept at /b/corrupt.sqlite."))
        #expect(shown(.startedEmpty).message.hasSuffix("started empty."))
    }

    @Test func onlyARunWithoutItsDatabaseSavesNothing() {
        #expect(DatabaseProblem.Reason.allCases.filter { shown($0).savesNothing } == [.openFailed, .newerSchema])
    }

    /// A sidebar with only groups has no empty state to say it: the notice does.
    @Test(arguments: DatabaseProblem.Reason.allCases) func aHostWithoutProjectsAlwaysSaysWhy(reason: DatabaseProblem.Reason) {
        #expect(shown(reason).placement(hasProjects: false, hasGroups: false) == .emptyState)
        #expect(shown(reason).placement(hasProjects: false, hasGroups: true) == .notice)
        #expect(shown(reason).placement(hasProjects: true, hasGroups: false) == (shown(reason).savesNothing ? .notice : nil))
    }

    @Test func unreadableProjectsAreStillThere() {
        #expect(shown(.unreadable).title == "Couldn't Read Projects")
        #expect(shown(.unreadable).message.hasSuffix("Nothing was deleted."))
    }
}
