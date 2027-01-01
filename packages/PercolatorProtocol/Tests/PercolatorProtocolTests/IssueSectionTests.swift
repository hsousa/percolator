import Foundation
import Testing
@testable import PercolatorProtocol

/// What only the issue extensions' sections say (#1709); the rest: Core's `BrowserIssueSectionTests`.
@Suite(.timeLimit(.minutes(1))) struct IssueSectionTests {
    static let item = WorkItemRecognizer.item(for: "https://github.com/Acme/widgets/issues/42")!

    @Test func aClosedAppSaysOnlyThat() throws {
        let section = IssueSection.closed(Self.item)
        #expect(section.issue == "acme/widgets#42" && section.session == nil && section.closed == true)
        let coded = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(section)) as? [String: Any])
        #expect(coded.keys.sorted() == ["closed", "issue"], "section.js reads these names")
    }

    @Test func withoutASessionNothingExtraIsSent() throws {
        let section = IssueSection(Self.item, in: nil, among: [], isOffline: { _ in true })
        let coded = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(section)) as? [String: Any])
        #expect(coded.keys.sorted() == ["issue"])
    }
}
