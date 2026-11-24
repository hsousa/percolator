#if os(macOS)
import AppKit
import SwiftUI
import Testing

@testable import PercolatorUI

/// The field's anchor rect (#280): where the slash popover's token `/` is, in the scroll view's top-left coordinates, and
/// the representable's coordinator reporting it.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct ComposerAnchorTests {
    private func rect(_ stand: ComposerBehaviourStand, _ offset: Int) throws -> CGRect {
        try #require(stand.field.anchorRect(forModelOffset: offset))
    }

    @Test func xGrowsWithTheTextBeforeTheSlash() throws {
        let alone = ComposerBehaviourStand("/c")
        defer { alone.close() }
        let after = ComposerBehaviourStand("hello world /c")
        defer { after.close() }
        let first = try rect(alone, 0)
        let later = try rect(after, 12)
        #expect(abs(first.minX - ComposerNSTextView.lineFragmentPadding) < 1, "a leading `/` sits at the text's start")
        #expect(first.minY == ComposerNSTextView.verticalInset, "the first line's top is the field's top inset")
        #expect(first.height > 10)
        #expect(later.minX > first.minX + 40, "the `/` after `hello world ` is well right of the field's edge")
        #expect(later.minY == first.minY, "same line")
        #expect(later.height == first.height)
    }

    @Test func aWrappedTokenIsOnALowerLine() throws {
        let stand = ComposerBehaviourStand("alpha beta gamma delta epsilon /c", width: 120)
        defer { stand.close() }
        stand.scroll.layoutSubtreeIfNeeded()
        let start = try rect(stand, 0)
        let slash = try rect(stand, 31)
        #expect(slash.minY >= start.maxY - 0.5, "wrapped to a line below the first")
        #expect(slash.maxX <= 120, "within the narrow field")
    }

    @Test func scrollingTheFieldMovesTheRectByTheScrollOffset() throws {
        let twelve = (1...12).map { "line \($0)" }.joined(separator: "\n") + " /c"
        let stand = ComposerBehaviourStand(twelve)
        defer { stand.close() }
        stand.scroll.frame.size.height = stand.height
        stand.scroll.layoutSubtreeIfNeeded()
        let offset = twelve.utf16.count - 2
        let before = try rect(stand, offset)
        #expect(before.minY > stand.scroll.bounds.height, "the last line starts below the 8 visible lines")
        stand.scroll.contentView.scroll(to: NSPoint(x: 0, y: 40))
        stand.scroll.reflectScrolledClipView(stand.scroll.contentView)
        let after = try rect(stand, offset)
        #expect(abs((before.minY - after.minY) - 40) < 0.5, "scrolled 40pt: the rect rises 40pt")
        #expect(after.minX == before.minX)
    }

    @Test func aChipBeforeTheSlashMapsModelToDisplayOffsets() throws {
        let stand = ComposerBehaviourStand("[Image #1] /c")
        defer { stand.close() }
        #expect(stand.field.string == "\u{FFFC} /c")
        let chip = try rect(stand, 0)
        let space = try rect(stand, 10)
        let slash = try rect(stand, 11)
        #expect(space.minX > chip.minX + 10, "the space after the chip sits past the chip's width")
        #expect(slash.minX > space.minX, "the `/` (model 11 = display 2) after the space")
        #expect(try rect(stand, 5).minX == chip.minX, "an offset inside the token is its chip")
    }

    @Test func aStaleOrOutOfRangeOffsetIsNilAndTheEndIsTheCaret() throws {
        let stand = ComposerBehaviourStand("ab /c")
        defer { stand.close() }
        #expect(stand.field.anchorRect(forModelOffset: -1) == nil)
        #expect(stand.field.anchorRect(forModelOffset: 6) == nil)
        #expect(stand.field.anchorRect(forModelOffset: Int.max) == nil)
        #expect(stand.field.anchorRect(forModelOffset: 5) != nil, "the end of the text: the caret's spot")
        stand.step { stand.field.setModelText("") }
        #expect(stand.field.anchorRect(forModelOffset: 3) == nil, "an offset from text since removed")
        #expect(stand.field.anchorRect(forModelOffset: 0) != nil, "empty text: its start")
    }

    @Test func noWindowGivesNil() {
        let stand = ComposerBehaviourStand("ab /c", inWindow: false)
        defer { stand.close() }
        #expect(stand.field.anchorRect(forModelOffset: 3) == nil)
    }

    // MARK: Coordinator reporting

    @MainActor final class Reports {
        var anchors: [ComposerAnchor?] = []
        var last: ComposerAnchor? { anchors.last ?? nil }
    }

    private func view(_ text: String, anchor: Int?, reports: Reports) -> ComposerTextView {
        ComposerTextView(
            text: .constant(text), selection: .constant(.end(of: text)), placeholder: "", isDisabled: false, chipStyles: [:],
            focus: .constant(false), onSubmit: {}, onKey: { _ in false }, anchorOffset: anchor,
            onAnchor: { reports.anchors.append($0) })
    }

    private func coordinator(for stand: ComposerBehaviourStand) -> ComposerTextView.Coordinator {
        let coordinator = ComposerTextView.Coordinator()
        coordinator.field = stand.field
        stand.field.delegate = coordinator
        coordinator.observeGeometry(of: stand.scroll, field: stand.field)
        return coordinator
    }

    /// Runs the coordinator's scheduled report, if any (deterministic: no sleeping).
    private func settle(_ coordinator: ComposerTextView.Coordinator) async {
        while let task = coordinator.anchorTask { await task.value }
    }

    @Test func theCoordinatorReportsAfterTheUpdatePassAndOnlyChanges() async throws {
        let text = "hello /c"
        let stand = ComposerBehaviourStand(text)
        defer { stand.close() }
        let reports = Reports()
        let coordinator = coordinator(for: stand)

        coordinator.update(from: view(text, anchor: nil, reports: reports))
        #expect(coordinator.anchorTask == nil, "nothing to follow, nothing reported: nothing scheduled")
        #expect(reports.anchors.isEmpty, "no report, not even nil")

        coordinator.update(from: view(text, anchor: 6, reports: reports))
        #expect(reports.anchors.isEmpty, "never during the update pass")
        #expect(coordinator.anchorTask != nil)
        await settle(coordinator)
        let first = try #require(reports.last)
        #expect(first.offset == 6)
        #expect(first.prefix == Array("hello ".utf16))
        #expect(first.rect == stand.field.anchorRect(forModelOffset: 6))
        #expect(SlashAnchorRules.anchor(for: first, offset: 6, in: text) == .at(try #require(first.rect)))

        coordinator.update(from: view(text, anchor: 6, reports: reports))
        await settle(coordinator)
        #expect(reports.anchors.count == 1, "an unchanged measurement isn't reported again")

        coordinator.update(from: view(text, anchor: 0, reports: reports))
        await settle(coordinator)
        #expect(reports.anchors.count == 2)
        #expect(reports.last?.offset == 0)
        #expect((reports.last?.rect?.minX ?? .infinity) < (first.rect?.minX ?? 0), "another offset: a new rect")

        coordinator.update(from: view(text, anchor: nil, reports: reports))
        await settle(coordinator)
        #expect(reports.anchors.count == 3)
        #expect(reports.anchors.last == .some(nil), "nil once there is nothing to follow")
        coordinator.update(from: view(text, anchor: nil, reports: reports))
        #expect(coordinator.anchorTask == nil)
        #expect(reports.anchors.count == 3)
    }

    @Test func theCoordinatorReportsWhenTheFieldScrollsOrResizes() async throws {
        let text = (1...12).map { "line \($0)" }.joined(separator: "\n") + " /c"
        let stand = ComposerBehaviourStand(text)
        defer { stand.close() }
        stand.scroll.frame.size.height = stand.height
        stand.scroll.layoutSubtreeIfNeeded()
        let reports = Reports()
        let coordinator = coordinator(for: stand)
        let offset = text.utf16.count - 2
        coordinator.update(from: view(text, anchor: offset, reports: reports))
        await settle(coordinator)
        let start = try #require(reports.last?.rect)

        stand.scroll.contentView.scroll(to: NSPoint(x: 0, y: 40))
        stand.scroll.reflectScrolledClipView(stand.scroll.contentView)
        #expect(coordinator.anchorTask != nil, "the clip view's bounds change schedules a report")
        await settle(coordinator)
        #expect(reports.anchors.count == 2)
        let scrolled = try #require(reports.last?.rect)
        #expect(abs((start.minY - scrolled.minY) - 40) < 0.5)

        stand.scroll.frame.size.width = 40
        stand.scroll.layoutSubtreeIfNeeded()
        #expect(coordinator.anchorTask != nil, "the field's frame change schedules a report")
        await settle(coordinator)
        #expect(reports.anchors.count == 3, "a narrower field rewraps: reported again")
    }

    /// An edit ahead of the token is measured at the offset the view last asked for, against the new text: the report
    /// carries that text, so the composer ignores it (stale for both the old and the new token) until the view asks for
    /// the new offset.
    @Test func aReportMeasuredAfterAnEditAheadOfTheTokenIsIgnoredUntilTheNewOffsetIsMeasured() async throws {
        let text = "ab /c"
        let stand = ComposerBehaviourStand(text)
        defer { stand.close() }
        let reports = Reports()
        let coordinator = coordinator(for: stand)
        coordinator.update(from: view(text, anchor: 3, reports: reports))
        await settle(coordinator)
        let before = try #require(reports.last)
        #expect(SlashAnchorRules.anchor(for: before, offset: 3, in: text) == .at(try #require(before.rect)))

        stand.window.makeFirstResponder(stand.field)
        stand.field.setSelectedRange(NSRange(location: 0, length: 0))
        stand.field.insertText("WWW", replacementRange: NSRange(location: NSNotFound, length: 0))
        let edited = "WWWab /c"
        #expect(coordinator.anchorTask != nil, "the edit schedules a report")
        await settle(coordinator)
        let stale = try #require(reports.last)
        #expect(stale.offset == 3, "still the offset the view asked for")
        #expect(SlashAnchorRules.anchor(for: stale, offset: 6, in: edited) == .pending, "not the new token's")
        #expect(SlashAnchorRules.anchor(for: stale, offset: 3, in: text) == .pending, "nor the old text's")

        coordinator.update(from: view(edited, anchor: 6, reports: reports))
        await settle(coordinator)
        let fresh = try #require(reports.last)
        let rect = try #require(fresh.rect)
        #expect(SlashAnchorRules.anchor(for: fresh, offset: 6, in: edited) == .at(rect))
        #expect(rect.minX > (before.rect?.minX ?? .infinity), "the `/` moved right with the text typed before it")
    }
}
#endif
