import Foundation
import PercolatorClient
import SwiftUI

/// How a session row's text is drawn: bold title while unread. Pure, so tested
/// without drawing.
struct SidebarRowStyle: Equatable {
    let titleWeight: Font.Weight

    init(content: SidebarRowContent) {
        titleWeight = content.glyph == .unread ? .bold : .regular
    }

    /// The header's `+` (new session) shows while the header is hovered or selected.
    static func showsNewSession(hovering: Bool, selected: Bool) -> Bool { hovering || selected }
}

/// When a row's elapsed time (tooltip, accessibility label) is re-read: once a second while a turn works (once a
/// minute in low-frequency mode); a single entry otherwise, so an idle or waiting row never re-renders on a timer
/// (and shows no elapsed time: `SidebarRowText` names it only while this ticks).
struct ElapsedSchedule: TimelineSchedule {
    let ticking: Bool

    /// Only a working turn ticks, and only it shows elapsed time.
    static func ticks(_ content: SidebarRowContent) -> Bool { content.glyph == .working && content.turnStartedAt != nil }

    func entries(from startDate: Date, mode: TimelineScheduleMode) -> AnyIterator<Date> {
        let step: TimeInterval = mode == .lowFrequency ? 60 : 1
        let ticking = ticking
        var next: Date? = startDate
        return AnyIterator {
            guard let current = next else { return nil }
            next = ticking ? current.addingTimeInterval(step) : nil
            return current
        }
    }
}
