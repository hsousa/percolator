import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI
import UIKit

/// Pair a host (#433): scan its pairing code (or paste the link) → confirm → pair. The rules live in PercolatorUI
/// `PairingSheetModel`; this only draws them. Closing it while pairing removes the half-added host.
struct PairHostSheet: View {
    let model: PairingSheetModel
    let flavor: AppFlavor
    /// `-PercolatorScanLink` (Debug): what the stand-in scanner starts with.
    let scanLink: String?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        NavigationStack {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(uiColor: .systemGroupedBackground))
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { toolbar }
                .animation(Motion.toggle(reduceMotion: reduceMotion), value: model.screen)
        }
        .onChange(of: model.screen) { _, screen in
            if screen == .connected { dismiss() }
        }
        // Closed by a swipe or Close: a host still pairing goes (a connected one stays).
        .onDisappear {
            let model = model
            Task { await model.cancel() }
        }
    }

    private var title: String {
        model.screen == .paste ? String(localized: "Paste Link") : String(localized: "Pair a Host")
    }

    @ViewBuilder private var content: some View {
        switch model.screen {
        case .scan: ScanStep(model: model, flavor: flavor, scanLink: scanLink)
        case .paste: PasteStep(model: model, flavor: flavor)
        case .confirm(let preview): ConfirmStep(model: model, preview: preview)
        case .pairing: PairingProgress(model: model)
        case .unreachable(let message): UnreachableStep(model: model, message: message)
        case .failed(let message): FailedStep(model: model, message: message, done: { dismiss() })
        case .connected: ProgressView()
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if model.screen == .paste || model.screen.isConfirm {
            ToolbarItem(placement: .topBarLeading) {
                Button("Back", systemImage: "chevron.backward") { model.back() }
                    .accessibilityIdentifier("pair.back")
            }
        }
        if model.screen.isClosable {
            ToolbarItem(placement: .cancellationAction) {
                Button(role: .close) { dismiss() }
                    .accessibilityIdentifier("pair.close")
            }
        }
    }
}

extension PairingSheetModel.Screen {
    var isConfirm: Bool {
        if case .confirm = self { true } else { false }
    }

    /// Pairing and can't-reach have their own Cancel (it says what it does); everything else closes.
    var isClosable: Bool {
        switch self {
        case .pairing, .unreachable: false
        default: true
        }
    }
}

// MARK: Scan

private struct ScanStep: View {
    let model: PairingSheetModel
    let flavor: AppFlavor
    let scanLink: String?

    var body: some View {
        ScrollView {
            VStack(spacing: Spacing.xl) {
                scanner
                    .frame(height: 330)
                    .clipShape(.rect(cornerRadius: 24))
                if let message = model.scanMessage {
                    Label(message, systemImage: "exclamationmark.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.statusError)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("pair.scan.message")
                }
                PairSteps(flavor: flavor)
            }
            .padding(.horizontal, Spacing.xl)
            .padding(.top, Spacing.l)
        }
        .safeAreaInset(edge: .bottom) {
            Button("Paste Link", systemImage: "doc.on.clipboard") { model.showPaste() }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .frame(maxWidth: .infinity)
                .padding(Spacing.xl)
                .accessibilityIdentifier("pair.paste")
        }
    }

    @ViewBuilder private var scanner: some View {
        #if DEBUG
        if scanLink != nil || !CodeScanner.isSupported {
            StandInScanner(link: scanLink ?? "") { model.scanned($0) }
        } else {
            CodeScanner { model.scanned($0) }
        }
        #else
        CodeScanner { model.scanned($0) }
        #endif
    }
}

/// What to do on the Mac (its labels: `RemoteAccessSection`).
private struct PairSteps: View {
    let flavor: AppFlavor

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            VStack(alignment: .leading, spacing: 0) {
                step(1, "On the Mac, open **\(flavor.macAppName)** Settings › **Remote access**.")
                Divider().padding(.leading, 52)
                step(2, "Turn it on, click **Pair a device…**, then scan the code.")
            }
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: .rect(cornerRadius: 20))
            Text("A \(flavor.build.rawValue) build pairs only with \(flavor.macAppName).")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.horizontal, Spacing.xl)
        }
    }

    private func step(_ number: Int, _ text: LocalizedStringKey) -> some View {
        Label {
            Text(text)
        } icon: {
            Image(systemName: "\(number).circle.fill").foregroundStyle(.tint)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Spacing.xl)
        .padding(.vertical, Spacing.l)
    }
}

