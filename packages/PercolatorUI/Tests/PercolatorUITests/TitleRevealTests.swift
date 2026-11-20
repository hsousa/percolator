import Foundation
import Testing
@testable import PercolatorUI

/// #233: only an auto-rename (a pending name given) types in; everything else shows at once.
@Suite(.timeLimit(.minutes(1))) struct TitleRevealTests {
    typealias Reveal = TitleReveal<String>
    typealias Entry = Reveal.Entry

    static func pending(_ name: String = "New session") -> Entry { Entry(name: name, pending: true) }
    static func named(_ name: String) -> Entry { Entry(name: name, pending: false) }

    @Test func anAutoRenameTypesInACharacterAtATime() {
        var reveal = Reveal()
        reveal.observe(["s": Self.pending()], at: .zero)
        reveal.observe(["s": Self.named("Fix login")], at: .seconds(1))
        let start = Duration.seconds(1)
        #expect(reveal.shown("s", name: "Fix login", at: start) == "F")
        #expect(reveal.shown("s", name: "Fix login", at: start + .milliseconds(30)) == "Fi")
        #expect(reveal.shown("s", name: "Fix login", at: start + .milliseconds(95)) == "Fix ")
        #expect(reveal.isTyping(at: start + .milliseconds(200)))
        #expect(reveal.shown("s", name: "Fix login", at: start + .milliseconds(240)) == "Fix login")
        #expect(!reveal.isTyping(at: start + .milliseconds(240)))
        #expect(reveal.isTyping("s", at: start + .milliseconds(200)))
        #expect(!reveal.isTyping("s", at: start + .milliseconds(240)))
        #expect(!reveal.isTyping("other", at: start))
    }

    @Test func aLongNameTakesAtMostMaxDuration() {
        var reveal = Reveal()
        let name = String(repeating: "x", count: 100)
        reveal.observe(["s": Self.pending()], at: .zero)
        reveal.observe(["s": Self.named(name)], at: .zero)
        #expect(reveal.isTyping(at: .milliseconds(590)))
        #expect(reveal.shown("s", name: name, at: Reveal.maxDuration) == name)
        #expect(!reveal.isTyping(at: Reveal.maxDuration))
    }

    @Test func aManualRenameOrAFirstSightingShowsAtOnce() {
        var reveal = Reveal()
        reveal.observe(["s": Self.named("Old")], at: .zero)
        #expect(reveal.typing.isEmpty, "first seen")
        reveal.observe(["s": Self.named("New")], at: .seconds(1))
        #expect(reveal.typing.isEmpty, "a manual rename")
        #expect(reveal.shown("s", name: "New", at: .seconds(1)) == "New")
        // First seen already named after a pending name elsewhere: nothing to type.
        reveal.observe(["s": Self.named("New"), "t": Self.named("Other")], at: .seconds(2))
        #expect(reveal.typing.isEmpty)
    }

    @Test func aNameChangingMidTypingShowsTheNewNameAtOnce() {
        var reveal = Reveal()
        reveal.observe(["s": Self.pending()], at: .zero)
        reveal.observe(["s": Self.named("Fix login")], at: .zero)
        reveal.observe(["s": Self.named("Mine")], at: .milliseconds(30))
        #expect(reveal.typing.isEmpty)
        #expect(reveal.shown("s", name: "Mine", at: .milliseconds(30)) == "Mine")
    }

    @Test func aSecondAutoRenameTypesAgain() {
        var reveal = Reveal()
        reveal.observe(["s": Self.pending()], at: .zero)
        reveal.observe(["s": Self.named("First")], at: .zero)
        reveal.observe(["s": Self.pending("First")], at: .milliseconds(30))
        #expect(reveal.typing.isEmpty, "pending again: shown as is")
        reveal.observe(["s": Self.named("Second")], at: .seconds(1))
        #expect(reveal.shown("s", name: "Second", at: .seconds(1)) == "S")
    }

    @Test func aStaleNameShowsAsGiven() {
        var reveal = Reveal()
        reveal.observe(["s": Self.pending()], at: .zero)
        reveal.observe(["s": Self.named("Fix login")], at: .zero)
        #expect(reveal.shown("s", name: "Something else", at: .zero) == "Something else")
        #expect(reveal.shown("other", name: "Other", at: .zero) == "Other")
    }

    @Test func aSessionGoneIsForgotten() {
        var reveal = Reveal()
        reveal.observe(["s": Self.pending()], at: .zero)
        reveal.observe(["s": Self.named("Fix login")], at: .zero)
        reveal.observe([:], at: .milliseconds(10))
        #expect(reveal.typing.isEmpty)
        // Back with a name it never saw pending: at once.
        reveal.observe(["s": Self.named("Fix login")], at: .milliseconds(20))
        #expect(reveal.typing.isEmpty)
    }

    @Test func nextChangeIsTheSoonestCharacter() {
        var reveal = Reveal()
        reveal.observe(["s": Self.pending()], at: .zero)
        reveal.observe(["s": Self.named("Fix")], at: .zero)
        #expect(reveal.nextChange(at: .milliseconds(10)) == .milliseconds(20))
        #expect(reveal.nextChange(at: .milliseconds(60)) == nil, "done")
    }

    @Test func aOneCharacterNameNeverTypes() {
        var reveal = Reveal()
        reveal.observe(["s": Self.pending()], at: .zero)
        reveal.observe(["s": Self.named("X")], at: .zero)
        #expect(!reveal.isTyping(at: .zero))
        #expect(reveal.typing.isEmpty)
    }
}
