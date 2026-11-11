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
/// (`canReveal`: once saved) and close. Auto-dismiss is the host's.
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

    /// Wide: thumbnail | text column (centred on it) | close, one button row. Compact (the wide one doesn't fit, e.g. the
    /// 200 pt side region): thumbnail + title + close header, stacked full-width buttons. Same inset on every edge; the
    /// close box is square so its glyph sits equally far from the top and trailing edges.
    var body: some View {
        let attach = SimulatorToastAttachPresentation.make(toast.attach)
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: Spacing.l) {
                HStack(alignment: .center, spacing: Spacing.l) {
                    thumbnail(height: Self.wideThumbnailHeight, maxAspect: 1.5)
                    VStack(alignment: .leading, spacing: Spacing.s) {
                        title
                        HStack(spacing: Spacing.s) { buttons(attach, fill: false) }
                        details(attach)
                    }
                }
                closeButton
            }
            VStack(alignment: .leading, spacing: Spacing.m) {
                HStack(alignment: .top, spacing: Spacing.m) {
                    HStack(alignment: .center, spacing: Spacing.m) {
                        thumbnail(height: Self.compactThumbnailHeight, maxAspect: 1)
                        title
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    closeButton
                }
                VStack(spacing: Spacing.xs) { buttons(attach, fill: true) }
                details(attach)
            }
        }
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: toast.savedURL)
        .padding(Spacing.l)
        .glassEffect(in: .rect(cornerRadius: 16))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("simulator-toast")
        #if os(macOS)
        .task(id: toast.id) { image = NSImage(data: toast.png) }
        #endif
    }

    static let wideThumbnailHeight: CGFloat = 72
    static let compactThumbnailHeight: CGFloat = 36
    /// Square close box: the glyph centred in it is as far from the top edge as from the trailing one.
    static let closeSide: CGFloat = 20

    private var title: some View {
        Text("Copied to the clipboard", bundle: #bundle).font(.callout.weight(.medium))
            .fixedSize(horizontal: false, vertical: true)
    }

    private var closeButton: some View {
        Button { onDismiss() } label: {
            Image(systemName: "xmark").frame(width: Self.closeSide, height: Self.closeSide).contentShape(.rect)
        }
        .buttonStyle(.borderless)
        .help(Text("Close", bundle: #bundle))
        .accessibilityLabel(Text("Close", bundle: #bundle))
        .accessibilityIdentifier("simulator-toast-close")
    }

    /// `fill`: each button as wide as the column (compact stack).
    private func buttons(_ attach: SimulatorToastAttachPresentation, fill: Bool) -> some View {
        Group {
            Button { actions.toastAttach() } label: {
                HStack(spacing: Spacing.xs) {
                    if attach.showsProgress { ProgressView().controlSize(.small) }
                    Text(verbatim: attach.title)
                }
                .frame(maxWidth: fill ? .infinity : nil)
            }
            .disabled(!attach.enabled)
            .accessibilityIdentifier("simulator-toast-attach")
            Button { actions.toastSave() } label: {
                Text("Save…", bundle: #bundle).frame(maxWidth: fill ? .infinity : nil)
            }
            .accessibilityIdentifier("simulator-toast-save")
            if canReveal {
                Button { actions.toastReveal() } label: {
                    Text("Reveal in Finder", bundle: #bundle).frame(maxWidth: fill ? .infinity : nil)
                }
                .accessibilityIdentifier("simulator-toast-reveal")
            }
        }
        .controlSize(.small)
    }

    /// The saved-file line (#392), full resolution row (#312) and the attach refusal, wrapping inside the column.
    @ViewBuilder private func details(_ attach: SimulatorToastAttachPresentation) -> some View {
        if let saved = toast.savedURL {
            Text(verbatim: SimulatorScreenshotFlow.savedText(saved))
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .help(Text(verbatim: saved.path))
                .accessibilityValue(Text(verbatim: saved.path))
                .accessibilityIdentifier("simulator-toast-saved")
                .transition(.opacity)
        }
        if SimulatorToastFullResolution.isOffered(toast) { fullResolutionRow }
        if let failure = attach.failure {
            Label { Text(verbatim: failure) } icon: { Image(systemName: "exclamationmark.triangle.fill") }
                .font(.caption).foregroundStyle(.statusError)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("simulator-toast-attach-error")
        }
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

    /// The image's own aspect inside `height` tall × `maxAspect` × `height` wide: no empty band beside a portrait
    /// screenshot, a landscape one shorter rather than wider.
    static func thumbnailSize(image: CGSize, height: CGFloat, maxAspect: CGFloat) -> CGSize? {
        guard image.width > 0, image.height > 0, image.width.isFinite, image.height.isFinite else { return nil }
        let aspect = image.width / image.height
        let width = min(height * aspect, height * maxAspect)
        return CGSize(width: width, height: width / aspect)
    }

    @ViewBuilder private func thumbnail(height: CGFloat, maxAspect: CGFloat) -> some View {
        #if os(macOS)
        if let image, let size = Self.thumbnailSize(image: image.size, height: height, maxAspect: maxAspect) {
            Image(nsImage: image).resizable().interpolation(.high)
                .frame(width: size.width, height: size.height)
                .clipShape(.rect(cornerRadius: height / 12))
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
