import PercolatorProtocol
import SwiftUI

/// One `SpawnApprovalCard` with its own model, kept while the request stays (`.id(request.id)` by the caller): the card's
/// arm delay and edited budget numbers belong to that request.
public struct SpawnApprovalRow: View {
    @State private var model: SpawnApprovalModel
    var bodyMaxHeight: Double?

    public init(
        request: SpawnApprovalRequest, hostName: String? = nil, bodyMaxHeight: Double? = nil,
        answer: @escaping @MainActor (String, SpawnApprovalAnswer) async throws -> Void
    ) {
        _model = State(initialValue: SpawnApprovalModel(request: request, hostName: hostName, answer: answer))
        self.bodyMaxHeight = bodyMaxHeight
    }

    public var body: some View {
        SpawnApprovalCard(model: model, bodyMaxHeight: bodyMaxHeight)
    }
}
