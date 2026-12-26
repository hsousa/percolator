import CoreGraphics
import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #1580: the space strip, the New / Edit Space form's name rules, Move to Space and drops on the strip.
@Suite(.timeLimit(.minutes(1))) struct SpaceRulesTests {
    typealias F = SpaceFixtures

    // MARK: Strip

    @Test func oneSpaceOrNoneHidesTheStrip() {
        #expect(SpaceStripModel(spaces: [], shown: nil, activity: [:]) == nil)
        #expect(SpaceStripModel(spaces: [F.space(F.home, "Home")], shown: F.home, activity: [:]) == nil)
        #expect(SpaceStripModel(spaces: F.layout.spaces, shown: F.home, activity: [:])?.items.map(\.id) == [F.home, F.work, F.play])
    }

    @Test func waitingIsACountAndUnreadADotAndTheLabelSaysSo() throws {
        let activity = [F.home: HostActivity(waiting: 2, unread: 3), F.work: HostActivity(unread: 1)]
        let model = try #require(SpaceStripModel(spaces: F.layout.spaces, shown: F.work, activity: activity))
        #expect(model.items.map(\.badge) == [.waiting(2), .unread, nil])
        #expect(model.items.map(\.label) == ["Home, 2 waiting", "Work, unread", "Play"])
        #expect(model.items.map(\.isCurrent) == [false, true, false])
    }

    @Test func aSpaceWithoutADrawableSymbolShowsItsFirstLetter() {
        let valid: (String) -> Bool = { $0 == "house" }
        #expect(SpaceMark(icon: .symbol("house"), name: "home", isValid: valid) == .symbol("house"))
        #expect(SpaceMark(icon: .symbol("from.a.later.system"), name: "home", isValid: valid) == .letter("H"))
        #expect(SpaceMark(icon: .letter, name: "  élan", isValid: valid) == .letter("É"))
        #expect(SpaceMark(icon: .unknown, name: "home", isValid: valid) == .letter("H"))
        #expect(SpaceMark(icon: .letter, name: " ", isValid: valid) == .letter("?"))
    }

    // MARK: Form

    @Test func aNameIsNeededAndUniqueIgnoringCaseButAnEditKeepsItsOwn() {
        let create = SpaceFormRequest(mode: .create), edit = SpaceFormRequest(mode: .edit(F.layout.spaces[1]))
        #expect(SpaceForm.problem("  ", for: create, in: F.layout) == .empty)
        #expect(SpaceForm.problem(" work ", for: create, in: F.layout) == .duplicate)
        #expect(SpaceForm.problem("work", for: edit, in: F.layout) == nil)
        #expect(SpaceForm.problem("home", for: edit, in: F.layout) == .duplicate)
        // A group may share a space's name.
        #expect(SpaceForm.problem("G", for: create, in: F.layout) == nil)
        #expect(SpaceForm.message(for: .empty) == nil, "the disabled button is enough")
        #expect(SpaceForm.message(for: .duplicate) == "A space with this name already exists.")
    }

    @Test func anEditIsStaleOnceItsSpaceIsGone() {
        let edit = SpaceFormRequest(mode: .edit(F.layout.spaces[1]))
        #expect(!edit.isStale(in: F.layout))
        #expect(edit.isStale(in: SidebarLayout(spaces: [F.space(F.home, "Home")])))
        #expect(!SpaceFormRequest(mode: .create).isStale(in: .empty))
    }

    @Test func aNewSpaceSuggestsAColourNoOtherHas() {
        let spaces = [F.space(F.home, "Home", color: .blue), F.space(F.work, "Work", color: .green)]
        #expect(SpaceForm.suggestedColor(in: SidebarLayout(spaces: spaces)) == .teal)
        let all = SpaceColor.named.enumerated().map { F.space(SpaceID(host: F.host, local: "\($0.offset)"), "\($0.offset)", color: $0.element) }
        #expect(SpaceForm.suggestedColor(in: SidebarLayout(spaces: all)) == .blue)
    }

    // MARK: Move to Space

    @Test func moveToSpaceListsEverySpaceWithTheRowsOwnChecked() {
        #expect(MoveToSpaceMenu(moving: .project(F.a), in: F.layout).items.map(\.isCurrent) == [true, false, false])
        #expect(MoveToSpaceMenu(moving: .project(F.b), in: F.layout).items.map(\.isCurrent) == [false, true, false], "its group's")
        #expect(MoveToSpaceMenu(moving: .group(F.group), in: F.layout).items.map(\.name) == ["Home", "Work", "Play"])
        #expect(MoveToSpaceMenu(moving: .session(F.session), in: F.layout).items.isEmpty)
        #expect(MoveToSpaceMenu(moving: .group(GroupID(host: F.host, local: "gone")), in: F.layout).items.isEmpty)
        #expect(MoveToSpaceMenu(moving: .project(F.a), in: SidebarLayout(entries: [.project(F.a)])).items.isEmpty, "no spaces")
    }

    @Test func movingAppendsToTheSpaceAndTheCurrentOneMovesNothing() {
        #expect(MoveToSpaceMenu.ops(moving: .project(F.a), to: F.work, in: F.layout) == [.moveProject(F.a, group: nil, index: 2, space: F.work)])
        #expect(MoveToSpaceMenu.ops(moving: .group(F.group), to: F.play, in: F.layout) == [.moveGroup(F.group, index: 0, space: F.play)])
        #expect(MoveToSpaceMenu.ops(moving: .project(F.a), to: F.home, in: F.layout).isEmpty)
        #expect(MoveToSpaceMenu.ops(moving: .session(F.session), to: F.work, in: F.layout).isEmpty)
    }

    // MARK: Order

    @Test func aSpaceStepsOnePlaceAndStopsAtTheEnds() {
        #expect(SpaceOrder.ops(moving: F.work, .left, in: F.layout) == [.moveSpace(F.work, index: 0)])
        #expect(SpaceOrder.ops(moving: F.home, .right, in: F.layout) == [.moveSpace(F.home, index: 1)])
        #expect(SpaceOrder.ops(moving: F.work, .right, in: F.layout) == [.moveSpace(F.work, index: 2)])
        #expect(SpaceOrder.ops(moving: F.home, .left, in: F.layout).isEmpty)
        #expect(SpaceOrder.ops(moving: F.play, .right, in: F.layout).isEmpty)
        #expect(SpaceOrder.ops(moving: SpaceID(host: F.host, local: "gone"), .left, in: F.layout).isEmpty)
    }

    // MARK: Drops

    /// Three icons 32 wide, 4 apart.
    static let frames: [SpaceID: CGRect] = [
        F.home: CGRect(x: 0, y: 0, width: 32, height: 28), F.work: CGRect(x: 36, y: 0, width: 32, height: 28),
        F.play: CGRect(x: 72, y: 0, width: 32, height: 28),
    ]

    private func target(_ item: SpaceStripItem, _ x: CGFloat, visible: CGFloat = 104) -> SpaceStripDrop.Target? {
        SpaceStripDrop.target(item, at: x, frames: Self.frames, visible: CGRect(x: 0, y: 0, width: visible, height: 28), in: F.layout)
    }

    /// Play is scrolled out, under the New Space button.
    @Test func anIconScrolledOutOfViewTakesNoDrop() {
        #expect(target(.row(.project(F.a)), 80, visible: 70) == nil)
        #expect(target(.row(.project(F.a)), 40, visible: 70) == .into(F.work))
        #expect(target(.space(F.home), 95, visible: 70) == .before(F.play), "after the last one in view")
    }

    @Test func anIconReleasedOverItselfIsAClick() {
        func clicked(_ item: SpaceStripItem, _ x: CGFloat, visible: CGFloat = 104) -> SpaceID? {
            SpaceStripDrop.slippedClick(item, at: x, frames: Self.frames, visible: CGRect(x: 0, y: 0, width: visible, height: 28))
        }
        #expect(clicked(.space(F.work), 40) == F.work)
        #expect(clicked(.space(F.work), 10) == nil)
        #expect(clicked(.space(F.play), 80, visible: 70) == nil)
        #expect(clicked(.row(.project(F.b)), 40) == nil)
    }

    @Test func aProjectOrGroupLandsInTheIconUnderThePointer() {
        #expect(target(.row(.project(F.a)), 40) == .into(F.work))
        #expect(target(.row(.group(F.group)), 80) == .into(F.play))
        #expect(target(.row(.project(F.a)), 10) == nil, "it is there already")
        #expect(target(.row(.project(F.a)), 34) == nil, "between two icons")
        #expect(target(.row(.project(F.a)), 200) == nil)
        #expect(target(.row(.session(F.session)), 40) == nil, "a session stays in its project")
    }

    @Test func aDraggedIconGoesBeforeTheOneWhoseMiddleIsAfterThePointer() {
        #expect(target(.space(F.play), 5) == .before(F.home))
        #expect(target(.space(F.play), 40) == .before(F.work))
        #expect(target(.space(F.home), 60) == .before(F.play))
        #expect(target(.space(F.home), 300) == .before(nil))
        #expect(target(.space(F.home), 10) == nil, "where it is")
        #expect(target(.space(F.play), 300) == nil, "last already")
        #expect(SpaceStripDrop.ops(.space(F.home), to: .before(nil), in: F.layout) == [.moveSpace(F.home, index: 2)])
        #expect(SpaceStripDrop.ops(.space(F.home), to: .into(F.work), in: F.layout).isEmpty)
    }

    @Test func theStripReadsARowsPayloadAndTheListCantReadAnIcon() throws {
        let row = try JSONEncoder().encode(SidebarDragPayload(id: .project(F.a)))
        #expect(try JSONDecoder().decode(SpaceStripItem.self, from: row) == .row(.project(F.a)))
        let icon = try JSONEncoder().encode(SpaceStripItem.space(F.work))
        #expect(try JSONDecoder().decode(SpaceStripItem.self, from: icon) == .space(F.work))
        #expect(throws: (any Error).self) { try JSONDecoder().decode(SidebarDragPayload.self, from: icon) }
    }

    /// #1583: one palette with projects; an older daemon keeps only the first six colours.
    @Test func spacesShareTheProjectsPalette() {
        #expect(SpaceForm.palette(custom: true) == ProjectTint.presets.map(\.hex))
        #expect(Set(SpaceForm.palette(custom: false)) == Set(SpaceColor.named.map(\.hex)))
        #expect(Set(SpaceColor.named.map { ProjectTint.name(of: $0.hex) }) == ["Blue", "Teal", "Green", "Violet", "Pink", "Graphite"])
    }

    @Test func anEmojiIsTheMarkAndOnlyTheCurrentOneIsAtFullStrength() {
        #expect(SpaceMark(icon: .emoji("🏡"), name: "Home") == .emoji("🏡"))
        #expect(SpaceMark(icon: .emoji("home"), name: "Home") == .letter("H"))
        #expect(SpaceMark.emoji("🏡").opacity(isCurrent: true) == 1)
        #expect(SpaceMark.emoji("🏡").opacity(isCurrent: false) < 1)
        #expect(SpaceMark.letter("H").opacity(isCurrent: false) == 1)
    }
}
