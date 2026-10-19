import SwiftUI

/// The app's Settings window (⌘,).
struct SettingsView: View {
    var body: some View {
        TabView {
            Tab("Accounts", systemImage: "person.2") {
                AccountsPane()
            }
        }
        .frame(width: 560, height: 420)
    }
}
