#if os(macOS)
import AppKit
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// The live card's drawn hover lies under the transcript's pointer: read off the pixels, so stale row frames show.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct QuestionCardHoverBandTests {
    private static func question(_ name: String, previews: Bool) -> UserQuestion {
        let long = "\(name) stays a plain map of defaults, lists the asked names and gives a label, help text and multiline."
        return UserQuestion(question: "\(name): how should it mark which props are asked?", header: name, options: (0 ..< 3).map {
            QuestionOption(label: "Option \($0)", description: String(repeating: long + " ", count: 2),
                           preview: previews ? String(repeating: "\"props\": { \($0) }\n", count: 12) : nil)
        }, multiSelect: false)
    }

    private let window = TestWindow(width: 900, height: 1400)

    private func card(_ questions: [UserQuestion]) -> (TranscriptPendingQuestionCell, AgentSession, PermissionRequest) {
        let request = PermissionRequest(id: "q", toolName: "AskUserQuestion", toolUseID: nil, input: .object([:]),
                                        description: nil, questions: questions)
        let source = IncrementalTranscriptTests.Source([])
        let session = AgentSession(agent: IncrementalTranscriptTests.Source.agent, source: { source }, flushInterval: .zero)
        let host = PendingQuestionHost(session: session, composerFocused: false, surfaceHasFocus: false)
        let cell = TranscriptPendingQuestionCell(pending: PendingQuestion(request: request), host: host)
        window.contentView = NSView(frame: NSRect(x: 0, y: 0, width: 900, height: 1400))
        window.contentView?.addSubview(cell)
        cell.onHeight = { [weak cell] _, height in cell.map { place($0, width: Double($0.frame.width), height: height) } }
        return (cell, session, request)
    }

    /// As the table does: asks the height at `width`, then gives the row that height.
    private func place(_ cell: TranscriptPendingQuestionCell, width: Double, height: Double? = nil) {
        let height = height ?? cell.measure(width: width)
        cell.frame = NSRect(x: 0, y: 1400 - height, width: width, height: height)
    }

    private func settle(_ cell: TranscriptPendingQuestionCell) async {
        for _ in 0 ..< 3 {
            window.contentView?.layoutSubtreeIfNeeded()
            await onNextMainTurn()
        }
    }

    private func onNextMainTurn() async {
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
    }

    /// The rows of pixels down the card's left padding, one byte sum per point.
    private func edge(_ hosting: NSView) throws -> [Double] {
        let rep = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        let scale = Double(rep.pixelsHigh) / Double(hosting.bounds.height)
        return (0 ..< Int(hosting.bounds.height)).map { y in
            guard let color = rep.colorAt(x: Int(5 * scale), y: Int((Double(y) + 0.5) * scale)) else { return 0 }
            return color.redComponent + color.greenComponent + color.blueComponent + color.alphaComponent
        }
    }

    /// Every highlighted band seen while the pointer goes down the options column; each must contain the pointer.
    private func bands(_ cell: TranscriptPendingQuestionCell, _ step: String) async throws -> Set<ClosedRange<Int>> {
        let hosting = try #require(cell.subviews.first)
        cell.pointer.location = nil
        await settle(cell)
        let plain = try edge(hosting)
        var seen: Set<ClosedRange<Int>> = []
        for y in stride(from: 5, to: Int(hosting.bounds.height), by: 40) {
            cell.pointer.location = CGPoint(x: 60, y: Double(y))
            await settle(cell)
            let changed = zip(plain, try edge(hosting)).enumerated().filter { abs($1.0 - $1.1) > 0.001 }.map(\.offset)
            guard let first = changed.first, let last = changed.last else { continue }
            seen.insert(first ... last)
            #expect((first - 1 ... last + 1).contains(y), "\(step): pointer at \(y), highlight at \(first)...\(last)")
        }
        cell.pointer.location = nil
        await settle(cell)
        return seen
    }

    /// A card scrolled under the window's toolbar: AppKit hands its hosting view a top safe area,
    /// which moved the card down inside its row while the pointer stayed located from the row's top.
    @Test func theHighlightIsUnderThePointerInsideASafeArea() async throws {
        let (cell, _, _) = card([Self.question("One", previews: true)])
        place(cell, width: 760)
        await settle(cell)
        cell.additionalSafeAreaInsets = NSEdgeInsets(top: 52, left: 0, bottom: 0, right: 0)
        await settle(cell)
        #expect(cell.subviews.first?.safeAreaInsets.top == 52)
        #expect(try await bands(cell, "safe area").count == 4)
        window.close()
    }

    enum Path: String, CaseIterable { case detached, widened, resized, paged, pagedAnimated, pagedBack }

    /// The options move from above the preview to beside it (narrower, so taller): the rows are matched as they lie now.
    @Test(arguments: Path.allCases) func theHighlightIsUnderThePointerWithThePreviewBeside(_ path: Path) async throws {
        let questions = [Self.question("One", previews: path != .paged && path != .pagedAnimated), Self.question("Two", previews: path != .pagedBack)]
        let (cell, session, request) = card(questions)
        let draft = session.questionDraftBinding(for: [request])
        switch path {
        case .detached:
            cell.removeFromSuperview()
            place(cell, width: 760)
            await settle(cell)
            window.contentView?.addSubview(cell)
        case .widened:
            place(cell, width: 500)
            await settle(cell)
            place(cell, width: 760)
        case .resized:
            place(cell, width: 880)
            await settle(cell)
            place(cell, width: 640)
        case .paged, .pagedAnimated, .pagedBack:
            place(cell, width: 760)
            await settle(cell)
            if path == .pagedAnimated { withAnimation { draft.wrappedValue.show(page: 1) } } else { draft.wrappedValue.show(page: 1) }
            await settle(cell)
            if path == .pagedBack { draft.wrappedValue.show(page: 0) }
        }
        await settle(cell)
        #expect(try await bands(cell, path.rawValue).count == 4)
        window.close()
    }
}
#endif
