import PercolatorClient
import PercolatorProtocol
import SwiftUI

// What both platforms' notes modes draw: `PageNotesOverlay` (a page, macOS), `PageNotesMarks` (a device, and iOS) and
// `PageNotesPanel` (iOS).

/// The element a click, a second tap or Return would take, with its name; on iOS also the one whose note is open.
struct PageNotesHighlight: View {
    let model: TabNotesModel
    let geometry: PageNotesGeometry

    private var element: PromptNoteTarget? {
        #if os(iOS)
        model.candidate ?? model.editing.flatMap { model.pins[$0.id] }
        #else
        model.candidate
        #endif
    }

    var body: some View {
        if let element, let place = geometry.frame(of: element) {
            let frame = place.size == .zero ? place.insetBy(dx: -Self.spotSide / 2, dy: -Self.spotSide / 2) : place
            let name = PromptNotesCard.name(of: element) ?? ""
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color.accentColor.opacity(0.12))
                    .strokeBorder(Color.accentColor, lineWidth: 2)
                    .frame(width: frame.width, height: frame.height)
                    .offset(x: frame.minX, y: frame.minY)
                // An open note's element has its pin there, and its editor names it.
                if model.candidate != nil {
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
            }
            .allowsHitTesting(false)
            .accessibilityElement()
            .accessibilityLabel(name)
            .accessibilityIdentifier("browser-notes-highlight")
            // What the keys picked is heard; a moving pointer is quiet.
            .onChange(of: element.spokenKey) { if model.isPicked { AccessibilityNotification.Announcement(name).post() } }
        }
    }

    private static let labelHeight: CGFloat = 18
    /// A spot has no size: its mark's.
    private static let spotSide: CGFloat = 24

    /// Over the element, else (no room) inside its top edge.
    private func labelY(_ frame: CGRect) -> CGFloat {
        let above = frame.minY - Self.labelHeight - 2
        return above >= geometry.clip.minY ? above : frame.minY + 2
    }
}

struct PageNotesPins: View {
    let model: TabNotesModel
    let items: [PageNoteItem]
    let geometry: PageNotesGeometry

    var body: some View {
        ForEach(items) { item in
            if let element = model.pins[item.id], let pin = geometry.pin(on: element) {
                Button { model.edit(item.id) } label: {
                    PageNoteNumber(number: item.number, side: PageNotesGeometry.pinSide)
                        .shadow(radius: 2, y: 1)
                        .touchTarget()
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

struct PageNoteNumber: View {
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
struct PageNoteEditorPlacement: View {
    let model: TabNotesModel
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

struct PageNoteEditor: View {
    let model: TabNotesModel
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
                Button { model.remove(item.id) } label: { Image(systemName: "trash").touchTarget() }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(String(localized: "Remove Note", bundle: #bundle))
                    .help(String(localized: "Remove Note", bundle: #bundle))
                    .accessibilityIdentifier("browser-note-remove")
                Spacer()
                Button(String(localized: "Done", bundle: #bundle)) { model.closeEditor() }
                    #if os(macOS)
                    .controlSize(.small)
                    #else
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    #endif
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

/// The notes as chips, a message above them, who gets them, and Send. `layout`: a docked one gives the message its own
/// line when a picker sits beside the buttons.
struct PageNotesComposer: View {
    let model: TabNotesModel
    let items: [PageNoteItem]
    let agents: [PageNotesAgent]
    let lastViewed: AgentID?
    var layout = PageNotesLayout.floating
    @Binding var focused: Bool
    @State private var selection = ComposerSelection.end(of: "")
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var recipient: AgentID? { model.recipient(lastViewed: lastViewed) }
    private var canSend: Bool { model.canSend && recipient != nil }

    private var showsPicker: Bool { PageNotesAgent.showsPicker(agents, recipient: recipient) }
    @ViewBuilder private var hint: some View {
        #if os(iOS)
        if model.isOnApp { Text("Tap a control to add a note.", bundle: #bundle) } else { Text("Tap an element to add a note.", bundle: #bundle) }
        #else
        if model.isOnApp {
            Text("Click a control to add a note. ↑ and ↓ pick what is around or inside it.", bundle: #bundle)
        } else {
            Text("Click an element to add a note. ↑ and ↓ pick what is around or inside it.", bundle: #bundle)
        }
        #endif
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            if items.isEmpty {
                hint
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("browser-notes-hint")
            } else {
                chips
            }
            if layout == .docked, showsPicker {
                field
                HStack(spacing: Spacing.m) {
                    picker
                    Spacer(minLength: 0)
                    closeButton
                    sendButton
                }
            } else {
                HStack(alignment: .bottom, spacing: Spacing.m) {
                    field
                    if showsPicker { picker }
                    closeButton
                    sendButton
                }
            }
        }
        .padding(.horizontal, Spacing.l)
        .padding(.vertical, Spacing.m)
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: items.map(\.id))
    }

    private var field: some View {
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
            .help(PageNotesOffer.close(model.subject).title)
            .accessibilityLabel(PageNotesOffer.close(model.subject).title)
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
            Button(action: remove) { Image(systemName: "xmark").font(.caption2.weight(.bold)).foregroundStyle(.secondary).contentShape(.rect).touchTarget(leading: 0) }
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

private extension PromptNoteTarget {
    /// Changes with what VoiceOver is told, not with its place.
    var spokenKey: [String] {
        switch self {
        case .element(let element): element.selector
        case .control(let control): [control.role, control.label, control.identifier]
        case .unknown: []
        }
    }
}

private extension View {
    /// Room for a finger around a small mark, without making it larger. `leading`: 0 beside another button.
    @ViewBuilder func touchTarget(leading: CGFloat = 10) -> some View {
        #if os(iOS)
        contentShape(TouchTarget(leading: leading))
        #else
        self
        #endif
    }
}

#if os(iOS)
private struct TouchTarget: Shape {
    let leading: CGFloat

    func path(in rect: CGRect) -> Path {
        Path(CGRect(x: rect.minX - leading, y: rect.minY - 10, width: rect.width + leading + 10, height: rect.height + 20))
    }
}
#endif

/// A bar's button for notes mode, with the notes not sent yet.
public struct PageNotesButton: View {
    let model: TabNotesModel
    let count: Int
    let offer: PageNotesOffer
    let id: String

    public init(model: TabNotesModel, count: Int, offer: PageNotesOffer, id: String) {
        self.model = model
        self.count = count
        self.offer = offer
        self.id = id
    }

    public var body: some View {
        Button { model.toggle() } label: {
            #if os(iOS)
            HStack(spacing: 0) {
                PaneBarIcon(systemImage: symbol)
                if count > 0 { number.font(.callout.weight(.semibold).monospacedDigit()).padding(.trailing, Spacing.s) }
            }
            .contentShape(.rect)
            #else
            HStack(spacing: Spacing.xxs) {
                Image(systemName: symbol)
                    .font(BarSymbol.font)
                    .foregroundStyle(model.isActive ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                if count > 0 { number.font(.caption.weight(.semibold).monospacedDigit()) }
            }
            .contentShape(.rect)
            #endif
        }
        .buttonStyle(.plain)
        .disabled(!offer.isEnabled)
        .help(offer.title)
        .accessibilityLabel(offer.accessibilityLabel(count: count))
        .accessibilityIdentifier(id)
    }

    private var symbol: String { model.isActive ? "text.bubble.fill" : "text.bubble" }
    private var number: Text { Text(verbatim: "\(count)") }
}
