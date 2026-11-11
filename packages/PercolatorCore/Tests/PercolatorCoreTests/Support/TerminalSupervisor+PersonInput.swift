import Foundation
import PercolatorProtocol
@testable import PercolatorCore

extension TerminalSupervisor {
    /// Input typed by the person, for tests that don't care who typed (typing provenance, #491: `TerminalTypistsTests`).
    func write(_ bytes: Data, to id: TerminalID) -> Bool {
        write(bytes, to: id, by: .person)
    }
}
