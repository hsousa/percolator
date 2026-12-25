import SwiftUI

/// A notice with what its buttons do.
public struct NoticeItem {
    public var notice: Notice
    /// An action's id (`Notice.Action.id`) and, from a menu, the choice's value.
    public var perform: @MainActor (_ action: String, _ choice: String?) -> Void
    /// Only an event's (`Notice.isEvent`).
    public var dismiss: (@MainActor () -> Void)?

    public init(
        _ notice: Notice, dismiss: (@MainActor () -> Void)? = nil,
        perform: @escaping @MainActor (_ action: String, _ choice: String?) -> Void
    ) {
        self.notice = notice
        self.perform = perform
        self.dismiss = dismiss
    }

    /// One without buttons. An own initializer: a default for `perform` would give its trailing closure to `dismiss`.
    public init(_ notice: Notice, dismiss: (@MainActor () -> Void)? = nil) {
        self.init(notice, dismiss: dismiss, perform: { _, _ in })
    }
}

/// Where a card lies: on the window chrome it is a card like the regions; inside a region it is set off by a fill.
/// Neither has a border.
public enum NoticeSurface: Equatable, Sendable {
    case chrome(cornerRadius: CGFloat)
    case region
}

public extension EnvironmentValues {
    /// The window's host is unreachable and its connection notice shows: notices inside the regions are hidden, their
    /// actions couldn't work (#1513). Set by the window's own notice place.
    @Entry var hidesHostNotices = false
}

/// The frames of the drawn cards' action buttons, by action id, for a popover hanging from one.
public struct NoticeActionAnchors: PreferenceKey {
    public static let defaultValue: [String: Anchor<CGRect>] = [:]
    public static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue()) { first, _ in first }
    }
}

/// THE place for notices (#1513), one per window, region or composer: the most important as a card with its actions, "N
/// more" opening the rest in it (`NoticeArrangement`). Takes its own space, never floats over content; empty without a
/// notice.
public struct NoticeStack: View {
    let items: [NoticeItem]
    let surface: NoticeSurface
    let insets: EdgeInsets
    let scope: AnyHashable?
    let onUnreachable: ((Bool) -> Void)?

    @State private var timer = NoticeTimer()
    @State private var expanded = false
    @Environment(\.hidesHostNotices) private var hidesHostNotices
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// `insets` are around the card, there only with it. `scope`: what the notices are about (a session, an agent);
    /// another one's show at once, without animating. `onUnreachable`: a connection notice shows or went.
    public init(
        _ items: [NoticeItem], surface: NoticeSurface = .region, insets: EdgeInsets = NoticeMetrics.regionInsets,
        scope: AnyHashable? = nil, onUnreachable: ((Bool) -> Void)? = nil
    ) {
        self.items = items
        self.surface = surface
        self.insets = insets
        self.scope = scope
        self.onUnreachable = onUnreachable
    }

