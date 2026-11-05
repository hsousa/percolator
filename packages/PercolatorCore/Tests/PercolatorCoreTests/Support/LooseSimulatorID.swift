import Foundation
import PercolatorProtocol
@testable import PercolatorCore

extension SimulatorProvider {
    /// Test fixtures only (short ids like `A1`): a canonical UUID, or 1–36 hex digits and `-` not starting with `-`.
    static func validateLoose(_ udid: String) throws {
        let isShortHexID = (1...36).contains(udid.count)
            && !udid.hasPrefix("-")
            && udid.allSatisfy { $0.isASCII && ($0.isHexDigit || $0 == "-") }
        guard UUID(uuidString: udid) != nil || isShortHexID else {
            throw ProtocolError(code: .invalidRequest, message: "Not a simulator id")
        }
    }
}
