import PercolatorClient
import PercolatorProtocol
import SwiftUI

private struct ProviderInfoKey: EnvironmentKey {
    static var defaultValue: ProviderInfo? { nil }
}

extension EnvironmentValues {
    /// The agent's provider as the host reported it; nil means Claude's capabilities. Read it through
    /// `ProviderInfo.effective`, never directly, so an unreported Claude keeps its features. The transcript table takes it
    /// through `TranscriptTable.Input`.
    var providerInfo: ProviderInfo? {
        get { self[ProviderInfoKey.self] }
        set { self[ProviderInfoKey.self] = newValue }
    }
}
