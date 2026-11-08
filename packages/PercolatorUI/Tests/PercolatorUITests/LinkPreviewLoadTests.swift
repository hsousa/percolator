import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@MainActor
@Suite(.timeLimit(.minutes(1))) struct LinkPreviewLoadTests {
    static let url = URL(string: "https://example.com/a")!
    static let hit = LinkPreviewCache.Outcome.preview(LinkPreview(
        url: url.absoluteString, kind: .generic, title: "Cached", fetchedAt: Date(timeIntervalSince1970: 0)
    ))
    static let answer = LinkPreviewCache.Outcome.preview(LinkPreview(
        url: url.absoluteString, kind: .generic, title: "Fetched", fetchedAt: Date(timeIntervalSince1970: 0)
    ))

    @Test func cachedHitEmitsItAndSkipsTheLookup() async {
        var emitted: [LinkPreviewCache.Outcome?] = []
        var lookups = 0
        await LinkPreviewLoad.load(
            Self.url, cached: { _ in Self.hit }, lookup: { _ in lookups += 1; return Self.answer },
            isWanted: { true }, emit: { emitted.append($0) }
        )
        #expect(emitted == [Self.hit])
        #expect(lookups == 0)
    }

    @Test func missShowsLoadingThenTheAnswer() async {
        var emitted: [LinkPreviewCache.Outcome?] = []
        var looked: [URL] = []
        await LinkPreviewLoad.load(
            Self.url, cached: { _ in nil }, lookup: { looked.append($0); return .unavailable },
            isWanted: { true }, emit: { emitted.append($0) }
        )
        #expect(emitted == [nil, .unavailable])
        #expect(looked == [Self.url])
    }

    @Test func answerAfterTheCardWentAwayIsIgnored() async {
        var emitted: [LinkPreviewCache.Outcome?] = []
        var wanted = true
        await LinkPreviewLoad.load(
            Self.url, cached: { _ in nil }, lookup: { _ in wanted = false; return Self.answer },
            isWanted: { wanted }, emit: { emitted.append($0) }
        )
        #expect(emitted == [nil])
    }

    @Test func answerAfterAnotherLinkReplacedItIsIgnored() async {
        var emitted: [LinkPreviewCache.Outcome?] = []
        var presented: URL? = Self.url
        await LinkPreviewLoad.load(
            Self.url, cached: { _ in nil }, lookup: { _ in presented = URL(string: "https://example.com/b"); return Self.answer },
            isWanted: { presented == Self.url }, emit: { emitted.append($0) }
        )
        #expect(emitted == [nil])
    }
}
