import AppKit
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

@main
struct PercolatorApp: App {
    @State private var model = AppModel()
    /// Sparkle, when `UpdatePolicy` allows (never in Debug, UI tests or a hosted unit-test run).
    @State private var updater = Updater()
    @NSApplicationDelegateAdaptor private var appDelegate: AppDelegate

    /// Registered at launch. Without `NSQuitAlwaysKeepsWindows`, macOS's default ("Close windows when quitting an app")
    /// closes the windows before quitting and `@SceneStorage` restores nothing after ⌘Q. Link clicks open in the
    /// session's browser until Settings > General says otherwise (#256). The terminal font is the system monospaced 13 (#125).
    static var registeredDefaults: [String: Any] {
        [
            "NSQuitAlwaysKeepsWindows": true, LinkOpenMode.storageKey: LinkOpenMode.default.rawValue,
            TerminalFontSetting.familyKey: "", TerminalFontSetting.sizeKey: TerminalFontSetting.defaultSize,
            ImageSizeSetting.storageKey: ImageSizePreset.standard.rawValue,
            PreviewTextOptions.wrapDefaultKey: PreviewTextOptions.wrapDefault, UpdateChannel.storageKey: false,
        ]
    }

    init() {
        UserDefaults.standard.register(defaults: Self.registeredDefaults)
        // Automatic window tabbing would claim ⇧⌘[ / ⇧⌘] for "Show Previous/Next Tab".
        NSWindow.allowsAutomaticWindowTabbing = false
        // Before any connection: every hello then says this app draws `panel_check` pictures (#1427, ADR 0052).
        PanelPictures.install { render in await PanelPictureRenderer.draw(render) }
    }

    var body: some Scene {
        WindowGroup(id: "main") {
            RootView()
                .environment(model)
                // `HostStateView`'s Update (a host newer than this app accepts, ADR 0036).
                .environment(updater)
                .environment(\.messageActionContext, MessageActionContext(reader: model.messageReader))
                // UI tests never wait on a fade, a slide or a title typing in (#233).
                .environment(\.textMotion, !model.options.isUITesting)
                // Already done at launch (`SessionCommands`); once-only, so this only covers a window that starts first.
                .task { model.launch(delegate: appDelegate) }
        }
        .defaultSize(width: 1100, height: 720)
        // A hosted unit-test run opens no window, new or restored (#883).
        .defaultLaunchBehavior(model.options.opensWindows ? .automatic : .suppressed)
        .restorationBehavior(model.options.opensWindows ? .automatic : .disabled)
        // An opened link is the delegate's (`AppDelegate`); without this SwiftUI opens another main window for it.
        .handlesExternalEvents(matching: [])
        .commands {
            UpdateCommands(updater: updater)
            SessionCommands(app: model, delegate: appDelegate)
        }

        // One per job and host: opening one already open focuses it (#707). Not restored: retained runs are pruned.
        WindowGroup(id: "slot-job", for: SlotJobWindowID.self) { $id in
            if let id { SlotJobWindow(id: id).environment(model) }
        }
        .defaultSize(width: 760, height: 560)
        .restorationBehavior(.disabled)
        .handlesExternalEvents(matching: [])
        .commandsRemoved()

        Settings {
            SettingsView()
                .environment(model)
                // General's "Get beta updates" (#1274).
                .environment(updater)
        }
        // Resizable from the content's minimum up; the window itself is set up by `SettingsWindowSizing`.
        .windowResizability(.contentMinSize)
        .restorationBehavior(model.options.opensWindows ? .automatic : .disabled)
    }
}
