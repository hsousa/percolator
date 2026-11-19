import Foundation
import PercolatorProtocol

/// Usage on demand (#826): a usage popover opening asks the daemon to re-read that account's usage.
extension DaemonStore {
    /// `usage.refresh` for `key` (an account id or a System id, `Account.usageKey`): the daemon decides whether to probe;
    /// the figures arrive on the `usage` event. A plain request: a refusal throws its `ProtocolError`, another answer
    /// `unexpectedResponse`, no link `connectionClosed`.
    public func refreshUsage(_ key: AccountID) async throws {
        guard case .accepted = try await send(.usageRefresh(AccountTarget(accountID: key))) else { throw ClientError.unexpectedResponse }
    }
}
