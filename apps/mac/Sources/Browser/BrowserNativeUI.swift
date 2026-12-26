import AppKit
import PercolatorClient
import PercolatorProtocol
import UniformTypeIdentifiers

/// The page's native requests (#344) as this app shows them. Each shown request ends in exactly one
/// `BrowserTabModel.answer(_:with:)`, or none when it was cancelled or replaced first (the daemon refuses it then).

enum BrowserNativeIDs {
    static let filePanel = "browser-file-panel"
    static let permissionSheet = "browser-permission-sheet"
    static let permissionAllow = "browser-permission-allow"
    static let permissionDeny = "browser-permission-deny"
}

/// A context menu or `<select>` popup as an `NSMenu` (pure parts).
enum BrowserNativeMenuPlan {
    enum Entry: Equatable {
        case separator
        case item(index: Int, title: String, enabled: Bool, checked: Bool)
    }

    /// The host's own bounds (`native_ui.h` `kMaxMenuItems`, `kMaxMenuTitle`), kept here too: never trust the wire.
    static let maxItems = 500
    static let maxTitleLength = 256
    /// A `<select>`'s width and font size, bounded (a page can claim anything).
    static let maxWidth: CGFloat = 4096
    static let maxFontSize: CGFloat = 72

    /// One entry per item, in order: an answer's index is the item's index in `menu.items` (the first `maxItems`).
    static func entries(_ menu: BrowserMenu) -> [Entry] {
        menu.items.prefix(maxItems).enumerated().map { index, item in
            item.separator ? .separator
                : .item(index: index, title: String(item.title.prefix(maxTitleLength)), enabled: item.enabled, checked: item.checked)
        }
    }

    /// `<select>`: its selected item sits on the element; nil for a context menu, no or a bad selection (a separator,
    /// out of range or past the clip).
    static func positioningIndex(_ menu: BrowserMenu) -> Int? {
        guard menu.kind == .select, let selected = menu.selected, selected >= 0, selected < min(menu.items.count, maxItems),
              !menu.items[selected].separator else { return nil }
        return selected
    }

    /// In the surface view's own (unflipped) coordinates: the click, the element's top-left (its selection lines up
    /// there), or just below the element when nothing is selected.
    static func location(_ menu: BrowserMenu, viewHeight: CGFloat) -> NSPoint {
        let below = menu.kind == .select && positioningIndex(menu) == nil ? (menu.h ?? 0) : 0
        return NSPoint(x: menu.x, y: viewHeight - menu.y - below)
    }

    static func fontSize(_ menu: BrowserMenu) -> CGFloat? {
        guard menu.kind == .select, let size = menu.fontSize, size.isFinite, size > 0 else { return nil }
        return min(CGFloat(size), maxFontSize)
    }

    static func minimumWidth(_ menu: BrowserMenu) -> CGFloat {
        guard menu.kind == .select, let width = menu.w, width.isFinite else { return 0 }
        return min(max(CGFloat(width), 0), maxWidth)
    }

    static func itemID(_ index: Int) -> String { "browser-native-menu-item-\(index)" }

    /// The text to copy on this Mac for the chosen item (Copy Link, #1228): an enabled context-menu item's `copy`, else nil.
    static func copyText(_ menu: BrowserMenu, chosen: Int?) -> String? {
        guard menu.kind == .context, let chosen, chosen >= 0, chosen < min(menu.items.count, maxItems) else { return nil }
        let item = menu.items[chosen]
        guard item.enabled, !item.separator else { return nil }
        return item.copy
    }

    /// The link a context menu was opened on, with its Copy Link item's index: the app's own rows go right after it (#1617).
    static func link(_ menu: BrowserMenu) -> (index: Int, url: String)? {
        for index in menu.items.prefix(maxItems).indices {
            if let url = copyText(menu, chosen: index) { return (index, url) }
        }
        return nil
    }
}

/// An `NSOpenPanel` / `NSSavePanel` for a file chooser (pure parts).
struct BrowserFilePanelPlan: Equatable {
    var isSave: Bool
    var canChooseFiles: Bool
    var canChooseDirectories: Bool
    var allowsMultipleSelection: Bool
    /// Empty = any file (also when no extension maps to a type).
    var allowedContentTypes: [UTType]
    var nameFieldValue: String?
    var message: String?

