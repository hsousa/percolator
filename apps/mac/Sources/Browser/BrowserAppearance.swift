import AppKit

/// A browser tab's light/dark override (#263), picked from the tab's ⋯ menu. Client-local: one per `BrowserPage` (this
/// window's page for the tab), never sent to the daemon. It drives the page's `prefers-color-scheme` through the web
/// view's `appearance` (WebKit reads the view's effective appearance; hosted-test verified).
enum BrowserAppearance: String, CaseIterable, Identifiable, Sendable {
    /// Follows the app's effective appearance (the web view inherits it).
    case system
    case light
    case dark

    var id: String { rawValue }

    /// What the web view's `appearance` is set to: nil inherits the window's (System).
    var nsAppearanceName: NSAppearance.Name? {
        switch self {
        case .system: nil
        case .light: .aqua
        case .dark: .darkAqua
        }
    }

    var nsAppearance: NSAppearance? { nsAppearanceName.flatMap { NSAppearance(named: $0) } }

    var label: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    /// The ⋯ menu item's accessibility identifier.
    var accessibilityIdentifier: String { "browser-menu-appearance-\(rawValue)" }
}
