#if os(macOS)
import AppKit
#endif
import SwiftUI

/// The toast's Attach to Message button per attach state (pure).
struct SimulatorToastAttachPresentation: Equatable {
    var title: String
    var enabled: Bool
    var showsProgress: Bool
    /// The refusal, shown under the buttons (the button stays: a click tries again).
    var failure: String?

    static func make(_ attach: SimulatorScreenshotToastModel.Attach) -> SimulatorToastAttachPresentation {
        let attachTitle = String(localized: "Attach to Message", bundle: #bundle)
        switch attach {
        case .idle:
            return SimulatorToastAttachPresentation(title: attachTitle, enabled: true, showsProgress: false)
        case .attaching:
            return SimulatorToastAttachPresentation(title: String(localized: "Attaching…", bundle: #bundle), enabled: false,
                                                    showsProgress: true)
        case .attached:
            return SimulatorToastAttachPresentation(title: String(localized: "Attached", bundle: #bundle), enabled: false,
                                                    showsProgress: false)
        case .failed(let message):
            return SimulatorToastAttachPresentation(title: attachTitle, enabled: true, showsProgress: false, failure: message)
        }
    }
}

/// After a screenshot was copied: thumbnail, "Copied to the clipboard", Attach to Message, Save…, Reveal in Finder
/// (`canReveal`: This Mac, once saved) and close. Auto-dismiss is the host's.
struct SimulatorScreenshotToast: View {
    let toast: SimulatorScreenshotToastModel.Toast
    let canReveal: Bool
    let actions: SimulatorSurfaceActions
    let onDismiss: @MainActor () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if os(macOS)
    /// Decoded once per toast id (`.task(id:)`), never per render.
    @State private var image: NSImage?
    #endif

    init(toast: SimulatorScreenshotToastModel.Toast, canReveal: Bool, actions: SimulatorSurfaceActions,
         onDismiss: @escaping @MainActor () -> Void) {
        self.toast = toast
        self.canReveal = canReveal
        self.actions = actions
        self.onDismiss = onDismiss
    }

    var body: some View {
        let attach = SimulatorToastAttachPresentation.make(toast.attach)
        HStack(alignment: .top, spacing: Spacing.l) {
            thumbnail
            VStack(alignment: .leading, spacing: Spacing.s) {
                Text("Copied to the clipboard", bundle: #bundle).font(.callout.weight(.medium))
                HStack(spacing: Spacing.s) {
                    Button { actions.toastAttach() } label: {
                        HStack(spacing: Spacing.xs) {
                            if attach.showsProgress { ProgressView().controlSize(.small) }
                            Text(verbatim: attach.title)
                        }
                    }
                    .disabled(!attach.enabled)
                    .accessibilityIdentifier("simulator-toast-attach")
                    Button { actions.toastSave() } label: { Text("Save…", bundle: #bundle) }
                        .accessibilityIdentifier("simulator-toast-save")
                    if canReveal {
                        Button { actions.toastReveal() } label: { Text("Reveal in Finder", bundle: #bundle) }
                            .accessibilityIdentifier("simulator-toast-reveal")
                    }
                }
                .controlSize(.small)
                if SimulatorToastFullResolution.isOffered(toast) { fullResolutionRow }
                if let failure = attach.failure {
                    Label { Text(verbatim: failure) } icon: { Image(systemName: "exclamationmark.triangle.fill") }
                        .font(.caption).foregroundStyle(.statusError)
                        .accessibilityIdentifier("simulator-toast-attach-error")
                }
            }
            Button { onDismiss() } label: { Image(systemName: "xmark") }
                .buttonStyle(.borderless)
                .help(Text("Close", bundle: #bundle))
                .accessibilityLabel(Text("Close", bundle: #bundle))
                .accessibilityIdentifier("simulator-toast-close")
        }
        .padding(Spacing.l)
        .glassEffect(in: .rect(cornerRadius: 16))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("simulator-toast")
        #if os(macOS)
        .task(id: toast.id) { image = NSImage(data: toast.png) }
        #endif
    }

    private var fullResolutionRow: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            HStack(spacing: Spacing.xs) {
                Toggle(isOn: SimulatorToastFullResolution.binding(toast: toast, perform: { actions.toastFullResolution($0) })) {
                    Text("Full resolution", bundle: #bundle)
                }
                .checkboxToggleStyle()
                .disabled(toast.fullState == .loading)
                .accessibilityIdentifier("simulator-toast-fullres")
                if toast.fullState == .loading { ProgressView().controlSize(.small).transition(.opacity) }
            }
            if let message = SimulatorToastFullResolution.errorText(toast) {
                Text(verbatim: message).font(.caption).foregroundStyle(.statusError)
                    .accessibilityIdentifier("simulator-toast-fullres-error")
                    .transition(.opacity)
            }
        }
        .controlSize(.small)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: toast.fullState)
    }

    @ViewBuilder private var thumbnail: some View {
        #if os(macOS)
        if let image {
            Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                .frame(width: 48, height: 72)
                .clipShape(.rect(cornerRadius: 6))
                .accessibilityHidden(true)
        }
        #endif
    }
}

extension SimulatorToastFullResolution {
    /// Read-only toggle binding: shows `useFull`, writes only go through `perform` (no local copy).
    /// The iOS SDK's `Binding(get:set:)` takes `@Sendable` closures: `perform` rides in a main-actor (Sendable) box.
    @MainActor static func binding(toast: SimulatorScreenshotToastModel.Toast, perform: @escaping @MainActor (Bool) -> Void) -> Binding<Bool> {
        let sink = Sink(perform: perform)
        return Binding(get: { toast.useFull }, set: { value in MainActor.assumeIsolated { sink.perform(value) } })
    }

    @MainActor private final class Sink {
        let perform: @MainActor (Bool) -> Void
        init(perform: @escaping @MainActor (Bool) -> Void) { self.perform = perform }
    }
}
