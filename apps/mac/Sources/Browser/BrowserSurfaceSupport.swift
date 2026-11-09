import AppKit
import PercolatorProtocol

/// The pane's `browser.geometry` (#323): size (rounded points, 1...16384), backing scale (1...4), screen origin (as is,
/// within the daemon's ±1e6; the host rounds it) and window number. nil for an empty or non-finite rect (hidden, mid-layout).
enum BrowserSurfaceGeometry {
    static let maxSide = 16384
    static let maxCoordinate = 1_000_000.0

    static func params(tab: BrowserTabID, screenRect rect: CGRect, backing: CGFloat, windowNumber: Int) -> BrowserGeometryParams? {
        guard rect.minX.isFinite, rect.minY.isFinite, rect.width.isFinite, rect.height.isFinite else { return nil }
        let w = Int(rect.width.rounded()), h = Int(rect.height.rounded())
        guard w >= 1, h >= 1 else { return nil }
        let x = min(max(Double(rect.minX), -maxCoordinate), maxCoordinate)
        let y = min(max(Double(rect.minY), -maxCoordinate), maxCoordinate)
        let scale = min(max(Double(backing), 1), 4)
        let below = (1...Int(Int32.max)).contains(windowNumber) ? windowNumber : nil
        return BrowserGeometryParams(tabID: tab, w: min(w, maxSide), h: min(h, maxSide), scale: scale, x: x, y: y, below: below)
    }
}

/// `cef_cursor_type_t` → `NSCursor` (spike #315 table).
enum BrowserCursor {
    static func cursor(for type: Int) -> NSCursor {
        switch type {
        case 1: .crosshair
        case 2: .pointingHand
        case 3: .iBeam
        case 6, 13, 15, 18: .resizeLeftRight
        case 7, 10, 14, 19: .resizeUpDown
        case 30: .iBeamCursorForVerticalLayout
        case 32: .contextualMenu
        case 33: .dragLink
        case 35, 38, 46: .operationNotAllowed
        case 36, 48: .dragCopy
        case 41: .openHand
        case 42: .closedHand
        default: .arrow
        }
    }
}

/// A ⌘-key the page didn't use, as the keyDown the app's menus match against.
enum BrowserKeyRefeed {
    static func flags(_ mods: UInt8) -> NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if mods & 1 != 0 { flags.insert(.shift) }
        if mods & 2 != 0 { flags.insert(.control) }
        if mods & 4 != 0 { flags.insert(.option) }
        if mods & 8 != 0 { flags.insert(.command) }
        return flags
    }

    static func event(_ key: BrowserHostKeyUnhandled, windowNumber: Int) -> NSEvent? {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags(key.mods), timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: windowNumber, context: nil, characters: key.chars, charactersIgnoringModifiers: key.chars, isARepeat: false,
            keyCode: key.code
        )
    }
}

enum BrowserLayerChange: Equatable {
    case none
    case show(UInt32)
    case clear
}

/// What the surface does with its `CALayerHost` when the tab's context id changes.
enum BrowserLayerPlan {
    static func change(from current: UInt32?, to next: UInt32?) -> BrowserLayerChange {
        switch (current, next) {
        case (nil, nil): .none
        case (.some, nil): .clear
        case let (current, next?): current == next ? .none : .show(next)
        }
    }
}

/// Which browser tab view a tab gets: with the browser host opted in (`browserHostView` user default; `-browserHostView
/// YES` launch args in UI tests) This Mac's tabs show the host's page itself (#323) and a remote host's tabs its video
/// (#317); off, every tab is the WKWebView tab (until #320).
enum BrowserBackend {
    enum Kind: Equatable { case webView, localHost, remoteMedia }

    static let defaultsKey = "browserHostView"

    static func kind(isLocal: Bool, enabled: Bool) -> Kind {
        guard enabled else { return .webView }
        return isLocal ? .localHost : .remoteMedia
    }

    static func usesHost(isLocal: Bool, enabled: Bool) -> Bool { kind(isLocal: isLocal, enabled: enabled) == .localHost }
}
