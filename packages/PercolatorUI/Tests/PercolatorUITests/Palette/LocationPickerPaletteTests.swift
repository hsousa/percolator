import Foundation
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// The location picker as a palette step over its form (#1725), and what it says.
@MainActor @Suite(.timeLimit(.minutes(1))) struct LocationPickerPaletteTests {
    private func picker() -> LocationPickerModel {
        LocationPickerModel(
            location: nil, name: "app", hostName: "Studio", isLocal: false,
            browse: { path in
                let path = path ?? "/h/Code"
                let names = path == "/h/Code" ? ["full", "src"] : []
                return HostDirectory(
                    path: path, home: "/h", parent: (path as NSString).deletingLastPathComponent, entries: names.map { HostEntry(name: $0) },
                    places: ["/h"], projectFolders: [])
            },
            check: { parent, name, _ in
                HostDestination(
                    path: parent + "/" + (name ?? ""), parent: parent, home: "/h", state: parent.hasSuffix("full") ? .notEmpty : .newFolder)
            },
            clock: ManualClock())
    }

    /// A palette opened on a form, the picker pushed over it.
    private func model(_ picker: LocationPickerModel) -> PaletteModel {
        let form = PaletteForm(fields: [PaletteFormField(id: "url", label: "Repository", kind: .text)], submitTitle: "Clone") { _ in nil }
        let model = PaletteModel(
            plugins: [], context: PaletteContext(windowHost: .local, hosts: [PaletteHost(ref: .local, name: "This Mac")]),
            page: PalettePage(id: "clone", title: "Clone", content: .form(form)))
        model.formValues["url"] = "percolator.git"
        model.pushPage(LocationPickerPage.make(picker))
        return model
    }

    @Test func itIsAStepWithoutThePalettesFieldAndBackReturnsToTheForm() {
        let picker = picker()
        let model = model(picker)
        #expect(model.location === picker)
        #expect(model.hidesField)
        #expect(model.breadcrumb == ["Clone", "Choose Location"])
        #expect(!model.handle(.backspaceOnEmpty), "⌫ is the path field's")
        #expect(model.handle(.escape))
        #expect(model.location == nil && model.form != nil)
        #expect(model.formValues == ["url": "percolator.git"] && model.formFocus == "url")
    }

    @Test func theKeysMoveInTheBrowserAndReturnHandsTheFolderOver() async {
        let picker = picker()
        var chosen: [String] = []
        let model = model(picker)
        // A form that keeps the folder in a field gets it after its values are back.
        picker.onChosen = { chosen.append($0); model.formValues["url"]? += " in \($0)" }
        await picker.start()
        #expect(model.handle(.down) && model.handle(.down))
        #expect(picker.browser.selection == "src")
        #expect(model.handle(.commandDown))
        #expect(await waitFor { picker.browser.directory?.path == "/h/Code/src" })
        #expect(model.handle(.commandUp))
        #expect(await waitFor { picker.browser.directory?.path == "/h/Code" })
        #expect(model.handle(.enter))
        #expect(await waitFor { model.location == nil })
        #expect(chosen == ["/h/Code"])
        #expect(model.formValues == ["url": "percolator.git in /h/Code"])
    }

    @Test func returnOnARefusedFolderStays() async {
        let picker = picker()
        picker.onChosen = { _ in Issue.record("chosen") }
        let model = model(picker)
        await picker.start()
        picker.browser.selection = "full"
        #expect(model.handle(.enter))
        #expect(await waitFor { picker.destination?.state == .notEmpty })
        #expect(model.location === picker)
        #expect(LocationPickerText.status(of: picker)?.isProblem == true)
    }

    @Test(arguments: [
        (HostDestination.State.newFolder, "~/Code/app will be created.", false),
        (.emptyFolder, "~/Code/app is empty and will be used.", false),
        (.notEmpty, "~/Code/app already exists and isn’t empty.", true),
        (.notAFolder, "~/Code/app isn’t a folder.", true),
        (.notWritable, "Percolator can’t write to ~/Code.", true),
        (.invalidName, "“app” can’t be used as a folder name.", true),
        (.unchecked, "~/Code/app will be checked when you choose it.", false),
        (.unknown, "The project can’t go there.", true),
    ])
    func everyAnswerSaysWhereOrWhyNot(state: HostDestination.State, text: String, isProblem: Bool) {
        let destination = HostDestination(path: "/h/Code/app", parent: "/h/Code", home: "/h", state: state)
        #expect(LocationPickerText.status(of: destination, name: "app") == .init(text: text, isProblem: isProblem))
    }

    @Test func missingFoldersAndAMissingNameAreSaid() {
        var destination = HostDestination(path: "/h/New/app", parent: "/h/New", home: "/h", state: .newFolder, createsParent: true)
        #expect(LocationPickerText.status(of: destination, name: "app").text == "~/New/app will be created, with the folders it needs.")
        destination = HostDestination(path: "/h/Code", parent: "/h/Code", home: "/h", state: .newFolder)
        #expect(LocationPickerText.status(of: destination, name: nil).text == "~/Code")
    }

    #if os(macOS)
    /// #544: the warning takes its place over the path; an ordinary folder has none.
    @Test func theWarningIsDrawnForARiskyFolderOnly() async {
        func height(_ risk: FolderRisk?) async -> CGFloat {
            let clock = ManualClock()
            let picker = LocationPickerModel(
                location: nil, name: "app", hostName: "Studio", isLocal: false,
                browse: { _ in HostDirectory(path: "/h/x", home: "/h", parent: "/h", entries: [], places: ["/h"], projectFolders: []) },
                check: { parent, _, _ in HostDestination(path: parent + "/app", parent: parent, home: "/h", state: .newFolder, risk: risk) },
                clock: clock)
            await picker.start()
            await clock.waitForSleepers()
            clock.advance(by: .milliseconds(200))
            #expect(await waitFor { picker.destination != nil })
            return NSHostingView(rootView: LocationPickerView(model: picker) {}.frame(width: 700)).fittingSize.height
        }
        let plain = await height(nil)
        #expect(await height(.iCloud) > plain)
        #expect(await height(.unknown) == plain)
    }
    #endif
}