    init(_ chooser: BrowserFileChooser) {
        isSave = chooser.mode == .save
        canChooseFiles = chooser.mode != .folder
        canChooseDirectories = chooser.mode == .folder
        allowsMultipleSelection = chooser.mode == .multiple
        allowedContentTypes = Self.types(chooser.extensions)
        nameFieldValue = chooser.mode == .save ? chooser.defaultName.flatMap(Self.fileName) : nil
        message = chooser.title.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Bare extensions (trimmed, leading dots dropped, lowercased); empty, wildcard or path-like ones dropped, repeats once.
    private static func types(_ extensions: [String]) -> [UTType] {
        var types: [UTType] = []
        for raw in extensions {
            var ext = Substring(raw.trimmingCharacters(in: .whitespaces).lowercased())
            while ext.first == "." { ext = ext.dropFirst() }
            guard !ext.isEmpty, !ext.contains("*"), !ext.contains("/"), let type = UTType(filenameExtension: String(ext)),
                  !types.contains(type) else { continue }
            types.append(type)
        }
        return types
    }

    /// A suggested name only, never a path: its last component; nil when nothing usable is left.
    private static func fileName(_ name: String) -> String? {
        let last = name.split(separator: "/").last.map(String.init) ?? ""
        return last.isEmpty || last == "." || last == ".." ? nil : last
    }

    /// The chosen files as absolute paths of this Mac; none = cancelled.
    static func answer(urls: [URL]) -> BrowserNativeAnswer { .paths(urls.map(\.path)) }
}

/// The permission sheet's words and buttons (Deny first, default and cancel; Allow only by click or Tab + Space).
enum BrowserPermissionPrompt {
    private static let names = [
        "camera": "your camera", "camera-ptz": "your camera's pan and zoom", "microphone": "your microphone",
        "geolocation": "your location", "notifications": "notifications", "local-fonts": "your installed fonts",
        "clipboard": "the clipboard", "screen": "your screen", "screen-audio": "your screen's audio", "midi": "MIDI devices",
        "storage-access": "its data on other sites", "top-level-storage-access": "its data on related sites",
        "other": "another feature",
    ]

    /// "your camera and microphone": a "your" right after another "your" is dropped.
    static func kindText(_ kinds: [String]) -> String {
        var words: [String] = []
        for kind in kinds {
            let word = names[kind] ?? "another feature (\(kind))"
            words.append(words.last?.hasPrefix("your ") == true && word.hasPrefix("your ") ? String(word.dropFirst(5)) : word)
        }
        switch words.count {
        case 0: return names["other"] ?? "another feature"
        case 1: return words[0]
        default: return words.dropLast().joined(separator: ", ") + " and " + (words.last ?? "")
        }
    }

    static func message(_ permission: BrowserPermission) -> String {
        let site = URL(string: permission.origin)?.host() ?? permission.origin
        return "Allow \(site) to use \(kindText(permission.kinds))?"
    }

    static func information(_ permission: BrowserPermission) -> String {
        "\(permission.origin) asks in a browser tab. Deny blocks this site from asking again in this browser."
    }

    @MainActor
    static func makeAlert(_ permission: BrowserPermission) -> (alert: NSAlert, deny: NSButton, allow: NSButton) {
        let alert = NSAlert()
        alert.messageText = message(permission)
        alert.informativeText = information(permission)
        let deny = alert.addButton(withTitle: String(localized: "Deny"))
        let allow = alert.addButton(withTitle: String(localized: "Allow"))
        alert.layout()
        // Return: Deny is the window's default button (AppKit ties that to its Return key equivalent: a button holds one
        // key, so Escape reaches Deny through `escapeDenies` while the sheet is up). Allow has no key at all.
        deny.keyEquivalent = "\r"
        allow.keyEquivalent = ""
        alert.window.defaultButtonCell = deny.cell as? NSButtonCell
        deny.setAccessibilityIdentifier(BrowserNativeIDs.permissionDeny)
        allow.setAccessibilityIdentifier(BrowserNativeIDs.permissionAllow)
        alert.window.identifier = NSUserInterfaceItemIdentifier(BrowserNativeIDs.permissionSheet)
        return (alert, deny, allow)
    }