    public var body: some View {
        let notices = hidesHostNotices && surface == .region ? [] : items.map(\.notice)
        let arrangement = NoticeArrangement(notices, settled: timer.settled)
        let drawn = arrangement.drawn(expanded: expanded)
        VStack(spacing: 0) {
            if !drawn.isEmpty {
                NoticeWidthFloor { card(drawn, moreCount: arrangement.moreCount) }
                    // A line above a composer at the largest sizes would fill a phone's screen.
                    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                    .padding(insets)
                    .transition(surface == .region ? .opacity : .move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: arrangement)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: expanded)
        // Another session's or agent's notices show at once (the inner transaction wins).
        .transaction(value: scope) { $0.animation = nil }
        .onChange(of: notices, initial: true) { _, notices in timer.follow(notices) }
        .onChange(of: drawn, initial: true) { _, drawn in read(drawn) }
        .onChange(of: arrangement.unreachableHosts, initial: true) { _, hosts in onUnreachable?(!hosts.isEmpty) }
        .onChange(of: arrangement.moreCount == 0) { _, alone in if alone { expanded = false } }
        .onChange(of: scope) { expanded = false }
        .onDisappear { timer.stop() }
    }

    private func read(_ drawn: [Notice]) {
        timer.read(drawn) { [items] notice in items.first { $0.notice.kind == notice.kind }?.dismiss?() }
    }

    private func card(_ drawn: [Notice], moreCount: Int) -> some View {
        VStack(spacing: 0) {
            ForEach(drawn) { notice in
                if notice.kind != drawn.first?.kind { Divider() }
                NoticeRow(
                    notice: notice, item: items.first { $0.notice.kind == notice.kind },
                    more: notice.kind == drawn.first?.kind && moreCount > 0 ? AnyView(moreButton(moreCount, top: notice.kind)) : nil
                )
                .transition(.opacity)
            }
        }
        .background { background }
        .clipShape(.rect(cornerRadius: cornerRadius))
    }

    private var cornerRadius: CGFloat {
        switch surface {
        case .chrome(let radius): radius
        case .region: BaseTokens.cardCornerRadius
        }
    }

    /// Opaque in both places: a composer's card has the transcript scrolling behind it.
    @ViewBuilder private var background: some View {
        switch surface {
        case .chrome: Rectangle().fill(.background)
        case .region: Rectangle().fill(.background).overlay(BaseTokens.band)
        }
    }

    private func moreButton(_ count: Int, top: NoticeKind) -> some View {
        Button { expanded.toggle() } label: {
            HStack(spacing: Spacing.xs) {
                Text(expanded ? String(localized: "Show less", bundle: #bundle) : String(localized: "\(count) more", bundle: #bundle))
                Image(systemName: expanded ? "chevron.up" : "chevron.down").imageScale(.small)
            }
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier("\(top.rawValue)-more")
    }
}

public enum NoticeMetrics {
    /// Around a card at the top of a region's surface.
    public static let regionInsets = EdgeInsets(top: Spacing.m, leading: Spacing.m, bottom: 0, trailing: Spacing.m)
    /// The least width the words keep beside the buttons; narrower, the buttons go below.
    static let minTextWidth: CGFloat = 200
    static let disclosureMaxHeight: CGFloat = 160
    /// A bare symbol's side to click or tap.
    static let symbolTarget: CGFloat = {
        #if os(iOS)
        DiffSurfaceLayout.touchTarget
        #else
        28
        #endif
    }()
    /// No region is this narrow: a proposal below it is a question about the least size (`NoticeWidthFloor`).
    static let leastWidth: CGFloat = 160
}

/// Answers a proposal of (almost) no width with the height at `leastWidth`. AppKit asks a window's content for its least
/// size that way; words wrapped at every letter made that taller than the screen, and the window grew to it.
private struct NoticeWidthFloor: Layout {
    private func floored(_ proposal: ProposedViewSize) -> ProposedViewSize {
        ProposedViewSize(width: proposal.width.map { max($0, NoticeMetrics.leastWidth) }, height: proposal.height)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let card = subviews.first else { return .zero }
        let size = card.sizeThatFits(floored(proposal))
        return CGSize(width: proposal.width.map { min($0, size.width) } ?? size.width, height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: floored(ProposedViewSize(bounds.size)))
    }
}

/// One notice in a card: symbol or spinner, words, buttons (below the words when they don't fit beside), dismissal.
private struct NoticeRow: View {
    let notice: Notice
    let item: NoticeItem?
    let more: AnyView?
    @State private var showsDisclosure = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Spacing.m) {
                    mark
                    ZStack(alignment: .leading) {
                        buttonHeight
                        words.frame(idealWidth: NoticeMetrics.minTextWidth, maxWidth: .infinity, alignment: .leading)
                    }
                    if hasButtons { HStack(spacing: Spacing.s) { buttons }.fixedSize() }
                    dismissButton
                }
                VStack(alignment: .leading, spacing: Spacing.s) {
                    HStack(alignment: .firstTextBaseline, spacing: Spacing.m) {
                        mark
                        words.frame(maxWidth: .infinity, alignment: .leading)
                        dismissButton
                    }
                    if hasButtons { PanelWrap(spacing: Spacing.s) { buttons } }
                }
            }
            if showsDisclosure, let disclosure = notice.disclosure {
                CappedScroll(maxHeight: NoticeMetrics.disclosureMaxHeight) {
                    Text(verbatim: disclosure)
                        .font(.callout.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .controlSize(.small)
        .padding(.horizontal, Spacing.l)
        .padding(.vertical, Spacing.m)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(notice.kind.rawValue)
    }

    @ViewBuilder private var mark: some View {
        if notice.showsProgress {
            ProgressView().controlSize(.small)
        } else {
            Image(systemName: notice.symbol ?? notice.severity.symbol)
                .foregroundStyle(notice.symbolTint?.color ?? notice.severity.color)
                .accessibilityLabel(notice.symbolLabel ?? notice.severity.label)
        }
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            Text(verbatim: notice.title)
                .font(.callout.weight(notice.details.isEmpty ? .regular : .semibold))
                .lineLimit(notice.titleLines)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .help(notice.titleHelp ?? "")
                .modifier(OptionalID(id: notice.titleID))
            ForEach(Array(notice.details.enumerated()), id: \.offset) { _, detail in
                Text(verbatim: detail.text)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(detail.isError ? AnyShapeStyle(.statusError) : AnyShapeStyle(.secondary))
                    .lineLimit(detail.isOneLine ? 1 : nil)
                    .truncationMode(.middle)
                    .fixedSize(horizontal: false, vertical: true)
                    .modifier(OptionalID(id: detail.id))
            }
        }
    }

    /// As high as a button and not drawn: a card keeps its height when its buttons come and go.
    private var buttonHeight: some View {
        Button {} label: { Text(verbatim: " ") }
            .buttonStyle(.bordered)
            .frame(width: 0)
            .hidden()
    }

    private var hasButtons: Bool { notice.disclosure != nil || !notice.actions.isEmpty || more != nil }

    private var buttons: some View {
        Group {
            if notice.disclosure != nil {
                Button(showsDisclosure ? String(localized: "Hide Details", bundle: #bundle) : String(localized: "Details", bundle: #bundle)) {
                    withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { showsDisclosure.toggle() }
                }
            }
            ForEach(notice.actions) { action in
                button(action)
                    .disabled(action.isDisabled || action.isBusy)
                    .help(action.help ?? (action.symbol == nil ? "" : action.title))
                    .accessibilityIdentifier(action.id)
                    .anchorPreference(key: NoticeActionAnchors.self, value: .bounds) { [action.id: $0] }
            }
            if let more { more }
        }
        .buttonStyle(.bordered)
    }

    @ViewBuilder private func button(_ action: Notice.Action) -> some View {
        if let choices = action.choices {
            let menu = Menu {
                if !action.notes.isEmpty {
                    ForEach(action.notes, id: \.self) { Text(verbatim: $0) }
                    Divider()
                }
                ForEach(choices) { choice in
                    Button(role: choice.isDestructive ? .destructive : nil) { item?.perform(action.id, choice.value) } label: {
                        Text(verbatim: choice.title)
                    }
                        .accessibilityIdentifier(choice.id)
                }
            } label: {
                if let symbol = action.symbol {
                    BareSymbol(name: symbol)
                } else {
                    Text(verbatim: action.title)
                }
            }
            .menuStyle(.button)
            .menuIndicator(action.symbol == nil ? .automatic : .hidden)
            .accessibilityLabel(Text(verbatim: action.title))
            if action.symbol == nil { menu } else { menu.buttonStyle(.plain).reachingIntoPadding() }
        } else if let symbol = action.symbol, !action.isBusy {
            // The bare symbol, like the dismiss button: no bezel.
            Button(role: action.isDestructive ? .destructive : nil) { item?.perform(action.id, nil) } label: {
                BareSymbol(name: symbol)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: action.title))
            .reachingIntoPadding()
        } else {
            Button(role: action.isDestructive ? .destructive : nil) { item?.perform(action.id, nil) } label: {
                if action.isBusy {
                    ProgressView().controlSize(.small)
                } else {
                    Text(verbatim: action.title)
                }
            }
        }
    }

    @ViewBuilder private var dismissButton: some View {
        if notice.isEvent, let dismiss = item?.dismiss {
            Button(action: dismiss) { Image(systemName: "xmark").font(BarSymbol.font) }
                .buttonStyle(.plain)
                .help(String(localized: "Dismiss", bundle: #bundle))
                .accessibilityLabel(String(localized: "Dismiss", bundle: #bundle))
                .accessibilityIdentifier(notice.dismissID)
        }
    }
}

/// An action drawn without a bezel, with a full-size target; `reachingIntoPadding` keeps the card as high as its words and
/// buttons.
private struct BareSymbol: View {
    let name: String

    var body: some View {
        Image(systemName: name).font(BarSymbol.font)
            .frame(minWidth: NoticeMetrics.symbolTarget, minHeight: NoticeMetrics.symbolTarget)
            .contentShape(.rect)
    }
}

private extension View {
    /// Around the control, never inside its label: a label's own padding makes the control itself smaller.
    func reachingIntoPadding() -> some View { padding(.vertical, -Spacing.m).padding(.trailing, -Spacing.m) }
}

/// An id only where there is one: an empty id would still replace the element's own.
private struct OptionalID: ViewModifier {
    let id: String?

    func body(content: Content) -> some View {
        if let id { content.accessibilityIdentifier(id) } else { content }
    }
}

extension Notice.SymbolTint {
    var color: Color {
        switch self {
        case .secondary: .secondary
        case .success: .statusSuccess
        }
    }
}

extension Notice.Severity {
    var symbol: String {
        switch self {
        case .info: "info.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .error: "exclamationmark.octagon.fill"
        }
    }

    var color: Color {
        switch self {
        case .info: .accentColor
        case .warning: .statusWaiting
        case .error: .statusError
        }
    }

    /// The severity in words: the symbol's shape and colour say it to the eye.
    var label: String {
        switch self {
        case .info: String(localized: "Information", bundle: #bundle)
        case .warning: String(localized: "Warning", bundle: #bundle)
        case .error: String(localized: "Error", bundle: #bundle)
        }
    }
}
