#if os(macOS)
import AppKit
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// A queue row's job popover (#746): it follows the job's timeline (`slots.follow`) exactly while it shows.
@MainActor @Suite(.timeLimit(.minutes(1))) struct SlotJobPopoverTests {
    private typealias M = SlotJobWindowModelTests

    private func show(_ popover: SlotJobPopover) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: ContentWidth.slotJobPopover, height: 500), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: popover)
        return window
    }

    private func popover(registry: SlotTimelineRegistry?, source: FakeSlotTimelineSource) -> SlotJobPopover {
        SlotJobPopover(
            id: SlotJobWindowID(host: .local, jobID: M.job), registry: registry, source: { source }, onOpenWindow: {},
            onShowSession: {}, onOpenJob: { _ in }, onOpenReport: nil, sessionName: { _ in nil })
    }

    @Test func thePopoverFollowsItsJobWhileShownAndLetsGoWhenItCloses() async {
        let source = FakeSlotTimelineSource()
        source.setSnapshot(M.snapshot())
        let registry = M.registry(source, clock: ManualClock())
        let window = show(popover(registry: registry, source: source))
        while source.follows.isEmpty, !Task.isCancelled { await runMainLoop(for: 0.02) }
        #expect(source.follows == [M.job])
        // Closing the popover takes its view away: the lease goes and the daemon's follow with it.
        window.contentView = nil
        window.close()
        while source.unfollows.isEmpty, !Task.isCancelled { await runMainLoop(for: 0.02) }
        #expect(source.unfollows == [M.job])
        #expect(source.follows == [M.job], "closing followed again")
    }

    @Test func aGoneHostFollowsNothingAndStillDraws() async {
        let source = FakeSlotTimelineSource()
        let window = show(popover(registry: nil, source: source))
        await runMainLoop(for: 0.2)
        #expect(source.follows.isEmpty)
        #expect((window.contentView?.fittingSize.height ?? 0) >= SlotJobPopoverMetrics.height)
        window.close()
    }
}
#endif
