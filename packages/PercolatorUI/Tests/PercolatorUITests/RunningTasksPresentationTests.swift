import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct RunningTasksPresentationTests {
    @Test func zeroShowsNothing() {
        #expect(RunningTasksPresentation(count: 0) == nil)
        #expect(RunningTasksPresentation(count: -1) == nil)
    }

    @Test func oneIsSingular() throws {
        let presentation = try #require(RunningTasksPresentation(count: 1))
        #expect(presentation.text == "1")
        #expect(presentation.label == "1 running task")
    }

    @Test func manyIsPlural() throws {
        let presentation = try #require(RunningTasksPresentation(count: 3))
        #expect(presentation.text == "3")
        #expect(presentation.label == "3 running tasks")
    }
}
