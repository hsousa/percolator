import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// The question a project's first submission asks (#1592), as a request card: a labelled row each for the target with
/// its URL, the command (a field, or as the project's settings have it) and what the branch runs after landing, each with what it replaces (#1604), then Not Now | Land Without Checks, Allow. Text
/// never truncates or scrolls inside the card. Where the project hasn't said how work lands (ADR 0065) the ways to land come
/// first, the queue's rows show only with the queue, and Applies To says for whom. Shown in the transcript of the session that submitted, and on the project page when that session has no agent left to show it.
/// Ids: `merge-queue-consent`, `merge-queue-consent-allow|without-checks|not-now|command|landed|target|scope`,
/// `merge-queue-consent-before-target|command|landed`, `merge-queue-consent-method-queue|pullRequest|none`, `merge-queue-consent-shares`.
public struct MergeQueueConsentCard: View {
    @Bindable var model: MergeQueueConsentModel
    /// ⌘↩ / ⌘⌫ answer (the card is the surface's current request).
    var bindsShortcuts: Bool
    /// ⌘⌫ deletes to the line's start while the command is typed.
    @FocusState private var editing: Bool
    @Environment(\.transcriptStyle) private var style
    @Environment(\.dynamicTypeSize) private var typeSize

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

    /// What is approved, one labelled row per fact; what else is asked one day is another row. At the largest text sizes each
    /// label goes above its value.
    private var details: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            Text(verbatim: model.explanation).textSelection(.enabled)
            if let scope = model.scope {
                Text(verbatim: scope).font(.callout).foregroundStyle(.secondary).accessibilityIdentifier("merge-queue-consent-scope")
            }
            if model.asksMethod { methods }
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: Spacing.l) { rows }
            } else {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: Spacing.l, verticalSpacing: Spacing.l) { rows }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var methods: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            ForEach(LandingMethod.allCases, id: \.self) { method in
                let selected = model.method == method
                Button { model.method = method } label: {
                    HStack(alignment: .top, spacing: Spacing.m) {
                        PendingChoiceMark(selected: selected, multi: false).padding(.top, 1)
                        VStack(alignment: .leading, spacing: Spacing.xs) {
                            Text(verbatim: method.title)
                            Text(verbatim: MergeQueueConsentModel.detail(method)).font(.callout).foregroundStyle(.secondary)
                        }
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("merge-queue-consent-method-\(method.rawValue)")
            }
        }
    }

    @ViewBuilder private var rows: some View {
        if model.usesQueue { queueRows }
        if model.asksMethod {
            row(Text("Applies to", bundle: .module)) {
                Picker(selection: $model.shares) {
                    Text("Just Me", bundle: .module).tag(false)
                    Text("Everyone", bundle: .module).tag(true)
                } label: {
                    Text("Applies to", bundle: .module)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .accessibilityIdentifier("merge-queue-consent-shares")
                note(model.sharesNote)
            }
        }
    }

    @ViewBuilder private var queueRows: some View {
        row(Text("Pushes to", bundle: .module)) {
            Text(verbatim: model.target).textSelection(.enabled)
            Text(verbatim: model.targetURL)
                .font(.callout.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                .accessibilityIdentifier("merge-queue-consent-target")
            note(model.previousTarget, id: "merge-queue-consent-before-target")
        }
        row(Text("Checks with", bundle: .module)) {
            command
            note(model.previousVerify, id: "merge-queue-consent-before-command")
            note(model.commandNote)
        }
        if let landed = model.landed {
            row(Text("After landing", bundle: .module)) {
                Text(verbatim: landed).font(.callout.monospaced()).textSelection(.enabled)
                    .accessibilityIdentifier("merge-queue-consent-landed")
                note(model.previousLanded, id: "merge-queue-consent-before-landed")
                note(model.landedNote)
            }
        } else if model.dropsLanded {
            row(Text("After landing", bundle: .module)) {
                Text("Nothing", bundle: .module)
                note(model.previousLanded, id: "merge-queue-consent-before-landed")
            }
        }
    }

    @ViewBuilder private func row(_ label: Text, @ViewBuilder _ value: () -> some View) -> some View {
        let label = label.foregroundStyle(.secondary)
        let value = VStack(alignment: .leading, spacing: Spacing.xs, content: value).frame(maxWidth: .infinity, alignment: .leading)
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: Spacing.xs) {
                label
                value
            }
        } else {
            GridRow {
                label.fixedSize()
                value
            }
        }
    }

    @ViewBuilder private func note(_ text: String?, id: String = "") -> some View {
        if let text { Text(verbatim: text).font(.callout).foregroundStyle(.secondary).textSelection(.enabled).accessibilityIdentifier(id) }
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
            if model.offersWithoutChecks {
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
