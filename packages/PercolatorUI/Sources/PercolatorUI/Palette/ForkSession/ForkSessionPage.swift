import Foundation
import Observation
import PercolatorProtocol

/// Fork Session's palette step (#917): Same workspace / New worktree, the name and, for a new worktree, the branch. The
/// rules are `ForkSessionForm`'s, rebuilt from the typed values on every edit: the branch problem shows live (including
/// a branch the project already has), the daemon's branch for the name arrives as the Branch prompt (debounced by the
/// palette), and a refusal shows inline with the palette still open.
public enum ForkSessionPage {
    public static let choiceField = "workspace"
    public static let nameField = "name"
    public static let branchField = "branch"

    /// What the page asks of the host; the app answers from its store.
    public struct Backend: Sendable {
        /// The daemon's branch for a new worktree named `name` (`previewWorkspace`); nil when it can't say.
        public var previewBranch: @MainActor @Sendable (_ project: ProjectID, _ name: String) async -> String?
        /// The project's local branch names; nil when they can't be read (the daemon still refuses a taken one).
        public var branches: @MainActor @Sendable (_ project: ProjectID) async -> Set<String>?
        /// Sends the fork and shows what it created; a throw is the refusal shown inline.
        public var fork: @MainActor @Sendable (SessionForkParams) async throws -> Void

        public init(
            previewBranch: @escaping @MainActor @Sendable (ProjectID, String) async -> String?,
            branches: @escaping @MainActor @Sendable (ProjectID) async -> Set<String>?,
            fork: @escaping @MainActor @Sendable (SessionForkParams) async throws -> Void
        ) {
            self.previewBranch = previewBranch
            self.branches = branches
            self.fork = fork
        }
    }

    @MainActor @Observable fileprivate final class Loaded {
        var branches: Set<String> = []
        @ObservationIgnored var previewedName = ""
        @ObservationIgnored var previewedBranch = ""
    }

    @MainActor public static func make(request: ForkRequest, isGitRepository: Bool, backend: Backend) -> PalettePage {
        let loaded = Loaded()
        if isGitRepository {
            // Once, as the page opens; a failure only means existing branches aren't flagged here.
            Task { loaded.branches = await backend.branches(request.projectID) ?? [] }
        }
        let state = { @MainActor @Sendable (values: PaletteFormValues) -> ForkSessionForm in
            var form = ForkSessionForm(defaultName: values[nameField] ?? "", isGitRepository: isGitRepository)
            form.choice = ForkSessionForm.Choice(rawValue: values[choiceField] ?? "") ?? .same
            form.branch = values[branchField] ?? ""
            form.existingBranches = loaded.branches
            // Placeholders are cleared by every edit, so one present here is for the name typed now.
            form.setBranchPlaceholder(values.placeholders[branchField] ?? "", forName: form.name)
            return form
        }
        var fields: [PaletteFormField] = []
        if isGitRepository {
            fields.append(PaletteFormField(
                id: choiceField, label: paletteText("Workspace"), initial: ForkSessionForm.Choice.same.rawValue,
                kind: .choice([
                    .init(id: ForkSessionForm.Choice.same.rawValue, title: paletteText("Same workspace")),
                    .init(id: ForkSessionForm.Choice.newWorktree.rawValue, title: paletteText("New worktree")),
                ])))
        }
        fields.append(PaletteFormField(
            id: nameField, label: paletteText("Name"), placeholder: paletteText("Session name"), initial: request.defaultName))
        if isGitRepository {
            fields.append(PaletteFormField(
                id: branchField, label: paletteText("Branch"),
                shownWhen: .init(id: choiceField, equals: ForkSessionForm.Choice.newWorktree.rawValue)))
        }
        let suggest: (@MainActor @Sendable ([String: String]) async -> [String: String])?
        if isGitRepository {
            suggest = { values in await suggestBranch(values, request: request, backend: backend, loaded: loaded) }
        } else {
            suggest = nil
        }
        return PalettePage(
            id: "fork-session:\(request.messageID)", title: paletteText("Fork Session"),
            content: .form(PaletteForm(
                fields: fields, submitTitle: paletteText("Fork"),
                validate: { values in
                    let form = state(values)
                    return PaletteFormValidation(
                        problems: form.branchProblem.map { [branchField: $0] } ?? [:], canSubmit: form.canFork)
                },
                suggest: suggest,
                submit: { values in
                    var form = state(values)
                    guard let params = form.params(for: request) else { return nil }
                    do {
                        try await backend.fork(params)
                        return nil
                    } catch {
                        form.failed(error)
                        return form.errorMessage
                    }
                })))
    }

    /// The Branch prompt for a new worktree named as typed: the daemon's, asked once per name (typing a branch never asks
    /// again); nothing for the same workspace, a blank name or a failed preview.
    @MainActor private static func suggestBranch(
        _ values: [String: String], request: ForkRequest, backend: Backend, loaded: Loaded
    ) async -> [String: String] {
        let name = (values[nameField] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard values[choiceField] == ForkSessionForm.Choice.newWorktree.rawValue, !name.isEmpty else { return [:] }
        if loaded.previewedName == name { return [branchField: loaded.previewedBranch] }
        guard let branch = await backend.previewBranch(request.projectID, name), !branch.isEmpty else { return [:] }
        loaded.previewedName = name
        loaded.previewedBranch = branch
        return [branchField: branch]
    }
}
