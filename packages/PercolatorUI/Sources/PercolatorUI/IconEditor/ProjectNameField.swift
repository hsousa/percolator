import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// The project's name in its editor (#1583): its text until edited, sent on Return, when the field loses focus and when it
/// goes; Esc puts the name back. A refusal puts the name back and is told to `onError`. Id `project-name-field`. Under it,
/// where the name comes from and Use Automatic (`ProjectSourceLine`), which drops what was typed.
public struct ProjectNameField: View {
    private let project: Project
    private let store: DaemonStore
    private let onError: @MainActor (any Error) -> Void
    @State private var name = ""
    /// The name the field was last seeded or committed with: text still equal to it was not edited, so it never
    /// overwrites a rename made elsewhere.
    @State private var baseline = ""
    @FocusState private var focused: Bool

    public init(project: Project, store: DaemonStore, onError: @escaping @MainActor (any Error) -> Void) {
        self.project = project
        self.store = store
        self.onError = onError
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            field
            ProjectSourceLine(.name, source: ProjectIdentitySource.name(of: project), useAutomatic: useAutomatic)
        }
    }

    private func useAutomatic() {
        name = baseline
        focused = false
        Task { [store, onError, id = project.id] in
            do { try await store.resetProjectName(id) } catch { onError(error) }
        }
    }

    private var field: some View {
        TextField(text: $name, prompt: Text("Project name", bundle: #bundle)) { Text("Name", bundle: #bundle) }
            .labelsHidden()
            // A settings row's popover inherits the row's trailing alignment.
            .multilineTextAlignment(.leading)
            .focused($focused)
            .submitLabel(.done)
            .onSubmit(commit)
            // Before the popover closes on it: closing sends what was typed.
            .onKeyPress(.escape) {
                name = baseline
                return .ignored
            }
            .onChange(of: focused) { _, focused in if !focused { commit() } }
            // Closed while the field is focused never blurs it; the baseline keeps a blur after this from sending twice.
            .onDisappear(perform: commit)
            .onChange(of: project.name, initial: true) { _, current in
                guard !focused || name == baseline else { return }
                name = current
                baseline = current
            }
            .accessibilityIdentifier("project-name-field")
    }

    /// Sends an edited, non-empty name; anything else (empty, untouched) shows the project's current name.
    private func commit() {
        switch SettingsModel.projectNameCommit(name, baseline: baseline) {
        case .revert:
            name = project.name
            baseline = project.name
        case .send(let committed):
            let previous = baseline
            name = committed
            baseline = committed // a blur right after Return doesn't send it again
            Task { [store, onError, id = project.id] in
                do { _ = try await store.renameProject(id, name: committed) } catch {
                    onError(error)
                    baseline = previous
                    if name == committed { name = previous } // not over text typed since
                }
            }
        }
    }
}
