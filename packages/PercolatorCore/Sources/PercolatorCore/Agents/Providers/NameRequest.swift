import Foundation

/// Everything a provider needs to name one session once; built by `ProviderNameGenerator` (which has done the account checks).
struct NameRequest: Sendable {
    var binary: URL
    /// The agent environment plus the account overlay.
    var environment: [String: String]
    /// The daemon home: no repo hooks or config run there.
    var directory: URL
    var task: String
    var instructions: String?
    /// Resolved: never `"cheapest"`/`"apple"`, never `-`-prefixed.
    var model: String
}
