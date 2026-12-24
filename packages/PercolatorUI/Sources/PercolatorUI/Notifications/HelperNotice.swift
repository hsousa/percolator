/// A notification the menu bar helper posts about This Mac rather than a session (low disk space, a busy simulator).
public struct HelperNotice: Equatable, Sendable {
    /// `<kind>|<subject>`: a later one for the subject replaces the delivered one; never a session's form
    /// (`<host>|<session>…`) nor a pairing's (`pairing-<id>`).
    public let identifier: String
    public let title: String
    public let body: String
}
