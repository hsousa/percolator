import AppKit
import PercolatorClient
import PercolatorUI
import SwiftUI

/// Settings > General: the browsers that show an issue's session in its GitHub page (#1709): Safari, then the installed Chromium ones
/// (`GeneralPane` looks again when it opens).
struct IssueExtensionSection: View {
    let extensions: IssueExtensions

    var body: some View {
        Section {
            safari
            ForEach(extensions.folders) { folder in
                Toggle(folder.name, isOn: Binding(get: { extensions.on.contains(folder.id) }, set: { extensions.set(folder, on: $0) }))
                    .accessibilityIdentifier("settings-issue-extension-\(folder.browsers[0].id)")
                    .settingDetail {
                        if extensions.on.contains(folder.id) {
                            IssueExtensionStatusText(status: extensions.status(of: folder))
                                .accessibilityIdentifier("settings-issue-extension-status-\(folder.browsers[0].id)")
                        }
                    }
            }
            if let message = extensions.errorMessage {
                Text(message)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings-issue-extension-error")
            }
            if !extensions.on.isEmpty, let folder = extensions.extensionFolder {
                LabeledContent("Extension") {
                    Button("Show in Finder") { reveal(folder) }
                        .accessibilityIdentifier("settings-issue-extension-reveal")
                }
                .settingDetail("""
                    Load it once in each browser: open the browser’s Extensions page, turn on Developer mode, and drag the \
                    folder onto the page. After Percolator is updated, reload the extension there.
                    """)
            }
        } header: {
            Text("Issues in other browsers")
        } footer: {
            Text("""
                An extension shows an issue’s session in its GitHub page, and opens Percolator to start one. Turning a browser \
                on lets that browser’s extension ask this app; Safari’s is turned on in Safari. This setting stays on this Mac.
                """)
        }
    }

    /// No switch (#1710): only Safari turns its extensions on. Asked again when the person comes back from there.
    private var safari: some View {
        LabeledContent("Safari") {
            Button("Open Safari Settings…") { Task { await extensions.openSafariSettings() } }
                .accessibilityIdentifier("settings-issue-extension-safari-open")
        }
        .settingDetail {
            SafariExtensionStatusText(status: extensions.safariStatus, error: extensions.safariError)
                .accessibilityIdentifier("settings-issue-extension-status-safari")
        }
        .task {
            await extensions.refreshSafari()
            for await _ in NotificationCenter.default.notifications(named: NSApplication.didBecomeActiveNotification).map({ _ in () }) {
                await extensions.refreshSafari()
            }
        }
    }

    /// The folder is inside the app, where `activateFileViewerSelecting` only brings Finder forward: a window rooted at its parent shows it.
    private func reveal(_ folder: URL) {
        let parent = folder.deletingLastPathComponent()
        if !NSWorkspace.shared.selectFile(folder.path, inFileViewerRootedAtPath: parent.path) { NSWorkspace.shared.open(parent) }
    }
}

private struct SafariExtensionStatusText: View {
    let status: IssueExtensions.SafariStatus
    let error: String?

    var body: some View {
        if let error {
            Text("Safari’s extension has a problem: \(error)")
        } else {
            switch status {
            case .on: Text("On")
            case .off: Text("Off. Turn on Percolator in Safari’s settings, under Extensions, and allow it on github.com.")
            case .unknown: Text("Safari doesn’t list the extension yet. Quit Safari and open it again.")
            }
        }
    }
}

private struct IssueExtensionStatusText: View {
    let status: IssueExtensions.Status

    var body: some View {
        switch status {
        case .connected: Text("Connected")
        case .outdated: Text("The extension is from another version of Percolator: reload it in the browser.")
        case .seen(let date): Text("Last connected \(date, format: .relative(presentation: .named))")
        case .notLoaded: Text("The extension isn’t loaded in this browser yet.")
        }
    }
}
