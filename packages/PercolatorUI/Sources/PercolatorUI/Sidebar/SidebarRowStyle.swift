import Foundation
import PercolatorClient
import SwiftUI

/// How a session row's text is drawn: bold title while unread. Pure, so tested
/// without drawing.
public struct SidebarRowStyle: Equatable {
    let titleWeight: Font.Weight

    init(content: SidebarRowContent) {
        titleWeight = content.glyph == .unread ? .bold : .regular
    }

    /// Waiting (approval/question), unread, blocked, failed and hand-off rows need the person: a selected one is ringed.
    public static func needsAttention(_ glyph: SidebarModel.GlyphState) -> Bool {
        switch glyph {
        case .waitingApproval, .waitingQuestion, .unread, .blocked, .failed, .handoff: true
        case .idle, .working, .limited, .stopped, .missing, .creating, .background, .building, .queued, .mergeQueued, .merging, .done: false
        }
    }

    /// The selection ring: only an attention row, only while the window is active.
    public static func showsSelectionRing(needsAttention: Bool, appearsActive: Bool) -> Bool { needsAttention && appearsActive }

    /// What a row's title line shows after the title, in order.
    enum TrailingItem: Equatable { case parentMarker, childrenRollup, childrenToggle }

    /// A session row: parent marker, then the children rollup and disclosure (its glyph is at the tree, #589). Build and
    /// task activity is the leading glyph (`SidebarRowContent.displayGlyph`, #924), its details are in the tooltip.
    static func trailingItems(_ content: SidebarRowContent) -> [TrailingItem] {
        var items: [TrailingItem] = []
        if content.crossProjectParent != nil { items.append(.parentMarker) }
        // A parent (#704): the collapsed rollup, then the disclosure.
        if content.childrenCollapsed, content.hasChildren { items.append(.childrenRollup) }
        if content.hasChildren { items.append(.childrenToggle) }
        return items
    }

    /// The header's `+` (new session) shows while the header is hovered or selected; `always` (touch, no hover: #1083).
    static func showsNewSession(hovering: Bool, selected: Bool, always: Bool = false) -> Bool { always || hovering || selected }
}

/// When a row's elapsed time (tooltip, accessibility label) is re-read: once a second while a turn works (once a
/// minute in low-frequency mode); every 30 s while the row has a build/test queue slot or its work is being landed (its help names the time);
/// a single entry otherwise, so an idle or waiting row never re-renders on a timer (and shows no elapsed time:
/// `SidebarRowText` names it only while a turn ticks).
struct ElapsedSchedule: TimelineSchedule, Equatable {
    let ticking: Bool
    let hasSlot: Bool

    init(ticking: Bool, hasSlot: Bool = false) {
        self.ticking = ticking
        self.hasSlot = hasSlot
    }

    init(_ content: SidebarRowContent) {
        self.init(ticking: Self.ticks(content), hasSlot: content.slot != nil || content.landing?.isRunning == true)
    }

    /// Only a working turn ticks, and only it shows elapsed time.
    static func ticks(_ content: SidebarRowContent) -> Bool { content.glyph == .working && content.turnStartedAt != nil }

    func entries(from startDate: Date, mode: TimelineScheduleMode) -> AnyIterator<Date> {
        let step: TimeInterval? = ticking ? (mode == .lowFrequency ? 60 : 1) : hasSlot ? 30 : nil
        var next: Date? = startDate
        return AnyIterator {
            guard let current = next else { return nil }
            next = step.map { current.addingTimeInterval($0) }
            return current
        }
    }
}
