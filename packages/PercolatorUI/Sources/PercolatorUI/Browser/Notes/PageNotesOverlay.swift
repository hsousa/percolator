#if os(macOS)
import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// Notes mode over a browser tab's page (#1646): the element to pick, the notes' pins, the open editor and the composer.
/// Lies over the page view and catches nothing in its empty parts: the page view itself reports pointer and keys to
/// `model`. macOS only: a touch has no hover (#1647 brings iPhone and iPad).
public struct PageNotesOverlay: View {
    private let model: BrowserNotesModel
    private let session: Session
    private let providers: [ProviderInfo]
    private let lastViewed: AgentID?
    private let geometry: PageNotesGeometry
    private let messageFocusRequests: Int
    private let focusPage: @MainActor () -> Void
    @State private var composerHeight: CGFloat = 0
    @State private var messageFocused = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// `messageFocusRequests`: each change moves the keys to the message (Tab on the page). `focusPage` gives them back.
    public init(
        model: BrowserNotesModel, session: Session, providers: [ProviderInfo], lastViewed: AgentID?, geometry: PageNotesGeometry,
        messageFocusRequests: Int = 0, focusPage: @escaping @MainActor () -> Void
    ) {
        self.model = model
        self.session = session
        self.providers = providers
        self.lastViewed = lastViewed
        self.geometry = geometry
        self.messageFocusRequests = messageFocusRequests
        self.focusPage = focusPage
    }

    private var items: [PageNoteItem] { PageNoteItem.items(model.notes, onShownPage: Set(model.pageNotes.map(\.id))) }

    public var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear.allowsHitTesting(false)
            PageNotesHighlight(model: model, geometry: geometry)
            PageNotesPins(model: model, items: items, geometry: geometry)
            PageNotesComposer(
                model: model, items: items, agents: PageNotesAgent.agents(in: session, providers: providers), lastViewed: lastViewed,
                focused: $messageFocused)
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }, action: { composerHeight = $0 })
                .frame(maxWidth: 560)
                .padding(Spacing.m)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            if let editing = model.editing, let item = items.first(where: { $0.id == editing.id }) {
                PageNoteEditorPlacement(model: model, item: item, geometry: geometry, composerHeight: composerHeight + Spacing.m)
                    .id(editing.id)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: model.editing?.id)
        .onChange(of: model.editing == nil) { _, closed in if closed, model.isActive, !messageFocused { focusPage() } }
        .onChange(of: messageFocusRequests) { messageFocused = true }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("browser-notes")
    }
}

/// The element a click or Return would take, with its name.
private struct PageNotesHighlight: View {
    let model: BrowserNotesModel
    let geometry: PageNotesGeometry

    var body: some View {
        if let element = model.candidate, let frame = geometry.frame(of: element) {
            let name = PromptNotesCard.name(of: .element(element)) ?? ""
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color.accentColor.opacity(0.12))
                    .strokeBorder(Color.accentColor, lineWidth: 2)
                    .frame(width: frame.width, height: frame.height)
                    .offset(x: frame.minX, y: frame.minY)
                Text(verbatim: name)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .padding(.horizontal, Spacing.s)
                    .frame(height: Self.labelHeight)
                    .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 4))
                    .frame(maxWidth: 320, alignment: .leading)
                    .offset(x: max(geometry.clip.minX, min(frame.minX, geometry.clip.maxX - 320)), y: labelY(frame))
            }
            .allowsHitTesting(false)
            .accessibilityElement()
            .accessibilityLabel(name)
            .accessibilityIdentifier("browser-notes-highlight")
            // What the keys picked is heard; a moving pointer is quiet.
            .onChange(of: element.selector) { if model.isPickedWithKeys { AccessibilityNotification.Announcement(name).post() } }
        }
    }

    private static let labelHeight: CGFloat = 18

    /// Over the element, else (no room) inside its top edge.
    private func labelY(_ frame: CGRect) -> CGFloat {
        let above = frame.minY - Self.labelHeight - 2
        return above >= geometry.clip.minY ? above : frame.minY + 2
    }
}

private struct PageNotesPins: View {
    let model: BrowserNotesModel
    let items: [PageNoteItem]
    let geometry: PageNotesGeometry

    var body: some View {
        ForEach(items) { item in
            if let element = model.pins[item.id], let pin = geometry.pin(on: element) {
                Button { model.edit(item.id) } label: {
                    PageNoteNumber(number: item.number, side: PageNotesGeometry.pinSide)
                        .shadow(radius: 2, y: 1)
                }
                .buttonStyle(.plain)
                .help(item.title)
                .accessibilityLabel(item.accessibilityLabel)
                .accessibilityIdentifier("browser-note-pin-\(item.number)")
                .position(pin)
            }
        }
    }
}

