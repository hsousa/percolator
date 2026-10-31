import Foundation

/// Who an account is signed in as, as its provider reports it.
struct AccountIdentity: Equatable, Sendable {
    var email: String?
    var orgName: String?
    var subscriptionType: String?
}

/// What a provider's sign-in status command reported (`AgentProvider.authStatus`).
enum AccountAuthStatus: Equatable, Sendable {
    case signedIn(AccountIdentity)
    /// The CLI said explicitly that no one is signed in.
    case signedOut
    /// Output the provider couldn't read.
    case unreadable
}
