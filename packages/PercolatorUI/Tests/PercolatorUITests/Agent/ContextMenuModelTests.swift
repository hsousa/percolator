import Foundation
import Testing
@testable import PercolatorUI

@MainActor @Suite(.timeLimit(.minutes(1))) struct ContextMenuModelTests {
    private func make(
        lists: Bool = true, known: [String] = ["compact", "clear", "review"], canClear: Bool = true,
        disabled: ComposerDisabledReason? = nil, turn: Bool = false
    ) -> ContextMenuModel {
        .make(header: "68k of 200k used · 34%", providerListsCommands: lists, known: known, canClear: canClear,
              disabled: disabled, isTurnActive: turn)
    }

    @Test func claudeOffersBoth() {
        let menu = make()
        #expect(menu.compact == .init(title: "Compact", enabled: true))
        #expect(menu.clear == .init(title: "Clear", enabled: true))
        #expect(menu.header == "68k of 200k used · 34%")
    }

    @Test func codexOffersNewChatOnly() {
        let menu = make(lists: false, known: [])
        #expect(menu.compact == nil)
        #expect(menu.clear == .init(title: "New Chat", enabled: true))
    }

    @Test func aProviderWithNeitherCommandHasNoItems() {
        let menu = make(known: ["review"])
        #expect(menu.compact == nil)
        #expect(menu.clear == nil)
    }

    @Test func aListNotReportedYetOffersBoth() {
        let menu = make(known: [])
        #expect(menu.compact != nil)
        #expect(menu.clear != nil)
    }

    @Test func noClearHookHidesClear() { #expect(make(canClear: false).clear == nil) }

    @Test(arguments: [ComposerDisabledReason.terminal, .providerUnavailable])
    func watchOnlyDisablesBoth(reason: ComposerDisabledReason) {
        let menu = make(disabled: reason)
        #expect(menu.compact?.enabled == false)
        #expect(menu.clear?.enabled == false)
    }

    @Test func aRunningTurnDisablesClearButQueuesCompact() {
        let menu = make(turn: true)
        #expect(menu.compact?.enabled == true)
        #expect(menu.clear?.enabled == false)
    }

    @Test func aFailureShowsInTheToast() async {
        struct Boom: Error, LocalizedError { var errorDescription: String? { "boom" } }
        let toast = ActionToastModel()
        await toast.run { throw Boom() }
        #expect(toast.message == "boom")
        toast.dismiss()
        #expect(toast.message == nil)
        await toast.run {}
        #expect(toast.message == nil, "a success shows nothing")
    }

    @Test func aRefusedSendShowsItsReasonOrAGenericLine() async {
        let toast = ActionToastModel()
        await toast.runSend({ false }, failure: { "Not now." })
        #expect(toast.message == "Not now.")
        toast.dismiss()
        await toast.runSend({ false }, failure: { nil })
        #expect(toast.message == "The command didn't go through.")
        toast.dismiss()
        await toast.runSend({ true }, failure: { "unused" })
        #expect(toast.message == nil)
    }
}
