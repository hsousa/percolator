import Foundation
import PercolatorProtocol

/// How a browser sign-in ended, whichever provider ran it.
enum AccountLoginEnd: Equatable, Sendable {
    /// The provider reports the account signed in.
    case succeeded
    /// The sign-in failed or `lifetime` ran out; carries the message for the person.
    case failed(String)
    /// `cancel`.
    case cancelled
    /// The connection that owned it ended (`connectionEnded`).
    case connectionLost
    /// A newer `start` for the account took over.
    case replaced
    /// The account was removed.
    case accountRemoved
    /// The daemon is stopping.
    case shutdown
}

/// Thrown by `start` when its login was ended, by something other than its own failure, before the link came.
struct AccountLoginInterrupted: Error, Equatable, Sendable {
    let end: AccountLoginEnd
}

/// What a sign-in runs: the provider's binary (nil when it can't be found) and its environment, resolved once per start.
typealias AccountLoginLaunch = @Sendable () async -> (binary: URL?, environment: [String: String])

/// One provider's browser sign-ins (`AccountService` holds one per provider and routes by `Account.provider`). Shared
/// contract: at most one login per account (a newer `start` replaces the running one once its own process is up; one
/// that can't launch leaves it alone); state in memory only; until the link is out `start` reports through its own
/// result (own failures throw `launchFailed`, anything else that ends it throws `AccountLoginInterrupted`); afterwards
/// `onEnd` runs exactly once, after the process is gone. Cancel, replace, account removal, connection loss, shutdown
/// and the lifetime always reap the process.
protocol AccountLoginRunning: Actor {
    /// Starts `account`'s sign-in and returns the link to open. `onNeedsCode` runs when the provider asks for a code
    /// pasted from the browser (only providers with a manual-code flow call it). `loopback`: the requester runs on this
    /// Mac (a local connection), so a link whose redirect is the CLI's own loopback listener works for it.
    func start(
        account: AccountID, owner: UUID?, loopback: Bool,
        onNeedsCode: @escaping @Sendable () async -> Void, onEnd: @escaping @Sendable (AccountLoginEnd) async -> Void
    ) async throws -> String
    /// Hands the pasted code to the running login; `invalidRequest` when there is nothing to hand it to.
    func submitCode(_ account: AccountID, code: String) async throws
    /// Ends `account`'s login (running or still starting) as `end`. Returns whether one was running or starting.
    @discardableResult
    func cancel(_ account: AccountID, because end: AccountLoginEnd) async -> Bool
    /// Cancels the logins (running or starting) `connection` owns, as `.connectionLost`; nothing once shutdown began.
    func connectionEnded(_ connection: UUID) async
    /// Whether a login for `account` runs or a start for it is still resolving.
    func isActive(_ account: AccountID) async -> Bool
    /// From now on `start` refuses and `connectionEnded` does nothing.
    func beginShutdown() async
    /// Ends every login as `.shutdown`; starts still resolving throw `AccountLoginInterrupted(.shutdown)`.
    func shutdown() async
}

extension AccountLoginEnd {
    /// Whether a login ending this way takes a new account with it: the person never finished signing it in.
    var removesNewAccount: Bool {
        switch self {
        case .failed, .cancelled, .connectionLost: true
        case .succeeded, .replaced, .accountRemoved, .shutdown: false
        }
    }

    /// What `account.login` answers when its login ended this way before handing out the link.
    var interruption: ProtocolError {
        switch self {
        case .accountRemoved: ProtocolError(code: .accountUnavailable, message: "The account was removed.")
        case .replaced: ProtocolError(code: .launchFailed, message: "Another sign-in for this account started.")
        case .shutdown: ProtocolError(code: .launchFailed, message: "Percolator is shutting down.")
        case .cancelled, .connectionLost: ProtocolError(code: .launchFailed, message: "The sign-in was cancelled.")
        case let .failed(message): ProtocolError(code: .launchFailed, message: message)
        case .succeeded: ProtocolError(code: .internalError, message: "The sign-in ended before it handed out a link.")
        }
    }
}
