import Foundation
import PercolatorClient
import PercolatorProtocol

/// What the unavailable-provider notice can do besides New Session… and Archive (#457), given by the host app. A nil
/// action hides its button.
public struct ProviderRecovery {
    /// Check Again (`DaemonStore.checkProviders`): nil on success (the banner goes once the provider runs), else the error
    /// to show.
    public var checkAgain: (@MainActor () async -> String?)?
    /// Open Settings at the provider's Agents pane.
    public var openSettings: (() -> Void)?
    /// What switching can do (`ProviderSwitchOffer.offer`).
    public var offer: ProviderSwitchOffer
    /// Switch (`DaemonStore.setAgentProvider`) to the target; nil on success, else the error to show.
    public var onSwitch: (@MainActor (ProviderID) async -> String?)?

    public init(
        checkAgain: (@MainActor () async -> String?)? = nil, openSettings: (() -> Void)? = nil, offer: ProviderSwitchOffer = .none,
        onSwitch: (@MainActor (ProviderID) async -> String?)? = nil
    ) {
        self.checkAgain = checkAgain
        self.openSettings = openSettings
        self.offer = offer
        self.onSwitch = onSwitch
    }
}

/// The notice's wording (#235, #457). Pure.
enum ProviderBannerText {
    /// The headline: the provider and why it can't run (the reason kind's sentence or the host's reason).
    static func message(for block: ProviderBlock) -> String {
        String(localized: "\(block.name) isn't available: \(block.reason)", bundle: #bundle)
    }

    /// The line under it: what this conversation can still do.
    static func note(for block: ProviderBlock, offer: ProviderSwitchOffer) -> String {
        switch offer {
        case .inPlace:
            String(localized: "Nothing has been sent yet, so you can switch provider.", bundle: #bundle)
        case .locked:
            String(localized: "This conversation can't move to another provider. Its transcript stays readable.", bundle: #bundle)
        case .none:
            String(localized: "This conversation can't continue here until \(block.name) runs. Its transcript stays readable.", bundle: #bundle)
        }
    }

    /// Help on the headline: the directories searched for a CLI not found.
    static func help(for block: ProviderBlock) -> String? {
        block.searchedPath.map { String(localized: "Searched: \($0)", bundle: #bundle) }
    }

    static func switchTitle(_ target: ProviderInfo) -> String {
        String(localized: "Switch to \(ProviderDisplay.name(for: target))", bundle: #bundle)
    }
}
