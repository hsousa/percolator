import PercolatorClient
import PercolatorProtocol
import SwiftUI

private struct ProviderInfoKey: EnvironmentKey {
    static var defaultValue: ProviderInfo? { nil }
}

extension EnvironmentValues {
    /// The agent's provider as the host reported it; nil means Claude's capabilities. Read it through
    /// `ProviderInfo.effective`, never directly, so an unreported Claude keeps its features. A transcript cell is a
    /// hosting root of its own, so `TranscriptCellContent` passes it on.
    var providerInfo: ProviderInfo? {
        get { self[ProviderInfoKey.self] }
        set { self[ProviderInfoKey.self] = newValue }
    }
}
