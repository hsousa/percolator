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
