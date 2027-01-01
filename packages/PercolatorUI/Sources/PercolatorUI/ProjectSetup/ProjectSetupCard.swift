import SwiftUI

/// The Overview's offer to set a project up with an agent (#1383), a row of both apps' project page. Shown per
/// `DaemonStore.offersSetup`.
public struct ProjectSetupCard: View {
    private let projectName: String
    private let setUp: @MainActor () async -> Void
    private let dismiss: @MainActor () async -> Void
    /// Starting or dismissing: asked once.
    @State private var isBusy = false

    public init(projectName: String, setUp: @escaping @MainActor () async -> Void, dismiss: @escaping @MainActor () async -> Void) {
        self.projectName = projectName
        self.setUp = setUp
        self.dismiss = dismiss
    }

    public var body: some View {
        HStack(alignment: .top, spacing: Spacing.m) {
            Image(systemName: "sparkles")
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Spacing.s) {
                Text("Set up \(projectName)", bundle: #bundle)
                    .font(.headline)
                    .accessibilityIdentifier("project-setup-title")
                Text(
                    "An agent looks at the repository and suggests how new worktrees get their dependencies and local files, and what can be cleaned up. You choose what to keep.",
                    bundle: #bundle)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button { run(setUp) } label: { Text("Set Up Project", bundle: #bundle) }
                    .buttonStyle(.borderedProminent)
                    .disabled(isBusy)
                    .accessibilityIdentifier("project-setup-start")
            }
            Spacer(minLength: 0)
            Button { run(dismiss) } label: {
                Image(systemName: "xmark").contentShape(.rect)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .disabled(isBusy)
            .help(Text("Dismiss", bundle: #bundle))
            .accessibilityLabel(Text("Dismiss", bundle: #bundle))
            .accessibilityIdentifier("project-setup-dismiss")
        }
        .padding(.vertical, Spacing.s)
    }

    private func run(_ action: @escaping @MainActor () async -> Void) {
        guard !isBusy else { return }
        isBusy = true
        Task {
            await action()
            isBusy = false
        }
    }
}
