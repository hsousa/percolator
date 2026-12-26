import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #1583: the icon editor's emoji and Image tab.
@Suite(.timeLimit(.minutes(1))) struct IconEditorTests {
    @Test func aChoiceComesFromAndGoesBackToASpacesOrProjectsIcon() {
        for icon in [SpaceIcon.letter, .symbol("star"), .emoji("🚀")] { #expect(IconChoice(icon)?.spaceIcon == icon) }
        #expect(IconChoice(SpaceIcon.unknown) == nil, "kept until something is picked")
        #expect(IconChoice(SettingsModel.IconDisplay.symbol("star"))?.projectIcon == .symbol("star"))
        #expect(IconChoice(SettingsModel.IconDisplay.emoji("🚀"))?.projectIcon == .emoji("🚀"))
        #expect(IconChoice(SettingsModel.IconDisplay.image("logo.png")) == nil)
        #expect(IconChoice(SettingsModel.IconDisplay.none) == nil)
        #expect(IconChoice.letter.projectIcon == nil, "a space's only")
    }

    @MainActor @Test func theProjectEditorSaysWhatTheDaemonSaid() async {
        let flow = ErrorMessage.editorFlow()
        let refusal = ProtocolError(code: .invalidRequest, message: "That isn't a color.")
        #expect(await flow.run { throw refusal } == .failed)
        #expect(flow.errorText == ErrorMessage.text(for: refusal))
        #expect(flow.errorText != refusal.localizedDescription)
    }

    @Test func everyCommonEmojiIsOneOnce() {
        #expect(EmojiCatalog.common.filter { !EmojiRule.isValid($0) }.isEmpty)
        #expect(Set(EmojiCatalog.common).count == EmojiCatalog.common.count)
        #expect(EmojiCatalog.common.count >= 150)
    }

    @Test func searchGoesOverAllOfThemByName() {
        #expect(EmojiCatalog.search("") == EmojiCatalog.common)
        #expect(EmojiCatalog.search("  ") == EmojiCatalog.common)
        #expect(EmojiCatalog.search("ROCKET") == ["🚀"])
        #expect(EmojiCatalog.search("house gar") == ["🏡"])
        #expect(EmojiCatalog.search("heart").contains("❤️"))
        #expect(EmojiCatalog.search("pizza") == ["🍕"], "a later word counts")
        #expect(EmojiCatalog.search("zzz").isEmpty)
        #expect(EmojiCatalog.named.allSatisfy { EmojiRule.isValid($0.emoji) })
    }

    @Test func aTypedEmojiIsTheResult() {
        #expect(EmojiCatalog.search("🇵🇹") == ["🇵🇹"])
        #expect(EmojiCatalog.search(" 👩🏽‍💻 ") == ["👩🏽‍💻"])
        #expect(EmojiCatalog.search("\u{2764}") == ["❤️"])
    }

    @Test func anEmojiReadsAsItsName() {
        #expect(EmojiCatalog.name(of: "🚀") == "rocket")
        #expect(EmojiCatalog.name(of: "👩‍💻") == "woman")
    }

    @Test func theImageTabsTilesInOrder() {
        typealias Cell = ProjectImageCell
        let logo = IconCandidate(path: "logo.png", kind: .web, token: "l")
        let own = IconCandidate(path: ".percolator/icon.png", kind: .file, token: "t")
        let settings = ProjectSettings(resolvedIcon: .image(path: own.path, token: own.token))
        #expect(Cell.all(settings: settings, state: .searching, choosesFiles: true) == [.chooseFile])
        #expect(Cell.all(settings: settings, state: .results([logo]), choosesFiles: true) == [.chooseFile, .own(own), .found(0, logo)])
        #expect(Cell.all(settings: settings, state: .empty, choosesFiles: false) == [.own(own)])
        #expect(Cell.all(settings: settings, state: .failed("x"), choosesFiles: true) == [.chooseFile, .own(own)])
        #expect(Cell.all(settings: nil, state: .results([logo]), choosesFiles: false) == [.found(0, logo)])
    }
}
