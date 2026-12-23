#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import PercolatorUI

/// What a notice place lays out (#1513). Hosting builds no accessibility tree: ids and clicks are the app UI tests'.
@MainActor @Suite(.timeLimit(.minutes(1))) struct NoticeStackHostedTests {
    private func height(_ notices: [Notice], width: CGFloat = 700, hidden: Bool = false) -> CGFloat {
        NSHostingController(rootView: NoticeStack(notices.map { NoticeItem($0) }).environment(\.hidesHostNotices, hidden))
            .sizeThatFits(in: CGSize(width: width, height: 10_000)).height
    }

    private let trust = Notice(.trust, .warning, title: "Commands", actions: [.init(id: "a", title: "Review commands…"), .init(id: "b", title: "Something else")])
    private let run = Notice(.vmScreenRun, .info, title: "A UI test ran")

    @Test func noNoticeTakesNoSpace() {
        #expect(height([]) == 0)
    }

    @Test func severalTakeTheHeightOfOne() {
        #expect(height([trust]) > 0)
        #expect(height([trust, run]) == height([trust]))
    }

    /// Buttons coming and going don't move what lies below.
    @Test func buttonsDontChangeTheHeight() {
        #expect(height([run]) == height([trust]))
    }

    /// Too narrow for the words beside the buttons: the buttons go below, nothing is cut.
    @Test func aNarrowPlacePutsTheButtonsBelow() {
        #expect(height([trust], width: 320) > height([trust], width: 700) + 15)
    }

    /// More buttons than a line holds wrap onto the next: none is cut off.
    @Test func manyButtonsWrapInANarrowPlace() {
        var many = trust
        many.actions = (0..<6).map { .init(id: "\($0)", title: "Something else") }
        #expect(height([many], width: 320) > height([trust], width: 320) + 15)
        let size = NSHostingController(rootView: NoticeStack([NoticeItem(many)])).sizeThatFits(in: CGSize(width: 320, height: 10_000))
        #expect(size.width <= 320)
    }

    /// AppKit asks for a window's least size with no width: wrapped at every letter, the words made the window taller than
    /// the screen.
    @Test func itsLeastSizeIsNotATallColumn() {
        let wordy = Notice(.connection, .warning, title: Array(repeating: "The daemon is a different version.", count: 4).joined(separator: " "),
                           actions: [.init(id: "a", title: "Replace")])
        #expect(height([wordy], width: 0) == height([wordy], width: NoticeMetrics.leastWidth + Spacing.m * 2))
        #expect(height([wordy], width: 0) < 400)
    }

    @Test func wordsFromOutsideAreCut() {
        let long = Array(repeating: "A long failure from a program.", count: 60).joined(separator: " ")
        let cut = Notice(.panelRun, .error, title: long, titleLines: 2)
        #expect(height([cut]) < height([Notice(.panelRun, .error, title: long)]) / 2)
        #expect(cut.titleHelp == long)
    }

    @Test func anUnreachableHostsRegionsShowNone() {
        #expect(height([trust], hidden: true) == 0)
    }

    @Test func progressTakesNoSpaceBeforeItLasts() {
        #expect(height([Notice(.connection, .info, title: "Reconnecting…", showsProgress: true)]) == 0)
    }
}
#endif
