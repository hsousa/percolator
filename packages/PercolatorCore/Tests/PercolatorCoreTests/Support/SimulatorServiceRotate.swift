import Foundation
import PercolatorProtocol
@testable import PercolatorCore

extension SimulatorService {
    /// The tab's rotate (one turn right, no turn named): the turn clients show afterwards.
    func rotate(_ device: SimulatorDeviceParams, connection: UUID?) async throws -> Int {
        try await rotate(SimulatorRotateParams(sessionID: device.sessionID, udid: device.udid), connection: connection).displayDegrees
    }
}
