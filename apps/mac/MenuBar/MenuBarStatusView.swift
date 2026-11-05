import PercolatorUI
import SwiftUI

/// The popover's status line (#210): a dot (green connected, amber reconnecting with a spinner, red mismatch), the
/// words, and the mismatch text underneath. Id `menu-bar-status`, its label the full text.
struct MenuBarStatusView: View {
    let line: MenuBarStatusLine

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            HStack(spacing: Spacing.s) {
                indicator
                Text(line.text).monospacedDigit()
            }
            if let note = line.note {
                Text(note).font(.system(size: 11)).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(tone)
        .menuInset()
        .padding(.top, Spacing.l)
        .padding(.bottom, Spacing.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([line.text, line.note].compactMap { $0 }.joined(separator: ". "))
        .accessibilityIdentifier("menu-bar-status")
    }

    @ViewBuilder private var indicator: some View {
        switch line {
        case .reconnecting:
            ProgressView().controlSize(.mini).scaleEffect(0.8).frame(width: 10, height: 10)
        case .connected:
            Circle().fill(Color.green).frame(width: 7, height: 7)
        case .mismatch:
            Circle().fill(Color.red).frame(width: 7, height: 7)
        }
    }

    private var tone: Color {
        switch line {
        case .connected: Color.secondary
        case .reconnecting: Color.orange
        case .mismatch: Color.red
        }
    }
}
