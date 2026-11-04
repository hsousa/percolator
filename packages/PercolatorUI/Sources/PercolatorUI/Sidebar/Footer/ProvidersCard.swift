import SwiftUI

/// The sidebar footer's providers card (`footer-providers`): one `AccountUsageRow` per account on a shared grid, no title.
public struct ProvidersCard: View {
    private let rows: [FooterAccountRow]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(rows: [FooterAccountRow]) {
        self.rows = rows
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            ForEach(rows) { AccountUsageRow(row: $0).transition(.opacity) }
        }
        .padding(.horizontal, Spacing.m)
        .padding(.vertical, Spacing.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(FooterCardStyle.fill, in: RoundedRectangle(cornerRadius: FooterCardStyle.cornerRadius))
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: rows.map(\.id))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("footer-providers")
    }
}

enum FooterCardStyle {
    static let fill = Color.primary.opacity(0.045)
    static let cornerRadius: CGFloat = 10
}
