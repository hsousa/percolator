import Foundation
import PercolatorClient

/// How a sidebar badge looks: a symbol (nil: a spinner), a colour role and an accessibility label. Pure, so the
/// status language of the design system is tested.
public struct StatusPresentation: Equatable, Sendable {
    public enum Tone: Equatable, Sendable { case tint, waiting, error, secondary }

    public let symbol: String?
    public let tone: Tone
    public let label: LocalizedStringResource

    public init?(_ badge: SidebarModel.Badge) {
        switch badge {
        case .none:
            return nil
        case .running:
            symbol = nil
            tone = .tint
            label = LocalizedStringResource("Running", bundle: #bundle)
        case .waiting:
            symbol = "exclamationmark.circle.fill"
            tone = .waiting
            label = LocalizedStringResource("Waiting for you", bundle: #bundle)
        case .limited:
            symbol = "clock.fill"
            tone = .waiting
            label = LocalizedStringResource("Limit reached", bundle: #bundle)
        case .stopped:
            symbol = "exclamationmark.triangle.fill"
            tone = .error
            label = LocalizedStringResource("Stopped", bundle: #bundle)
        case .missing:
            symbol = "questionmark.folder"
            tone = .secondary
            label = LocalizedStringResource("Workspace missing", bundle: #bundle)
        case .unread:
            symbol = "circle.fill"
            tone = .tint
            label = LocalizedStringResource("Unread", bundle: #bundle)
        }
    }
}
