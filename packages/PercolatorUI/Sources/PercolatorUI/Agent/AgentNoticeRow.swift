import PercolatorProtocol
import SwiftUI

/// Pure wording and glyph choices for `AgentNoticeRow`.
enum AgentNoticeStyle {
    static func symbol(for level: AgentNoticeLevel) -> String {
        switch level {
        case .info: "info.circle"
        case .warning: "exclamationmark.circle.fill"
        case .error: "xmark.circle.fill"
        }
    }

    static func levelName(_ level: AgentNoticeLevel) -> String {
        switch level {
        case .info: String(localized: "Info", bundle: #bundle)
        case .warning: String(localized: "Warning", bundle: #bundle)
        case .error: String(localized: "Error", bundle: #bundle)
        }
    }

    /// The level first, so VoiceOver says what kind of line it is before reading it.
    static func accessibilityLabel(for notice: AgentNotice) -> String {
        String(localized: "\(levelName(notice.level)): \(notice.text)", bundle: #bundle)
    }
}

/// A provider's informational line (Claude `system/informational`, Codex warnings): a quiet glyph and the text.
struct AgentNoticeRow: View {
    let notice: AgentNotice

    var body: some View {
        if let landing = notice.landing, let card = LandingCard(landing) {
            LandingCardView(card: card, landing: landing)
        } else {
            line
        }
    }

    private var line: some View {
        LineStack(alignment: .top) {
            RowIcon(symbol: AgentNoticeStyle.symbol(for: notice.level), style: glyphStyle)
        } content: {
            Text(verbatim: notice.text)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .font(TranscriptType.prose)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: AgentNoticeStyle.accessibilityLabel(for: notice)))
        .accessibilityAddTraits(.isStaticText)
        .accessibilityIdentifier("agent-notice")
    }

    private var glyphStyle: AnyShapeStyle {
        switch notice.level {
        case .info: AnyShapeStyle(.secondary)
        case .warning: AnyShapeStyle(Color.statusWaiting)
        case .error: AnyShapeStyle(Color.statusError)
        }
    }
}