private struct PageNoteNumber: View {
    let number: Int
    let side: CGFloat

    var body: some View {
        Text(verbatim: "\(number)")
            .font(.system(size: side * 0.55, weight: .semibold).monospacedDigit())
            .foregroundStyle(.white)
            .frame(width: side, height: side)
            .background(Color.accentColor, in: Circle())
            .contentShape(.circle)
    }
}

/// The open editor beside its pin. Reads the pins, which move with every scroll, apart from the editor itself.
private struct PageNoteEditorPlacement: View {
    let model: BrowserNotesModel
    let item: PageNoteItem
    let geometry: PageNotesGeometry
    let composerHeight: CGFloat
    @State private var height: CGFloat = 90

    var body: some View {
        let origin = geometry.editorOrigin(
            pin: model.pins[item.id].flatMap(geometry.pin(on:)), height: height, composerHeight: composerHeight)
        PageNoteEditor(model: model, item: item)
            .frame(width: PageNotesGeometry.editorWidth)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }, action: { height = $0 })
            .offset(x: origin.x, y: origin.y)
    }
}

private struct PageNoteEditor: View {
    let model: BrowserNotesModel
    let item: PageNoteItem
    @State private var selection = ComposerSelection.end(of: "")
    @State private var focused = false

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            HStack(spacing: Spacing.s) {
                PageNoteNumber(number: item.number, side: 16)
                Text(verbatim: item.name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            ComposerTextView(
                text: Binding(get: { model.editing.flatMap { $0.id == item.id ? $0.text : nil } ?? item.text }, set: { model.setEditingText($0, of: item.id) }), selection: $selection, owner: model,
                placeholder: String(localized: "What should change?", bundle: #bundle), isDisabled: model.isSending, chipStyles: [:],
                focus: $focused, maxLines: 6, onSubmit: { model.closeEditor() },
                onKey: { key in
                    guard key == .escape else { return false }
                    model.escape()
                    return true
                },
                accessibility: ComposerFieldAccessibility(
                    id: "browser-note-field", label: String(localized: "Note \(item.number)", bundle: #bundle) + ", " + item.name))
            HStack(spacing: Spacing.m) {
                Button(String(localized: "Remove Note", bundle: #bundle), systemImage: "trash") { model.remove(item.id) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help(String(localized: "Remove Note", bundle: #bundle))
                    .accessibilityIdentifier("browser-note-remove")
                Spacer()
                Button(String(localized: "Done", bundle: #bundle)) { model.closeEditor() }
                    .controlSize(.small)
                    .accessibilityIdentifier("browser-note-done")
            }
        }
        .padding(Spacing.m)
        .glassEffect(.regular, in: .rect(cornerRadius: 12))
        .disabled(model.isSending)
        .onAppear {
            selection = .end(of: model.editing?.text ?? "")
            focused = true
        }
    }
}

/// The notes as chips, a message above them, who gets them, and Send.
private struct PageNotesComposer: View {
    let model: BrowserNotesModel
    let items: [PageNoteItem]
    let agents: [PageNotesAgent]
    let lastViewed: AgentID?
    @Binding var focused: Bool
    @State private var selection = ComposerSelection.end(of: "")
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var recipient: AgentID? { model.recipient(lastViewed: lastViewed) }
    private var canSend: Bool { model.canSend && recipient != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            if items.isEmpty {
                Text("Click an element to add a note. ↑ and ↓ pick what is around or inside it.", bundle: #bundle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("browser-notes-hint")
            } else {
                chips
            }
            HStack(alignment: .bottom, spacing: Spacing.m) {
                ComposerTextView(
                    text: Bindable(model).message, selection: $selection, owner: model,
                    placeholder: String(localized: "Add a message (optional)", bundle: #bundle), isDisabled: model.isSending, chipStyles: [:],
                    focus: $focused, maxLines: 6, onSubmit: { send() },
                    onKey: { key in
                        switch key {
                        case .escape:
                            model.escape()
                            return true
                        case .optionReturn where agents.first(where: { $0.id == recipient })?.deliversNow == true:
                            send(.afterTurn)
                            return true
                        default: return false
                        }
                    },
                    accessibility: ComposerFieldAccessibility(
                        id: "browser-notes-message", label: String(localized: "Message with the notes", bundle: #bundle)))
                if PageNotesAgent.showsPicker(agents, recipient: recipient) { picker }
                closeButton
                sendButton
            }
        }
        .padding(.horizontal, Spacing.l)
        .padding(.vertical, Spacing.m)
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: items.map(\.id))
    }

    private func send(_ delivery: PromptDelivery = .now) {
        guard canSend else { return }
        model.send(lastViewed: lastViewed, delivery: delivery)
    }

    private var chips: some View {
        ScrollView(.horizontal) {
            HStack(spacing: Spacing.s) {
                ForEach(items) { item in
                    PageNoteChip(item: item, isOpen: model.editing?.id == item.id, edit: { model.edit(item.id) }, remove: { model.remove(item.id) })
                        .transition(.opacity)
                }
            }
        }
        .scrollIndicators(.hidden)
        .disabled(model.isSending)
    }

    private var picker: some View {
        Menu {
            ForEach(agents) { agent in
                Toggle(isOn: Binding(get: { agent.id == recipient }, set: { _ in model.setAgent(agent.id) })) {
                    Text(verbatim: agent.name)
                    if let state = agent.state { Text(verbatim: state) }
                }
            }
        } label: {
            HStack(spacing: Spacing.xs) {
                if let agent = agents.first(where: { $0.id == recipient }) {
                    StatusGlyph(agent.glyph)
                    Text(verbatim: agent.name).lineLimit(1)
                } else {
                    Text("Choose Agent", bundle: #bundle)
                }
            }
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .frame(maxWidth: 160)
        .fixedSize()
        .frame(height: ComposerMetrics.buttonSide)
        .disabled(model.isSending)
        .help(String(localized: "Agent that gets the notes", bundle: #bundle))
        .accessibilityLabel(String(localized: "Agent that gets the notes", bundle: #bundle))
        .accessibilityValue(agents.first { $0.id == recipient }.map { [$0.name, $0.state].compactMap(\.self).joined(separator: ", ") } ?? "")
        .accessibilityIdentifier("browser-notes-agent")
    }

    private var closeButton: some View {
        Button { model.deactivate() } label: { Image(systemName: "xmark").composerCircle() }
            .buttonStyle(.plain)
            .help(PageNotesOffer.close.title)
            .accessibilityLabel(PageNotesOffer.close.title)
            .accessibilityIdentifier("browser-notes-close")
    }

    private var sendButton: some View {
        Button { send() } label: {
            Group {
                if model.isSending { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.up").fontWeight(.semibold) }
            }
            .foregroundStyle(canSend ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
            .composerCircle(canSend ? .regular.tint(.accentColor).interactive() : .regular)
        }
        .buttonStyle(.plain)
        .disabled(!canSend)
        .help(String(localized: "Send Notes", bundle: #bundle))
        .accessibilityLabel(String(localized: "Send Notes", bundle: #bundle))
        .accessibilityIdentifier("browser-notes-send")
    }
}

/// A note in the composer: opens its editor; its ✕ removes it.
private struct PageNoteChip: View {
    let item: PageNoteItem
    let isOpen: Bool
    let edit: () -> Void
    let remove: () -> Void

    var body: some View {
        HStack(spacing: Spacing.xs) {
            Button(action: edit) {
                HStack(spacing: Spacing.xs) {
                    PageNoteNumber(number: item.number, side: 16)
                    Text(verbatim: item.title)
                        .font(.callout)
                        .lineLimit(1)
                        .foregroundStyle(item.text.isEmpty ? .secondary : .primary)
                        .frame(maxWidth: 180)
                        .fixedSize()
                }
                .contentShape(.rect)
            }
            .help(item.accessibilityLabel)
            .accessibilityLabel(item.accessibilityLabel)
            .accessibilityIdentifier("browser-note-chip-\(item.number)")
            Button(action: remove) { Image(systemName: "xmark").font(.caption2.weight(.bold)).foregroundStyle(.secondary).contentShape(.rect) }
                .help(String(localized: "Remove Note", bundle: #bundle))
                .accessibilityLabel(String(localized: "Remove Note \(item.number)", bundle: #bundle))
                .accessibilityIdentifier("browser-note-chip-remove-\(item.number)")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, Spacing.s)
        .padding(.vertical, Spacing.xs)
        .background(isOpen ? AnyShapeStyle(Color.accentColor.opacity(0.2)) : AnyShapeStyle(.quaternary), in: Capsule())
    }
}
#endif
