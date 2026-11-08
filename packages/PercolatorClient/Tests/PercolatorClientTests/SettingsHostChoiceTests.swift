import Testing
@testable import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct SettingsHostChoiceTests {
    static let a = HostRef.remote("h-a")
    static let b = HostRef.remote("h-b")

    @Test func rememberedKnownWins() {
        #expect(SettingsHostChoice.resolve(remembered: Self.a, selected: Self.b, known: [Self.a, Self.b]) == Self.a)
    }

    @Test func rememberedRemovedFallsBackToSelected() {
        #expect(SettingsHostChoice.resolve(remembered: Self.a, selected: Self.b, known: [Self.b]) == Self.b)
    }

    @Test func selectedUnknownFallsBackToThisMac() {
        #expect(SettingsHostChoice.resolve(remembered: Self.a, selected: Self.b, known: [.remote("h-c")]) == nil)
    }

    @Test func rememberedNilUsesSelected() {
        #expect(SettingsHostChoice.resolve(remembered: nil, selected: Self.b, known: [Self.a, Self.b]) == Self.b)
    }

    @Test func rememberedLocalNormalizesToNilEvenWithSelected() {
        #expect(SettingsHostChoice.resolve(remembered: .local, selected: Self.b, known: [Self.b]) == nil)
    }

    @Test func selectedLocalNormalizesToNil() {
        #expect(SettingsHostChoice.resolve(remembered: nil, selected: .local, known: [Self.a]) == nil)
    }

    @Test func emptyKnownIsNil() {
        #expect(SettingsHostChoice.resolve(remembered: Self.a, selected: Self.b, known: []) == nil)
    }

    @Test func duplicatesInKnownAreHarmless() {
        #expect(SettingsHostChoice.resolve(remembered: Self.a, selected: nil, known: [Self.a, Self.a, Self.b]) == Self.a)
    }

    @Test func knownContainingLocalIsIgnored() {
        #expect(SettingsHostChoice.resolve(remembered: Self.a, selected: .local, known: [.local]) == nil)
    }
}
