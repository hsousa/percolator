import AppKit
import PercolatorClient
import PercolatorProtocol
import Testing
import UniformTypeIdentifiers
@testable import Percolator_Dev

/// #344: how the page's native requests become AppKit UI (pure plans).
@MainActor @Suite(.timeLimit(.minutes(1))) struct BrowserNativeUITests {
    private let items = [BrowserMenuItem(title: "Back"), BrowserMenuItem(title: "", enabled: false, separator: true),
                         BrowserMenuItem(title: "Spell", checked: true), BrowserMenuItem(title: "Off", enabled: false)]

    @Test func menuEntriesKeepTheirIndices() {
        let menu = BrowserMenu(id: 1, kind: .context, x: 10, y: 20, items: items)
        #expect(BrowserNativeMenuPlan.entries(menu) == [
            .item(index: 0, title: "Back", enabled: true, checked: false), .separator,
            .item(index: 2, title: "Spell", enabled: true, checked: true), .item(index: 3, title: "Off", enabled: false, checked: false),
        ])
        #expect(BrowserNativeMenuPlan.itemID(2) == "browser-native-menu-item-2")
    }

    /// #1228: choosing Copy Link copies its `copy` text here (the host never touches a clipboard); nothing else copies.
    @Test func aChosenItemsCopyTextIsWhatThisMacCopies() {
        let copy = BrowserMenuItem(title: "Copy Link", copy: "https://a.test/x")
        let menu = BrowserMenu(id: 1, kind: .context, x: 1, y: 2, items: [BrowserMenuItem(title: "Open"), copy] + items)
        #expect(BrowserNativeMenuPlan.copyText(menu, chosen: 1) == "https://a.test/x")
        for chosen in [nil, -1, 0, 2, 3, 99] as [Int?] { #expect(BrowserNativeMenuPlan.copyText(menu, chosen: chosen) == nil, "\(String(describing: chosen))") }
        var disabled = menu
        disabled.items[1].enabled = false
        #expect(BrowserNativeMenuPlan.copyText(disabled, chosen: 1) == nil)
        var select = menu
        select.kind = .select
        #expect(BrowserNativeMenuPlan.copyText(select, chosen: 1) == nil)
    }

    @Test func aContextMenuOpensAtTheClick() {
        let menu = BrowserMenu(id: 1, kind: .context, x: 10, y: 20, items: items)
        #expect(BrowserNativeMenuPlan.location(menu, viewHeight: 600) == NSPoint(x: 10, y: 580))
        #expect(BrowserNativeMenuPlan.positioningIndex(menu) == nil && BrowserNativeMenuPlan.fontSize(menu) == nil)
        #expect(BrowserNativeMenuPlan.minimumWidth(menu) == 0)
    }

    @Test func aSelectLinesItsSelectionUpOnTheElement() {
        let select = BrowserMenu(id: 2, kind: .select, x: 20, y: 30, w: 160, h: 22, fontSize: 13, selected: 2, items: items)
        #expect(BrowserNativeMenuPlan.positioningIndex(select) == 2)
        #expect(BrowserNativeMenuPlan.location(select, viewHeight: 600) == NSPoint(x: 20, y: 570))
        #expect(BrowserNativeMenuPlan.fontSize(select) == 13 && BrowserNativeMenuPlan.minimumWidth(select) == 160)
        var unselected = select
        unselected.selected = nil
        #expect(BrowserNativeMenuPlan.positioningIndex(unselected) == nil)
        #expect(BrowserNativeMenuPlan.location(unselected, viewHeight: 600) == NSPoint(x: 20, y: 548), "below the element")
        unselected.selected = 1  // a separator can't sit on the element
        #expect(BrowserNativeMenuPlan.positioningIndex(unselected) == nil)
        unselected.selected = 9
        #expect(BrowserNativeMenuPlan.positioningIndex(unselected) == nil)
        unselected.selected = -1
        #expect(BrowserNativeMenuPlan.positioningIndex(unselected) == nil)
        unselected.selected = 3  // a disabled item still sits on the element (it is the shown value)
        #expect(BrowserNativeMenuPlan.positioningIndex(unselected) == 3)
    }

    @Test func aSelectsOddSizesAreBounded() {
        var select = BrowserMenu(id: 2, kind: .select, x: 0, y: 0, w: -5, h: 22, fontSize: 0, items: items)
        #expect(BrowserNativeMenuPlan.minimumWidth(select) == 0 && BrowserNativeMenuPlan.fontSize(select) == nil)
        select.w = 1e9
        select.fontSize = 500
        #expect(BrowserNativeMenuPlan.minimumWidth(select) == BrowserNativeMenuPlan.maxWidth)
        #expect(BrowserNativeMenuPlan.fontSize(select) == BrowserNativeMenuPlan.maxFontSize)
    }

    @Test func hugeMenusAreClipped() {
        let long = String(repeating: "x", count: 1000)
        let many = (0..<2000).map { BrowserMenuItem(title: $0 == 0 ? long : "i\($0)") }
        let entries = BrowserNativeMenuPlan.entries(BrowserMenu(id: 1, kind: .select, x: 0, y: 0, items: many))
        #expect(entries.count == BrowserNativeMenuPlan.maxItems)
        guard case let .item(index, title, _, _) = entries[0], case let .item(lastIndex, _, _, _) = entries[entries.count - 1] else {
            Issue.record("items expected")
            return
        }
        #expect(index == 0 && title.count == BrowserNativeMenuPlan.maxTitleLength)
        #expect(lastIndex == BrowserNativeMenuPlan.maxItems - 1)
        var select = BrowserMenu(id: 1, kind: .select, x: 0, y: 0, selected: 1500, items: many)
        #expect(BrowserNativeMenuPlan.positioningIndex(select) == nil, "a selection past the clip isn't shown")
        select.selected = 10
        #expect(BrowserNativeMenuPlan.positioningIndex(select) == 10)
    }

    @Test func filePanelsFollowTheMode() {
        let open = BrowserFilePanelPlan(BrowserFileChooser(id: 1, mode: .open, extensions: ["png", "jpg"]))
        #expect(!open.isSave && open.canChooseFiles && !open.canChooseDirectories && !open.allowsMultipleSelection)
        #expect(open.allowedContentTypes == [UTType.png, UTType.jpeg])
        let many = BrowserFilePanelPlan(BrowserFileChooser(id: 2, mode: .multiple))
        #expect(many.allowsMultipleSelection && many.allowedContentTypes.isEmpty)
        let folder = BrowserFilePanelPlan(BrowserFileChooser(id: 3, mode: .folder))
        #expect(folder.canChooseDirectories && !folder.canChooseFiles)
        let save = BrowserFilePanelPlan(BrowserFileChooser(id: 4, mode: .save, title: "Export", defaultName: "a.txt"))
        #expect(save.isSave && save.nameFieldValue == "a.txt" && save.message == "Export")
        #expect(BrowserFilePanelPlan(BrowserFileChooser(id: 5, mode: .open, title: "", defaultName: "x")).message == nil)
        #expect(BrowserFilePanelPlan(BrowserFileChooser(id: 5, mode: .open, defaultName: "x")).nameFieldValue == nil, "open panels take no name")
        #expect(BrowserFilePanelPlan.answer(urls: [URL(fileURLWithPath: "/Users/me/a b.png")]) == .paths(["/Users/me/a b.png"]))
        #expect(BrowserFilePanelPlan.answer(urls: []) == .paths([]))
    }

    @Test func oddFileFiltersAreNormalisedOrDropped() {
        let odd = BrowserFilePanelPlan(BrowserFileChooser(id: 1, mode: .open, extensions: ["", " ", ".PNG", "png", "jpeg", "jpg", "*"]))
        #expect(odd.allowedContentTypes == [UTType.png, UTType.jpeg], "empty, wildcard and repeats dropped; a leading dot and case ignored")
        let none = BrowserFilePanelPlan(BrowserFileChooser(id: 2, mode: .open, extensions: ["", "."]))
        #expect(none.allowedContentTypes.isEmpty, "nothing usable = any file")
        let unknown = BrowserFilePanelPlan(BrowserFileChooser(id: 3, mode: .open, extensions: ["zzqq"]))
        #expect(unknown.allowedContentTypes.count == 1 && unknown.allowedContentTypes[0].preferredFilenameExtension == "zzqq")
        let save = BrowserFilePanelPlan(BrowserFileChooser(id: 4, mode: .save, defaultName: ""))
        #expect(save.nameFieldValue == nil, "an empty suggested name is no name")
        let path = BrowserFilePanelPlan(BrowserFileChooser(id: 5, mode: .save, defaultName: "../../etc/x.txt"))
        #expect(path.nameFieldValue == "x.txt", "a name, never a path")
    }

    @Test func permissionTextNamesTheSiteAndWhatItWants() {
        let both = BrowserPermission(id: 1, origin: "https://meet.example:8443", kinds: ["camera", "microphone"])
        #expect(BrowserPermissionPrompt.message(both) == "Allow meet.example to use your camera and microphone?")
        #expect(BrowserPermissionPrompt.information(both).contains("https://meet.example:8443"))
        #expect(BrowserPermissionPrompt.information(both).contains("Deny blocks this site from asking again"))
        #expect(BrowserPermissionPrompt.kindText(["top-level-storage-access", "storage-access"])
            == "its data on related sites and its data on other sites")
        #expect(BrowserPermissionPrompt.kindText(["geolocation"]) == "your location")
        #expect(BrowserPermissionPrompt.kindText(["local-fonts", "clipboard", "notifications"]) == "your installed fonts, the clipboard and notifications")
        #expect(BrowserPermissionPrompt.kindText(["other"]) == "another feature")
        #expect(BrowserPermissionPrompt.kindText([]) == "another feature")
        #expect(BrowserPermissionPrompt.kindText(["camera", "clipboard", "geolocation"]) == "your camera, the clipboard and your location")
        #expect(BrowserPermissionPrompt.kindText(["window-management"]) == "another feature (window-management)")
        #expect(BrowserPermissionPrompt.message(BrowserPermission(id: 2, origin: "not a url", kinds: ["camera"])) == "Allow not a url to use your camera?")
    }

    @Test func thePermissionSheetDeniesOnReturnAndEscape() {
        let (alert, deny, allow) = BrowserPermissionPrompt.makeAlert(BrowserPermission(id: 1, origin: "https://a.test", kinds: ["camera"]))
        #expect(alert.buttons.first === deny && alert.buttons.last === allow)
        // Return: Deny is the default button (AppKit gives the default cell Return as its key; one key per button).
        #expect(deny.keyEquivalent == "\r" && allow.keyEquivalent.isEmpty)
        #expect(alert.window.defaultButtonCell === deny.cell)
        #expect(deny.accessibilityIdentifier() == BrowserNativeIDs.permissionDeny && allow.accessibilityIdentifier() == BrowserNativeIDs.permissionAllow)
        #expect(alert.window.identifier?.rawValue == BrowserNativeIDs.permissionSheet)
    }

    @Test func escapeInTheSheetClicksDenyAndNothingElse() throws {
        let (alert, _, _) = BrowserPermissionPrompt.makeAlert(BrowserPermission(id: 1, origin: "https://a.test", kinds: ["camera"]))
        let sheet = alert.window
        var clicks = 0
        func press(_ code: UInt16, _ flags: NSEvent.ModifierFlags = [], in window: NSWindow?, sheet: NSWindow?) -> Bool {
            BrowserPermissionPrompt.escapeDenies(keyCode: code, flags: flags, in: window, sheet: sheet) { clicks += 1 }
        }
        let other = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10), styleMask: [.titled], backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        #expect(!press(53, in: other, sheet: sheet), "another window's Escape passes")
        #expect(!press(0, in: sheet, sheet: sheet))
        #expect(!press(53, .command, in: sheet, sheet: sheet))
        #expect(!press(53, in: nil, sheet: sheet))
        #expect(clicks == 0)
        #expect(press(53, .function, in: sheet, sheet: sheet))
        #expect(clicks == 1)
        #expect(!press(53, in: sheet, sheet: nil), "sheet gone")
        #expect(clicks == 1)
    }
}
