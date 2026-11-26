import Foundation
@testable import PercolatorCore
import PercolatorProtocol
import Testing

/// The one tool output cut (#868, ADR 0028): head + tail characters, the omitted middle counted in UTF-8 bytes.
@Suite(.timeLimit(.minutes(1))) struct ProviderTextTests {
    static let half = ToolResult.maxContentLength / 2

    @Test func textWithinTheLimitIsKeptWhole() {
        let text = String(repeating: "a", count: ToolResult.maxContentLength)
        let cut = ProviderText.toolOutput(text)
        #expect(cut.text == text && cut.omittedBytes == nil)
    }

    @Test func longTextKeepsHeadAndTailAndCountsTheMiddleInBytes() {
        let head = String(repeating: "h", count: Self.half)
        let tail = String(repeating: "t", count: Self.half)
        // Three 4-byte emoji in the middle: 3 characters, 12 bytes.
        let cut = ProviderText.toolOutput(head + "🙂🙂🙂" + tail)
        #expect(cut.omittedBytes == 12)
        #expect(cut.text.hasPrefix(head) && cut.text.hasSuffix(tail))
        #expect(cut.text == head + "\n… [12 bytes omitted] …\n" + tail)
    }

    @Test func toolResultsCarryTheCut() {
        let text = String(repeating: "h", count: Self.half) + "xyz" + String(repeating: "t", count: Self.half)
        let result = ProviderText.toolResult(toolUseID: "c", content: text, isError: false)
        #expect(result.truncated && result.omittedBytes == 3)
        #expect(result.content == ProviderText.toolOutput(text).text)
        let short = ProviderText.toolResult(toolUseID: "c", content: "ok", isError: true)
        #expect(short == ToolResult(toolUseID: "c", content: "ok", isError: true, truncated: false))
    }
}
