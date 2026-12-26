import SwiftUI

/// A menu the app draws itself, for popovers and the menu bar extra whose rows hold what an `NSMenu` can't (coloured
/// badges, spinners, live progress). It looks and answers like the system's: its spacing, the whole row lit under the
/// pointer and clickable. A menu of plain items stays a SwiftUI `Menu`.
///
/// Rows are `Button`s with `MenuRowLabel` (or their own label) and `.buttonStyle(.menuRow)`; `MenuSeparator` and
/// `MenuHeader` go between them; anything else aligns with their text through `menuInset()`.
public struct PopoverMenu<Content: View>: View {
    private let showsChecks: Bool
    private let content: Content

    /// `showsChecks`: some row can be checked, so every `MenuRowLabel` keeps the leading checkmark column.
    public init(showsChecks: Bool = false, @ViewBuilder content: () -> Content) {
        self.showsChecks = showsChecks
        self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .padding(.top, MenuMetrics.edge).padding(.bottom, MenuMetrics.edge)
            .environment(\.menuShowsChecks, showsChecks)
    }
}

/// The system menu's measures (`PopoverMenuTests` compares them with a real `NSMenu`); touch-sized rows on iOS. Only the
/// edge and highlight are rounder: a popover's corner is 20 pt, a menu's 13, and the system's 5 and 8 pinch in it.
enum MenuMetrics {
    /// Around the rows, and between a row's highlight and the menu's side.
    static let edge: CGFloat = 8
    /// From the menu's side to a row's content.
    static let inset: CGFloat = edge + 11
    static let rowPadding: CGFloat = 3
    static let highlightRadius: CGFloat = 10
    static let checkColumn: CGFloat = 14
    static let iconColumn: CGFloat = 16
    static let separatorHeight: CGFloat = 11
    #if os(macOS)
    static let rowHeight: CGFloat = 24
    static let detailFont = Font.subheadline
    #else
    static let rowHeight: CGFloat = 44
    static let detailFont = Font.footnote
    #endif
}

extension EnvironmentValues {
    /// Whether the menu row around this view is lit: its content draws in white then (`MenuTint`).
    @Entry public var menuRowHighlighted = false
    @Entry var menuShowsChecks = false
}

/// A colour inside a menu row that gives way to white while the row is lit.
public struct MenuTint: ShapeStyle {
    let color: Color
    var highlighted = Color.white

    public func resolve(in environment: EnvironmentValues) -> Color {
        environment.menuRowHighlighted ? highlighted : color
    }
}

extension ShapeStyle where Self == MenuTint {
    /// Secondary text and icons of a menu row.
    public static var menuSecondary: MenuTint { MenuTint(color: .secondary, highlighted: .white.opacity(0.8)) }
    public static func menuTint(_ color: Color) -> MenuTint { MenuTint(color: color) }
}

extension View {
    /// Aligns what isn't a row (a status line, a list) with the rows' content. Spelled leading + trailing on purpose:
    /// `.padding(.horizontal, _)` was ignored in the MenuBarExtra window on macOS 27 (rows were offered the full width).
    public func menuInset() -> some View { padding(.leading, MenuMetrics.inset).padding(.trailing, MenuMetrics.inset) }
}

/// The line between two groups of rows.
public struct MenuSeparator: View {
    public init() {}

    public var body: some View {
        Divider().menuInset().frame(height: MenuMetrics.separatorHeight)
    }
}

/// The title over a group of rows.
public struct MenuHeader: View {
    private let title: Text

    public init(_ title: Text) { self.title = title }

