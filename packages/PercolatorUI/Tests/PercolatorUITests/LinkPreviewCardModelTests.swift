import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct LinkPreviewCardModelTests {
    static let locale = Locale(identifier: "en_US")
    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    static let threeDaysAgo = now.addingTimeInterval(-3 * 86400)
    static let issueURL = URL(string: "https://github.com/acme/widgets/issues/42")!

    static func preview(
        _ kind: LinkPreviewKind, title: String = "Fix the widget", subtitle: String? = "acme/widgets", detail: String? = nil,
        number: Int? = nil, state: LinkPreviewState? = nil, author: String? = "octo", date: Date? = threeDaysAgo
    ) -> LinkPreviewCache.Outcome {
        .preview(LinkPreview(
            url: issueURL.absoluteString, kind: kind, title: title, subtitle: subtitle, detail: detail, number: number,
            state: state, author: author, date: date, fetchedAt: now
        ))
    }

    static func model(_ outcome: LinkPreviewCache.Outcome?, url: URL = issueURL, hostName: String? = nil) -> LinkPreviewCardModel {
        LinkPreviewCardModel.make(outcome, url: url, hostName: hostName, now: now, locale: locale)
    }

    @Test func openIssue() {
        let model = Self.model(Self.preview(.githubIssue, detail: "The body", number: 42, state: .open))
        #expect(model == LinkPreviewCardModel(
            glyph: .issueOpen, heading: "acme/widgets #42", title: "Fix the widget", detail: nil, byline: "octo · 3 days ago", footer: nil
        ))
    }

    @Test(arguments: [
        (LinkPreviewKind.githubIssue, LinkPreviewState.open, "Open issue"),
        (.githubIssue, .closed, "Closed issue"),
        (.githubPullRequest, .open, "Open pull request"),
        (.githubPullRequest, .closed, "Closed pull request"),
        (.githubPullRequest, .merged, "Merged pull request"),
        (.githubPullRequest, .draft, "Draft pull request"),
    ])
    func stateDescriptions(_ kind: LinkPreviewKind, _ state: LinkPreviewState, _ expected: String) {
        #expect(Self.model(Self.preview(kind, number: 1, state: state)).stateDescription == expected)
    }

    @Test func nonIssueCardsHaveNoStateDescription() {
        #expect(Self.model(Self.preview(.githubRepo)).stateDescription == nil)
        #expect(Self.model(Self.preview(.githubCommit)).stateDescription == nil)
        #expect(Self.model(nil).stateDescription == nil)
    }

    @Test func closedIssue() {
        #expect(Self.model(Self.preview(.githubIssue, number: 42, state: .closed)).glyph == .issueClosed)
    }

    @Test func issueWithoutStateReadsAsOpen() {
        #expect(Self.model(Self.preview(.githubIssue, number: 42, state: nil)).glyph == .issueOpen)
    }

    @Test(arguments: [
        (LinkPreviewState?.some(.open), LinkPreviewCardModel.Glyph.pullOpen),
        (.closed, .pullClosed),
        (.merged, .pullMerged),
        (.draft, .pullDraft),
        (nil, .pullOpen),
    ])
    func pullRequestStates(state: LinkPreviewState?, glyph: LinkPreviewCardModel.Glyph) {
        let model = Self.model(Self.preview(.githubPullRequest, number: 7, state: state))
        #expect(model.glyph == glyph)
        #expect(model.heading == "acme/widgets #7")
    }

    @Test func issueWithoutNumberHeadsWithTheRepo() {
        #expect(Self.model(Self.preview(.githubIssue, number: nil, state: .open)).heading == "acme/widgets")
    }

    @Test func repo() {
        let model = Self.model(Self.preview(.githubRepo, title: "acme/widgets", detail: "Widgets for everyone", author: nil, date: nil))
        #expect(model == LinkPreviewCardModel(
            glyph: .repo, heading: nil, title: "acme/widgets", detail: "Widgets for everyone", byline: nil, footer: nil
        ))
    }

    @Test func commit() {
        let model = Self.model(Self.preview(.githubCommit, title: "Add widgets", subtitle: "acme/widgets @ 1a2b3c4"))
        #expect(model.glyph == .commit)
        #expect(model.heading == "acme/widgets @ 1a2b3c4")
        #expect(model.title == "Add widgets")
        #expect(model.byline == "octo · 3 days ago")
    }

    @Test func generic() {
        let model = Self.model(Self.preview(
            .generic, title: "A page", subtitle: "Example", detail: "What it says", author: nil, date: nil
        ), url: URL(string: "https://example.com/a")!)
        #expect(model == LinkPreviewCardModel(
            glyph: .page, heading: "Example", title: "A page", detail: "What it says", byline: nil, footer: nil
        ))
    }

    @Test func unavailableShowsTheURLWithoutScheme() {
        let model = Self.model(.unavailable, url: URL(string: "https://example.com/a/b?q=1")!)
        #expect(model == LinkPreviewCardModel(
            glyph: .page, heading: nil, title: "example.com/a/b?q=1", detail: "No preview", byline: nil, footer: nil
        ))
    }

    @Test func loadingShowsHostAndPath() {
        let model = Self.model(nil, url: URL(string: "https://example.com/a/b?q=1")!)
        #expect(model == LinkPreviewCardModel(
            glyph: .page, heading: nil, title: "example.com/a/b", detail: nil, byline: nil, footer: nil
        ))
    }

    @Test func remoteHostAddsAFooter() {
        #expect(Self.model(Self.preview(.githubIssue, number: 42), hostName: "Studio").footer == "via Studio")
        #expect(Self.model(.unavailable, hostName: "Studio").footer == "via Studio")
        #expect(Self.model(nil, hostName: "Studio").footer == nil)
        #expect(Self.model(Self.preview(.githubIssue, number: 42), hostName: nil).footer == nil)
    }

    @Test func bylineDropsWhatIsMissing() {
        #expect(Self.model(Self.preview(.githubIssue, number: 42, author: nil, date: nil)).byline == nil)
        #expect(Self.model(Self.preview(.githubIssue, number: 42, author: "octo", date: nil)).byline == "octo")
        #expect(Self.model(Self.preview(.githubIssue, number: 42, author: nil)).byline == "3 days ago")
        #expect(Self.model(Self.preview(.githubIssue, number: 42, author: "")).byline == "3 days ago")
    }
}
