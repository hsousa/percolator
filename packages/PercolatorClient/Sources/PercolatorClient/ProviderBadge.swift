import Foundation
import PercolatorProtocol

/// When a sidebar session row shows its provider. A client preference (the Mac app's `UserDefaults`), never daemon state.
public enum ProviderBadgeMode: String, CaseIterable, Sendable {
    case always, different, never

    /// The `UserDefaults` / `@AppStorage` key.
    public static let storageKey = "providerBadgeMode"
    public static let `default`: ProviderBadgeMode = .different

    /// The mode stored as `raw`; the default for nothing or a string this build doesn't know.
    public init(stored raw: String?) {
        self = raw.flatMap(ProviderBadgeMode.init(rawValue:)) ?? Self.default
    }
}

/// Which provider a sidebar row names, and how. Pure.
public enum ProviderBadge {
    /// What a row shows: the provider and its display name.
    public struct Label: Equatable, Sendable {
        public var provider: ProviderID
        public var name: String
        public var icon: ProviderIcon
        public init(provider: ProviderID, name: String, icon: ProviderIcon = ProviderIcon(assetName: nil, symbol: "questionmark.square")) {
            self.provider = provider
            self.name = name
            self.icon = icon
        }
    }

    /// The provider of the first agent (in session order) that qualifies under `mode`: any agent for `always`, one whose
    /// provider differs from the project's effective default (`ProviderAvailability.effectiveProvider`: its default while
    /// `providers` lists it available, else Claude, #235) for `different`. Nil for `never`, an archived session or one
    /// with no agents.
    public static func provider(
        for session: Session, project: Project?, providers: [ProviderInfo], mode: ProviderBadgeMode
    ) -> ProviderID? {
        guard mode != .never, session.status != .archived else { return nil }
        let projectDefault = ProviderAvailability.effectiveProvider(of: project, in: providers)
        return session.agents.map(\.resolvedProvider).first { mode == .always || $0 != projectDefault }
    }

    /// The label a row shows for `provider`, named from the host's info (an unlisted id shows as itself).
    public static func label(for provider: ProviderID, info: ProviderInfo?) -> Label {
        let info = info ?? .unknown(provider)
        return Label(provider: provider, name: ProviderDisplay.name(for: info), icon: ProviderIcon.icon(for: info))
    }

    /// The mark only tells providers apart, so it shows when the host registers two or more.
    public static func isShown(registeredProviders count: Int) -> Bool { count >= 2 }
}
