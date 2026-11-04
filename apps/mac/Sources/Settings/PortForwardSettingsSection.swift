import SwiftUI

/// Settings > General > Remote host ports (#278). Values live in `UserDefaults` (this Mac only); logic in
/// `PortForwardSettingsPaneModel`.
struct PortForwardSettingsSection: View {
    private let model: PortForwardSettingsPaneModel
    @State private var samePort: Bool
    @State private var autoForward: Bool
    @State private var denied: String
    @State private var fallback: String
    @State private var fallbackError = FallbackErrorState()
    @FocusState private var focus: Field?

    private enum Field { case denied, fallback }

    init(model: PortForwardSettingsPaneModel = PortForwardSettingsPaneModel()) {
        self.model = model
        _samePort = State(initialValue: model.samePort)
        _autoForward = State(initialValue: model.autoForward)
        _denied = State(initialValue: model.deniedText)
        _fallback = State(initialValue: model.fallbackText)
    }

    private var samePortBinding: Binding<Bool> {
        Binding(get: { samePort }, set: { samePort = $0; model.setSamePort($0) })
    }

    private var autoForwardBinding: Binding<Bool> {
        Binding(get: { autoForward }, set: { autoForward = $0; model.setAutoForward($0) })
    }

    var body: some View {
        Section {
            Toggle("Use the same port on this Mac when free", isOn: samePortBinding)
                .accessibilityIdentifier("settings-port-same-port")
            Toggle("Forward discovered ports while a browser tab is open", isOn: autoForwardBinding)
                .accessibilityIdentifier("settings-port-auto-forward")
            TextField("Never same-port or auto-forward", text: $denied, prompt: Text("e.g. 22, 5000-5100"))
                .focused($focus, equals: .denied)
                .onSubmit(commitDenied)
                .accessibilityIdentifier("settings-port-denied")
            VStack(alignment: .leading, spacing: 4) {
                TextField("Fallback local ports", text: $fallback, prompt: Text("Any free port"))
                    .focused($focus, equals: .fallback)
                    .onSubmit(commitFallback)
                    .onChange(of: fallback) { _, text in fallbackError.edited(to: text) }
                    .accessibilityIdentifier("settings-port-fallback")
                if fallbackError.isShown {
                    Text("Enter a port or a range from 1024 to 65535, like 49200-49299.")
                        .font(.caption)
                        .foregroundStyle(.red)
                        .accessibilityIdentifier("settings-port-fallback-error")
                }
            }
            Button("Restore Defaults") {
                model.restoreDefaults()
                fallbackError.reset()
                reload()
            }
            .accessibilityIdentifier("settings-port-defaults")
        } header: {
            Text("Remote host ports")
        } footer: {
            Text("""
                A forward listens on this Mac's loopback (IPv4 and IPv6) and is reachable by any local process, like \
                `ssh -L`. Ports below 1024 never use their own number. A port already in use falls back to the fallback \
                range, then any free port. While a remote session has a browser tab, its discovered ports stay forwarded, \
                so a local server on the same port can't start meanwhile. The \"Never same-port or auto-forward\" list is \
                re-read at each auto-forward refresh (adding a port releases its auto-forward); other changes apply to new \
                forwards. These settings stay on this Mac.
                """)
        }
        .onAppear { fallbackError.reset() }
        .onChange(of: focus) { old, _ in
            if old == .denied { commitDenied() }
            if old == .fallback { commitFallback() }
        }
        .onDisappear {
            commitDenied()
            commitFallback()
            fallbackError.reset()
        }
    }

    private func reload() {
        samePort = model.samePort
        autoForward = model.autoForward
        denied = model.deniedText
        fallback = model.fallbackText
    }

    private func commitDenied() {
        guard denied != model.deniedText else { return }
        model.commitDenied(denied)
        denied = model.deniedText
    }

    /// Invalid text is not stored: the field goes back to the stored value and the error stays until the field is
    /// edited (`FallbackErrorState`). Unchanged text is a no-op (a blur after Return must not touch the error).
    private func commitFallback() {
        guard fallback != model.fallbackText else { return }
        let rejected = fallback
        if model.commitFallback(rejected) == .invalid {
            fallbackError.reject(rejected, revertedTo: model.fallbackText)
        } else {
            fallbackError.reset()
        }
        fallback = model.fallbackText
    }
}
