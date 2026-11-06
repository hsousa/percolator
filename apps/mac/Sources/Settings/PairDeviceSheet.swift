import AppKit
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Pair a device: opens one invitation (a QR code and a link, one use, 5 minutes) and shows it until the device pairs
/// (a confirmation naming it), the code expires or is cancelled (New code / Close). New code replaces the open one.
/// However the sheet closes (Cancel, Esc, Done, the window) the open invitation is cancelled.
/// The invitation itself lives in `DaemonStore` (also recovered after a reconnect); the sheet uses the picked host's store (`host.store`).
struct PairDeviceSheet: View {
    let host: HostScope
    @Environment(\.dismiss) private var dismiss
    @State private var flow = PairingFlow()

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            content(InvitationSheetModel(
                invitation: host.store.invitation, result: host.store.invitationResult, now: context.date
            ))
        }
        .padding(Spacing.xl)
        .frame(width: 420)
        .onAppear { flow.start(store: host.store) }
        .onDisappear { flow.close(store: host.store) }
    }

    private func content(_ model: InvitationSheetModel) -> some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            Text("Pair a device").font(.title2.weight(.semibold))
            switch model.phase(isCreating: flow.isCreating, createError: flow.createError) {
            case .error(let message):
                Text(message)
                    .foregroundStyle(.statusError)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("pair-result")
                buttons(model, closeTitle: "Close")
            case .code:
                if let message = flow.createError {
                    Text(message)
                        .foregroundStyle(.statusError)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("pair-error")
                }
                if let link = model.link { code(model, link: link) }
            case .result:
                if let title = model.resultTitle { result(model, title: title) }
            case .creating:
                ProgressView("Making a code…")
                    .frame(maxWidth: .infinity)
                buttons(model, closeTitle: "Cancel")
            case .empty:
                Text("No code is open.")
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("pair-result")
                buttons(model, closeTitle: "Close")
            }
        }
    }

    private func code(_ model: InvitationSheetModel, link: String) -> some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            HStack {
                Spacer()
                PairQRImage(link: link)
                Spacer()
            }
            if let countdown = model.countdown {
                Text("Expires in \(countdown)")
                    .font(.callout.monospacedDigit())
                    .accessibilityAddTraits(.updatesFrequently)
                    .accessibilityIdentifier("pair-countdown")
            }
            Text(verbatim: link)
                .font(.caption.monospaced())
                .textSelection(.enabled)
                .lineLimit(3)
                .truncationMode(.middle)
                .accessibilityIdentifier("pair-link")
            if let tries = model.triesText {
                Text(verbatim: tries)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("pair-tries")
            }
            Label(InvitationSheetModel.warning, systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.statusWaiting)
                .fixedSize(horizontal: false, vertical: true)
            Label(
                RemoteAccessModel.pairSheetEncryptionText(status: host.store.remoteStatus, invitation: model.invitation),
                systemImage: "lock.fill"
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            buttons(model, closeTitle: "Cancel")
        }
    }

    private func result(_ model: InvitationSheetModel, title: String) -> some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Label(title, systemImage: model.state.isPaired ? "checkmark.circle.fill" : "clock.badge.exclamationmark")
                    .font(.headline)
                if let detail = model.resultDetail {
                    Text(detail).font(.callout).foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("pair-result")
            buttons(model, closeTitle: model.state.isPaired ? "Done" : "Close")
        }
    }

    private func buttons(_ model: InvitationSheetModel, closeTitle: LocalizedStringKey) -> some View {
        HStack {
            if model.showsCode, let link = model.link {
                Button("Copy link") {
                    Self.copy(link)
                }
                .accessibilityIdentifier("pair-copy")
            }
            Spacer()
            if !model.state.isPaired {
                Button("New code") { flow.create(store: host.store) }
                    .disabled(flow.isCreating)
                    .accessibilityIdentifier("pair-new")
            }
            if model.showsCode || model.state == .none {
                Button(closeTitle, role: .cancel) { closeSheet() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("pair-cancel")
            } else {
                Button(closeTitle) { closeSheet() }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("pair-done")
            }
        }
    }

    /// The link grants pairing, so clipboard managers are asked to skip it (the nspasteboard.org conventions).
    private static func copy(_ link: String) {
        let pasteboard = NSPasteboard.general
        let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
        let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
        pasteboard.clearContents()
        pasteboard.declareTypes([.string, concealed, transient], owner: nil)
        pasteboard.setString(link, forType: .string)
        pasteboard.setData(Data(), forType: concealed)
        pasteboard.setData(Data(), forType: transient)
    }

    /// Cancel / Done / Close: cancel the open invitation, then dismiss (Esc and the window go through `onDisappear`).
    private func closeSheet() {
        flow.close(store: host.store)
        dismiss()
    }
}

/// The QR bitmap, made once per link (the sheet's countdown re-renders it every second).
private struct PairQRImage: View {
    let link: String
    @State private var rendered: (link: String, image: Image?)?

    var body: some View {
        Group {
            if let rendered, rendered.link == link {
                if let image = rendered.image {
                    image
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 220, height: 220)
                } else {
                    Text("This link is too long for a QR code. Copy it instead.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            } else {
                Color.clear.frame(width: 220, height: 220)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("QR code for the pairing link")
        .accessibilityAddTraits(.isImage)
        .accessibilityIdentifier("pair-qr")
        .task(id: link) { rendered = (link, QRCode.swiftUIImage(for: link)) }
    }
}
