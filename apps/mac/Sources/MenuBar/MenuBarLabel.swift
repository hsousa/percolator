import SwiftUI

/// The menu bar item: a cup when idle, the orange attention symbol while something waits, with a count.
struct MenuBarLabel: View {
    @Environment(AppModel.self) private var app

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
    }
}
