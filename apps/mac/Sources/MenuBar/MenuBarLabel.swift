import SwiftUI

/// The menu bar item: a cup when idle, the attention symbol while something waits, with a count.
/// A menu bar label is a template image, so both draw in the menu bar's own color (not orange).
struct MenuBarLabel: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let summary = app.summary
        let waiting = summary.waitingCount
        let count = waiting > 0 ? waiting : summary.runningCount
        HStack(spacing: 2) {
            Image(systemName: waiting > 0 ? "exclamationmark.circle.fill" : "cup.and.saucer")
            if count > 0 {
                Text("\(count)").monospacedDigit()
            }
        }
        .onChange(of: waiting, initial: true) { app.updateDockBadge() }
        .onAppear { app.openWindow = openWindow }
    }
}
