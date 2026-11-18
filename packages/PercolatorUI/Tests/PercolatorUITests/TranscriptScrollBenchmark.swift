import AppKit
import Foundation
import SwiftUI
import Testing
@testable import PercolatorUI

/// Scroll cost of a transcript holding one large table-heavy message (like Claude's `/context`), against the same
/// message written as lists. Hosts `TranscriptView` in an off-screen window and scrolls it frame by frame.
/// Opt-in, timing only: `PERCOLATOR_BENCHMARK=1 scripts/test.sh PercolatorUI --filter TranscriptScrollBenchmark`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["PERCOLATOR_BENCHMARK"] == "1"), .timeLimit(.minutes(5)))
struct TranscriptScrollBenchmark {
    /// Claude's `/context` report. Kept in step by hand with `TranscriptLargeConversation.contextMessage` and
    /// `LargeTranscript.contextMessage` (apps/mac/UITests/Support/FakeClaudeSupport.swift).
    static func contextMessage(tables: Bool) -> String {
        var text = "## Context Usage\n\n**Model:** claude-opus  \n**Tokens:** 52.1k / 200k (26%)\n\n"
        for section in ["Estimated usage by category", "MCP Tools", "Custom Agents", "Memory Files", "Skills"] {
            text += "### \(section)\n\n"
            if tables { text += "| Name | Source | Tokens |\n|------|--------|-------:|\n" }
            for index in 0..<40 {
                let name = "`item-\(index)-\(section.prefix(3))`"
                text += tables ? "| \(name) | **plugin** | \(index * 37) |\n" : "- \(name) **plugin** \(index * 37)\n"
            }
            text += "\n"
        }
        return text
    }

    /// Milliseconds per 10-point scroll step with the large message on screen.
    func millisecondsPerFrame(tables: Bool, frames: Int = 200) throws -> Double {
        var rows = (0..<6).map { TranscriptRow.text(id: "before-\($0)", text: "Paragraph \($0) with *some* text.", isStreaming: false) }
        rows.append(.text(id: "context", text: Self.contextMessage(tables: tables), isStreaming: false))
        rows += (0..<6).map { TranscriptRow.text(id: "after-\($0)", text: "Paragraph \($0).", isStreaming: false) }
        let host = NSHostingView(rootView: TranscriptView(rows: rows, isTurnActive: false, retry: {}, state: AgentSurfaceState()).frame(width: 900, height: 700))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        func settle(_ seconds: Double) { host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
        settle(0.5)
        func findScrollView(in view: NSView) -> NSScrollView? {
            view as? NSScrollView ?? view.subviews.lazy.compactMap(findScrollView(in:)).first
        }
        let scrollView = try #require(findScrollView(in: host))
        var offset: CGFloat = 0
        func scrollTo(_ y: CGFloat) {
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: y))
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
        scrollTo(offset)
        settle(0.3)
        let start = ContinuousClock.now
        for _ in 0..<frames {
            offset += 10
            scrollTo(offset)
            RunLoop.main.run(mode: .default, before: Date())
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
        }
        return (ContinuousClock.now - start) / .milliseconds(1) / Double(frames)
    }

    @Test func scrollingPastATableHeavyMessage() throws {
        _ = try millisecondsPerFrame(tables: true, frames: 50)  // warm up
        let tables = try millisecondsPerFrame(tables: true)
        let lists = try millisecondsPerFrame(tables: false)
        print("TranscriptScrollBenchmark: tables \(tables.formatted(.number.precision(.fractionLength(2)))) ms/frame, "
            + "lists \(lists.formatted(.number.precision(.fractionLength(2)))) ms/frame")
    }
}
