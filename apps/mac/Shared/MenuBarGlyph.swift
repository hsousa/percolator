import Foundation

/// The menu bar item's image (#210): a template glyph per build (P for Release, D for Debug so both can run side by
/// side) and per state (the badge variant, a dot at the top right, while something waits). The four image sets live in
/// `MenuBarGlyphs.xcassets` (in `Shared`, so the Mac unit tests can resolve them); their sources are in
/// `resources/brand/menubar`.
enum MenuBarGlyph {
    static let allNames = [false, true].flatMap { isDev in
        [false, true].map { waiting in assetName(waiting: waiting, isDev: isDev) }
    }

    static var isDevBuild: Bool {
        #if DEBUG
        true
        #else
        false
        #endif
    }

    static func assetName(waiting: Bool, isDev: Bool = isDevBuild) -> String {
        "MenuBarGlyph" + (isDev ? "Dev" : "Prod") + (waiting ? "Badge" : "")
    }
}