#if DEBUG
/// Debug only (#433): the simulator has no camera, so this "scans" a given link through the same path as the camera
/// (`PairingSheetModel.scanned`). Prefilled from `-PercolatorScanLink`.
private struct StandInScanner: View {
    @State private var text: String
    let scan: (String) -> Void

    init(link: String, scan: @escaping (String) -> Void) {
        _text = State(initialValue: link)
        self.scan = scan
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            Text("DEBUG · NO CAMERA")
                .font(.caption.weight(.bold))
                .padding(.horizontal, Spacing.m)
                .padding(.vertical, Spacing.xxs)
                .background(.orange, in: .capsule)
            Text("Stand-in scanner: scans this link through the same path as the camera.")
                .font(.subheadline)
            TextField("Link to scan", text: $text, axis: .vertical)
                .font(.footnote.monospaced())
                .lineLimit(3...4)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(Spacing.m)
                .background(.white.opacity(0.12), in: .rect(cornerRadius: 12))
                .accessibilityIdentifier("pair.debug.link")
            Button("Scan") { scan(text) }
                .buttonStyle(.borderedProminent)
                .tint(.white)
                .foregroundStyle(.black)
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("pair.debug.scan")
        }
        .padding(Spacing.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(.white)
        .background(Color(white: 0.11))
        .environment(\.colorScheme, .dark)
    }
}
#endif

// MARK: Paste

private struct PasteStep: View {
    @Bindable var model: PairingSheetModel
    let flavor: AppFlavor

