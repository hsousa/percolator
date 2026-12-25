import Foundation
import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// What a space's icon draws (#1580): its SF Symbol, else (none, an unknown kind, a name this system doesn't have) the
/// first letter of its name.
public enum SpaceMark: Hashable, Sendable {
    case symbol(String)
    case letter(String)

    public init(icon: SpaceIcon, name: String, isValid: (String) -> Bool = SymbolCatalog.isSystemSymbol) {
        if case .symbol(let symbol) = icon, isValid(symbol) {
            self = .symbol(symbol)
        } else {
            self = .letter(name.trimmingCharacters(in: .whitespacesAndNewlines).first.map { String($0).uppercased() } ?? "?")
        }
    }
}

extension SpaceColor {
    /// The current space's icon; the strip's other icons are neutral.
    public var color: Color {
        switch self {
        case .blue: .blue
        case .teal: .teal
        case .green: .green
        case .purple: .purple
        case .pink: .pink
        case .gray: .gray
        }
    }

    public var name: String {
        switch self {
        case .blue: String(localized: "Blue", bundle: #bundle)
        case .teal: String(localized: "Teal", bundle: #bundle)
        case .green: String(localized: "Green", bundle: #bundle)
        case .purple: String(localized: "Purple", bundle: #bundle)
        case .pink: String(localized: "Pink", bundle: #bundle)
        case .gray: String(localized: "Gray", bundle: #bundle)
        }
    }
}

/// The host's spaces as the sidebar's strip shows them (#1580). Pure.
public struct SpaceStripModel: Equatable {
    /// What a space's icon carries: a count of waiting sessions, else a dot for unread ones. Running shows nothing.
    public enum Badge: Equatable, Sendable {
        case waiting(Int)
        case unread
    }

    public struct Item: Identifiable, Equatable {
        public let space: SidebarSpace
        public let mark: SpaceMark
        public let isCurrent: Bool
        public let badge: Badge?
        public var id: SpaceID { space.id }

        /// The accessibility label: the name and what the badge says.
        public var label: String {
            switch badge {
            case .waiting(let count): String(localized: "\(space.name), \(count) waiting", bundle: #bundle)
            case .unread: String(localized: "\(space.name), unread", bundle: #bundle)
            case nil: space.name
            }
        }
    }

    public let items: [Item]

    /// Nil hides the strip: one space (New Space is in the host's menu), or a daemon without any.
    public init?(
        spaces: [SidebarSpace], shown: SpaceID?, activity: [SpaceID: HostActivity],
        isValid: (String) -> Bool = SymbolCatalog.isSystemSymbol
    ) {
        guard spaces.count > 1 else { return nil }
        items = spaces.map { space in
            Item(
                space: space, mark: SpaceMark(icon: space.icon, name: space.name, isValid: isValid), isCurrent: space.id == shown,
                badge: Self.badge(activity[space.id] ?? HostActivity()))
        }
    }

    static func badge(_ activity: HostActivity) -> Badge? {
        if activity.waiting > 0 { return .waiting(activity.waiting) }
        return activity.unread > 0 ? .unread : nil
    }
}
