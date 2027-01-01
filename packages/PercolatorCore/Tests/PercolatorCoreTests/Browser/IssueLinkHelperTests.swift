import Foundation
import PercolatorClient
import Testing
@testable import PercolatorCore

/// The built `percolator-issue-link` (#1709): a program that is no known browser gets nothing from it, whatever it says.
@Suite(.timeLimit(.minutes(1))) struct IssueLinkHelperTests {
    @Test(arguments: [[ExtensionFlavor.debug.origin], ["chrome-extension://aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/"], []])
    func aStrangerIsRefused(_ arguments: [String]) async throws {
        let executable = try #require(BundledExecutable.locate(IssueLinkHelper.name), "percolator-issue-link isn't built next to the test bundle")
        let temp = try TempDir()
        defer { temp.remove() }
        let result = try await TestProcess.run(
            executable, arguments, environment: ["PERCOLATOR_HOME": temp.url.path], input: Data())
        #expect(result.status == 1)
        #expect(result.output.isEmpty)
    }
}
