import PercolatorProtocol

/// What the stand-in answers to anything that would change a real Mac (a new session, git, files): the app turns it into
/// an alert that offers pairing. Reuses an existing error code, so the wire gains nothing (the answer never crosses a real
/// wire); `isDemoRefusal` tells it from a real daemon's `invalidRequest`.
public enum DemoRefusal {
    public static let message = "Pair a host to do this."

    public static var error: ProtocolError { ProtocolError(code: .invalidRequest, message: message) }
}

extension ProtocolError {
    /// The stand-in daemon's refusal (`DemoRefusal`).
    public var isDemoRefusal: Bool { code == .invalidRequest && message == DemoRefusal.message }
}

extension Error {
    /// This error is the stand-in daemon's refusal.
    public var isDemoRefusal: Bool { (self as? ProtocolError)?.isDemoRefusal ?? false }
}
