import PercolatorProtocol

/// Where an account's browser sign-in stands, as `DaemonStore.accountLogins` mirrors it.
public enum AccountLoginState: Equatable, Sendable {
    /// The link is out; the person is signing in in the browser.
    case waiting
    /// The CLI asked for the code from the sign-in page (`submitAccountLoginCode`).
    case needsCode
    /// A code was submitted; the CLI is checking it.
    case checkingCode
    /// The CLI asked for the code again after one was submitted: that code didn't work.
    case codeRejected
    /// The daemon reported the result: `error` is nil when it signed in.
    case finished(error: String?)

    /// Whether the sign-in waits for (or is checking) a pasted code.
    public var takesCode: Bool {
        switch self {
        case .needsCode, .checkingCode, .codeRejected: true
        case .waiting, .finished: false
        }
    }
}
