import PercolatorClient
import PercolatorUI
import SwiftUI

/// The one-time notice (#1045) that a Mac UI test took this Mac's screen for lack of a VM: This Mac only, until the
/// person dismisses it or opens its Settings row.
struct VMScreenRunBanner: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        let store = app.local.store
        let seen = app.vmScreenRunNoticeSeen
        Group {
            if VMScreenRunNotice.shows(store.vmImage, seen: seen) { banner }
        }
        // The daemon reads the images only when asked: again for each new screen run.
        .task(id: Read(at: store.vmImage?.screenRunAt, seen: seen)) {
            guard VMScreenRunNotice.needsRead(store.vmImage, seen: seen) else { return }
            // A failure leaves it unread: no notice about something nobody can tell.
            try? await store.refreshVMImage()
        }
    }

    private struct Read: Equatable {
        let at: Date?
        let seen: Bool
    }

    private var banner: some View {
        HStack(spacing: Spacing.m) {
            Image(systemName: "display").foregroundStyle(.statusWaiting)
            Text("A UI test ran on this Mac's screen. Set up a VM to run UI tests without taking it over.")
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("vm-screen-run-message")
            Spacer()
            Button("Set Up…") { app.openVMImageSettings { openSettings() } }
                .accessibilityIdentifier("vm-screen-run-set-up")
            Button("Dismiss") { app.dismissVMScreenRunNotice() }
                .accessibilityIdentifier("vm-screen-run-dismiss")
        }
        .padding(.horizontal, Spacing.l)
        .padding(.vertical, Spacing.m)
        .background(.bar)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("vm-screen-run-banner")
    }
}
