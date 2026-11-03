import SwiftUI

/// "Check for Updates…" after About, only in a build with an updater (`Updater.isAvailable`: Release with a feed and a
/// key), disabled while Sparkle can't check (one is already running).
struct UpdateCommands: Commands {
    let updater: Updater

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            if updater.isAvailable {
                Button("Check for Updates…") { updater.checkForUpdates() }
                    .accessibilityIdentifier("check-for-updates")
                    .disabled(!updater.canCheckForUpdates)
            }
        }
    }
}
