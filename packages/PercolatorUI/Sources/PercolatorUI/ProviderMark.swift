import PercolatorClient
import SwiftUI

/// The names in `Providers.xcassets`. A provider's `icon` outside this list draws its letter symbol instead.
public enum ProviderAssets {
    public static let names = ["claude", "codex"]
    public static func contains(_ name: String) -> Bool { names.contains(name) }
}

/// A provider's mark: its template image tinted by the surrounding foreground style, else the letter symbol. A fixed
/// 14pt square, so showing or hiding it never shifts the name. Decorative: the provider's name carries the label.
public struct ProviderMark: View {
    public static let size: CGFloat = 14
    private let icon: ProviderIcon

    public init(icon: ProviderIcon) {
        self.icon = icon
    }

    /// What gets drawn: the bundled template image when the provider names one the catalog has, else its letter symbol.
    enum Drawing: Equatable {
        case asset(String)
        case symbol(String)
    }

    nonisolated static func drawing(for icon: ProviderIcon) -> Drawing {
        if let name = icon.assetName, ProviderAssets.contains(name) { return .asset(name) }
        return .symbol(icon.symbol)
    }

    public var body: some View {
        Group {
            switch Self.drawing(for: icon) {
            case .asset(let name): Image(name, bundle: .module).resizable().scaledToFit()
            case .symbol(let symbol): Image(systemName: symbol).resizable().scaledToFit()
            }
        }
        .frame(width: Self.size, height: Self.size)
        .accessibilityHidden(true)
    }
}

/// `<mark> Name`, for pickers and headers.
public struct ProviderLabel: View {
    private let name: String
    private let icon: ProviderIcon

    public init(name: String, icon: ProviderIcon) {
        self.name = name
        self.icon = icon
    }

    public var body: some View {
        Label { Text(verbatim: name) } icon: { ProviderMark(icon: icon) }
    }
}