    /// A local key-down monitor's body while the sheet is up: Escape (no modifiers but Fn) in `sheet` runs `deny` and is
    /// consumed (true); every other key passes.
    @MainActor
    static func escapeDenies(keyCode: UInt16, flags: NSEvent.ModifierFlags, in window: NSWindow?, sheet: NSWindow?,
                             deny: () -> Void) -> Bool {
        let mods = flags.intersection(.deviceIndependentFlagsMask).subtracting([.function, .numericPad, .capsLock])
        guard keyCode == escapeKeyCode, mods.isEmpty, let sheet, window === sheet else { return false }
        deny()
        return true
    }

    static let escapeKeyCode: UInt16 = 53
}

/// The chosen item of a popped-up menu.
@MainActor private final class BrowserMenuTarget: NSObject {
    var chosen: Int?
    /// The app's own rows (`BrowserLinkMenuItem`), and the one chosen: never an index the page hears.
    var added: [BrowserLinkMenuItem] = []
    var chosenAdded: BrowserLinkMenuItem?
    @objc func choose(_ sender: NSMenuItem) { chosen = sender.tag }
    @objc func chooseAdded(_ sender: NSMenuItem) { if added.indices.contains(sender.tag) { chosenAdded = added[sender.tag] } }

    func menuItems() -> [NSMenuItem] {
        added.enumerated().map { index, row in
            let item = NSMenuItem(title: row.title, action: #selector(chooseAdded(_:)), keyEquivalent: "")
            item.target = self
            item.tag = index
            item.setAccessibilityIdentifier(row.id)
            return item
        }
    }
}

/// One local event monitor, removed at most once (a sheet's completion and its take-down may both end it).
@MainActor private final class BrowserKeyMonitor {
    private var token: Any?
    private let removeMonitor: @MainActor (Any) -> Void

    init(_ token: Any?, remove: @escaping @MainActor (Any) -> Void) {
        self.token = token
        removeMonitor = remove
    }

    func remove() {
        if let token { removeMonitor(token) }
        token = nil
    }
}

/// Shows one tab's pending native request for the surface that owns it (`BrowserTabModel.nativeOwner`) and answers it.
@MainActor
final class BrowserNativePresenter {
    /// How each UI is shown (test seam). `popUp` returns when the menu closes; the sheets call `done` once they end;
    /// `endSheet(parent, sheet, code)` ends one (its `done` follows); `addKeyMonitor` installs a key-down handler
    /// (key code, flags, event window → consumed) and returns its token for `removeKeyMonitor`.
    @MainActor struct Seams {
        typealias Done = @MainActor (NSApplication.ModalResponse) -> Void
        typealias KeyHandler = @MainActor (UInt16, NSEvent.ModifierFlags, NSWindow?) -> Bool

        var popUp: @MainActor (NSMenu, NSMenuItem?, NSPoint, NSView) -> Void = { menu, item, point, view in
            _ = menu.popUp(positioning: item, at: point, in: view)
        }
        var beginPanel: @MainActor (NSSavePanel, NSWindow, @escaping Done) -> Void =
            { panel, window, done in panel.beginSheetModal(for: window) { done($0) } }
        var beginAlert: @MainActor (NSAlert, NSWindow, @escaping Done) -> Void =
            { alert, window, done in alert.beginSheetModal(for: window) { done($0) } }
        var endSheet: @MainActor (NSWindow, NSWindow, NSApplication.ModalResponse) -> Void =
            { parent, sheet, code in parent.endSheet(sheet, returnCode: code) }
        var addKeyMonitor: @MainActor (@escaping KeyHandler) -> Any? = { handler in
            NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                let consumed = MainActor.assumeIsolated { handler(event.keyCode, event.modifierFlags, event.window) }
                return consumed ? nil : event
            }
        }
        var removeKeyMonitor: @MainActor (Any) -> Void = { NSEvent.removeMonitor($0) }
        var copy: @MainActor (String) -> Void = { text in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
    }

    /// The presenters of every surface of a tab that is in a window (weak), so its native UI can move between them.
    private static let surfaces = NSMapTable<BrowserTabModel, NSHashTable<BrowserNativePresenter>>.weakToStrongObjects()

