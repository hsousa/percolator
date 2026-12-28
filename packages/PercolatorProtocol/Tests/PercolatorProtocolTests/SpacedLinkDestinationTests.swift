import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct SpacedLinkDestinationTests {
    @Test(arguments: [
        ("![a](/t/a b.png)", ["/t/a b.png"]),
        (#"[a]( /t/a b.md "A title" )"#, ["/t/a b.md"]),
        ("[a](/t/a b.md 'A title')", ["/t/a b.md"]),
        (#"[a](/t/Shot\ \(1\) (2).png)"#, ["/t/Shot (1) (2).png"]),
        ("[a](/t/é b.md) [c](/t/c d.md)", ["/t/é b.md", "/t/c d.md"]),
        ("[a](/t/a.md) [b](</t/a b.md>) [c](/t/a%20b.md)", []),
        (#"[a](/t/a.md "a title")"#, []),
        ("[a](/t/é.md)", []),
        ("[a](/t/a\nb c.md) [b](/t/a b", []),
        ("](", []),
    ])
    func destinations(text: String, expected: [String]) {
        #expect(SpacedLinkDestination.all(in: text).map(\.destination) == expected)
    }

    @Test func theRangeIsWhatStandsBetweenTheParentheses() throws {
        let text = "é [a](/t/a b.md)"
        let range = try #require(SpacedLinkDestination.all(in: text).first).range
        #expect(String(decoding: Array(text.utf8)[range], as: UTF8.self) == "/t/a b.md")
    }
}
