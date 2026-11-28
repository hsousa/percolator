import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// One `SpawnApprovalCard` with its own model, kept while the plan and its items stay (`.id(pending.cardKey)` by the caller: a grown plan is a new card): the card's
/// arm delay and expanded list belong to that plan.
public struct SpawnApprovalRow: View {
    @State private var model: SpawnApprovalModel
    var bodyMaxHeight: Double?

    public init(
        pending: PendingSpawnPlan, hostName: String? = nil, bodyMaxHeight: Double? = nil,
        answer: @escaping @MainActor (PendingSpawnPlan, SpawnApprovalAnswer) async throws -> Void
    ) {
        _model = State(initialValue: SpawnApprovalModel(pending: pending, hostName: hostName, answer: answer))
        self.bodyMaxHeight = bodyMaxHeight
    }

    public var body: some View {
        SpawnApprovalCard(model: model, bodyMaxHeight: bodyMaxHeight)
    }
}