    public var body: some View {
        title.font(MenuMetrics.detailFont.weight(.semibold)).foregroundStyle(.secondary)
            .menuInset()
            .frame(minHeight: 24, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A row's content: checkmark column (in a menu that `showsChecks`), icon, title, detail line, trailing accessory.
public struct MenuRowLabel<Icon: View, Trailing: View>: View {
    private let title: Text
    private let detail: Text?
    private let isChecked: Bool
    private let icon: Icon
    private let trailing: Trailing
    @Environment(\.menuShowsChecks) private var showsChecks

    public init(_ title: Text, detail: Text? = nil, isChecked: Bool = false,
                @ViewBuilder icon: () -> Icon, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.detail = detail
        self.isChecked = isChecked
        self.icon = icon()
        self.trailing = trailing()
    }

    public var body: some View {
        HStack(spacing: 0) {
            if showsChecks {
                Image(systemName: "checkmark").font(.caption.weight(.bold))
                    .opacity(isChecked ? 1 : 0)
                    .frame(width: MenuMetrics.checkColumn, alignment: .leading)
                    .accessibilityHidden(true)
            }
            if Icon.self != EmptyView.self {
                icon.frame(width: MenuMetrics.iconColumn).padding(.trailing, Spacing.s)
            }
            VStack(alignment: .leading, spacing: 0) {
                title.lineLimit(1)
                if let detail {
                    detail.font(MenuMetrics.detailFont).foregroundStyle(.menuSecondary).lineLimit(1)
                }
            }
            Spacer(minLength: Spacing.l)
            trailing
        }
    }
}

extension MenuRowLabel where Icon == EmptyView {
    public init(_ title: Text, detail: Text? = nil, isChecked: Bool = false, @ViewBuilder trailing: () -> Trailing) {
        self.init(title, detail: detail, isChecked: isChecked, icon: { EmptyView() }, trailing: trailing)
    }
}

extension MenuRowLabel where Icon == EmptyView, Trailing == EmptyView {
    public init(_ title: Text, detail: Text? = nil, isChecked: Bool = false) {
        self.init(title, detail: detail, isChecked: isChecked, icon: { EmptyView() }, trailing: { EmptyView() })
    }
}

extension MenuRowLabel where Icon == Image, Trailing == EmptyView {
    public init(_ title: Text, detail: Text? = nil, systemImage: String, isChecked: Bool = false) {
        self.init(title, detail: detail, isChecked: isChecked, icon: { Image(systemName: systemImage) }, trailing: { EmptyView() })
    }
}

/// How a row is drawn for its state. Pure.
struct MenuRowAppearance: Equatable {
    /// Filled: under the pointer or pressed, in an enabled row of an active window.
    let isLit: Bool
    /// Lit with the accent colour: the content turns white. A destructive row keeps its red over a red wash instead.
    let isHighlighted: Bool

    init(isHovering: Bool, isPressed: Bool, isEnabled: Bool, isActive: Bool, isDestructive: Bool) {
        isLit = isEnabled && isActive && (isHovering || isPressed)
        #if os(macOS)
        isHighlighted = isLit && !isDestructive
        #else
        isHighlighted = false // a grey wash, as iOS menus: the content keeps its colours
        #endif
    }
}

/// A `PopoverMenu` row: lit from side to side under the pointer, darker while pressed, clickable everywhere.
public struct MenuRowButtonStyle: ButtonStyle {
    let isDestructive: Bool

    public func makeBody(configuration: Configuration) -> some View {
        MenuRowBody(configuration: configuration, isDestructive: isDestructive || configuration.role == .destructive)
    }
}

extension ButtonStyle where Self == MenuRowButtonStyle {
    public static var menuRow: MenuRowButtonStyle { MenuRowButtonStyle(isDestructive: false) }
}

private struct MenuRowBody: View {
    let configuration: ButtonStyleConfiguration
    let isDestructive: Bool
    @State private var isHovering = false
    @Environment(\.isEnabled) private var isEnabled
    /// False once the menu's window resigns key or goes away: a pointer exit may never arrive then.
    @Environment(\.appearsActive) private var appearsActive

    var body: some View {
        let look = MenuRowAppearance(isHovering: isHovering, isPressed: configuration.isPressed, isEnabled: isEnabled,
                                     isActive: appearsActive, isDestructive: isDestructive)
        configuration.label
            .padding(.top, MenuMetrics.rowPadding).padding(.bottom, MenuMetrics.rowPadding)
            .menuInset()
            .frame(maxWidth: .infinity, minHeight: MenuMetrics.rowHeight, alignment: .leading)
            .foregroundStyle(foreground(look))
            .background {
                RoundedRectangle(cornerRadius: MenuMetrics.highlightRadius)
                    .fill(fill(look))
                    .padding(.leading, MenuMetrics.edge).padding(.trailing, MenuMetrics.edge)
            }
            .environment(\.menuRowHighlighted, look.isHighlighted)
            .contentShape(Rectangle())
            .onHover { isHovering = $0 }
            .onChange(of: appearsActive) { _, active in
                if !active { isHovering = false }
            }
    }

    private func foreground(_ look: MenuRowAppearance) -> AnyShapeStyle {
        if !isEnabled { return AnyShapeStyle(.tertiary) }
        if isDestructive { return AnyShapeStyle(Color.red) }
        return look.isHighlighted ? AnyShapeStyle(Color.white) : AnyShapeStyle(.primary)
    }

    private func fill(_ look: MenuRowAppearance) -> Color {
        guard look.isLit else { return .clear }
        if isDestructive { return Color.red.opacity(configuration.isPressed ? 0.24 : 0.14) }
        guard look.isHighlighted else { return Color.primary.opacity(0.08) }
        return configuration.isPressed ? Color.accentColor.mix(with: .black, by: 0.2) : Color.accentColor
    }
}
