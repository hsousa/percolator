#if os(macOS)
import AppKit
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// A prompt's bubble measured the way the table measures a cell: a long prompt clamps (with the Show more row) whatever
/// its length and grows when expanded through `TranscriptRowState`; a short one is its text plus padding, no toggle; the
/// bubble is proposed 85% of the row. In process SwiftUI builds no accessibility tree, so the toggle's absence shows as
/// the height it would add; `AgentSurfaceUITests` checks the ids.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct PromptBubbleLayoutTests {
    private static let width = 700.0

    private func cellHeight(_ row: TranscriptRow, rowState: TranscriptRowState?) throws -> Double {
        let content = TranscriptCellContent(
            item: .row(row), version: 0, isLoadingOlder: false, rowState: rowState, retry: nil, loadEarlier: {},
            openTask: nil, taskKeys: [:], messageActionContext: MessageActionContext(), report: nil
        )
        return try #require(TranscriptCell(rootView: content).fittingHeight(width: Self.width))
    }

    private func fittingSize<V: View>(_ view: V, width: Double) -> CGSize {
        let controller = NSHostingController(rootView: view.fixedSize(horizontal: false, vertical: true))
        controller.sizingOptions = []
        return controller.sizeThatFits(in: CGSize(width: width, height: 0))
    }

    private func prompt(_ text: String, id: String = "p") -> TranscriptRow {
        .prompt(UserMessage(id: id, text: text, parentToolUseID: nil))
    }

    private func lines(_ count: Int) -> String { (0..<count).map { "line \($0)" }.joined(separator: "\n") }

    /// The bubble's text width in a cell `width` wide (the cell pads `Spacing.xxl` each side).
    private static func bubbleTextWidth(_ width: Double = PromptBubbleLayoutTests.width) -> Double {
        (width - 2 * Spacing.xxl) * PromptBubbleMetrics.widthFraction - 2 * PromptBubbleMetrics.horizontalPadding
    }

    /// Prose as the bubble shows it, at the bubble's text width.
    private func textHeight(_ text: String) -> Double {
        let shown = Text(verbatim: text).font(TranscriptType.prose)
            .lineSpacing(TranscriptType.lineSpacing(bodySize: TranscriptType.defaultBodySize))
        return Double(fittingSize(shown, width: Self.bubbleTextWidth()).height)
    }

    /// A long paragraph that wraps inside the bubble but stays under the clamp.
    private let wrapping = String(repeating: "wrap me ", count: 40)

    /// What a prompt row adds around its bubble's content: the cell's vertical insets, the bubble's padding, the strip.
    private var chrome: Double { Spacing.l + 2 * PromptBubbleMetrics.verticalPadding + MessageActions.stripHeight }

    @Test func aLongPromptClampsWhateverItsLength() throws {
        let clamped = chrome + PromptBubbleMetrics.clampHeight + PromptBubbleMetrics.toggleHeight
        for count in [80, 400] {
            #expect(abs(try cellHeight(prompt(lines(count)), rowState: TranscriptRowState()) - clamped) < 0.5, "\(count)")
            // No row state in the environment: the local flag, collapsed too.
            #expect(abs(try cellHeight(prompt(lines(count)), rowState: nil) - clamped) < 0.5, "\(count), no row state")
        }
    }

    @Test func anExpandedLongPromptShowsAllOfItsText() throws {
        let rowState = TranscriptRowState()
        var changed: [String] = []
        rowState.onChange = { changed.append($0) }
        let row = prompt(lines(80), id: "long")
        let collapsed = try cellHeight(row, rowState: rowState)
        rowState.toggle("long", default: false)
        #expect(changed == ["long"])
        let expanded = try cellHeight(row, rowState: rowState)
        let text = textHeight(lines(80))
        #expect(expanded > collapsed + 200)
        #expect(abs(expanded - (chrome + text + PromptBubbleMetrics.toggleHeight)) < 0.5)
        rowState.toggle("long", default: false)
        #expect(abs(try cellHeight(row, rowState: rowState) - collapsed) < 0.5)
    }

    @Test func aShortPromptIsItsTextWithNoToggle() throws {
        let rowState = TranscriptRowState()
        #expect(textHeight(wrapping) > 2 * textHeight("hello"), "the paragraph should wrap")
        for text in ["hello", lines(4), wrapping] {
            let natural = textHeight(text)
            #expect(natural < PromptBubbleMetrics.clampHeight)
            #expect(abs(try cellHeight(prompt(text), rowState: rowState) - (chrome + natural)) < 0.5, "\(text)")
        }
        // Marked expanded (say a narrower window made it overflow): still no toggle while it fits.
        rowState.setExpanded("p", true)
        #expect(abs(try cellHeight(prompt("hello"), rowState: rowState) - (chrome + textHeight("hello"))) < 0.5)
    }

    @Test func theBubbleIsProposedItsFractionOfTheRowAndTakesTheRowsWidth() {
        let text = String(repeating: "word ", count: 150)
        let bubbleWidth = 600 * PromptBubbleMetrics.widthFraction
        let alone = fittingSize(Text(verbatim: text).frame(width: bubbleWidth, alignment: .leading), width: bubbleWidth)
        let laidOut = fittingSize(
            TrailingFractionLayout(fraction: PromptBubbleMetrics.widthFraction) { Text(verbatim: text) }, width: 600
        )
        #expect(abs(laidOut.height - alone.height) < 0.5)
        #expect(abs(laidOut.width - 600) < 0.5)
        // Narrower than the full row, so it wraps to more lines there than across the whole width.
        let fullWidth = fittingSize(Text(verbatim: text), width: 600)
        #expect(laidOut.height > fullWidth.height)
    }

    // MARK: Estimator agreement

    @Test func theEstimatorsInsetsAndLineHeightMatchTheCell() {
        #expect(RowHeightEstimator.horizontalPadding == Double(2 * Spacing.xxl), "\(RowHeightEstimator.horizontalPadding) vs \(Spacing.xxl)")
        let one = textHeight("line")
        let five = textHeight(lines(5))
        #expect(abs(one - RowHeightEstimator.proseLineHeight) < 0.5, "one line: \(one)")
        let perLine = RowHeightEstimator.proseLineHeight + RowHeightEstimator.proseLineSpacing
        #expect(abs((five - one) / 4 - perLine) < 0.5, "per line: \((five - one) / 4)")
    }

    /// The estimator and the cell agree on where a prompt starts to clamp.
    @Test func theEstimatorClampsWhereTheCellDoes() throws {
        let clampedEstimate = RowHeightEstimator.rowInsets + 2 * PromptBubbleMetrics.verticalPadding
            + PromptBubbleMetrics.clampHeight + PromptBubbleMetrics.toggleHeight + MessageActions.stripHeight
        let clampedCell = chrome + PromptBubbleMetrics.clampHeight + PromptBubbleMetrics.toggleHeight
        for count in [10, 13, 14, 20] {
            let row = prompt(lines(count))
            let cellClamps = abs(try cellHeight(row, rowState: nil) - clampedCell) < 0.5
            let estimateClamps = RowHeightEstimator.height(for: .row(row), width: Self.width) == clampedEstimate
            #expect(cellClamps == estimateClamps, "\(count) lines: cell \(cellClamps), estimate \(estimateClamps)")
        }
    }

    // MARK: Placement

    /// The frame of the view tagged `probe`, in the hosting view's coordinates, after laying `view` out `width` wide.
    private func probeFrame<V: View>(_ view: V, width: Double) throws -> CGRect {
        let box = FrameBox()
        let root = view
            .onPreferenceChange(ProbeFrameKey.self) { box.frame = $0 }
            .coordinateSpace(.named(ProbeFrameKey.space))
            .frame(width: width, alignment: .topLeading)
            .fixedSize(horizontal: false, vertical: true)
        // A window forces a full layout pass (and the preference callbacks that go with it) with no timed wait.
        let host = NSHostingView(rootView: root)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: 1000), styleMask: [.borderless],
                              backing: .buffered, defer: true)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        host.layoutSubtreeIfNeeded()
        return try #require(box.frame)
    }

    @Test func aShortBubbleHugsItsTextAgainstTheTrailingEdge() throws {
        let width = 600.0
        let frame = try probeFrame(TrailingFractionLayout(fraction: PromptBubbleMetrics.widthFraction) {
            Text(verbatim: "hello").padding(PromptBubbleMetrics.horizontalPadding).probe()
        }, width: width)
        #expect(abs(frame.maxX - width) < 0.5, "\(frame)")
        #expect(frame.width < width * PromptBubbleMetrics.widthFraction / 2, "\(frame)")
        #expect(frame.minX > width * (1 - PromptBubbleMetrics.widthFraction), "\(frame)")
    }

    @Test func aLongBubbleIsCappedAtItsFractionOfTheRow() throws {
        let width = 600.0
        let frame = try probeFrame(TrailingFractionLayout(fraction: PromptBubbleMetrics.widthFraction) {
            Text(verbatim: String(repeating: "word ", count: 150)).probe()
        }, width: width)
        #expect(abs(frame.maxX - width) < 0.5, "\(frame)")
        #expect(frame.width <= width * PromptBubbleMetrics.widthFraction + 0.5, "\(frame)")
        #expect(frame.width > width * PromptBubbleMetrics.widthFraction - 40, "\(frame)")
    }

    /// `PromptBlock`'s body is this layout around the bubble, so the bubble takes the whole row and places its bubble
    /// as above; here: it reports the row's width for a short prompt (a bubble that took its own width would not).
    @Test func aPromptBlockTakesTheRowsWidth() {
        let block = PromptBlock(message: UserMessage(id: "p", text: "hello", parentToolUseID: nil))
        #expect(abs(fittingSize(block, width: 600).width - 600) < 0.5)
    }

    /// A subagent's task prompt (a nested row: `SubagentBlock` clears `messageActionsEnabled`) is plain text across the
    /// whole row: no bubble padding, no 85% width, no clamp or toggle, however long; a top-level one is a bubble.
    @Test func aNestedPromptIsPlainTextNotABubble() {
        let width = 600.0
        func row(_ text: String, topLevel: Bool) -> some View {
            TranscriptRowView(
                row: .prompt(UserMessage(id: "n", text: text, parentToolUseID: topLevel ? nil : "task")), retry: nil
            )
            .environment(\.messageActionsEnabled, topLevel)
        }
        for text in [wrapping, lines(80)] {
            let plain = fittingSize(Text(verbatim: text).font(TranscriptType.prose)
                .lineSpacing(TranscriptType.lineSpacing(bodySize: TranscriptType.defaultBodySize)), width: width)
            let nested = fittingSize(row(text, topLevel: false), width: width)
            #expect(abs(nested.height - plain.height) < 0.5, "nested: \(nested) vs \(plain)")
            #expect(abs(nested.width - width) < 0.5, "\(nested)")
        }
        // The same paragraph as a top-level prompt wraps narrower inside its padded bubble (toolbar strip included).
        let bubbled = fittingSize(row(wrapping, topLevel: true), width: width)
        let nested = fittingSize(row(wrapping, topLevel: false), width: width)
        #expect(bubbled.height > nested.height + 2 * PromptBubbleMetrics.verticalPadding, "\(bubbled) vs \(nested)")
    }

    @Test func withNoWidthTheLayoutIsItsChildsIdealSize() {
        let child = Text(verbatim: "an unwrapped line of text")
        let ideal = NSHostingController(rootView: child.fixedSize()).sizeThatFits(in: CGSize(width: 10_000, height: 10_000))
        let laidOut = NSHostingController(rootView: TrailingFractionLayout(fraction: 0.5) { child }.fixedSize())
            .sizeThatFits(in: CGSize(width: 10_000, height: 10_000))
        #expect(abs(laidOut.width - ideal.width) < 0.5 && abs(laidOut.height - ideal.height) < 0.5, "\(laidOut) vs \(ideal)")
        let infinite = NSHostingController(rootView: TrailingFractionLayout(fraction: 0.5) { child })
            .sizeThatFits(in: CGSize(width: CGFloat.infinity, height: CGFloat.infinity))
        #expect(infinite.width.isFinite && infinite.height.isFinite, "\(infinite)")
        #expect(abs(infinite.width - ideal.width) < 0.5, "\(infinite) vs \(ideal)")
    }
}

@MainActor private final class FrameBox { var frame: CGRect? }

private struct ProbeFrameKey: PreferenceKey {
    static let space = "prompt-bubble-probe"
    static let defaultValue: CGRect? = nil
    static func reduce(value: inout CGRect?, nextValue: () -> CGRect?) { value = value ?? nextValue() }
}

private extension View {
    func probe() -> some View {
        background(GeometryReader { proxy in
            Color.clear.preference(key: ProbeFrameKey.self, value: proxy.frame(in: .named(ProbeFrameKey.space)))
        })
    }
}
#endif
