import Foundation
import PercolatorProtocol

/// Who `codex` is signed in as under the `CODEX_HOME` its app-server runs in.
enum CodexAccountInfo: Equatable, Sendable {
    /// Signed in. A ChatGPT account has `email` and `planType` (either nil when Codex omits or blanks it); an API key,
    /// Bedrock or any other account type (also ones this version doesn't know) has neither.
    case signedIn(email: String?, planType: String?)
    /// `account: null` (or no `account` at all): no credentials.
    case signedOut
}

/// The account's usage windows (`account/rateLimits/read`), mapped as `CodexConnection.usageWindows` does.
struct CodexRateLimits: Equatable, Sendable {
    var fiveHour: UsageWindow?
    var sevenDay: UsageWindow?
}

/// A started ChatGPT sign-in: the URL the person opens, and the id `account/login/completed` and cancel carry.
struct CodexLoginStart: Equatable, Sendable {
    var authURL: String
    var loginID: String
}

/// The account methods of an open `CodexAppServer` (started with the account's `CODEX_HOME`): who is signed in, its
/// usage, and the ChatGPT browser sign-in. Each method fails with a `ProviderFailure` when Codex refuses
/// (`refused`, Codex's message), the process goes or times out, or the answer isn't what the schema promises (never
/// crashes on hostile or newer output). The sign-in's outcome arrives as an `account/login/completed` notification, which
/// the caller reads through `CodexAppServer`'s `onNotification` hook (`{success, error?, loginId?}`).
struct CodexAccountClient: Sendable {
    let server: CodexAppServer

    static let chatGPTLoginType = "chatgpt"
    static let chatGPTAccountType = "chatgpt"

    static func readParams(refreshToken: Bool = false) -> [String: JSONValue] { ["refreshToken": .bool(refreshToken)] }
    static func loginParams() -> [String: JSONValue] { ["type": .string(chatGPTLoginType)] }
    static func cancelParams(loginID: String) -> [String: JSONValue] { ["loginId": .string(loginID)] }

    /// `account/read`. `refreshToken` asks Codex to refresh the ChatGPT token first (can start a network call).
    func read(refreshToken: Bool = false) async throws(ProviderFailure) -> CodexAccountInfo {
        let result = try await call(CodexWire.accountRead, CodexAccountClient.readParams(refreshToken: refreshToken))
        guard let info = Self.info(from: result) else { throw Self.unreadable("account") }
        return info
    }

    /// What an `account/read` answer says; nil when it isn't one (not an object, or an `account` without a string `type`).
    /// Shared with the pre-turn check on an agent's own app-server (`CodexConnection.accountCheck`).
    static func info(from result: JSONValue) -> CodexAccountInfo? {
        guard result.objectValue != nil else { return nil }
        guard let account = result["account"], account != .null else { return .signedOut }
        guard account.objectValue != nil, let type = account["type"]?.stringValue else { return nil }
        guard type == chatGPTAccountType else { return .signedIn(email: nil, planType: nil) }
        return .signedIn(email: text(account["email"]), planType: text(account["planType"]))
    }

    /// `account/rateLimits/read`: the `rateLimits` snapshot, else the `codex` bucket of `rateLimitsByLimitId`; no
    /// readable window is an empty answer, not a failure.
    func rateLimits() async throws(ProviderFailure) -> CodexRateLimits {
        let result = try await call(CodexWire.accountRateLimitsRead, [:])
        guard result.objectValue != nil else { throw Self.unreadable("usage") }
        let snapshot = [result["rateLimits"], result["rateLimitsByLimitId"]?["codex"]].compactMap { $0 }.first { $0.objectValue != nil }
        let (fiveHour, sevenDay) = snapshot.map(CodexConnection.usageWindows) ?? (nil, nil)
        return CodexRateLimits(fiveHour: fiveHour, sevenDay: sevenDay)
    }

    /// `account/login/start {type: chatgpt}`: Codex listens for the browser's redirect until the sign-in ends, is
    /// cancelled, or the process exits. Fails on any answer without a `chatgpt` type, an `authUrl` that is an http(s) URL
    /// and a `loginId`.
    func startChatGPTLogin(timeout: Duration? = nil) async throws(ProviderFailure) -> CodexLoginStart {
        let result = try await call(CodexWire.accountLoginStart, CodexAccountClient.loginParams(), timeout: timeout)
        guard result["type"]?.stringValue == Self.chatGPTLoginType, let url = Self.text(result["authUrl"]),
              let scheme = URL(string: url)?.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let loginID = Self.text(result["loginId"])
        else { throw Self.unreadable("sign-in") }
        return CodexLoginStart(authURL: url, loginID: loginID)
    }

    /// `account/login/cancel {loginId}`; the answer's `status` (canceled, or not found) is not read.
    func cancelLogin(loginID: String) async throws(ProviderFailure) {
        _ = try await call(CodexWire.accountLoginCancel, CodexAccountClient.cancelParams(loginID: loginID))
    }

    private func call(_ method: String, _ params: [String: JSONValue], timeout: Duration? = nil) async throws(ProviderFailure) -> JSONValue {
        switch await server.send(method, params: params, timeout: timeout) {
        case .success(let result): return result
        case .failure(let failure): throw failure
        }
    }

    /// A non-empty string, else nil.
    private static func text(_ value: JSONValue?) -> String? {
        value?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
    }

    private static func unreadable(_ what: String) -> ProviderFailure {
        ProviderFailure(message: "Codex sent an unreadable \(what) answer")
    }
}
