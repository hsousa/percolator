import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// What the provider-loss alert says (#235): the provider, the host's reason, the projects whose new sessions start on it
/// and the live sessions it runs, and whether Reset Projects to Claude is offered (only with projects). Pure.
struct ProviderLossAlert: Equatable {
    let title: String
    let message: String
    let offersReset: Bool

    init(_ loss: ProviderLoss) {
        // The banner's wording (`ProviderLoss.block`/`explanation`): a provider the host dropped reads as one it doesn't offer.
        title = String(localized: "\(loss.block.name) is no longer available")
        var parts: [String] = []
        if let reason = loss.explanation { parts.append(reason) }
        let projectNames = Self.names(loss.projects.map(\.name))
        switch loss.projects.count {
        case 0: break
        case 1: parts.append(String(localized: "New sessions in \(projectNames) start on it."))
        default: parts.append(String(localized: "New sessions in \(loss.projects.count) projects start on it: \(projectNames)."))
        }
        let sessionNames = Self.names(loss.sessions.map(\.name))
        switch loss.sessions.count {
        case 0: break
        case 1: parts.append(String(localized: "\(sessionNames) runs on it and can't take prompts until it's back."))
        default:
            parts.append(String(localized: "\(loss.sessions.count) sessions run on it and can't take prompts until it's back: \(sessionNames)."))
        }
        offersReset = !loss.projects.isEmpty
        switch loss.projects.count {
        case 0: break
        case 1: parts.append(String(localized: "Reset \(projectNames) to Claude?"))
        default: parts.append(String(localized: "Reset these projects to Claude?"))
        }
        message = parts.joined(separator: "\n\n")
    }

    /// How many names a list shows before "and N more".
    static let maxNames = 5

    /// `names` comma-separated, the first `maxNames` only, then "and N more".
    static func names(_ names: [String]) -> String {
        let shown = names.prefix(maxNames).joined(separator: ", ")
        let rest = names.count - maxNames
        return rest > 0 ? String(localized: "\(shown) and \(rest) more") : shown
    }

    /// Reset Projects to Claude on the loss's own host (`resolve(loss.host)`, whatever host the window shows):
    /// `project.setDefault` with provider nil and account inherited for every project, one refusal not stopping the
    /// others. Nil when all succeeded; else the window alert's text: one line per refused project with its own reason,
    /// or, when the host is gone (`resolve` nil), one line naming every project.
    @MainActor static func reset(
        _ loss: ProviderLoss, resolve: @MainActor (HostRef) -> (any ProjectDefaultSetting)?
    ) async -> String? {
        guard !loss.projects.isEmpty else { return nil }
        guard let setter = resolve(loss.host) else {
            let names = loss.projects.map(\.name).joined(separator: ", ")
            return String(localized: "Couldn't reset \(names) to Claude: that host was removed.")
        }
        var lines: [String] = []
        for project in loss.projects {
            do {
                try await setter.setProjectDefault(project.id, provider: nil, accountID: nil)
            } catch {
                let reason = ErrorMessage.text(for: error)
                lines.append(String(localized: "Couldn't reset \(project.name) to Claude: \(reason)"))
            }
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }
}

/// What Reset Projects to Claude sends (`DaemonStore`; tests fake it).
@MainActor
protocol ProjectDefaultSetting: AnyObject {
    func setProjectDefault(_ projectID: ProjectID, provider: ProviderID?, accountID: AccountID?) async throws
}

extension DaemonStore: ProjectDefaultSetting {}

/// The window's provider-loss alert (`SceneModel.providerLoss`, taken from `AppModel.providerLosses` by the active
/// window). Reset acts on the loss's host, whatever host the window shows; a refusal goes to the window's alert.
private struct ProviderLossAlertModifier: ViewModifier {
    let scene: SceneModel
    let app: AppModel

    func body(content: Content) -> some View {
        content.alert(
            Text(verbatim: scene.providerLoss.map { ProviderLossAlert($0).title } ?? ""),
            isPresented: Binding(get: { scene.providerLoss != nil }, set: { if !$0 { scene.providerLoss = nil } }),
            presenting: scene.providerLoss
        ) { loss in
            if ProviderLossAlert(loss).offersReset {
                Button("Reset Projects to Claude") { reset(loss) }
                    .accessibilityIdentifier("provider-loss-reset")
                Button("Keep as Is", role: .cancel) { scene.providerLoss = nil }
                    .accessibilityIdentifier("provider-loss-keep")
            } else {
                Button("OK", role: .cancel) { scene.providerLoss = nil }
                    .accessibilityIdentifier("provider-loss-keep")
            }
        } message: { loss in
            Text(verbatim: ProviderLossAlert(loss).message)
        }
    }

    private func reset(_ loss: ProviderLoss) {
        scene.providerLoss = nil
        Task { [scene, app] in
            let failure = await ProviderLossAlert.reset(loss) { app.scope(for: $0)?.store }
            if let failure { scene.errorMessage = failure }
        }
    }
}

extension View {
    /// The provider-loss alert of `scene`'s window (#235).
    func providerLossAlert(scene: SceneModel, app: AppModel) -> some View {
        modifier(ProviderLossAlertModifier(scene: scene, app: app))
    }
}
