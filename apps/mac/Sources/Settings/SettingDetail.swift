import PercolatorUI
import SwiftUI

extension View {
    /// A settings row's description, under its title and control at the row's full width. A second `Text` in the
    /// control's own label would only get the width the control leaves.
    func settingDetail(@ViewBuilder _ detail: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            self
            Group { detail() }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    func settingDetail(_ text: LocalizedStringKey) -> some View {
        settingDetail { Text(text) }
    }
}
