import Foundation
import PercolatorProtocol

/// What to draw for a provider: the named asset when the client has it, else the SF Symbol letter mark. Pure; it does
/// not know which assets exist (`PercolatorUI.ProviderMark` decides).
public struct ProviderIcon: Equatable, Sendable {
    public var assetName: String?
    public var symbol: String

    public init(assetName: String?, symbol: String) {
        self.assetName = assetName
        self.symbol = symbol
    }

    /// The longest asset name kept (a host-supplied name is cut to it).
    public static let maxAssetNameLength = 40

    /// The mark of `info` (Claude's built-in entry while it is unreported). The asset name is host-supplied, so cleaned
    /// like a device name; the symbol is the first ASCII letter of the display name as `<letter>.square.fill`, else
    /// `questionmark.square`.
    public static func icon(for info: ProviderInfo?) -> ProviderIcon {
        let info = ProviderInfo.effective(info)
        let cleaned = info.icon.map {
            String(DeviceName.cleaned($0).prefix(maxAssetNameLength)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return ProviderIcon(
            assetName: cleaned.flatMap { $0.isEmpty ? nil : $0 },
            symbol: symbol(forName: ProviderDisplay.name(for: info)))
    }

    static func symbol(forName name: String) -> String {
        guard let letter = name.lowercased().first(where: { $0.isASCII && $0.isLetter }) else { return "questionmark.square" }
        return "\(letter).square.fill"
    }
}
