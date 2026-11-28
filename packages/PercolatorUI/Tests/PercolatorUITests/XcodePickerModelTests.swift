import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct XcodePickerModelTests {
    static let release = XcodeInstall(path: "/Applications/Xcode.app", version: "27.2", build: "27C5050", selected: true)
    static let beta = XcodeInstall(path: "/Applications/Xcode-beta.app", version: "27.3", build: "27D5", beta: true, betaNumber: 2)
    static let older = XcodeInstall(path: "/Applications/Xcode-26.app", version: "26.4", build: "26E1")
    static let installs = [beta, release, older]

    @Test func theProjectOffersDefaultThenEveryInstalledXcode() {
        let model = XcodePickerModel(installed: Self.installs, choice: nil, scope: .project)
        #expect(model.options.map(\.choice) == [nil, "27.3", "27.2", "26.4"])
        // Default's id is "": every option's id differs (the picker's ForEach).
        #expect(model.options.map(\.id) == ["", "27.3", "27.2", "26.4"])
        #expect(model.options.map(\.title) == ["Default (Xcode 27.2)", "Xcode 27.3 beta 2", "Xcode 27.2", "Xcode 26.4"])
        #expect(model.selection == nil)
        #expect(!model.showsNoneInstalled)
        #expect(model.options.allSatisfy { $0.installed })
    }

    @Test func theSessionInheritsTheProjectsChoice() {
        let named = XcodePickerModel(installed: Self.installs, choice: nil, scope: .session(projectChoice: "26.4"))
        #expect(named.options.first?.title == "Inherit (Xcode 26.4)")
        let none = XcodePickerModel(installed: Self.installs, choice: nil, scope: .session(projectChoice: nil))
        #expect(none.options.first?.title == "Inherit (Default)")
        let gone = XcodePickerModel(installed: Self.installs, choice: "27.9", scope: .session(projectChoice: "25.1"))
        #expect(gone.options.first?.title == "Inherit (25.1)")
        #expect(gone.selection == "27.9")
    }

    @Test func aChoiceSelectsTheXcodeItResolvesTo() {
        #expect(XcodePickerModel(installed: Self.installs, choice: "27.2", scope: .project).selection == "27.2")
        // Stored as a build, shown as its version.
        #expect(XcodePickerModel(installed: Self.installs, choice: "26E1", scope: .project).selection == "26.4")
        // A major alone = its newest release, never a beta.
        #expect(XcodePickerModel(installed: Self.installs, choice: "27", scope: .project).selection == "27.2")
        #expect(XcodePickerModel(installed: Self.installs, choice: "27", scope: .project).options.count == 4)
    }

    @Test func aChoiceNotInstalledStaysListedAndSelected() {
        let model = XcodePickerModel(installed: Self.installs, choice: "25.1", scope: .project)
        #expect(model.selection == "25.1")
        #expect(model.options.last == XcodePickerModel.Option(choice: "25.1", title: "25.1 (not installed)", installed: false))
    }

    @Test func noneInstalledOffersOnlyDefaultAndSaysSo() {
        let empty = XcodePickerModel(installed: [], choice: nil, scope: .project)
        #expect(empty.options.map(\.title) == ["Default"])
        #expect(empty.showsNoneInstalled)
        let stored = XcodePickerModel(installed: [], choice: "27.2", scope: .session(projectChoice: nil))
        #expect(stored.options.map(\.title) == ["Inherit (Default)", "27.2 (not installed)"])
    }

    @Test func anUnknownListGivesNoVerdict() {
        let model = XcodePickerModel(installed: nil, choice: "27.2", scope: .project)
        #expect(model.options.map(\.title) == ["Default", "27.2"])
        #expect(model.options.allSatisfy { $0.installed })
        #expect(!model.showsNoneInstalled)
        #expect(model.selection == "27.2")
    }

    @Test func twoXcodesOfOneVersionAreTheirBuilds() {
        let twin = XcodeInstall(path: "/Applications/Xcode-27.2b.app", version: "27.2", build: "27C5060")
        let model = XcodePickerModel(installed: [Self.release, twin], choice: "27.2", scope: .project)
        #expect(model.options.map(\.choice) == [nil, "27C5050", "27C5060"])
        #expect(model.options.map(\.title) == ["Default (Xcode 27.2 (27C5050))", "Xcode 27.2 (27C5050)", "Xcode 27.2 (27C5060)"])
        // A version stored before the twin appeared: the first release of it.
        #expect(model.selection == "27C5050")
    }

    @Test func anXcodeWithoutABuildOrTwiceIsOneOptionAtMost() {
        let noBuild = XcodeInstall(path: "/Applications/Xcode-copy.app", version: "27.2", build: "")
        let copy = XcodeInstall(path: "/Users/me/Downloads/Xcode.app", version: "27.2", build: "27C5050")
        let model = XcodePickerModel(installed: [copy, noBuild, Self.release], choice: nil, scope: .project)
        #expect(model.options.map(\.id) == ["", "27.2"])
        #expect(XcodePickerModel.distinct([copy, noBuild, Self.release]) == [Self.release])
    }

    @Test func aBetaWithoutItsNumberIsJustABeta() {
        let beta = XcodeInstall(path: "/b", version: "28.0", build: "28A1", beta: true)
        #expect(XcodePickerModel.title(beta) == "Xcode 28.0 beta")
        #expect(XcodePickerModel.install(matching: "28", in: [beta]) == nil)
        #expect(XcodePickerModel.install(matching: "28.0", in: [beta]) == beta)
        #expect(XcodePickerModel.install(matching: "", in: [beta]) == nil)
    }
}