    var seams = Seams()
    /// The app's own rows for the link a context menu was opened on (#1617).
    var linkItems: (@MainActor (String) -> [BrowserLinkMenuItem])?
    /// The request on screen (nil: none).
    private(set) var shownID: Int?
    private let model: BrowserTabModel
    private weak var view: NSView?
    private var dismiss: (@MainActor () -> Void)?
    /// A menu is about to pop up or tracks: a request arriving meanwhile shows once it closes, never nested in it.
    private var tracking = false

    init(model: BrowserTabModel, view: NSView) {
        self.model = model
        self.view = view
    }

    private var peers: NSHashTable<BrowserNativePresenter> {
        if let table = Self.surfaces.object(forKey: model) { return table }
        let table = NSHashTable<BrowserNativePresenter>.weakObjects()
        Self.surfaces.setObject(table, forKey: model)
        return table
    }

    private var viewID: ObjectIdentifier? { view.map(ObjectIdentifier.init) }

    /// This surface takes the tab's native UI (`model.nativeOwner`): the previous owner's open menu or sheet goes
    /// unanswered (never shown twice), the pending request shows here.
    func claim() {
        guard let viewID else { return }
        if model.nativeOwner != viewID {
            for peer in peers.allObjects where peer !== self && peer.viewID == model.nativeOwner { peer.takeDown() }
        }
        peers.add(self)
        model.nativeOwner = viewID
        update(model.pendingNativeUI, owns: true)
    }

    /// The surface leaves its window: what it shows goes unanswered; as the owner it hands the tab's native UI to another
    /// surface of the tab still in a window (which shows the pending request), else to none (the request waits for a
    /// surface to claim it, the daemon's deadline or the tab's stop).
    func leave() {
        takeDown()
        peers.remove(self)
        guard let viewID, model.nativeOwner == viewID else { return }
        model.nativeOwner = nil
        peers.allObjects.first { $0.view?.window != nil }?.claim()
    }

    /// Shows `pending` when this presenter's surface owns the tab's native UI; takes down what it shows once that request
    /// is gone or replaced (no answer: cancelled or refused elsewhere). Owning it with no window to show it in, or a
    /// window already showing a sheet, refuses it at once (the page never waits on UI nobody can see; never queued).
    func update(_ pending: BrowserNativeUI?, owns: Bool) {
        if let shownID, pending?.id != shownID { takeDown() }
        guard let pending, owns, shownID == nil, !tracking else { return }
        guard let view, let window = view.window, window.attachedSheet == nil else {
            model.answer(pending.id, with: pending.refusal)
            return
        }
        shownID = pending.id
        switch pending {
        case .menu(let menu): showMenu(menu, in: view)
        case .fileChooser(let chooser): showPanel(chooser, for: window)
        case .permission(let permission): showAlert(permission, for: window)
        }
    }

    /// Takes the shown UI down without answering (the request is gone, or the surface left its window).
    func takeDown() {
        let close = dismiss
        dismiss = nil
        shownID = nil
        close?()
    }

    private func answer(_ id: Int, _ answer: BrowserNativeAnswer) {
        guard shownID == id else { return } // taken down meanwhile: nothing to answer
        shownID = nil
        dismiss = nil
        model.answer(id, with: answer)
    }

