import Foundation
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// Transcript token runs: matching tokens become styled runs inside one `AttributedString`; everything else is untouched.
@Suite(.timeLimit(.minutes(1))) struct PromptTokenRunsTests {
    private static func attachment(_ number: Int, kind: AttachmentKind = .image, withInfo: Bool = true) -> PromptAttachment {
        let id = AttachmentID(hashing: Data([UInt8(number)]))
        let info = AttachmentInfo(id: id, name: "a.bin", kind: kind, mimeType: "application/octet-stream", size: 1)
        return PromptAttachment(number: number, id: id, info: withInfo ? info : nil)
    }

    /// Runs as (text, isChip).
    private static func runs(_ text: AttributedString) -> [(String, Bool)] {
        text.runs.map { (String(text[$0.range].characters), $0.backgroundColor != nil) }
    }

    @Test func aMatchingImageTokenBecomesAStyledRun() throws {
        let raw = "look [Image #1] here"
        let result = try #require(PromptTokenRuns.attributed(text: raw, attachments: [Self.attachment(1)]))
        #expect(String(result.characters) == "look Image #1 here")
        let parts = Self.runs(result)
        #expect(parts.map(\.0) == ["look ", "Image #1", " here"])
        #expect(parts.map(\.1) == [false, true, false])
        let chip = try #require(result.runs.first { $0.backgroundColor != nil })
        #expect(chip.font == PromptTokenRuns.chipFont)
        #expect(chip.foregroundColor == PromptTokenRuns.chipForeground)
        #expect(chip.backgroundColor == PromptTokenRuns.chipBackground)
    }

    @Test func aFileTokenReadsFile() throws {
        let result = try #require(PromptTokenRuns.attributed(text: "[File #2] x", attachments: [Self.attachment(2, kind: .file)]))
        #expect(Self.runs(result).map(\.0) == ["File #2", " x"])
    }

    @Test func plainTextAroundAChipHasNoChipAttributes() throws {
        let result = try #require(PromptTokenRuns.attributed(text: "a [Image #1] b", attachments: [Self.attachment(1)]))
        for run in result.runs where run.backgroundColor == nil {
            #expect(run.font == nil)
            #expect(run.foregroundColor == nil)
        }
    }

    @Test func aTokenWithoutAMatchingAttachmentStaysLiteral() throws {
        let result = try #require(PromptTokenRuns.attributed(text: "[Image #1] and [Image #3]", attachments: [Self.attachment(1)]))
        #expect(String(result.characters) == "Image #1 and [Image #3]")
        #expect(Self.runs(result).map(\.1) == [true, false])
    }

    @Test func nothingMatchingGivesNil() {
        #expect(PromptTokenRuns.attributed(text: "[Image #3]", attachments: [Self.attachment(1)]) == nil)
        #expect(PromptTokenRuns.attributed(text: "no tokens", attachments: [Self.attachment(1)]) == nil)
    }

    @Test func anAttachmentWithoutInfoLeavesTheTokenLiteral() {
        #expect(PromptTokenRuns.attributed(text: "[Image #1]", attachments: [Self.attachment(1, withInfo: false)]) == nil)
    }

    @Test func duplicateNumbersFirstWins() {
        let withInfo = Self.attachment(1)
        let bare = Self.attachment(1, withInfo: false)
        #expect(PromptTokenRuns.attributed(text: "[Image #1]", attachments: [withInfo, bare]) != nil)
        // Entries without info are dropped first (as `PromptAttachmentRow.items` does), so a later one with info still wins.
        #expect(PromptTokenRuns.attributed(text: "[Image #1]", attachments: [bare, withInfo]) != nil)
    }

    @Test func aNumberWhoseOnlyEntriesLackInfoStaysLiteralWhileAnotherMatches() throws {
        let attachments = [Self.attachment(1, withInfo: false), Self.attachment(1, withInfo: false), Self.attachment(2)]
        let result = try #require(PromptTokenRuns.attributed(text: "[Image #1] [Image #2]", attachments: attachments))
        #expect(Self.runs(result).map(\.0) == ["[Image #1] ", "Image #2"])
        #expect(Self.runs(result).map(\.1) == [false, true])
    }

    /// The bubble and the send side read the same tokens (one shared regex, `ComposerAttachments.tokenRegex`).
    @Test func agreesWithComposerAttachmentsOnWhichTokensCount() {
        let texts = [
            "[Image #1]", "[Image #1]\u{301}", "[Image #1 [Image #] [image #1] [Image #1 ]", "[File #007] x[Image #00]y",
            "[Image #99999999999999999999] [Image #2]", "e\u{301}[Image #4]e\u{301}", "[Image #1][File #2]",
        ]
        for text in texts {
            let numbers = ComposerAttachments.numbers(in: text)
            let attachments = numbers.map { Self.attachment($0) }
            let chips = PromptTokenRuns.attributed(text: text, attachments: attachments).map { Self.runs($0).filter(\.1).count } ?? 0
            #expect(chips == numbers.count, "\(text)")
        }
    }

    @Test func theSameTokenTwiceMakesTwoRuns() throws {
        let result = try #require(PromptTokenRuns.attributed(text: "[Image #1] [Image #1]", attachments: [Self.attachment(1)]))
        #expect(Self.runs(result).map(\.0) == ["Image #1", " ", "Image #1"])
        #expect(Self.runs(result).map(\.1) == [true, false, true])
    }

    @Test func nilOrEmptyAttachmentsGiveNil() {
        #expect(PromptTokenRuns.attributed(text: "[Image #1]", attachments: nil) == nil)
        #expect(PromptTokenRuns.attributed(text: "[Image #1]", attachments: []) == nil)
    }

    @Test func aTextOfOnlyATokenIsOneRun() throws {
        let result = try #require(PromptTokenRuns.attributed(text: "[Image #1]", attachments: [Self.attachment(1)]))
        #expect(Self.runs(result).map(\.0) == ["Image #1"])
    }

    @Test func adjacentTokensAreTwoChips() throws {
        let result = try #require(
            PromptTokenRuns.attributed(text: "[Image #1][File #2]", attachments: [Self.attachment(1), Self.attachment(2, kind: .file)])
        )
        #expect(String(result.characters) == "Image #1\u{200A}File #2")
        // An unstyled hair space keeps the two chips visually apart.
        #expect(Self.runs(result).map(\.0) == ["Image #1", "\u{200A}", "File #2"])
        #expect(Self.runs(result).map(\.1) == [true, false, true])
        let separator = try #require(result.runs.first { String(result[$0.range].characters) == "\u{200A}" })
        #expect(separator.font == nil)
        #expect(separator.foregroundColor == nil)
        #expect(separator.backgroundColor == nil)
    }

    @Test func anOverflowNumberStaysText() {
        let big = "[Image #99999999999999999999]"
        #expect(PromptTokenRuns.attributed(text: big, attachments: [Self.attachment(1)]) == nil)
        let mixed = PromptTokenRuns.attributed(text: big + "[Image #1]", attachments: [Self.attachment(1)])
        #expect(mixed.map { String($0.characters) } == big + "Image #1")
    }

    @Test func emojiAndNewlinesAroundTokensSurvive() throws {
        let result = try #require(PromptTokenRuns.attributed(text: "👩‍👩‍👧\n[Image #1] e\u{301}\r\nend", attachments: [Self.attachment(1)]))
        #expect(String(result.characters) == "👩‍👩‍👧\nImage #1 e\u{301}\r\nend")
    }

    /// Same grapheme-level matching as `ComposerAttachments`: `]` + a combining mark is not a closing bracket, so what the
    /// send side doesn't count as a token isn't drawn as one.
    @Test func aCombiningMarkRightAfterTheBracketIsNotAToken() {
        #expect(PromptTokenRuns.attributed(text: "[Image #1]\u{301}", attachments: [Self.attachment(1)]) == nil)
    }

    @Test func unterminatedAndMalformedTokensAreText() {
        let text = "[Image #1 [Image #] [image #1] [Image #1 ]"
        #expect(PromptTokenRuns.attributed(text: text, attachments: [Self.attachment(1)]) == nil)
    }

    /// #1712: the SwiftUI bubble formats what the drawn one does.
    @Test func markdownAndKnownCommandsAreStyled() throws {
        let text = "/go **b** ~~s~~ *i* `c`\n- x\n> q\n```\ncode\n```"
        let result = try #require(PromptTokenRuns.attributed(text: text, attachments: nil, commands: KnownCommands(names: ["go"])))
        #expect(String(result.characters) == "/go b s i c\n• x\nq\ncode")
        func run(_ word: String) throws -> AttributedString.Runs.Run {
            let range = try #require(result.range(of: word))
            return try #require(result[range].runs.first.map { _ in result.runs[range.lowerBound] })
        }
        #expect(try run("/go").foregroundColor == .accentColor)
        #expect(try run("b").font == .body.bold())
        #expect(try run("s").strikethroughStyle == .single)
        #expect(try run("i").font == .body.italic())
        #expect(try run("c").backgroundColor == .primary.opacity(ChipRects.opacity))
        #expect(try run("q").foregroundColor == .secondary)
        #expect(try run("code").font == TranscriptType.code)
        let unknown = try #require(PromptTokenRuns.attributed(text: text, attachments: nil))
        #expect(unknown.runs.first?.foregroundColor == nil)
    }
}
