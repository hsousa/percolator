import Foundation
import PercolatorProtocol

/// Rename Session's palette step (#867): the name, and for a worktree session on a branch the branch too. The rules are
/// `RenameSessionModel`'s, rebuilt from the typed values on every edit: the branch problem shows live, Rename waits
/// for a usable change, and a daemon refusal (taken branch) shows inline with the palette still open.
public enum RenameSessionPage {
    public static let nameField = "name"
    public static let branchField = "branch"

    /// The page for `session`; `rename` performs the request (a throw is the refusal shown inline).
    @MainActor public static func make(
        session: Session, rename: @escaping @MainActor @Sendable (SessionRenameParams) async throws -> Void
    ) -> PalettePage {
        let opened = RenameSessionModel(session: session)
        var fields = [
            PaletteFormField(id: nameField, label: paletteText("Name"), placeholder: paletteText("Session name"), initial: opened.name)
        ]
        if opened.hasBranchField {
            fields.append(PaletteFormField(id: branchField, label: paletteText("Branch"), initial: opened.branch))
        }
        // The model diffs against what the page opened with, never the live session (the namer may rename it meanwhile).
        let typed = { @Sendable (values: PaletteFormValues) -> RenameSessionModel in
            var model = opened
            model.name = values[nameField] ?? ""
            if model.hasBranchField { model.branch = values[branchField] ?? "" }
            return model
        }
        return PalettePage(
            id: "rename-session:\(session.id)", title: paletteText("Rename Session"),
            content: .form(PaletteForm(
                fields: fields, submitTitle: paletteText("Rename"),
                validate: { values in
                    let model = typed(values)
                    return PaletteFormValidation(
                        problems: model.branchProblem.map { [branchField: $0] } ?? [:], canSubmit: model.canSave)
                },
                submit: { values in
                    var model = typed(values)
                    guard let params = model.beginSave() else { return nil }
                    do {
                        try await rename(params)
                        return nil
                    } catch {
                        model.fail(error)
                        return model.errorMessage
                    }
                })))
    }
}
