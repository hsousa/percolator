import Foundation
import PercolatorClient
import PercolatorProtocol

/// `POST /daemons/<id>/person-ask` answer (#1141): how the plain local client's person-only request ended, once the
/// person answered its approval (or the daemon refused it without asking).
public struct FixturePersonOutcome: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// The daemon took the change: the person allowed it.
        case accepted
        /// Refused: `code` names the `ProtocolError.Code` (`personDenied`, `personRequired`, ...).
        case refused
    }

    public var outcome: Kind
    public var code: String?

    public init(outcome: Kind, code: String? = nil) {
        self.outcome = outcome
        self.code = code
    }
}

extension FixtureDaemon {
    /// A plain local client (never the person: no ticket) turns the xcslot shims on, a person-only host setting (as the
    /// Mac's `PersonApprovalUITests`). With the gate on (`restartWithPersonGate`) the daemon asks the paired app; returns
    /// once it answered, the request expired (60 s) or the daemon refused it outright.
    func personAsk() async throws -> FixturePersonOutcome {
        try await withClient { client in
            switch try await client.request(.hostSetSetting(HostSettingParams(key: HostSettingKey.xcslotShims, value: .bool(true)))) {
            case .accepted: FixturePersonOutcome(outcome: .accepted)
            case .failure(let error): FixturePersonOutcome(outcome: .refused, code: error.code.rawValue)
            default: throw FixtureError.unexpectedResponse("host.setSetting")
            }
        }
    }
}
