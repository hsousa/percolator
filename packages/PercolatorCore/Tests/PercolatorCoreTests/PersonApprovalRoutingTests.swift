import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// `person.approval.answer` before anything raises person approvals (#488; the gate is #490).
@Suite(.timeLimit(.minutes(1))) struct PersonApprovalRoutingTests {
    typealias Rig = BrowserRequestRoutingTests.Rig

    static let answer = Request.personApprovalAnswer(PersonApprovalAnswerParams(id: "r", allow: true))

    private func code(_ response: Response) -> ProtocolError.Code? {
        if case let .failure(error) = response { return error.code }
        return nil
    }

    @Test func anAnswerFindsNoApproval() async throws {
        let rig = try await Rig.make()
        let response = await rig.person(Self.answer)
        await rig.teardown()
        #expect(code(response) == .notFound)
    }
}
