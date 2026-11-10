import PercolatorProtocol

/// The ⋯ menu's Appearance choice (#263, #320): what the person picks for a tab's page `prefers-color-scheme`. Maps to
/// the daemon's stored `BrowserTab.appearance` (nil = follow the system, which the daemon applies to the page).
enum BrowserAppearanceChoice: String, CaseIterable, Identifiable, Sendable {
    case system
    case light
    case dark

    var id: String { rawValue }

    /// The choice a tab's stored override shows as (nil = System).
    init(_ stored: BrowserAppearance?) {
        switch stored {
        case nil: self = .system
        case .light?: self = .light
        case .dark?: self = .dark
        }
    }

    /// What `browser.setAppearance` carries: nil clears the override.
    var stored: BrowserAppearance? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }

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
