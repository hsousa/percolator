import PercolatorProtocol
import SwiftUI

/// Asks the host to re-read an account's usage (`DaemonStore.refreshUsage`) when a usage popover opens (#826); the
/// host's environment sets it (the store of the host whose usage the popover shows). Default: nothing.
public struct UsageRefreshAction: Sendable {
    private let run: @MainActor @Sendable (AccountID) -> Void

    public init(_ run: @escaping @MainActor @Sendable (AccountID) -> Void) { self.run = run }

    @MainActor public func callAsFunction(_ key: AccountID) { run(key) }

    public static let none = UsageRefreshAction { _ in }
}

extension EnvironmentValues {
    @Entry public var usageRefresh: UsageRefreshAction = .none
}

/// A usage popover's pace headline (`UsagePace.Headline`): a symbol tinted by its level, then the sentence. No box.
struct UsagePaceHeadline: View {
    let headline: UsagePace.Headline
    let id: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.m) {
            Image(systemName: Self.symbol(headline.kind))
                .foregroundStyle(headline.level.style)
                .accessibilityHidden(true)
            Text(verbatim: headline.text)
                .foregroundStyle(.primary)
                .contentTransition(.numericText())
                .fixedSize(horizontal: false, vertical: true)
        }
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: headline)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: headline.text))
        .accessibilityIdentifier(id)
    }

    static func symbol(_ kind: UsagePace.Kind) -> String {
        switch kind {
        case .onTrack: "checkmark.circle"
        case .atRisk: "exclamationmark.triangle.fill"
        case .reached: "xmark.octagon.fill"
        }
    }
}
