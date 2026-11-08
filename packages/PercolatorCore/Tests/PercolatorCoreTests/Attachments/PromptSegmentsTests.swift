import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct PromptSegmentsTests {
    static func attachment(_ number: Int, _ kind: AttachmentKind, _ name: String = "x") -> ResolvedAttachment {
        let id = AttachmentID(hashing: Data("\(number)\(name)".utf8))
        return ResolvedAttachment(number: number, info: AttachmentInfo(id: id, name: name, kind: kind, mimeType: "image/png", size: 1),
                                  path: URL(fileURLWithPath: "/store/\(id.rawValue)/\(name)"))
    }

    @Test func aPlacedImageStaysAtItsTokenWithTheTokenText() {
        let image = Self.attachment(1, .image)
        #expect(PromptSegments.parts("look [Image #1] here", attachments: [image]) == [.text("look [Image #1]"), .image(image), .text(" here")])
    }

    @Test func eitherWordPlacesByNumber() {
        let image = Self.attachment(2, .image)
        let file = Self.attachment(3, .file, "log.txt")
        #expect(PromptSegments.parts("[File #2] and [Image #3]", attachments: [image, file]) == [
            .text("[File #2]"), .image(image), .text(" and [File #3: /store/\(file.info.id.rawValue)/log.txt]"),
        ])
    }

    @Test func aTokenPlacedTwiceIsPlacedTwice() {
        let image = Self.attachment(1, .image)
        #expect(PromptSegments.parts("[Image #1][Image #1]", attachments: [image]) == [.text("[Image #1]"), .image(image), .text("[Image #1]"), .image(image)])
        #expect(PromptSegments.placed("[Image #1][Image #1]", attachments: [image]) == [PromptAttachment(number: 1, id: image.info.id, info: image.info)])
    }

    @Test func publishedNumbersAreTheTokensEvenWithAGap() {
        // #1 was removed from the draft; #2 and #3 remain and keep their numbers.
        let two = Self.attachment(2, .image, "two")
        let three = Self.attachment(3, .file, "three")
        #expect(PromptSegments.placed("a [Image #2] b [File #3]", attachments: [two, three]).map(\.number) == [2, 3])
    }

    @Test func aStrayTokenStaysText() {
        #expect(PromptSegments.parts("see [Image #9] and [Image #x]", attachments: []) == [.text("see [Image #9] and [Image #x]")])
    }

    @Test func unreferencedAttachmentsAreAppendedAfterANewlineInNumberOrder() {
        let a = Self.attachment(2, .image, "a")
        let b = Self.attachment(1, .file, "b")
        #expect(PromptSegments.parts("hi", attachments: [a, b]) == [
            .text("hi\n[File #1: /store/\(b.info.id.rawValue)/b][Image #2]"), .image(a),
        ])
        #expect(PromptSegments.placed("hi", attachments: [a, b]).map(\.number) == [1, 2])
    }

    @Test func emptyTextSendsOnlyTheAttachments() {
        let a = Self.attachment(1, .image)
        #expect(PromptSegments.parts("", attachments: [a]) == [.text("[Image #1]"), .image(a)])
    }

    @Test func noAttachmentsIsPlainText() {
        #expect(PromptSegments.parts("plain", attachments: []) == [.text("plain")])
        #expect(PromptSegments.placed("plain", attachments: []).isEmpty)
    }

    @Test func placedOrderIsFirstAppearance() {
        let one = Self.attachment(1, .image, "1")
        let two = Self.attachment(2, .image, "2")
        #expect(PromptSegments.placed("[Image #2] then [Image #1]", attachments: [one, two]) == [
            PromptAttachment(number: 2, id: two.info.id, info: two.info), PromptAttachment(number: 1, id: one.info.id, info: one.info),
        ])
    }
}
