import Foundation
import PercolatorProtocol
import Testing
@testable import Percolator_Dev

@Suite(.timeLimit(.minutes(1))) struct SessionNamingPaneModelTests {
    private func settings(
        enabled: Bool = true, models: [String] = ["apple", "cheapest"], instructions: String? = nil,
        references: [String] = [], apple: Bool? = nil
    ) -> HostSettings {
        HostSettings(
            autoName: .init(enabled: enabled, model: models, instructions: instructions, references: references),
            xcslotShims: true, appleModelAvailable: apple
        )
    }

    private func model(_ settings: HostSettings? = nil) -> SessionNamingPaneModel {
        SessionNamingPaneModel(settings: settings ?? self.settings())
    }

    private func refusal(_ model: SessionNamingPaneModel, _ edit: SessionNamingPaneModel.Edit) -> SessionNamingPaneModel.Refusal? {
        do { _ = try model.write(for: edit) } catch let refusal as SessionNamingPaneModel.Refusal { return refusal } catch { return nil }
        return nil
    }

    // MARK: Reading

    @Test func nilSettingsIsLoading() {
        let model = SessionNamingPaneModel(settings: nil)
        #expect(model.isLoading)
        #expect(model.models.isEmpty)
        #expect(refusal(model, .setEnabled(false)) == .loading)
    }

    @Test func showsWhatTheHostHolds() {
        let model = model(settings(enabled: false, models: ["cheapest", "gpt-x"], instructions: "Short.", references: ["(?<id>#\\d+)"]))
        #expect(!model.isLoading)
        #expect(!model.enabled)
        #expect(model.models.map(\.name) == ["cheapest", "gpt-x", "apple"])
        #expect(model.instructions == "Short.")
        #expect(model.references == ["(?<id>#\\d+)"])
    }

    @Test func nilInstructionsReadAsEmpty() {
        #expect(model(settings(instructions: nil)).instructions == "")
    }

    @Test func rowsKnowTheirIndexAndBounds() {
        let rows = model(settings(models: ["a", "b", "c"])).models
        #expect(rows.map(\.name) == ["a", "b", "c", "apple", "cheapest"])
        #expect(rows.map(\.index) == [0, 1, 2, 3, 4])
        #expect(rows.map(\.isEnabled) == [true, true, true, false, false])
        #expect(rows.map(\.canMoveUp) == [false, true, true, false, false])
        #expect(rows.map(\.canMoveDown) == [true, true, false, false, false])
        #expect(rows.map(\.canRemove) == [true, true, true, false, false])
        #expect(rows.map(\.accessibilityID) == (0..<5).map { "session-naming-model-\($0)" })
    }

    @Test func builtInsAreAlwaysListed() {
        #expect(model(settings(models: ["x"])).models.compactMap(\.builtIn) == [.apple, .cheapest])
        #expect(model(settings()).models.map(\.name) == ["apple", "cheapest"])
        #expect(model(settings()).models.allSatisfy { $0.isEnabled && $0.builtIn != nil })
    }

    @Test func enabledEntriesKeepTheHostsOrderThenDisabledBuiltInsFollow() {
        let rows = model(settings(models: ["gpt-x", "cheapest", "other"])).models
        #expect(rows.map(\.name) == ["gpt-x", "cheapest", "other", "apple"])
        #expect(rows.map(\.isEnabled) == [true, true, true, false])
        let none = model(settings(models: ["gpt-x"])).models
        #expect(none.map(\.name) == ["gpt-x", "apple", "cheapest"])
        #expect(none.map(\.isEnabled) == [true, false, false])
    }

    @Test func builtInsAreRecognisedTrimmedAndCaseInsensitively() {
        let rows = model(settings(models: [" Apple ", "CHEAPEST"])).models
        #expect(rows.map(\.name) == ["apple", "cheapest"])
        #expect(rows.map(\.builtIn) == [.apple, .cheapest])
        #expect(rows.allSatisfy { !$0.canRemove })
    }

    @Test func builtInRowsCanNeverBeRemoved() {
        let model = model(settings(models: ["apple", "x", "cheapest"]))
        #expect(model.models.map(\.canRemove) == [false, true, false])
        #expect(refusal(model, .removeModel(0)) == .builtInNotRemovable)
        #expect(refusal(model, .removeModel(2)) == .builtInNotRemovable)
        // A disabled built-in's row is past the written list.
        #expect(refusal(self.model(settings(models: ["x"])), .removeModel(1)) == .outOfBounds)
        #expect(refusal(self.model(settings(models: ["apple"])), .removeModel(0)) == .builtInNotRemovable)
    }

    @Test func theLastEnabledCustomCannotBeRemoved() {
        let model = model(settings(models: ["x"]))
        #expect(model.models.first?.canRemove == false)
        #expect(refusal(model, .removeModel(0)) == .lastModel)
    }

    @Test func aCustomIsRemovableWhileABuiltInIsOn() throws {
        let model = model(settings(models: ["x", "apple"]))
        #expect(model.models.first?.canRemove == true)
        #expect(try model.write(for: .removeModel(0)).value == .strings(["apple"]))
    }

    @Test func turningABuiltInOffWritesTheListWithoutIt() throws {
        let write = try model(settings(models: ["apple", "x", "cheapest"])).write(for: .setBuiltIn(.apple, enabled: false))
        #expect(write.key == "sessions.autoName.model")
        #expect(write.value == .strings(["x", "cheapest"]))
        #expect(try model(settings(models: ["Apple ", "x"])).write(for: .setBuiltIn(.apple, enabled: false)).value == .strings(["x"]))
    }

    @Test func turningABuiltInOnAppendsIt() throws {
        let write = try model(settings(models: ["cheapest", "x"])).write(for: .setBuiltIn(.apple, enabled: true))
        #expect(write.key == "sessions.autoName.model")
        #expect(write.value == .strings(["cheapest", "x", "apple"]))
        #expect(try model(settings(models: ["x"])).write(for: .setBuiltIn(.cheapest, enabled: true)).value == .strings(["x", "cheapest"]))
    }

    @Test func turningOnAnEnabledBuiltInChangesNothing() throws {
        #expect(try model().write(for: .setBuiltIn(.apple, enabled: true)).value == .strings(["apple", "cheapest"]))
    }

    @Test func turningOffAnAlreadyOffBuiltInLeavesTheListAlone() throws {
        // Off and off again: nothing to drop, the list stays as it is.
        #expect(try model(settings(models: ["x"])).write(for: .setBuiltIn(.apple, enabled: false)).value == .strings(["x"]))
    }

    @Test func turningOffTheLastEnabledEntryIsRefused() {
        #expect(refusal(model(settings(models: ["cheapest"])), .setBuiltIn(.cheapest, enabled: false)) == .lastModel)
        #expect(refusal(model(settings(models: [" APPLE"])), .setBuiltIn(.apple, enabled: false)) == .lastModel)
        #expect(refusal(model(settings(models: ["apple", "cheapest"])), .setBuiltIn(.apple, enabled: false)) == nil)
    }

    @Test func turningABuiltInOnPastTheCapIsRefused() {
        let eight = model(settings(models: ["a", "b", "c", "d", "e", "f", "g", "h"]))
        #expect(refusal(eight, .setBuiltIn(.apple, enabled: true)) == .tooManyModels)
        let seven = model(settings(models: ["a", "b", "c", "d", "e", "f", "g"]))
        #expect(refusal(seven, .setBuiltIn(.apple, enabled: true)) == nil)
    }

    @Test func addingABuiltInsNameEnablesItInsteadOfDuplicating() throws {
        let model = model(settings(models: ["x"]))
        #expect(try model.write(for: .addModel("Apple")).value == .strings(["x", "apple"]))
        #expect(try model.write(for: .addModel(" cheapest ")).value == .strings(["x", "cheapest"]))
        #expect(try model.write(for: .addModel("APPLE")).key == "sessions.autoName.model")
        // Already on: still a duplicate.
        #expect(refusal(self.model(), .addModel("Apple")) == .duplicateModel)
    }

    @Test func movesSkipDisabledRowsAndStopAtTheEnabledEnd() throws {
        let model = model(settings(models: ["a", "b"]))
        // rows: a, b, apple (off), cheapest (off)
        #expect(model.models.map(\.canMoveDown) == [true, false, false, false])
        #expect(refusal(model, .moveModel(1, up: false)) == .outOfBounds)
        #expect(refusal(model, .moveModel(2, up: true)) == .outOfBounds)
        #expect(refusal(model, .moveModel(2, up: false)) == .outOfBounds)
        #expect(try model.write(for: .moveModel(0, up: false)).value == .strings(["b", "a"]))
    }

    @Test func builtInsMoveLikeAnyEnabledEntry() throws {
        let model = model(settings(models: ["apple", "x", "cheapest"]))
        #expect(try model.write(for: .moveModel(1, up: true)).value == .strings(["x", "apple", "cheapest"]))
        #expect(try model.write(for: .moveModel(0, up: false)).value == .strings(["x", "apple", "cheapest"]))
    }

    @Test func theAppleFlagShowsOnTheAppleRowEnabledOrNot() {
        let on = model(settings(models: ["apple", "x"], apple: false))
        #expect(on.models.map(\.isUnavailable) == [true, false, false])
        let off = model(settings(models: ["x"], apple: false))
        #expect(off.models.map(\.name) == ["x", "apple", "cheapest"])
        #expect(off.models.map(\.isUnavailable) == [false, true, false])
        #expect(off.showsAppleUnavailable)
    }

    @Test func appleIsUnavailableOnlyWhenTheHostSaysSo() {
        #expect(model(settings(apple: false)).models.map(\.isUnavailable) == [true, false])
        #expect(model(settings(apple: true)).models.map(\.isUnavailable) == [false, false])
        #expect(model(settings(apple: nil)).models.map(\.isUnavailable) == [false, false])
        #expect(model(settings(apple: false)).showsAppleUnavailable)
        #expect(!model(settings(apple: true)).showsAppleUnavailable)
        #expect(!model(settings(apple: nil)).showsAppleUnavailable)
        #expect(!SessionNamingPaneModel.appleUnavailableText.isEmpty)
    }

    @Test func builtInsHaveSubtitlesAndToggleIDs() {
        #expect(SessionNamingPaneModel.BuiltIn.apple.toggleID == "session-naming-builtin-apple")
        #expect(SessionNamingPaneModel.BuiltIn.cheapest.toggleID == "session-naming-builtin-cheapest")
        #expect(SessionNamingPaneModel.BuiltIn.allCases.allSatisfy { !$0.subtitle.isEmpty })
    }

    @Test func canAddFollowsTheEightModelCap() {
        // Disabled built-ins don't count towards the cap.
        #expect(model(settings(models: ["a", "b", "c", "d", "e", "f", "g"])).models.count == 9)
        #expect(model(settings(models: ["a", "b", "c", "d", "e", "f", "g"])).canAddModel)
        #expect(!model(settings(models: ["a", "b", "c", "d", "e", "f", "g", "h"])).canAddModel)
        #expect(model(settings()).canAddReference)
        #expect(!model(settings(references: Array(repeating: "(?<id>x)", count: 16))).canAddReference)
    }

    // MARK: Enabled

    @Test func enabledMapsToABool() throws {
        let write = try model().write(for: .setEnabled(false))
        #expect(write.key == "sessions.autoName.enabled")
        #expect(write.value == .bool(false))
        #expect(try model().write(for: .setEnabled(true)).value == .bool(true))
    }

    @Test func keysAreTheDaemonsKeys() {
        #expect(SessionNamingPaneModel.enabledKey == "sessions.autoName.enabled")
        #expect(SessionNamingPaneModel.modelKey == "sessions.autoName.model")
        #expect(SessionNamingPaneModel.instructionsKey == "sessions.autoName.instructions")
        #expect(SessionNamingPaneModel.referencesKey == "sessions.autoName.references")
    }

    // MARK: Models

    @Test func addingAModelAppendsIt() throws {
        let write = try model().write(for: .addModel("  claude-haiku-4-5 "))
        #expect(write.key == "sessions.autoName.model")
        #expect(write.value == .strings(["apple", "cheapest", "claude-haiku-4-5"]))
    }

    @Test func addingABlankModelIsRefused() {
        #expect(refusal(model(), .addModel("")) == .emptyModel)
        #expect(refusal(model(), .addModel("  \n ")) == .emptyModel)
    }

    @Test func addingADuplicateIsRefused() {
        #expect(refusal(model(), .addModel("apple")) == .duplicateModel)
        #expect(refusal(model(), .addModel(" cheapest ")) == .duplicateModel)
    }

    @Test func addingAModelStartingWithADashIsRefused() {
        #expect(refusal(model(), .addModel("-model")) == .modelLeadingDash)
    }

    @Test func addingATooLongModelIsRefused() throws {
        #expect(refusal(model(), .addModel(String(repeating: "a", count: 129))) == .modelTooLong)
        // 128 bytes pass; the limit counts UTF-8 bytes, not characters.
        _ = try model().write(for: .addModel(String(repeating: "a", count: 128)))
        #expect(refusal(model(), .addModel(String(repeating: "é", count: 65))) == .modelTooLong)
    }

    @Test func addingAModelWithControlCharactersIsRefused() {
        #expect(refusal(model(), .addModel("a\u{07}b")) == .modelControlCharacters)
        #expect(refusal(model(), .addModel("a\tb")) == .modelControlCharacters)
    }

    @Test func aNinthModelIsRefused() throws {
        let seven = model(settings(models: ["a", "b", "c", "d", "e", "f", "g"]))
        #expect(try seven.write(for: .addModel("h")).value == .strings(["a", "b", "c", "d", "e", "f", "g", "h"]))
        let eight = model(settings(models: ["a", "b", "c", "d", "e", "f", "g", "h"]))
        #expect(refusal(eight, .addModel("i")) == .tooManyModels)
    }

    @Test func removingAModelKeepsTheOrderOfTheRest() throws {
        let model = model(settings(models: ["a", "b", "c"]))
        #expect(try model.write(for: .removeModel(1)).value == .strings(["a", "c"]))
        #expect(try model.write(for: .removeModel(0)).value == .strings(["b", "c"]))
    }

    @Test func removingAnUnknownIndexIsRefused() {
        #expect(refusal(model(), .removeModel(2)) == .outOfBounds)
        #expect(refusal(model(), .removeModel(-1)) == .outOfBounds)
    }

    @Test func movingSwapsWithTheNeighbour() throws {
        let model = model(settings(models: ["a", "b", "c"]))
        #expect(try model.write(for: .moveModel(1, up: true)).value == .strings(["b", "a", "c"]))
        #expect(try model.write(for: .moveModel(1, up: false)).value == .strings(["a", "c", "b"]))
    }

    @Test func movingPastABoundIsRefused() {
        let model = model(settings(models: ["a", "b", "c"]))
        #expect(refusal(model, .moveModel(0, up: true)) == .outOfBounds)
        #expect(refusal(model, .moveModel(2, up: false)) == .outOfBounds)
        #expect(refusal(model, .moveModel(5, up: true)) == .outOfBounds)
    }

    // MARK: Instructions

    @Test func instructionsMapToAString() throws {
        let write = try model().write(for: .setInstructions("Name sessions in German."))
        #expect(write.key == "sessions.autoName.instructions")
        #expect(write.value == .string("Name sessions in German."))
    }

    @Test func blankInstructionsUnsetTheKey() throws {
        #expect(try model().write(for: .setInstructions("")).value == .unset)
        #expect(try model().write(for: .setInstructions("  \n\t ")).value == .unset)
    }

    @Test func instructionsAreTrimmed() throws {
        #expect(try model().write(for: .setInstructions("\n Be brief. \n")).value == .string("Be brief."))
    }

    @Test func overLimitInstructionsAreRefused() throws {
        #expect(refusal(model(), .setInstructions(String(repeating: "a", count: 4097))) == .instructionsTooLong)
        _ = try model().write(for: .setInstructions(String(repeating: "a", count: 4096)))
        #expect(refusal(model(), .setInstructions(String(repeating: "é", count: 2049))) == .instructionsTooLong)
    }

    // MARK: References

    @Test func addingAReferenceAppendsIt() throws {
        let write = try model(settings(references: ["(?<id>A-\\d+)"])).write(for: .addReference(" (?<id>#\\d+) "))
        #expect(write.key == "sessions.autoName.references")
        #expect(write.value == .strings(["(?<id>A-\\d+)", "(?<id>#\\d+)"]))
    }

    @Test func aReferenceWithoutTheIDGroupIsRefused() {
        #expect(refusal(model(), .addReference("#\\d+")) == .referenceNeedsID)
        #expect(refusal(model(), .addReference("(\\d+)")) == .referenceNeedsID)
    }

    @Test func aReferenceThatDoesNotCompileIsRefused() {
        #expect(refusal(model(), .addReference("(?<id>[a-")) == .referenceInvalid)
    }

    @Test func aBlankReferenceIsRefused() {
        #expect(refusal(model(), .addReference("  ")) == .emptyReference)
    }

    @Test func aSeventeenthReferenceIsRefused() throws {
        let fifteen = model(settings(references: (0..<15).map { "(?<id>x\($0))" }))
        #expect(try fifteen.write(for: .addReference("(?<id>y)")).value == .strings((0..<15).map { "(?<id>x\($0))" } + ["(?<id>y)"]))
        let sixteen = model(settings(references: (0..<16).map { "(?<id>x\($0))" }))
        #expect(refusal(sixteen, .addReference("(?<id>y)")) == .tooManyReferences)
    }

    @Test func removingEveryReferenceWritesAnEmptyList() throws {
        let model = model(settings(references: ["(?<id>a)"]))
        let write = try model.write(for: .removeReference(0))
        #expect(write.key == "sessions.autoName.references")
        #expect(write.value == .strings([]))
    }

    @Test func removingAnUnknownReferenceIsRefused() {
        #expect(refusal(model(settings(references: ["(?<id>a)"])), .removeReference(1)) == .outOfBounds)
        #expect(refusal(model(), .removeReference(0)) == .outOfBounds)
    }

    @Test func refusalForReportsWhyOrNil() {
        #expect(model().refusal(for: .addModel("  ")) == .emptyModel)
        #expect(model().refusal(for: .addModel("x")) == nil)
        #expect(model().refusal(for: .addReference("\n")) == .emptyReference)
    }

    @Test func aDuplicateReferenceIsRefused() {
        let model = model(settings(references: ["(?<id>#\\d+)"]))
        #expect(refusal(model, .addReference("(?<id>#\\d+)")) == .duplicateReference)
        #expect(refusal(model, .addReference("  (?<id>#\\d+) ")) == .duplicateReference)
        #expect(refusal(model, .addReference("(?<id>[A-Z]+-\\d+)")) == nil)
    }

    @Test func onlyATooLongInstructionKeepsTheDraft() {
        #expect(SessionNamingPaneModel.Refusal.instructionsTooLong.keepsDraft)
        #expect(!SessionNamingPaneModel.Refusal.duplicateModel.keepsDraft)
        #expect(!SessionNamingPaneModel.Refusal.referenceInvalid.keepsDraft)
    }

    @Test func aTooLongInstructionKeepsTheDraftCommittable() {
        var draft = TextDraft("old")
        draft.text = String(repeating: "x", count: SessionNamingPaneModel.maxInstructionBytes + 1)
        #expect(model().refusal(for: .setInstructions(draft.text)) == .instructionsTooLong)
        // The pane does not mark it committed when refused: it stays dirty and committable.
        #expect(draft.committable == draft.text)
    }

    @Test func everyRefusalHasAMessage() {
        let all: [SessionNamingPaneModel.Refusal] = [
            .loading, .emptyModel, .modelTooLong, .modelControlCharacters, .modelLeadingDash, .duplicateModel, .tooManyModels,
            .lastModel, .builtInNotRemovable, .outOfBounds, .instructionsTooLong, .emptyReference, .referenceNeedsID, .referenceInvalid, .tooManyReferences,
            .duplicateReference,
        ]
        #expect(all.allSatisfy { !$0.message.isEmpty })
        #expect(Set(all.map(\.message)).count == all.count)
    }
}

