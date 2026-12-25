import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// The question a project's first submission asks (#1592), as a request card: the target with its URL, the command (a field,
/// or as the project's settings have it), what the branch runs after landing, then Not Now | Land Without Checks, Allow. Text
/// never truncates or scrolls inside the card. Shown in the transcript of the session that submitted, and on the project page when that session has no agent left to show it.
/// Ids: `merge-queue-consent`, `merge-queue-consent-allow|without-checks|not-now|command|landed|target|scope`.
public struct MergeQueueConsentCard: View {
    @Bindable var model: MergeQueueConsentModel
    /// ⌘↩ / ⌘⌫ answer (the card is the surface's current request).
    var bindsShortcuts: Bool
    /// ⌘⌫ deletes to the line's start while the command is typed.
    @FocusState private var editing: Bool
    @Environment(\.transcriptStyle) private var style

    public init(model: MergeQueueConsentModel, bindsShortcuts: Bool = false) {
        self.model = model
        self.bindsShortcuts = bindsShortcuts
    }

    private var padding: CGFloat { style.requestCard.card.padding }

    public var body: some View {
        PendingCard {
            PendingCardHeader(eyebrow: model.eyebrow, text: model.title, textID: "merge-queue-consent-question", needsYou: true)
            PendingCardHairline()
            // Never in a scroll of its own: what is approved would hide below its fold, with the buttons in reach.
            details.padding(padding).frame(maxWidth: .infinity, alignment: .leading)
            if let notice = model.notice {
                Text(verbatim: notice).font(.callout).foregroundStyle(.statusError)
                    .padding(.horizontal, padding).padding(.bottom, Spacing.m)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("merge-queue-consent-notice")
            }
            footer
        }
        .task {
            try? await Task.sleep(for: MergeQueueConsentModel.armDelay)
            model.arm()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("merge-queue-consent")
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Text(verbatim: model.explanation).textSelection(.enabled)
                Text(verbatim: model.pending.request.destination.url)
                    .font(.callout.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                    .accessibilityIdentifier("merge-queue-consent-target")
            }
            if let scope = model.scope {
                Text(verbatim: scope).font(.callout).foregroundStyle(.secondary).accessibilityIdentifier("merge-queue-consent-scope")
            }
            if let current = model.current {
                Text(verbatim: current).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            }
            VStack(alignment: .leading, spacing: Spacing.s) {
                Text("Check each one with", bundle: .module).font(.callout).foregroundStyle(.secondary)
                command
                Text(verbatim: model.commandNote).font(.callout).foregroundStyle(.secondary)
            }
            if let landed = model.landed {
                VStack(alignment: .leading, spacing: Spacing.s) {
                    Text("Run after each landing", bundle: .module).font(.callout).foregroundStyle(.secondary)
                    Text(verbatim: landed).font(.callout.monospaced()).textSelection(.enabled)
                        .accessibilityIdentifier("merge-queue-consent-landed")
                    Text(verbatim: model.landedNote).font(.callout).foregroundStyle(.secondary)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var command: some View {
        if model.canEdit {
            TextField(text: $model.verify, prompt: Text(verbatim: "make test"), axis: .vertical) {
                Text("Command that must pass", bundle: .module)
            }
            .labelsHidden()
            .font(.callout.monospaced())
            .textFieldStyle(.roundedBorder)
            .autocorrectionDisabled()
            #if os(iOS)
            .textInputAutocapitalization(.never)
            // The plain keyboard: the usual one turns `--` into a dash and curls quotes.
            .keyboardType(.asciiCapable)
            #endif
            .focused($editing)
            .accessibilityIdentifier("merge-queue-consent-command")
        } else {
            Text(verbatim: model.verify).font(.callout.monospaced()).textSelection(.enabled)
                .accessibilityIdentifier("merge-queue-consent-command")
        }
    }

    private var keys: Bool { bindsShortcuts && !editing }

    private var footer: some View {
        PendingCardFooter {
            Button { Task { await model.answer(.notNow) } } label: {
                PendingCardButtonLabel(title: Text("Not Now", bundle: .module), keys: keys ? ["⌘", "⌫"] : [])
            }
            .buttonStyle(PendingCardButtonStyle())
            .keyboardShortcut(keys ? KeyboardShortcut(.delete, modifiers: .command) : nil)
            .accessibilityIdentifier("merge-queue-consent-not-now")
            .disabled(!model.canAct)
        } trailing: {
            if model.canEdit {
                Button { Task { await model.answer(.landWithoutChecks) } } label: {
                    PendingCardButtonLabel(title: Text("Land Without Checks", bundle: .module))
                }
                .buttonStyle(PendingCardButtonStyle())
                .accessibilityIdentifier("merge-queue-consent-without-checks")
                .disabled(!model.canAct)
            }
            Button { Task { await model.answer(.allow) } } label: {
                PendingCardButtonLabel(title: Text("Allow", bundle: .module), keys: keys ? ["⌘", "↩"] : [], onAccent: true)
            }
            .buttonStyle(PendingCardButtonStyle(prominent: true))
            .keyboardShortcut(keys ? KeyboardShortcut(.return, modifiers: .command) : nil)
            .accessibilityIdentifier("merge-queue-consent-allow")
            .disabled(!model.canAllow)
        }
    }
}

/// The card as a transcript row (`PendingQuestion.Payload.merge`).
struct PendingMergeConsentRow: View {
    let host: PendingQuestionHost
    private let rowID: String
    @State private var model: MergeQueueConsentModel

    init(pending: PendingMergeConsent, host: PendingQuestionHost) {
        self.host = host
        rowID = PendingQuestion(merge: pending).id
        _model = State(initialValue: MergeQueueConsentModel(
            pending: pending, hostName: host.hostName, drafts: host.mergeDrafts ?? MergeConsentDrafts()
        ) { [answer = host.mergeAnswer] in try await answer?($0, $1) })
    }

    var body: some View {
        MergeQueueConsentCard(
            model: model, bindsShortcuts: host.shortcutOwner == rowID && host.surfaceHasFocus && !host.composerFocused
        )
        .simultaneousGesture(TapGesture().onEnded { host.onFocusGained?() })
    }
}

/// The card on its own, off a transcript (the project page).
public struct MergeQueueConsentPanel: View {
    @State private var model: MergeQueueConsentModel

    /// Give it `.id(pending.id)`: another request is another card.
    public init(
        pending: PendingMergeConsent, hostName: String? = nil, drafts: MergeConsentDrafts,
        answer: @escaping @MainActor (PendingMergeConsent, MergeConsentAnswer) async throws -> Void
    ) {
        _model = State(initialValue: MergeQueueConsentModel(pending: pending, hostName: hostName, drafts: drafts, answer: answer))
    }

    public var body: some View { MergeQueueConsentCard(model: model).transcriptStyleEnvironment() }
}
