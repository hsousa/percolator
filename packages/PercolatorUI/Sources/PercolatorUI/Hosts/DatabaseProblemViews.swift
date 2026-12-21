import SwiftUI

/// The empty project list's state when the host couldn't load its projects (#1515).
public struct DatabaseProblemEmptyState: View {
    let problem: DatabaseProblemPresentation

    public init(_ problem: DatabaseProblemPresentation) {
        self.problem = problem
    }

    public var body: some View {
        ContentUnavailableView(problem.title, systemImage: "exclamationmark.triangle", description: Text(problem.message))
            .emptyStateFill()
            .accessibilityIdentifier("database-problem")
    }
}

/// The same problem above a list that has rows (`DatabaseProblemPresentation.placement`).
public struct DatabaseProblemNotice: View {
    let problem: DatabaseProblemPresentation

    public init(_ problem: DatabaseProblemPresentation) {
        self.problem = problem
    }

    public var body: some View {
        Label {
            Text(problem.message).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
        }
        .font(.footnote)
        .foregroundStyle(.statusWaiting)
        .padding(.horizontal, Spacing.l)
        .padding(.vertical, Spacing.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("database-problem-notice")
    }
}
