import Foundation
import Testing
@testable import PercolatorUI

/// Remote images in a panel's Markdown (#1663, ADR 0071): which become blocks, and what stays text or a link.
@Suite(.timeLimit(.minutes(1))) struct PanelImageMarkdownTests {
    private func blocks(_ text: String, _ style: AgentMarkdown.Style = .verbatim) -> [AgentMarkdownBlock] {
        AgentMarkdown.parse(text, imageScheme: nil, style: style)
    }

    /// Each block in a word: prose as its text, an image as its address.
    private func outline(_ text: String) -> [String] {
        blocks(text).map { block in
            switch block {
            case .prose(let rows): rows.map { ($0.marker ?? "") + String($0.text.characters) }.joined(separator: "|")
            case .remoteImage(let image): "image \(image.url.absoluteString)"
            case .code: "code"
            case .table: "table"
            case .rule: "rule"
            case .image: "file"
            }
        }
    }

    private func image(_ text: String) throws -> MarkdownRemoteImage {
        try #require(blocks(text).lazy.compactMap { if case .remoteImage(let image) = $0 { image } else { nil } }.first)
    }

    @Test func anImageIsABlockBetweenTheTextAroundIt() {
        #expect(outline("Before ![a](https://x.example/a.png) after") == ["Before", "image https://x.example/a.png", "after"])
        #expect(outline("![a](https://x.example/a.png)\n![b](http://y.example/b.png)") == ["image https://x.example/a.png", "image http://y.example/b.png"])
    }

    @Test func agentTextKeepsItsLinks() {
        guard case .prose? = blocks("![a](https://x.example/a.png)", .prose).first else { return #expect(Bool(false), "an agent's image is a link") }
        #expect(blocks("<img src=\"https://x.example/a.png\">", .prose) == [.prose([ProseRow(AttributedString("<img src=\"https://x.example/a.png\">"))])])
    }

    @Test func aListItemsImageSitsUnderItsText() throws {
        #expect(outline("- one ![](https://x.example/a.png)\n- two") == ["•one", "image https://x.example/a.png", "•two"])
        #expect(outline("- ![](https://x.example/a.png)") == ["•", "image https://x.example/a.png"])
        #expect(try image("- one ![](https://x.example/a.png)").leading == AgentMarkdown.bulletColumn)
        let quoted = try image("> ![](https://x.example/a.png)")
        #expect(quoted.quoteBar == 0 && quoted.leading == AgentMarkdown.quoteInset)
    }

    @Test func aLinkHoldingOnlyImagesLeadsWhereItSays() throws {
        let linked = try image("[![Build](https://x.example/b.png)](https://ci.example/1)")
        #expect(linked.link?.absoluteString == "https://ci.example/1" && linked.alt == "Build")
        #expect(outline("[see ![b](https://x.example/b.png)](https://ci.example/1)").count == 1, "text and an image: one link")
    }

    @Test func headingsTablesAndEmphasisKeepALink() throws {
        for text in ["# T ![a](https://x.example/a.png)", "**![a](https://x.example/a.png)**", "# <img alt=\"a\" src=\"https://x.example/a.png\">"] {
            guard case .prose(let rows)? = blocks(text).first, blocks(text).count == 1 else { Issue.record("\(text)"); continue }
            #expect(rows[0].text.runs.compactMap(\.link).first?.absoluteString == "https://x.example/a.png", "\(text)")
        }
        guard case .table(let table)? = blocks("|a|\n|-|\n|<img src=\"https://x.example/a.png\">|").first else { throw CancellationError() }
        #expect(table.rows[0][0].plainText == "x.example")
        #expect(table.rows[0][0].text.runs.compactMap(\.link).count == 1)
    }

    @Test func anImgTagGivesItsSizeAndDecodesItsAddress() throws {
        let read = try image("<img width=\"640\" height='360px' alt=\"A &quot;crash&quot; &#x41;\" src=\"https://x.example/a?b=1&amp;c=2\" />")
        #expect(read.url.absoluteString == "https://x.example/a?b=1&c=2")
        #expect(read.alt == "A \"crash\" A" && read.width == 640 && read.height == 360)
        let inline = try image("Look: <IMG SRC=https://x.example/a.png width=50% alt> here")
        #expect(inline.url.absoluteString == "https://x.example/a.png" && inline.width == nil && inline.alt == nil)
    }

    @Test func otherHTMLStaysAsWritten() {
        #expect(outline("<p align=\"center\">\n<img src=\"https://x.example/a.png\">\n</p>") == ["<p align=\"center\">", "image https://x.example/a.png", "</p>"])
        #expect(outline("<!-- <img src=\"https://x.example/a.png\"> -->") == ["<!-- <img src=\"https://x.example/a.png\"> -->"])
        #expect(outline("<div onclick=\"x()\">hi</div>") == ["<div onclick=\"x()\">hi</div>"])
    }

    @Test(arguments: [
        "<img src=\"file:///etc/passwd\">", "<img src=\"/a.png\">", "<img src=\"data:image/png;base64,AA\">", "<img alt=\"a\">",
        "<imgx src=\"https://x.example/a.png\">",
    ]) func aTagWithoutARemoteAddressStaysText(tag: String) {
        #expect(outline(tag) == [tag])
        #expect(outline("a \(tag)") == ["a \(tag)"])
    }

    @Test func aHugeOrUnendedTagStaysText() {
        #expect(HTMLImageTag("<img src=\"https://x.example/\(String(repeating: "a", count: HTMLImageTag.maxBytes))\">") == nil)
        #expect(HTMLImageTag("<img src=\"https://x.example/a.png\"") == nil && HTMLImageTag("<img src=\"a") == nil && HTMLImageTag("<img src=") == nil)
        let many = String(repeating: "<img src=\"", count: 20_000)
        #expect(HTMLImageTag.pieces(of: many) == [.text(many)])
    }

    /// Every unended tag reads up to `maxBytes`: past a few the rest of the block is text, so a hostile one costs little.
    @Test func afterAFewUnendedTagsTheRestIsText() {
        let unended = "<img " + String(repeating: " ", count: HTMLImageTag.maxBytes)
        let last = "<img src=\"https://x.example/a.png\">"
        #expect(HTMLImageTag.pieces(of: String(repeating: unended, count: 7) + last).count == 2)
        let many = String(repeating: unended, count: 8) + last
        #expect(HTMLImageTag.pieces(of: many) == [.text(many)])
    }

    @Test func theFirstOfTwoAttributesCountsAndUnknownEntitiesStay() throws {
        let tag = try #require(HTMLImageTag("<img alt=\"a &bogus; & &#0x; b\" alt=second/>"))
        #expect(tag["alt"] == "a &bogus; & &#0x; b")
    }
}
