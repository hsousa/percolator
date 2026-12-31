import CoreGraphics
import Foundation
import PercolatorProtocol

extension ToolLayout.Body {
    /// A left-out result's line (#1704, `LeftOutResults.note`) from `top`, with Retry after it once a fetch failed;
    /// returns the bottom.
    func leftOutNote(_ result: ToolResult, top: Double, into build: inout ToolLayout.Build) -> Double {
        let string = LeftOutResults.note(result)
        let font = TranscriptFonts.system(size: TranscriptType.size(.callout, bodySize: context.bodySize))
        let retry = result.loadProblem == .failed ? StatusRowLayout.retryWidth(bodySize: context.bodySize) : 0
        let gap = retry > 0 ? Double(Spacing.m) : 0
        let text = TextLayout(TranscriptText.plain(string, font: font, role: .secondary), x: 0,
                              width: max(context.width - retry - gap, 1), lineSpacing: 0)
        let height = max(text.height, retry > 0 ? StatusRowLayout.retryHeight : 0)
        let origin = CGPoint(x: 0, y: (height - text.height) / 2)
        var decorations: [PieceLayout.Decoration] = []
        if retry > 0 {
            let x = (text.lines.map(\.width).max() ?? 0) + gap
            decorations.append(.loadOutput(
                CGRect(x: x, y: (height - StatusRowLayout.retryHeight) / 2, width: retry, height: StatusRowLayout.retryHeight),
                toolID: tool.id))
        }
        build.add(PieceLayout(texts: [.init(layout: text, origin: origin, role: .body)], quoteBar: nil, height: height,
                              decorations: decorations), at: CGPoint(x: 0, y: top))
        build.regions.append(AccessibleRegion(id: nil, rect: CGRect(x: 0, y: top, width: text.lines.map(\.width).max() ?? 0, height: height),
                                              text: string))
        return top + height
    }
}
