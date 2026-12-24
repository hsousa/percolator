import Foundation
import PercolatorProtocol

/// Rename Agent's palette step (#1454): the person's name for an agent's tab; empty gives it its automatic one back (from its
/// first prompt, or its provider's while it is alone), shown as the placeholder.
public enum RenameAgentPage {
    public static let nameField = "name"

    /// Nil when `session` doesn't have the agent open. `providerName`: what a nameless tab shows.
    @MainActor public static func make(
        agent: AgentID, in session: Session, providerName: String, rename: @escaping @MainActor @Sendable (String?) async throws -> Void
    ) -> PalettePage? {
        guard session.status != .archived, let index = session.agents.firstIndex(where: { $0.id == agent }) else { return nil }
        let current = session.agents[index].name ?? ""
        var unnamed = session
        unnamed.agents[index].name = nil
        let typed = { @Sendable (values: PaletteFormValues) in
            (values[nameField] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return PalettePage(
            id: "rename-agent:\(agent)", title: paletteText("Rename Agent"),
            content: .form(PaletteForm(
                fields: [PaletteFormField(
                    id: nameField, label: paletteText("Name"), placeholder: unnamed.name(of: agent) ?? providerName, initial: current,
                    help: paletteText("Leave empty for the automatic name."))],
                submitTitle: paletteText("Rename"),
                validate: { PaletteFormValidation(canSubmit: typed($0) != current) },
                submit: { values in
                    let name = typed(values)
                    do {
                        try await rename(name.isEmpty ? nil : name)
                        return nil
                    } catch {
                        return ErrorMessage.text(for: error)
                    }
                })))
    }
}
