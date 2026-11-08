import Foundation
import PercolatorProtocol
import Testing

@testable import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct ComposerAttachmentsTests {
    static func info(_ seed: String, kind: AttachmentKind = .image, size: Int64 = 100) -> AttachmentInfo {
        AttachmentInfo(id: AttachmentID(hashing: Data(seed.utf8)), name: "\(seed).png", kind: kind, mimeType: "image/png", size: size)
    }

    /// Two items: #1 image ready, #2 file uploading.
    static func two() -> (ComposerAttachments, UploadToken, UploadToken) {
        var draft = ComposerAttachments()
        let first = UploadToken(), second = UploadToken()
        _ = draft.add(name: "a.png", kind: .image, size: 100, token: first)
        _ = draft.add(name: "b.log", kind: .file, size: 50, token: second)
        draft.apply([first: .ready(info("a")), second: .uploading(0.5)])
        return (draft, first, second)
    }

    @Test func addReturnsKindSpecificTokensAndNumbersGrow() {
        var draft = ComposerAttachments()
        #expect(draft.add(name: "a.png", kind: .image, size: 1, token: UploadToken()).item?.tokenText == "[Image #1]")
        #expect(draft.add(name: "b.txt", kind: .file, size: 1, token: UploadToken()).item?.tokenText == "[File #2]")
        _ = draft.remove(2, from: "")
        #expect(draft.add(name: "c.txt", kind: .file, size: 1, token: UploadToken()).item?.number == 3)
    }

    @Test func addStopsAtTheLimit() {
        var draft = ComposerAttachments()
        for _ in 0..<AttachmentLimits.maxPerPrompt { #expect(draft.add(name: "a", kind: .file, size: 1, token: UploadToken()).item != nil) }
        #expect(draft.add(name: "a", kind: .file, size: 1, token: UploadToken()) == .full)
        #expect(draft.items.count == AttachmentLimits.maxPerPrompt)
    }

    @Test func removeDropsTheItemAndEveryTokenOfIt() {
        var (draft, _, _) = Self.two()
        #expect(draft.remove(1, from: "see [Image #1] and [File #1] [File #2]") == "see and [File #2]")
        #expect(draft.items.map(\.number) == [2])
    }

    @Test func removeAtTextStartTakesTheFollowingSpaceAndNeverReusesTheNumber() {
        var (draft, _, _) = Self.two()
        #expect(draft.remove(2, from: "[File #2] tail") == "tail")
        #expect(draft.nextNumber == 3)
        _ = draft.remove(1, from: "")
        #expect(draft.nextNumber == 3)
        #expect(draft.add(name: "n", kind: .file, size: 1, token: UploadToken()).item?.number == 3)
    }

    @Test func cuttingATokenDetachesAndPastingItBackPlaces() {
        let (draft, _, _) = Self.two()
        #expect(draft.placement(in: "x [Image #1] [File #2]") == [1: .placed, 2: .placed])
        #expect(draft.placement(in: "x [File #2]") == [1: .detached, 2: .placed])
        #expect(draft.placement(in: "x [File #2] [File #1]") == [1: .placed, 2: .placed]) // either word places by number
    }

    @Test func strayAndDuplicateTokens() {
        let (draft, _, _) = Self.two()
        #expect(ComposerAttachments.numbers(in: "[Image #9] [Image #1] [Image #1] [Image #x]") == [9, 1, 1])
        #expect(draft.placement(in: "[Image #9]") == [1: .detached, 2: .detached])
        #expect(draft.outgoing("[Image #9] [Image #1] [Image #1]").map(\.number) == [1]) // duplicates place twice, send once
        #expect(draft.total("[Image #9] [Image #1] [Image #1]").count == 1)
    }

    @Test func outgoingIsPlacedReadyItemsInOrderOfFirstAppearance() {
        var (draft, _, second) = Self.two()
        draft.apply([second: .ready(Self.info("b", kind: .file, size: 50))])
        #expect(draft.outgoing("[File #2] then [Image #1] and [File #2]").map(\.number) == [2, 1])
        #expect(draft.outgoing("only [File #2]").map(\.number) == [2])
        #expect(draft.outgoing("[File #2]").allSatisfy { $0.info == nil })
        #expect(draft.outgoing("nothing").isEmpty)
    }

    @Test func outgoingSkipsPlacedItemsThatAreNotReady() {
        let (draft, _, _) = Self.two()
        #expect(draft.outgoing("[Image #1] [File #2]").map(\.number) == [1]) // #2 still uploading
    }

    @Test func sendability() {
        var (draft, _, second) = Self.two()
        #expect(ComposerAttachments().sendability("  ") == .empty)
        #expect(ComposerAttachments().sendability("hi") == .ready)
        #expect(draft.sendability("[Image #1]") == .ready) // attachment only
        #expect(draft.sendability("[Image #1] [File #2]") == .waitingForUploads)
        #expect(draft.sendability("[Image #1]") == .ready) // the uploading item is detached
        draft.apply([second: .failed(.connectionLost)])
        #expect(draft.sendability("[File #2]") == .blocked(errorCount: 1))
        #expect(draft.sendability("[Image #1]") == .ready) // a detached error doesn't block
        draft.markMissing(Self.info("a").id)
        #expect(draft.sendability("[Image #1] [File #2]") == .blocked(errorCount: 2))
        #expect(draft.sendability("") == .empty) // all detached, blank text
    }

    @Test func anAsyncFailureAfterUploadingZeroBlocks() {
        var draft = ComposerAttachments()
        let token = UploadToken()
        _ = draft.add(name: "big", kind: .file, size: 1, token: token)
        draft.apply([token: .uploading(0)])
        #expect(draft.sendability("[File #1]") == .waitingForUploads)
        draft.apply([token: .failed(.tooLarge)])
        #expect(draft.sendability("[File #1]") == .blocked(errorCount: 1))
        #expect(draft.item(1)?.isError == true)
    }

    @Test func blockedWinsOverWaiting() {
        var (draft, first, _) = Self.two()
        draft.apply([first: .failed(.unreadable)])
        #expect(draft.sendability("[Image #1] [File #2]") == .blocked(errorCount: 1))
    }

    @Test func totals() {
        let (draft, _, _) = Self.two()
        #expect(draft.total("[Image #1] [File #2]") == .init(count: 2, bytes: 150, of: 2))
        #expect(draft.total("[Image #1]") == .init(count: 1, bytes: 100, of: 2))
        #expect(draft.total("") == .init(count: 0, bytes: 0, of: 2))
    }

    @Test func totalsPreferTheDaemonsSizeOverTheLocalOne() {
        var draft = ComposerAttachments()
        let token = UploadToken()
        _ = draft.add(name: "a", kind: .image, size: 999, token: token)
        draft.apply([token: .ready(Self.info("a", size: 7))])
        #expect(draft.total("[Image #1]").bytes == 7)
    }

    @Test func restoreRenumbersAQueuedPromptIntoTheDraft() {
        var (draft, _, _) = Self.two()
        let one = Self.info("q1"), two = Self.info("q2", kind: .file)
        let restored = draft.restore(
            [PromptAttachment(number: 1, id: one.id, info: one), PromptAttachment(number: 2, id: two.id, info: two)],
            text: "see [Image #1] and [File #2] [Image #1]")
        #expect(restored.text == "see [Image #3] and [File #4] [Image #3]")
        #expect(restored.skipped == 0)
        #expect(draft.items.suffix(2).map(\.number) == [3, 4])
        #expect(draft.items.suffix(2).map(\.state) == [.ready, .ready])
        #expect(draft.nextNumber == 5)
    }

    @Test func restoreBurnsTokensItDidNotRestoreSoTheyStayStrays() {
        var draft = ComposerAttachments()
        let one = Self.info("q1")
        let restored = draft.restore(
            [PromptAttachment(number: 5, id: one.id, info: one), PromptAttachment(number: 6, id: Self.info("n").id, info: nil)],
            text: "[Image #5] [File #6] [Image #7] [File #6]")
        #expect(restored.text == "[Image #1] [File #2] [Image #3] [File #2]") // no info and stray: fresh numbers, no items, word kept
        #expect(restored.skipped == 1)
        #expect(draft.items.map(\.number) == [1])
        #expect(draft.nextNumber == 4)
        #expect(draft.outgoing(restored.text).map(\.number) == [1])
    }

    @Test func aQueuedTokenNeverPlacesTheDraftsOwnItem() {
        var (draft, _, second) = Self.two() // draft holds #1 and #2
        draft.apply([second: .ready(Self.info("b", kind: .file, size: 50))])
        // Queued prompt: its #2 has no info, so it isn't restored; the old number must not land on the draft's #2.
        let queued = [PromptAttachment(number: 2, id: Self.info("n").id, info: nil)]
        let restored = draft.restore(queued, text: "look [File #2]")
        #expect(restored.text == "look [File #3]")
        #expect(draft.placement(in: restored.text) == [1: .detached, 2: .detached])
        #expect(draft.outgoing(restored.text).isEmpty)
        #expect(restored.skipped == 1)
    }

    @Test func restoreAtTheLimitSkipsAndCountsTheRest() {
        var (draft, _, _) = Self.two()
        for _ in 0..<(AttachmentLimits.maxPerPrompt - 3) { _ = draft.add(name: "a", kind: .file, size: 1, token: UploadToken()) }
        let one = Self.info("q1"), two = Self.info("q2", kind: .file)
        let queued = [PromptAttachment(number: 1, id: one.id, info: one), PromptAttachment(number: 2, id: two.id, info: two)]
        let first = draft.restore(queued, text: "[Image #1] [File #2]")
        #expect(draft.items.count == AttachmentLimits.maxPerPrompt)
        #expect(first.skipped == 1) // room for one of two
        #expect(draft.outgoing(first.text).count == 1)
        let more = draft.restore(queued, text: "[Image #1] [File #2]")
        #expect(more.skipped == 2)
        #expect(draft.items.count == AttachmentLimits.maxPerPrompt)
        #expect(draft.outgoing(more.text).isEmpty)
    }

    @Test func addSkipsPastStrayTokensInTheText() {
        var draft = ComposerAttachments()
        let item = draft.add(name: "a", kind: .image, size: 1, token: UploadToken(), text: "typed [Image #5] and [File #2]").item
        #expect(item?.number == 6)
        #expect(draft.placement(in: "[Image #5]") == [6: .detached])
        #expect(draft.nextNumber == 7)
    }

    @Test func aStrayAtTheCeilingDoesNotBlockAddingAndAddDistinguishesItsRefusals() {
        var draft = ComposerAttachments()
        let text = "[Image #\(ComposerAttachments.maxNumber)]"
        let item = draft.add(name: "a", kind: .file, size: 1, token: UploadToken(), text: text).item
        #expect(item != nil) // strays above the window never move nextNumber, so 20 items still fit
        for _ in 1..<AttachmentLimits.maxPerPrompt {
            #expect(draft.add(name: "a", kind: .file, size: 1, token: UploadToken(), text: text).item != nil)
        }
        #expect(draft.add(name: "a", kind: .file, size: 1, token: UploadToken(), text: text) == .full)
        #expect(draft.placement(in: text).values.allSatisfy { $0 == .detached })
    }

    @Test func restoreMovesPastTypedStraysOfTheCurrentText() {
        var (draft, _, _) = Self.two() // nextNumber 3
        let queued = (1...3).map { PromptAttachment(number: $0, id: Self.info("q\($0)").id, info: Self.info("q\($0)")) }
        let restored = draft.restore(queued, text: "[Image #1] [Image #2] [Image #3]", currentText: "typed [Image #5]")
        #expect(restored.text == "[Image #6] [Image #7] [Image #8]")
        #expect(draft.items.suffix(3).map(\.number) == [6, 7, 8])
        #expect(draft.placement(in: "typed [Image #5]").values.allSatisfy { $0 == .detached })
    }

    @Test func restoreAtTheLastNumberBurnsPastIt() throws {
        var draft = try PercolatorJSON.decoder().decode(ComposerAttachments.self, from: Data("{\"nextNumber\":\(ComposerAttachments.maxNumber)}".utf8))
        let queued = [PromptAttachment(number: 1, id: Self.info("q").id, info: Self.info("q"))]
        let restored = draft.restore(queued, text: "[Image #1] [File #9]")
        #expect(restored.text == "[Image #\(ComposerAttachments.maxNumber)] [File #\(ComposerAttachments.maxNumber + 1)]")
        #expect(restored.skipped == 0)
        #expect(draft.items.map(\.number) == [ComposerAttachments.maxNumber])
        #expect(draft.nextNumber == ComposerAttachments.maxNumber + 1)
    }

    @Test func aHugeStrayNumberInTheTextNeverOverflowsAdd() {
        var draft = ComposerAttachments()
        let item = draft.add(name: "a", kind: .file, size: 1, token: UploadToken(), text: "[File #\(Int.max)]").item
        #expect(item?.number == 1)
    }

    @Test func decodeDropsItemsAboveTheCeilingWithoutTrapping() throws {
        let entries = [
            Self.storedItem(Int.max), Self.storedItem(ComposerAttachments.maxNumber + 1),
            Self.storedItem(ComposerAttachments.maxNumber, seed: "b")
        ]
        let json = "{\"nextNumber\":\(Int.max),\"items\":[\(entries.joined(separator: ","))]}"
        var decoded = try PercolatorJSON.decoder().decode(ComposerAttachments.self, from: Data(json.utf8))
        #expect(decoded.items.map(\.number) == [ComposerAttachments.maxNumber])
        #expect(decoded.nextNumber == ComposerAttachments.maxNumber + 1)
        #expect(decoded.add(name: "a", kind: .file, size: 1, token: UploadToken()) == .exhausted)
        let queued = [PromptAttachment(number: 1, id: Self.info("q").id, info: Self.info("q"))]
        #expect(decoded.restore(queued, text: "[File #1]").text == "[File #\(ComposerAttachments.maxNumber + 1)]") // burned
        #expect(decoded.restore(queued, text: "[File #1]").skipped == 1) // no number left: nothing restored, nothing traps
    }

    @Test func aStoredNextNumberOfIntMaxIsClamped() throws {
        let decoded = try PercolatorJSON.decoder().decode(ComposerAttachments.self, from: Data("{\"nextNumber\":\(Int.max)}".utf8))
        #expect(decoded.nextNumber == ComposerAttachments.maxNumber + 1)
    }

    @Test func missingIDTakesTheFirstValidIDOfSeveralMatches() {
        let hex = Self.info("m").id.rawValue
        let error = ProtocolError(code: .attachmentNotFound, message: "No attachment abc then No attachment \(hex)")
        #expect(ComposerAttachments.missingID(in: error) == AttachmentID(rawValue: hex))
    }

    @Test func restoreStopsAtTheLimit() {
        var draft = ComposerAttachments()
        for _ in 0..<(AttachmentLimits.maxPerPrompt - 1) { _ = draft.add(name: "a", kind: .file, size: 1, token: UploadToken()) }
        let one = Self.info("q1"), two = Self.info("q2")
        _ = draft.restore([PromptAttachment(number: 1, id: one.id, info: one), PromptAttachment(number: 2, id: two.id, info: two)], text: "")
        #expect(draft.items.count == AttachmentLimits.maxPerPrompt)
    }

    @Test func missingIDIsReadFromTheDaemonsMessage() {
        let id = Self.info("m").id
        #expect(ComposerAttachments.missingID(in: ProtocolError(code: .attachmentNotFound, message: "No attachment \(id.rawValue)")) == id)
        #expect(ComposerAttachments.missingID(in: ProtocolError(code: .notFound, message: "No attachment \(id.rawValue)")) == nil)
        #expect(ComposerAttachments.missingID(in: ProtocolError(code: .attachmentNotFound, message: "gone")) == nil)
    }

    @Test func missingIDRejectsMalformedMessages() {
        let hex = Self.info("m").id.rawValue
        func parse(_ message: String) -> AttachmentID? {
            ComposerAttachments.missingID(in: ProtocolError(code: .attachmentNotFound, message: message))
        }
        #expect(parse("") == nil)
        #expect(parse("No attachment ") == nil)
        #expect(parse("No attachment \(hex.prefix(63))") == nil)
        #expect(parse("No attachment \(hex.uppercased())") == nil)
        #expect(parse("No attachment \(String(repeating: "g", count: 64))") == nil)
        #expect(parse("No attachment \(hex)0") == nil) // 65 hex chars is not an id
        #expect(parse("Error: No attachment \(hex).") == AttachmentID(rawValue: hex))
    }

    @Test func markMissingTouchesOnlyThatID() {
        var (draft, _, _) = Self.two()
        draft.markMissing(Self.info("zzz").id)
        #expect(draft.items.map(\.state) == [.ready, .uploading(0.5)])
        draft.markMissing(Self.info("a").id)
        #expect(draft.item(1)?.state == .missing)
    }

    @Test func codableKeepsOnlyReadyItemsAndNeverReusesNumbers() throws {
        var (draft, _, _) = Self.two()
        _ = draft.add(name: "c", kind: .file, size: 1, token: UploadToken())
        let decoded = try PercolatorJSON.decoder().decode(ComposerAttachments.self, from: PercolatorJSON.encoder().encode(draft))
        #expect(decoded.items.map(\.number) == [1])
        #expect(decoded.items.first?.token == nil)
        #expect(decoded.items.first?.state == .ready)
        #expect(decoded.nextNumber == 4)
    }

    @Test func hostileStoredDraftsDecodeWhatTheyCan() throws {
        let id = Self.info("a").id.rawValue
        let json = #"{"nextNumber":1,"items":[{"number":5,"info":{"id":"\#(id)","name":"a","kind":"image","mimeType":"image/png","size":1}},{"number":"x"},{"number":2,"info":{"id":"bad"}}]}"#
        let decoded = try PercolatorJSON.decoder().decode(ComposerAttachments.self, from: Data(json.utf8))
        #expect(decoded.items.map(\.number) == [5])
        #expect(decoded.nextNumber == 6)
        #expect(try PercolatorJSON.decoder().decode(ComposerAttachments.self, from: Data("{}".utf8)).isEmpty)
    }

    private static func storedItem(_ number: Int, seed: String = "a") -> String {
        let id = info(seed).id.rawValue
        return #"{"number":\#(number),"info":{"id":"\#(id)","name":"a","kind":"image","mimeType":"image/png","size":1},"extra":true}"#
    }

    @Test func negativeZeroAndDuplicateNumbersAreDropped() throws {
        let entries = [Self.storedItem(-3), Self.storedItem(0), Self.storedItem(4), Self.storedItem(4, seed: "b")]
        let json = "{\"nextNumber\":2,\"unknown\":1,\"items\":[\(entries.joined(separator: ","))]}"
        let decoded = try PercolatorJSON.decoder().decode(ComposerAttachments.self, from: Data(json.utf8))
        #expect(decoded.items.map(\.number) == [4])
        #expect(decoded.items.first?.info == Self.info("a").withName("a")) // the first of the duplicates wins
        #expect(decoded.nextNumber == 5)
    }

    @Test func moreThanTheLimitIsCutAndNextNumberStaysAheadOfIt() throws {
        let items = (1...(AttachmentLimits.maxPerPrompt + 5)).map { Self.storedItem($0) }.joined(separator: ",")
        let decoded = try PercolatorJSON.decoder().decode(ComposerAttachments.self, from: Data("{\"items\":[\(items)]}".utf8))
        #expect(decoded.items.count == AttachmentLimits.maxPerPrompt)
        #expect(decoded.nextNumber == AttachmentLimits.maxPerPrompt + 1)
    }

    @Test func aNegativeOrWrongTypedNextNumberFallsBackToAboveTheItems() throws {
        let negative = "{\"nextNumber\":-4,\"items\":[\(Self.storedItem(2))]}"
        #expect(try PercolatorJSON.decoder().decode(ComposerAttachments.self, from: Data(negative.utf8)).nextNumber == 3)
        let wrong = "{\"nextNumber\":\"x\",\"items\":[]}"
        #expect(try PercolatorJSON.decoder().decode(ComposerAttachments.self, from: Data(wrong.utf8)).nextNumber == 1)
    }
}

private extension AttachmentInfo {
    /// `storedItem` writes name "a", size 1; the helper `info` writes "<seed>.png", 100.
    func withName(_ name: String) -> AttachmentInfo { AttachmentInfo(id: id, name: name, kind: kind, mimeType: mimeType, size: 1) }
}
