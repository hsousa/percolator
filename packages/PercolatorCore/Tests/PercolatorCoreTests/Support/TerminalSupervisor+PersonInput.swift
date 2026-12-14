import Foundation
import PercolatorProtocol
@testable import PercolatorCore

extension TerminalSupervisor {
    /// Input typed by the person, for tests that don't care who typed (typing provenance, #491: `TerminalTypistsTests`).
    func write(_ bytes: Data, to id: TerminalID) -> Bool {
        write(bytes, to: id, by: .person)
    }

    /// An older client's attach (byte replay, answers its own queries), for tests about the replay and the stream; the
    /// snapshot attach (#1386) is `attach(_:answersQueries: false)`.
    func attach(_ id: TerminalID) async throws -> TerminalAttachment {
        try await attach(id, answersQueries: true)
    }
}
