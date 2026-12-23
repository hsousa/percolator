import Testing
@testable import Percolator_Dev

@Suite(.timeLimit(.minutes(1))) struct TabCloseRevealTests {
    @Test func onlyTheTintedTabShowsItOnHover() {
        var reveal = TabCloseReveal()
        #expect(!reveal.showsClose(isTinted: true))
        reveal.hovered(true)
        #expect(reveal.showsClose(isTinted: true))
        #expect(!reveal.showsClose(isTinted: false))
    }

    @Test func commandShowsItOnAnyTabUnderThePointer() {
        var reveal = TabCloseReveal()
        reveal.isCommandDown = true
        #expect(!reveal.showsClose(isTinted: false), "not under the pointer")
        reveal.hovered(true)
        #expect(reveal.showsClose(isTinted: false))
        reveal.isCommandDown = false
        #expect(!reveal.showsClose(isTinted: false))
    }

    @Test func aClickThatSelectsOnTheIconKeepsItUntilThePointerLeavesIt() {
        var reveal = TabCloseReveal()
        reveal.hovered(true)
        reveal.overIcon(true)
        reveal.tintChanged(isTinted: true)
        #expect(!reveal.showsClose(isTinted: true))
        #expect(reveal.click(isTinted: true, isCommandDown: false, isRepeat: false) == .ignore)
        reveal.isCommandDown = true
        #expect(reveal.showsClose(isTinted: true), "⌘ closes regardless")
        reveal.isCommandDown = false
        reveal.overIcon(false)
        #expect(reveal.showsClose(isTinted: true))
    }

    @Test func aTabSelectedByItsTitleShowsItAtOnce() {
        var reveal = TabCloseReveal()
        reveal.hovered(true)
        reveal.tintChanged(isTinted: true)
        #expect(reveal.showsClose(isTinted: true))
    }

    @Test func aDoubleClickClosesOneTabUnlessCommandIsHeld() {
        let reveal = TabCloseReveal()
        #expect(reveal.click(isTinted: true, isCommandDown: false, isRepeat: false) == .close)
        #expect(reveal.click(isTinted: true, isCommandDown: false, isRepeat: true) == .ignore)
        #expect(reveal.click(isTinted: false, isCommandDown: true, isRepeat: true) == .close)
    }

    @Test func aClickAfterAMissedCommandReleaseSelects() {
        var reveal = TabCloseReveal()
        reveal.hovered(true)
        reveal.isCommandDown = true
        #expect(reveal.click(isTinted: false, isCommandDown: false, isRepeat: false) == .select)
    }
}
