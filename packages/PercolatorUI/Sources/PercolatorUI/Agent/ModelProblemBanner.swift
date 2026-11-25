import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// Above the composer while the provider refuses the agent's model (#814): which model, where it came from, and a fix
/// written to that layer (`ModelProblemFix`). Never drops a model by itself: the person picks.
struct ModelProblemBanner: View {
    nonisolated static let horizontalPadding = AgentSurfaceRules.blockInset

    let problem: AgentModelProblem
    let providerName: String
    /// The models Pick model… offers (the provider's catalog, else its built-in aliases); the refused one is left out.
    let models: [ModelInfo]
    let onFix: (ModelProblemFix.Action) -> Void

    var body: some View {
        let model = ModelProblemBannerModel(problem: problem, providerName: providerName)
        HStack(spacing: Spacing.m) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.statusError).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Text(verbatim: model.title).font(.callout.weight(.semibold))
                Text(verbatim: model.detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if let useDefault = model.useDefaultTitle {
                Button { onFix(.useDefault) } label: { Text(verbatim: useDefault) }
                    .accessibilityIdentifier("model-problem-use-default")
            }
            Menu {
                ForEach(models.filter { $0.value != problem.model }, id: \.value) { entry in
                    Button { onFix(.pick(entry.value)) } label: { Text(verbatim: entry.displayName) }
                        .accessibilityIdentifier("model-problem-pick-\(entry.value)")
                }
            } label: {
                Text("Pick model…", bundle: .module)
            }
            .fixedSize()
            .accessibilityIdentifier("model-problem-pick")
        }
        .padding(.horizontal, Self.horizontalPadding)
        .padding(.vertical, Spacing.m)
        .background(.statusError.opacity(0.10))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("model-problem-banner")
    }
}
