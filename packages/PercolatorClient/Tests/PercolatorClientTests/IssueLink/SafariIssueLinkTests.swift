#if os(macOS)
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorClient

/// The Safari extension's native half (#1710): a request waits for news, and only for news.
@Suite(.timeLimit(.minutes(1))) struct SafariIssueLinkTests {
    typealias Rig = IssueLinkRelayTests.Rig
    static let item = IssueLinkRelayTests.item
    static let address = IssueLinkRelayTests.address
    static let working = IssueLinkReply(id: 1, state: section("Working"), link: "percolator-dev://session?id=a:s")

    static func section(_ status: String) -> IssueSection {
        var section = IssueSection(item, in: nil, among: [])
        section.session = .init(name: "Reorder rows", status: status)
        return section
    }

    static func link(_ rig: Rig) -> SafariIssueLink {
        SafariIssueLink(scheme: "percolator-dev", clock: rig.clock, dial: rig.dial)
    }

    static func question(_ client: String = "a", knowing reply: IssueLinkReply? = nil, url: String = address) -> SafariIssueLink.Question {
        .init(client: client, version: "27.1", asks: [.init(id: 1, url: url, state: reply?.state, link: reply?.link)])
    }

    @Test func theAppIsAskedAndANewAnswerEndsTheWait() async throws {
        let rig = Rig(), link = Self.link(rig), app = rig.open()
        let asked = Task { await link.answer(Self.question(knowing: Self.working)) }
        #expect(try await IssueLinkRelayTests.requests(2, at: app) == [.hello(version: "27.1", browser: "safari"), .ask(id: 1, item: Self.item)])
        try await app.send(IssueLinkRelayTests.frame(IssueLinkReply(welcome: true)))
        // What the scripts know already is no news.
        try await app.send(IssueLinkRelayTests.frame(Self.working))
        let waiting = IssueLinkReply(id: 1, state: Self.section("Waiting for you"), link: Self.working.link)
        try await app.send(IssueLinkRelayTests.frame(waiting))
        #expect(await asked.value == .init(answers: [waiting]))
        // The connection ends with the request.
        for try await _ in app.frames { Issue.record("asked again") }
    }

    @Test func withoutNewsTheWaitEndsEmpty() async throws {
        let rig = Rig(), link = Self.link(rig), app = rig.open()
        let asked = Task { await link.answer(Self.question(knowing: Self.working)) }
        _ = try await IssueLinkRelayTests.requests(2, at: app)
        try await app.send(IssueLinkRelayTests.frame(Self.working))
        await rig.clock.waitForSleepers()
        rig.clock.advance(by: SafariIssueLink.patience)
        #expect(await asked.value == .init())
    }

    @Test func aClosedAppIsSaidOnceAndItsReturnIsNews() async throws {
        let rig = Rig(), link = Self.link(rig)
        let closed = IssueLinkReply.closed(id: 1, item: Self.item, scheme: "percolator-dev")
        #expect(await link.answer(Self.question()) == .init(answers: [closed]))
        let asked = Task { await link.answer(Self.question(knowing: closed)) }
        await rig.clock.waitForSleepers(2)
        let app = rig.open()
        rig.clock.advance(by: IssueLinkRelay.retry)
        _ = try await IssueLinkRelayTests.requests(2, at: app)
        try await app.send(IssueLinkRelayTests.frame(Self.working))
        #expect(await asked.value == .init(answers: [Self.working]))
    }

    @Test func aNewerRequestOfTheSameScriptsEndsTheOlderOneOnly() async throws {
        let rig = Rig(), link = Self.link(rig), first = rig.open()
        let old = Task { await link.answer(Self.question("a")) }
        _ = try await IssueLinkRelayTests.requests(2, at: first)
        let second = rig.open()
        let other = Task { await link.answer(Self.question("b")) }
        _ = try await IssueLinkRelayTests.requests(2, at: second)
        let third = rig.open()
        let new = Task { await link.answer(Self.question("a")) }
        #expect(await old.value == .init())
        _ = try await IssueLinkRelayTests.requests(2, at: third)
        for app in [second, third] { try await app.send(IssueLinkRelayTests.frame(Self.working)) }
        #expect(await other.value == .init(answers: [Self.working]))
        #expect(await new.value == .init(answers: [Self.working]))
    }

    @Test func anAppThatRefusesIsSaidSo() async throws {
        let rig = Rig(), link = Self.link(rig), app = rig.open()
        let asked = Task { await link.answer(Self.question()) }
        _ = try await IssueLinkRelayTests.requests(2, at: app)
        app.cancel()
        #expect(await asked.value == .init(refused: true))
    }

    @Test(arguments: ["", "[]", #"{"client":"a"}"#, #"{"client":"a","version":"1","asks":[{"id":0,"url":"x"}]}"#])
    func whatIsNoRequestIsRefusedWithoutAskingTheApp(_ message: String) async throws {
        let answer = await Self.link(Rig()).answer(Data(message.utf8))
        #expect(try JSONDecoder().decode(SafariIssueLink.Answer.self, from: answer) == .init(refused: true))
    }

    @Test func aProcessWithoutTheAppGroupHasNoSocket() { #expect(SafariIssueLink.socket() == nil) }
}
#endif
