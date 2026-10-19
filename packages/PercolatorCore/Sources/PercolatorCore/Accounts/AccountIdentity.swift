import Foundation

/// Who an account is signed in as, as Claude reports it.
struct AccountIdentity: Equatable, Sendable {
    var email: String?
    var orgName: String?
    var subscriptionType: String?
}

/// Reads an account's identity from Claude: `claude auth status --json`, or the `oauthAccount` Claude writes to
/// `<config>/.claude.json` when someone signs in.
enum AccountIdentityReader {
    /// Reads `<configDirectory>/.claude.json` `oauthAccount` (emailAddress, organizationName; the subscription from
    /// `subscriptionType`, else `organizationType` without its `claude_` prefix, else `billingType`). nil when the file
    /// is absent or unreadable, or holds no login.
    static func fromConfigFile(_ configDirectory: URL) -> AccountIdentity? {
        guard let data = try? Data(contentsOf: configDirectory.appending(path: ".claude.json")),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let account = object["oauthAccount"] as? [String: Any] else { return nil }
        let subscription = string(account["subscriptionType"])
            ?? string(account["organizationType"]).map { $0.hasPrefix("claude_") ? String($0.dropFirst("claude_".count)) : $0 }
            ?? string(account["billingType"])
        let identity = AccountIdentity(
            email: string(account["emailAddress"]), orgName: string(account["organizationName"]), subscriptionType: subscription
        )
        return identity == AccountIdentity() ? nil : identity
    }

    /// What `claude auth status --json` reported.
    enum AuthStatus: Equatable {
        case signedIn(AccountIdentity)
        /// An explicit `"loggedIn": false`.
        case signedOut
        /// Not JSON, or no boolean `loggedIn`.
        case unreadable
    }

    /// Parses `claude auth status --json` output (`{"loggedIn":true,"email":…,"orgName":…,"subscriptionType":…}`);
    /// tolerant of missing identity keys.
    static func authStatus(_ data: Data) -> AuthStatus {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let loggedIn = object["loggedIn"] as? Bool else { return .unreadable }
        guard loggedIn else { return .signedOut }
        return .signedIn(AccountIdentity(
            email: string(object["email"]), orgName: string(object["orgName"]), subscriptionType: string(object["subscriptionType"])
        ))
    }

    /// The identity of a signed-in `claude auth status --json`; nil when signed out or unreadable.
    static func fromAuthStatus(_ data: Data) -> AccountIdentity? {
        if case let .signedIn(identity) = authStatus(data) { return identity }
        return nil
    }

    private static func string(_ value: Any?) -> String? {
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }
}

/// Recognises Claude's "your login is no longer valid" failures in a run's result or stderr. Narrow on purpose: a
/// false positive tells the person to sign in again for nothing. So it only judges short, error-like text (at most
/// `maxLength` characters; stderr by its tail), ignores anything that names an MCP server (their own OAuth failures
/// read the same), and takes the ambiguous "failed to authenticate" / "could not be refreshed" only next to a marker
/// of Claude's own login (`API Error: 401`, OAuth, `/login`).
enum AuthFailureDetector {
    /// Longer text is prose (the model explaining something), not Claude's own one-line error.
    static let maxLength = 600

    private static let phrases = [
        "oauth token expired", "oauth token has expired", "oauth session expired", "invalid_grant",
        "authentication_error", "please run /login", "please run `/login`", "token has been revoked",
    ]
    private static let ambiguousPhrases = ["failed to authenticate", "could not be refreshed"]
    private static let claudeLoginMarkers = ["api error: 401", "oauth", "/login"]

    static func isAuthFailure(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maxLength else { return false }
        let lowered = trimmed.lowercased()
        guard !lowered.contains("mcp") else { return false }
        if phrases.contains(where: lowered.contains) { return true }
        return ambiguousPhrases.contains(where: lowered.contains) && claudeLoginMarkers.contains(where: lowered.contains)
    }

    /// Judges a process's stderr by its last `maxLength` characters, where Claude prints the error it exits with.
    static func isAuthFailure(stderr: String) -> Bool {
        isAuthFailure(String(stderr.trimmingCharacters(in: .whitespacesAndNewlines).suffix(maxLength)))
    }
}
