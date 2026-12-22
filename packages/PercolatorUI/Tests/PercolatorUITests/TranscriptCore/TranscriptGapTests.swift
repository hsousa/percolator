import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// The ONE spacing rule between transcript rows (#1338): a table over row kinds, the same on both apps.
@Suite(.timeLimit(.minutes(1))) struct TranscriptGapTests {
    typealias Kind = TranscriptGap.Kind

    static let prompt = TranscriptRow.prompt(UserMessage(id: "p", text: "Hi", parentToolUseID: nil))
    static let reply = TranscriptRow.text(id: "r", text: "Done.", isStreaming: false)
    static let tool = TranscriptRow.tool(ToolRow(id: "t", name: "Bash", input: .object([:]), result: nil, children: []))
    static let thought = TranscriptRow.thinking(id: "th", text: "Hmm", isStreaming: false)
    static let activity = TranscriptRow.activity(TurnActivity(status: .thinking, startedAt: nil))
    static let footer = TranscriptRow.turn(id: "f", TurnResult(isError: false, subtype: "success", text: nil, durationMs: 60_000,
                                                              costUSD: nil))
    static var question: TranscriptRow {
        let result = ToolResult(toolUseID: "q", content: "answered", isError: false, truncated: false,
                                questionAnswers: [QuestionAnswer(question: "Layout?", answer: "Stacked")])
        return .tool(ToolRow(id: "q", name: "AskUserQuestion", input: AnsweredQuestionsTests.input, result: result, children: []))
    }

    @Test func rowsMapToTheirKinds() {
        #expect(TranscriptGap.kind(of: Self.prompt) == .prompt)
        #expect(TranscriptGap.kind(of: Self.reply) == .prose)
        #expect(TranscriptGap.kind(of: Self.tool) == .work)
        #expect(TranscriptGap.kind(of: Self.thought) == .work)
        #expect(TranscriptGap.kind(of: Self.activity) == .work)
        #expect(TranscriptGap.kind(of: .activity(TurnActivity(status: .compacting, startedAt: nil))) == .card)
        #expect(TranscriptGap.kind(of: Self.question) == .card)
        #expect(TranscriptGap.kind(of: Self.footer) == .footer)
        // #1508: a fold is as far from work as from a reply, so opening it never moves what is under it by a few points.
        let fold = TurnFold(promptID: "u", anchorID: "u", isWoken: false, isLive: false, isExpanded: true,
                            startedAt: nil, result: nil, at: nil, steps: 2,
                            changes: nil, failed: 0)
        #expect(TranscriptGap.kind(of: .turnFold(fold)) == .summary)
        #expect(TranscriptGap.between(.turnFold(fold), Self.tool) == TranscriptGap.message)
        #expect(TranscriptGap.between(.turnFold(fold), Self.reply) == TranscriptGap.message)
        #expect(TranscriptGap.kind(of: .agentNotice(id: "n", AgentNotice(level: .info, text: "x"))) == .card)
    }

    /// 24 wherever a prompt, reply or turn fold meets anything; 6 between work lines; 12 for the rest.
    @Test func theTable() {
        let all: [Kind] = [.prompt, .prose, .work, .card, .footer, .summary]
        for above in all {
            for below in all {
                let expected: Double = if [.prompt, .prose, .summary].contains(above) || [.prompt, .prose, .summary].contains(below) {
                    24
                } else if above == .work, below == .work {
                    6
                } else {
                    12
                }
                #expect(TranscriptGap.between(above, below) == expected, "\(above) → \(below)")
            }
        }
        #expect(TranscriptGap.top == 16)
        #expect(TranscriptGap.bottom == 24)
    }

    /// A message's strip floats in the gap under it: every gap under a prompt or reply, and the end, holds it.
    @Test func everyGapUnderAMessageHoldsItsStrip() {
        for above: Kind in [.prompt, .prose] {
            for below: Kind in [.prompt, .prose, .work, .card, .footer] {
                #expect(TranscriptGap.between(above, below) >= MessageActions.stripHeight)
            }
        }
        #expect(TranscriptGap.bottom >= MessageActions.stripHeight)
    }

    /// The activity row, the live slot (a group) and the settled group are all work: swapping one for another under a
    /// reply or a prompt moves nothing.
    @Test func theLiveLineSitsWhereItsGroupWill() {
        let group = TranscriptRow.toolGroup(ToolGroup(members: [.tool(ToolRow(id: "a", name: "Bash", input: .object([:]),
                                                                               result: nil, children: []))]))
        for above in [Self.reply, Self.prompt] {
            #expect(TranscriptGap.between(above, Self.activity) == TranscriptGap.between(above, group))
            #expect(TranscriptGap.between(above, Self.activity) == 24)
        }
        #expect(TranscriptGap.between(Self.tool, Self.activity) == 6)
    }

    /// A queued prompt's strip always shows: the next waiting message keeps clear of it.
    @Test func stackedQueuedMessagesHaveSpaceUnderTheStrip() {
        let first = TranscriptRow.queued(QueuedPrompt(id: "a", text: "one", queuedAt: .now), paused: false)
        let second = TranscriptRow.queued(QueuedPrompt(id: "b", text: "two", queuedAt: .now), paused: false)
        #expect(TranscriptGap.between(first, second) == MessageActions.stripHeight + TranscriptGap.related)
    }

    /// #1512: a delivered message's strip shows on hover only, so it is spaced as any prompt, its quick reply as prose.
    @Test func aDeliveredMessageIsSpacedAsAPrompt() {
        let queued = TranscriptRow.queued(QueuedPrompt(id: "a", text: "one", queuedAt: .now, delivered: true), paused: false)
        let reply = TranscriptRow.quickReply(id: "quick-reply-a", text: "Soon")
        #expect(TranscriptGap.between(queued, reply) == TranscriptGap.message)
        #expect(TranscriptGap.below(last: queued) == TranscriptGap.bottom)
        #expect(TranscriptGap.kind(of: reply) == .prose)
    }

    /// Last, its strip keeps clear of the composer; any other last row keeps `bottom`.
    @Test func aLastQueuedMessageHasSpaceUnderTheStrip() {
        let queued = TranscriptRow.queued(QueuedPrompt(id: "a", text: "one", queuedAt: .now), paused: false)
        #expect(TranscriptGap.below(last: queued) == MessageActions.stripHeight + TranscriptGap.related)
        #expect(TranscriptGap.below(last: Self.reply) == TranscriptGap.bottom)
    }
}