    private func showMenu(_ request: BrowserMenu, in view: NSView) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        if let size = BrowserNativeMenuPlan.fontSize(request) { menu.font = NSFont.menuFont(ofSize: size) }
        menu.minimumWidth = BrowserNativeMenuPlan.minimumWidth(request)
        let target = BrowserMenuTarget()
        let positioningIndex = BrowserNativeMenuPlan.positioningIndex(request)
        var positioning: NSMenuItem?
        let link = BrowserNativeMenuPlan.link(request)
        if let link { target.added = linkItems?(link.url) ?? [] }
        for entry in BrowserNativeMenuPlan.entries(request) {
            switch entry {
            case .separator:
                menu.addItem(.separator())
            case let .item(index, title, enabled, checked):
                let item = NSMenuItem(title: title, action: #selector(BrowserMenuTarget.choose(_:)), keyEquivalent: "")
                item.target = target
                item.tag = index
                item.isEnabled = enabled
                item.state = checked ? .on : .off
                item.setAccessibilityIdentifier(BrowserNativeMenuPlan.itemID(index))
                menu.addItem(item)
                if index == positioningIndex { positioning = item }
                if index == link?.index { for added in target.menuItems() { menu.addItem(added) } }
            }
        }
        let id = request.id
        let location = BrowserNativeMenuPlan.location(request, viewHeight: view.bounds.height)
        dismiss = { [weak menu] in menu?.cancelTracking() }
        tracking = true
        // `popUp` blocks in its tracking loop. Run it from a main run-loop callout (as AppKit's own event dispatch does),
        // never inside a main-actor job such as the caller (the surface's state loop): a run loop nested in a main-queue
        // job doesn't drain other main-actor jobs (hosted-test measured), so the state loop would stall and could never
        // take this menu down (`cancelTracking`) when it is cancelled or replaced.
        let track: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            if self.shownID == id { self.seams.popUp(menu, positioning, location, view) }
            self.tracking = false
            if self.shownID == id, let text = BrowserNativeMenuPlan.copyText(request, chosen: target.chosen) { self.seams.copy(text) }
            let added = self.shownID == id ? target.chosenAdded : nil
            self.answer(id, .index(target.chosen ?? -1))
            // After the answer: the page's own menu is dismissed whatever the row does.
            added?.perform()
            // A request that replaced this menu while it tracked shows now.
            if let viewID = self.viewID { self.update(self.model.pendingNativeUI, owns: self.model.nativeOwner == viewID) }
        }
        let main = CFRunLoopGetMain()
        CFRunLoopPerformBlock(main, CFRunLoopMode.commonModes.rawValue) { MainActor.assumeIsolated { track() } }
        CFRunLoopWakeUp(main)
    }

    private func showPanel(_ chooser: BrowserFileChooser, for window: NSWindow) {
        let plan = BrowserFilePanelPlan(chooser)
        let panel: NSSavePanel
        if plan.isSave {
            panel = NSSavePanel()
            if let name = plan.nameFieldValue { panel.nameFieldStringValue = name }
        } else {
            let open = NSOpenPanel()
            open.canChooseFiles = plan.canChooseFiles
            open.canChooseDirectories = plan.canChooseDirectories
            open.allowsMultipleSelection = plan.allowsMultipleSelection
            panel = open
        }
        if !plan.allowedContentTypes.isEmpty { panel.allowedContentTypes = plan.allowedContentTypes }
        if let message = plan.message { panel.message = message }
        panel.identifier = NSUserInterfaceItemIdentifier(BrowserNativeIDs.filePanel)
        let id = chooser.id
        // Holds the panel until it is answered or taken down (the window only weakly: it owns this presenter's view).
        let endSheet = seams.endSheet
        dismiss = { [weak window] in if let window { endSheet(window, panel, .abort) } }
        seams.beginPanel(panel, window) { [weak self, weak panel] response in
            let urls: [URL]
            if response != .OK {
                urls = []
            } else if let open = panel as? NSOpenPanel {
                urls = open.urls
            } else {
                urls = panel?.url.map { [$0] } ?? []
            }
            self?.answer(id, BrowserFilePanelPlan.answer(urls: urls))
        }
    }

    private func showAlert(_ permission: BrowserPermission, for window: NSWindow) {
        let (alert, _, _) = BrowserPermissionPrompt.makeAlert(permission)
        let id = permission.id
        let sheet = alert.window
        let endSheet = seams.endSheet
        let escape = BrowserKeyMonitor(seams.addKeyMonitor { [weak sheet, weak window] code, flags, eventWindow in
            BrowserPermissionPrompt.escapeDenies(keyCode: code, flags: flags, in: eventWindow, sheet: sheet) {
                // What Deny does: the sheet ends with the first button's return.
                if let sheet, let window { endSheet(window, sheet, .alertFirstButtonReturn) }
            }
        }, remove: seams.removeKeyMonitor)
        let endEscape = { escape.remove() }
        dismiss = { [weak window] in
            endEscape()
            if let window { endSheet(window, sheet, .abort) }
        }
        seams.beginAlert(alert, window) { [weak self] response in
            endEscape()
            self?.answer(id, .allow(response == .alertSecondButtonReturn))
        }
    }
}
