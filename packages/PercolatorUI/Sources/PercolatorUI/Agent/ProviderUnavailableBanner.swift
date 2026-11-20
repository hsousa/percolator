import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// What the unavailable-provider banner can do besides New Session… and Archive (#457), given by the host app. A nil
/// action hides its button.
public struct ProviderRecovery {
    /// Check Again (`DaemonStore.checkProviders`): nil on success (the banner goes once the provider runs), else the error
    /// to show.
    public var checkAgain: (@MainActor () async -> String?)?
    /// Open Settings at the provider's Agents pane.
    public var openSettings: (() -> Void)?
    /// What switching can do (`ProviderSwitchOffer.offer`).
    public var offer: ProviderSwitchOffer
    /// Switch (`DaemonStore.setAgentProvider`): the target and whether it clears the conversation; nil on success, else the
    /// error to show.
    public var onSwitch: (@MainActor (ProviderID, Bool) async -> String?)?

    public init(
        checkAgain: (@MainActor () async -> String?)? = nil, openSettings: (() -> Void)? = nil, offer: ProviderSwitchOffer = .none,
        onSwitch: (@MainActor (ProviderID, Bool) async -> String?)? = nil
    ) {
        self.checkAgain = checkAgain
        self.openSettings = openSettings
        self.offer = offer
        self.onSwitch = onSwitch
    }
}

/// The banner's wording (#235, #457). Pure.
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
        case .clearing:
            String(localized: "Switching starts a new conversation; this one stays in the session's history.", bundle: #bundle)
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

    static func switchTitle(_ target: ProviderInfo, clearing: Bool) -> String {
        let name = ProviderDisplay.name(for: target)
        return clearing ? String(localized: "Switch to \(name)…", bundle: #bundle) : String(localized: "Switch to \(name)", bundle: #bundle)
    }
}

/// Above an agent whose provider isn't registered on the host or can't run there (#235, #457): the composer below is
/// disabled, the transcript stays readable. Check Again re-probes, Open Settings goes to the provider's pane, Switch moves
/// an agent that can still move (a home's started one after a confirmation); New Session… starts over in the same project
/// and Archive (asks only when something still runs, #836), offered when no switch is.
struct ProviderUnavailableBanner: View {
    let block: ProviderBlock
    let recovery: ProviderRecovery
    let onNewSession: (() -> Void)?
    let onArchive: (() -> Void)?

    @State private var checking = false
    @State private var switching = false
    /// After Check Again or a switch: what happened ("Still unavailable…" or the error).
    @State private var result: String?
    @State private var confirmingSwitch: ProviderInfo?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static func message(for block: ProviderBlock) -> String { ProviderBannerText.message(for: block) }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.m) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.statusError).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Text(verbatim: ProviderBannerText.message(for: block))
                    .font(.callout.weight(.semibold))
                    .help(ProviderBannerText.help(for: block) ?? "")
                    .accessibilityIdentifier("provider-unavailable-reason")
                if let searched = ProviderBannerText.help(for: block) {
                    Text(verbatim: searched)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .accessibilityIdentifier("provider-unavailable-searched")
                }
                Text(verbatim: ProviderBannerText.note(for: block, offer: recovery.offer))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("provider-unavailable-note")
                if let result {
                    Text(verbatim: result)
                        .font(.caption)
                        .foregroundStyle(.statusError)
                        .transition(.opacity)
                        .accessibilityIdentifier("provider-unavailable-result")
                }
            }
            Spacer()
            actions
        }
        .padding(.horizontal, Spacing.l)
        .padding(.vertical, Spacing.m)
        .background(.bar)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("provider-unavailable-banner")
        .confirmationDialog(
            confirmingSwitch.map { ProviderBannerText.switchTitle($0, clearing: false) } ?? "",
            isPresented: Binding(get: { confirmingSwitch != nil }, set: { if !$0 { confirmingSwitch = nil } })
        ) {
            if let target = confirmingSwitch {
                Button(ProviderBannerText.switchTitle(target, clearing: false)) { runSwitch(to: target.id, clearing: true) }
                    .accessibilityIdentifier("provider-unavailable-switch-confirm")
            }
            Button(String(localized: "Cancel", bundle: #bundle), role: .cancel) {}
        } message: {
            Text("This home's conversation is cleared and starts again on the new provider; the old one stays in its history.", bundle: #bundle)
        }
    }

    @ViewBuilder private var actions: some View {
        if let checkAgain = recovery.checkAgain {
            Button {
                Task { @MainActor in
                    checking = true
                    result = nil
                    let error = await checkAgain()
                    checking = false
                    // Still shown: the provider still can't run (the banner goes when it can).
                    withAnimation(Motion.toggle(reduceMotion: reduceMotion)) {
                        result = error ?? String(localized: "Still unavailable.", bundle: #bundle)
                    }
                }
            } label: {
                if checking { ProgressView().controlSize(.small) } else { Text("Check Again", bundle: #bundle) }
            }
            .disabled(checking || switching)
            .accessibilityIdentifier("provider-unavailable-check-again")
        }
        if let openSettings = recovery.openSettings {
            Button(action: openSettings) { Text("Open Settings…", bundle: #bundle) }
                .accessibilityIdentifier("provider-unavailable-open-settings")
        }
        switchButtons
        if recovery.offer.targets.isEmpty || recovery.onSwitch == nil {
            if let onNewSession {
                Button(action: onNewSession) { Text("New Session…", bundle: #bundle) }
                    .accessibilityIdentifier("provider-unavailable-new-session")
            }
        }
        if let onArchive {
            Button(action: onArchive) { Text("Archive", bundle: #bundle) }
                .accessibilityIdentifier("provider-unavailable-archive")
        }
    }

    @ViewBuilder private var switchButtons: some View {
        if recovery.onSwitch != nil {
            let clearing = if case .clearing = recovery.offer { true } else { false }
            let targets = recovery.offer.targets
            if targets.count == 1, let target = targets.first {
                Button(ProviderBannerText.switchTitle(target, clearing: clearing)) { pick(target, clearing: clearing) }
                    .disabled(switching || checking)
                    .accessibilityIdentifier("provider-unavailable-switch")
            } else if targets.count > 1 {
                Menu {
                    ForEach(targets) { target in
                        Button(ProviderBannerText.switchTitle(target, clearing: clearing)) { pick(target, clearing: clearing) }
                    }
                } label: {
                    Text("Switch Provider", bundle: #bundle)
                }
                .fixedSize()
                .disabled(switching || checking)
                .accessibilityIdentifier("provider-unavailable-switch")
            }
        }
    }

    private func pick(_ target: ProviderInfo, clearing: Bool) {
        if clearing { confirmingSwitch = target } else { runSwitch(to: target.id, clearing: false) }
    }

    private func runSwitch(to provider: ProviderID, clearing: Bool) {
        guard let onSwitch = recovery.onSwitch else { return }
        Task { @MainActor in
            switching = true
            result = nil
            let error = await onSwitch(provider, clearing)
            switching = false
            withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { result = error }
        }
    }
}