    var body: some View {
        Form {
            Section {
                TextField(
                    "Pairing link", text: $model.pasteText, prompt: Text(verbatim: "\(flavor.urlScheme)://pair?…"), axis: .vertical
                )
                .font(.callout.monospaced())
                .lineLimit(3...6)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityIdentifier("pair.paste.field")
            } footer: {
                if let error = model.pasteInput.error {
                    Label(error, systemImage: "exclamationmark.circle.fill")
                        .foregroundStyle(.statusError)
                        .accessibilityIdentifier("pair.paste.error")
                } else {
                    Text("On the Mac, click **Copy link** under the code, then paste it here.")
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: Spacing.m) {
                Button("Paste", systemImage: "doc.on.clipboard") {
                    if let string = UIPasteboard.general.string { model.pasteText = string }
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("pair.paste.paste")
                Button("Continue") { model.continueFromPaste() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.canContinue)
                    .accessibilityIdentifier("pair.paste.continue")
            }
            .controlSize(.large)
            .frame(maxWidth: .infinity)
            .padding(Spacing.xl)
        }
    }
}

// MARK: Confirm

private struct ConfirmStep: View {
    @Bindable var model: PairingSheetModel
    let preview: InvitationPreview

    var body: some View {
        Form {
            Section {
                VStack(spacing: Spacing.xs) {
                    Image(systemName: "laptopcomputer").font(.largeTitle).foregroundStyle(.tint)
                    Text(verbatim: preview.defaultName)
                        .font(.title2.bold())
                        .accessibilityIdentifier("pair.confirm.host")
                    if let known = model.knownHostName {
                        Text("Already paired as \(known) · Pair again")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("pair.confirm.known")
                    } else {
                        Text("invites this \(model.pairing.device)").font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
            }
            Section {
                LabeledContent("Host key") {
                    Text(verbatim: preview.fingerprint)
                        .font(.callout.monospaced())
                        .accessibilityIdentifier("pair.confirm.key")
                }
                LabeledContent("Expires") {
                    if preview.looksExpired {
                        Label("Looks expired", systemImage: "clock.badge.exclamationmark").foregroundStyle(.statusWaiting)
                    } else {
                        Text(preview.link.expiresAt, format: .relative(presentation: .named))
                    }
                }
                .accessibilityIdentifier("pair.confirm.expires")
            } footer: {
                Text("From the code. Only a host answering with this key is trusted.")
            }
            Section {
                ForEach(Array(model.routes.enumerated()), id: \.element.id) { index, route in
                    RouteRow(route: route).accessibilityIdentifier("pair.confirm.route.\(index)")
                }
            } header: {
                Text("Routes")
            } footer: {
                Text("Tried in this order. Local and Tailscale addresses are checked again until each answers; others only once you tap Pair.")
            }
            Section {
                LabeledContent("Name") {
                    TextField("Name", text: $model.deviceName)
                        .multilineTextAlignment(.trailing)
                        .textInputAutocapitalization(.words)
                        .accessibilityIdentifier("pair.confirm.name")
                }
            } header: {
                Text("This device")
            } footer: {
                Text("\(preview.defaultName) lists this \(model.pairing.device) by this name in Settings › Devices.")
            }
        }
        .task(id: preview) { await model.watchRoutes(every: .seconds(5)) }
        .safeAreaInset(edge: .bottom) {
            Button("Pair") { model.pair() }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .frame(maxWidth: .infinity)
                .disabled(!model.canPair)
                .padding(Spacing.xl)
                .accessibilityIdentifier("pair.confirm.pair")
        }
    }
}

private struct RouteRow: View {
    let route: PairingSheetModel.Route

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: Spacing.xxs) {
                Text(kind)
                Text(verbatim: route.address)
                    .font(.footnote.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            reachability.font(.subheadline)
        }
        .accessibilityElement(children: .combine)
    }

    private var kind: LocalizedStringKey {
        switch route.kind {
        case .tailscale: "Tailscale"
        case .localNetwork: "Local network"
        case .other: "Address"
        }
    }

    @ViewBuilder private var reachability: some View {
        switch route.reachability {
        case .checking:
            Label { Text("Checking…") } icon: { ProgressView().controlSize(.mini) }
                .foregroundStyle(.secondary)
        case .reachable:
            Label("Reachable", systemImage: "checkmark.circle.fill").foregroundStyle(.statusSuccess)
        case .unreachable:
            Label("Not reachable", systemImage: "minus.circle").foregroundStyle(.secondary)
        case .notChecked:
            // A public address may be the link's author: tried only after Pair (#532).
            Label("Tried on Pair", systemImage: "questionmark.circle").foregroundStyle(.secondary)
        }
    }
}

// MARK: Progress and outcomes

private struct PairingProgress: View {
    let model: PairingSheetModel

    var body: some View {
        Outcome(symbol: "laptopcomputer", tint: .accentColor, title: "Pairing with \(model.pairing.targetName)…") {
            ProgressView()
            Text("Using the invitation from the code. Nothing to approve on the host.")
        } actions: {
            Button("Cancel") { Task { await model.cancel() } }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("pair.pairing.cancel")
            Text("Cancel forgets \(model.pairing.targetName) on this \(model.pairing.device).")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .accessibilityIdentifier("pair.pairing")
    }
}

private struct UnreachableStep: View {
    let model: PairingSheetModel
    let message: String

    var body: some View {
        Outcome(symbol: "wifi.exclamationmark", tint: .statusWaiting, title: "Can't reach \(model.pairing.targetName)") {
            Text(message).accessibilityIdentifier("pair.unreachable")
            Text("Still retrying in the background. Turn on Tailscale or join the host's network, then try again.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } actions: {
            Button("Try Again") { Task { await model.retry() } }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("pair.retry")
            Button("Cancel") { Task { await model.cancel() } }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("pair.unreachable.cancel")
        }
    }
}

private struct FailedStep: View {
    let model: PairingSheetModel
    let message: String
    let done: () -> Void

    var body: some View {
        Outcome(symbol: "exclamationmark.triangle", tint: .statusWaiting, title: "Couldn't pair with \(model.pairing.targetName)") {
            Text(message).accessibilityIdentifier("pair.failed")
        } actions: {
            Button("Scan Again", systemImage: "qrcode.viewfinder") { model.scanAgain() }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("pair.scanAgain")
            Button("Done", action: done)
                .buttonStyle(.bordered)
                .accessibilityIdentifier("pair.done")
        }
    }
}

/// A centred outcome: symbol, title, details, then actions at the bottom.
private struct Outcome<Details: View, Actions: View>: View {
    let symbol: String
    let tint: Color
    let title: LocalizedStringKey
    @ViewBuilder let details: Details
    @ViewBuilder let actions: Actions

    var body: some View {
        VStack(spacing: Spacing.l) {
            Spacer()
            Image(systemName: symbol).font(.system(size: 52)).foregroundStyle(tint)
            Text(title).font(.title2.bold())
            details
            Spacer()
            VStack(spacing: Spacing.m) { actions }
                .controlSize(.large)
        }
        .multilineTextAlignment(.center)
        .padding(Spacing.xl)
        .accessibilityElement(children: .contain)
    }
}
