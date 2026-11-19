#if os(macOS)
import AppKit
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// #826: both usage popovers draw the pace headline and row hints, and ask their host to re-read the account's usage
/// once they show.
@MainActor @Suite(.timeLimit(.minutes(1))) struct UsagePopoverHostedTests {
    @MainActor final class Refreshes {
        var keys: [AccountID] = []
    }

    static let usage = AccountUsage(
        fiveHour: UsageWindow(utilization: 0.9, resetsAt: UsagePaceTests.now.addingTimeInterval(3600), durationMinutes: 300),
        sevenDay: UsagePaceTests.weekly(0.6), updatedAt: UsagePaceTests.now,
        modelWeekly: [ModelUsageWindow(name: "Opus", window: UsagePaceTests.weekly(0.6))])

    private func show(_ view: some View, refreshes: Refreshes) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: UsagePopover.width, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view.environment(\.usageRefresh, UsageRefreshAction { refreshes.keys.append($0) }))
        return window
    }

    @Test func theAccountPopoverDrawsThePaceAndRefreshesItsAccount() async {
        let rows = FooterAccounts.rows(
            accounts: [], usage: [Account.defaultID: Self.usage], providers: [FooterModelTests.claude],
            now: UsagePaceTests.now, locale: StatusBarModelTests.locale, timeZone: StatusBarModelTests.utc)
        guard let row = rows.first else { Issue.record("no row"); return }
        #expect(row.pace.headline?.kind == .atRisk)
        let refreshes = Refreshes()
        let window = show(AccountUsagePopover(row: row), refreshes: refreshes)
        while refreshes.keys.isEmpty, !Task.isCancelled { await runMainLoop(for: 0.02) }
        #expect(refreshes.keys == [Account.defaultID])
        #expect((window.contentView?.fittingSize.height ?? 0) > 0)
        window.close()
    }

    @Test func theSessionPopoverDrawsThePaceAndRefreshesTheSessionsAccount() async {
        let model = StatusBarModel(
            StatusBarModel.Input(
                agent: StatusBarModelTests.agent(), projectDefaults: nil, catalog: StatusBarModelTests.catalog, usage: Self.usage,
                accountName: "Work", limitActive: false, usageAccount: "work"),
            now: UsagePaceTests.now, locale: StatusBarModelTests.locale, timeZone: StatusBarModelTests.utc)
        #expect(model.usageAccount == "work")
        #expect(model.fiveHour?.atRisk == true)
        let refreshes = Refreshes()
        let window = show(UsagePopover(model: model), refreshes: refreshes)
        while refreshes.keys.isEmpty, !Task.isCancelled { await runMainLoop(for: 0.02) }
        #expect(refreshes.keys == ["work"])
        window.close()
    }

    @Test func eachKindHasItsSymbolAndTheDefaultActionDoesNothing() {
        #expect(UsagePaceHeadline.symbol(.onTrack) == "checkmark.circle")
        #expect(UsagePaceHeadline.symbol(.atRisk) == "exclamationmark.triangle.fill")
        #expect(UsagePaceHeadline.symbol(.reached) == "xmark.octagon.fill")
        UsageRefreshAction.none(Account.defaultID)
    }
}
#endif