@Suite(.timeLimit(.minutes(1))) struct TextDraftTests {
    @Test func startsAtTheHostsValue() {
        let draft = TextDraft("one")
        #expect(draft.text == "one")
        #expect(!draft.isDirty)
        #expect(draft.committable == nil)
    }

    @Test func aChangeFromTheHostFillsAnIdleField() {
        var draft = TextDraft("one")
        draft.reseed(to: "two", isEditing: false)
        #expect(draft.text == "two")
        #expect(!draft.isDirty)
    }

    @Test func aChangeFromTheHostFillsAFocusedFieldTheUserHasNotTouched() {
        var draft = TextDraft("one")
        draft.reseed(to: "two", isEditing: true)
        #expect(draft.text == "two")
    }

    @Test func typingIsNeverClobberedWhileEditing() {
        var draft = TextDraft("one")
        draft.text = "one, typing"
        #expect(draft.isDirty)
        draft.reseed(to: "two", isEditing: true)
        #expect(draft.text == "one, typing")
        // The host's newer value is the baseline now, so the pending text still counts as an edit.
        #expect(draft.committable == "one, typing")
    }

    @Test func anUnrelatedEventLeavesTheTextAlone() {
        var draft = TextDraft("one")
        draft.text = "one, typing"
        draft.reseed(to: "one", isEditing: true)
        #expect(draft.text == "one, typing")
        draft.reseed(to: "one", isEditing: false)
        #expect(draft.text == "one, typing")
    }

    @Test func committingReturnsTheTextOnlyWhenItDiffers() {
        var draft = TextDraft("one")
        #expect(draft.committable == nil)
        draft.text = "two"
        #expect(draft.committable == "two")
        draft.text = "one"
        #expect(draft.committable == nil)
    }

    @Test func afterACommitTheHostsEchoLeavesTheText() {
        var draft = TextDraft("one")
        draft.text = "two"
        draft.reseed(to: "two", isEditing: false)
        #expect(draft.text == "two")
        #expect(!draft.isDirty)
    }

    @Test func aValueTheHostChangedWhileTheUserEditedWinsOnceTheUserLeavesUntouched() {
        var draft = TextDraft("one")
        draft.text = "one!"
        draft.reseed(to: "two", isEditing: true)
        draft.text = "one"
        #expect(draft.committable == "one")
    }

    @Test func aCommittedTextIsNotCommittedAgain() {
        var draft = TextDraft("one")
        draft.text = "two"
        #expect(draft.committable == "two")
        draft.markCommitted()
        #expect(draft.committable == nil)
        #expect(!draft.isDirty)
    }

    @Test func theHostsEchoOfACommittedTextLeavesTheField() {
        var draft = TextDraft("one")
        draft.text = "two"
        draft.markCommitted()
        draft.reseed(to: "two", isEditing: false)
        #expect(draft.text == "two")
        #expect(draft.committable == nil)
        // A host that coerced the text (blank instructions unset) wins once the user isn't editing.
        var blank = TextDraft("one")
        blank.text = "   "
        blank.markCommitted()
        blank.reseed(to: "", isEditing: false)
        #expect(blank.text == "")
    }

    @Test func aRefusedCommitDoesNotCommitAgainFromTheOldField() {
        var draft = TextDraft("one")
        draft.text = "two"
        draft.markCommitted()
        // The host kept "one" (refused): no event arrives, the old field going away sends nothing, and the rebuilt
        // field starts from the host's value.
        #expect(draft.committable == nil)
        let rebuilt = TextDraft("one")
        #expect(rebuilt.text == "one")
        #expect(rebuilt.committable == nil)
    }
}
