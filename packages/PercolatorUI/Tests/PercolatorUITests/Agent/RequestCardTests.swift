#if os(macOS)
import AppKit
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// #1442: request cards (tool approval, spawn plan, held message, question) are the card frame plus the needs-you band,
/// read from `\.transcriptStyle.requestCard`; the answered record and the limit banner take the plain card frame
/// (`\.transcriptStyle.card`). In-process hosting builds no AX tree: sizes stand in.
@MainActor @Suite(.timeLimit(.minutes(1))) struct RequestCardTests {
    static let width = 640.0
    static let extra: CGFloat = 10

    /// `style` with every card padding `extra` larger.
    static func padded(_ style: TranscriptStyle) -> TranscriptStyle {
        var padded = style
        padded.card.padding += extra
        padded.requestCard.card.padding += extra
        return padded
    }

    static func height(_ view: some View, style: TranscriptStyle) -> Double {
        let root = view.frame(width: width).environment(\.transcriptStyle, style)
        return Double(NSHostingController(rootView: root).sizeThatFits(in: CGSize(width: width, height: 100_000)).height)
    }

    /// How much taller `view` gets when the card padding grows by `extra`.
    static func paddingGrowth(_ view: some View, style: TranscriptStyle) -> Double {
        height(view, style: padded(style)) - height(view, style: style)
    }

    static let approval = PendingApprovalContent(
        kind: .tool, eyebrow: "Bash", question: "Allow this command?", body: "ls", denyTitle: "Deny", allowTitle: "Allow",
        cardID: "approval-card", allowID: "approval-allow", denyID: "approval-deny"
    )

    static func approvalCard(canAct: Bool = true) -> some View {
        PendingApprovalCard(content: approval, canAct: canAct, bindsShortcuts: false, deny: {}, allow: {})
    }

    /// The header, the request and the footer are each inset by the request card's padding above and below.
    @Test(arguments: [TranscriptStyle.mac, .touch]) func anApprovalReadsItsPaddingFromTheStyle(style: TranscriptStyle) {
        let growth = Self.paddingGrowth(Self.approvalCard(), style: style)
        #expect(abs(growth - 6 * Self.extra) < 1, "\(growth)")
    }

    /// The question card: header, each option row, Other and the footer, each inset by the padding.
    @Test func aQuestionReadsItsPaddingFromTheStyle() {
        let question = UserQuestion(question: "Which?", header: "Pick", options: [
            QuestionOption(label: "A", description: nil, preview: nil), QuestionOption(label: "B", description: nil, preview: nil),
        ], multiSelect: false)
        let request = PermissionRequest(id: "q", toolName: "AskUserQuestion", toolUseID: nil, input: .object([:]),
                                        description: nil, questions: [question])
        let card = QuestionBlock(request: request, draft: .constant(QuestionDraft(questions: [question])), isResponding: false,
                                 bindsShortcuts: false) { _ in }
        let growth = Self.paddingGrowth(card, style: .mac)
        #expect(abs(growth - 2 * 5 * Self.extra) < 1, "header, 2 options, Other, footer: \(growth)")
    }

    /// While pending the header carries the "Needs you" pill (a line of its own without an eyebrow);
    /// without it (a question, an answered record) it doesn't.
    @Test(arguments: [TranscriptStyle.mac, .touch]) func theNeedsYouPillShowsOnlyWhilePending(style: TranscriptStyle) {
        let pending = Self.height(PendingCardHeader(eyebrow: nil, text: "Allow?", needsYou: true), style: style)
        let answered = Self.height(PendingCardHeader(eyebrow: nil, text: "Allow?", needsYou: false), style: style)
        #expect(pending > answered + 10, "\(pending) vs \(answered)")
        #expect(abs(Self.paddingGrowth(PendingCardHeader(eyebrow: nil, text: "Allow?", needsYou: false), style: style)
            - 2 * Self.extra) < 1)
    }

    /// Touch: every request-card button is at least the 44 pt hit target; Mac: the button's own size.
    @Test func touchButtonsKeep44PointHitTargets() {
        let button = Button {} label: { PendingCardButtonLabel(title: Text(verbatim: "Deny")) }
            .buttonStyle(PendingCardButtonStyle()).fixedSize()
        func size(_ style: TranscriptStyle) -> CGSize {
            NSHostingController(rootView: button.environment(\.transcriptStyle, style))
                .sizeThatFits(in: CGSize(width: 1_000, height: 1_000))
        }
        let touch = size(.touch)
        #expect(touch.height >= 44 && touch.width >= 44, "\(touch)")
        #expect(size(.mac).height < 44)
    }

    /// The record (collapsed): its header on the band and its entries, each inset by the plain card padding.
    @Test func theRecordReadsThePlainCardPadding() throws {
        let (tool, record) = try PendingCardRenderTests.record(result: CardRowLayoutTests.answered.result)
        let growth = Self.paddingGrowth(QuestionRecordBlock(tool: tool, record: record), style: .mac)
        #expect(abs(growth - 4 * Self.extra) < 1, "\(growth)")
    }

    /// Options with previews: the pane beside them (past `previewBesideMinWidth`, a hairline between) is shorter than
    /// the pane below them.
    @Test func thePreviewPaneSitsBesideTheOptionsInAWideColumn() {
        let options = PendingCardRenderTests.questions[0].options
        func layout(_ width: Double) -> some View {
            QuestionOptionsLayout(width: width, hasPreviews: true, options: options, shownPreview: 0) {
                Color.red.frame(height: 40)
                Color.blue.frame(height: 40)
            }
            .frame(width: width)
        }
        let wide = QuestionDraft.previewBesideMinWidth + 10
        #expect(QuestionDraft.previewBeside(width: wide) && !QuestionDraft.previewBeside(width: 300))
        func height(_ width: Double) -> Double {
            Double(NSHostingController(rootView: layout(width).environment(\.transcriptStyle, .mac))
                .sizeThatFits(in: CGSize(width: width, height: 10_000)).height)
        }
        #expect(height(wide) < height(300), "beside \(height(wide)) vs below \(height(300))")
    }

    /// The limit banner is a plain card: inset by the card padding.
    @Test func theLimitBannerReadsThePlainCardPadding() {
        let banner = LimitBanner(limit: AgentLimit(kind: .session), accountName: nil, accountChoices: [], onSwitchAccount: nil,
                                 onOpenURL: { _ in })
        let growth = Self.paddingGrowth(banner, style: .mac)
        #expect(abs(growth - 2 * Self.extra) < 1, "\(growth)")
    }
}
#endif
