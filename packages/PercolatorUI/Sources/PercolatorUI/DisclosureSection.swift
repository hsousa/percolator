import SwiftUI

/// A plain-button disclosure (#186): a header with a turning chevron, its content shown below, opening and closing with
/// `Motion.toggle` (at once under Reduce Motion). Its body is a `Group`, so in a `Form` the header and each content
/// view are rows of their own, as a `DisclosureGroup`'s are.
public struct DisclosureSection<Label: View, Content: View>: View {
    @Binding private var isExpanded: Bool
    private let accessibilityID: String
    private let label: Label
    private let content: Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        isExpanded: Binding<Bool>, accessibilityID: String,
        @ViewBuilder content: () -> Content, @ViewBuilder label: () -> Label
    ) {
        _isExpanded = isExpanded
        self.accessibilityID = accessibilityID
        self.content = content()
        self.label = label()
    }

    public var body: some View {
        Group {
            Button {
                withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { isExpanded.toggle() }
            } label: {
                HStack(spacing: Spacing.s) {
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .accessibilityHidden(true)
                    label
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityValue(isExpanded ? Text("Expanded", bundle: .module) : Text("Collapsed", bundle: .module))
            .accessibilityIdentifier(accessibilityID)
            if isExpanded {
                content.transition(.opacity)
            }
        }
    }
}

extension DisclosureSection where Label == Text {
    public init(_ title: LocalizedStringKey, isExpanded: Binding<Bool>, accessibilityID: String, @ViewBuilder content: () -> Content) {
        self.init(isExpanded: isExpanded, accessibilityID: accessibilityID, content: content) { Text(title) }
    }
}
