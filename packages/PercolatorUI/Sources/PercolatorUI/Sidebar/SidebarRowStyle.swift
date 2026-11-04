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

    /// Waiting (approval/question) and unread rows need the person: a selected one is ringed.
    public static func needsAttention(_ glyph: SidebarModel.GlyphState) -> Bool {
        switch glyph {
        case .waitingApproval, .waitingQuestion, .unread: true
        case .idle, .working, .limited, .stopped, .missing, .creating: false
        }
    }

    /// The selection ring: only an attention row, only while the window is active.
    public static func showsSelectionRing(needsAttention: Bool, appearsActive: Bool) -> Bool { needsAttention && appearsActive }

    /// The header's `+` (new session) shows while the header is hovered or selected.
    static func showsNewSession(hovering: Bool, selected: Bool) -> Bool { hovering || selected }
}

/// When a row's elapsed time (tooltip, accessibility label) is re-read: once a second while a turn works (once a
/// minute in low-frequency mode); every 30 s while the row has a build/test queue slot (its help names the slot's age);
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
        self.init(ticking: Self.ticks(content), hasSlot: content.slot != nil)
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
