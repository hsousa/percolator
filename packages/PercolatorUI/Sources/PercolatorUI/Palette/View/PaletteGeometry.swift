import SwiftUI

/// The palette's sizes for one kind of host (#1081, the `SidebarGeometry` pattern): `mac` (the default, the Mac panel's
/// compact rows) or `touch` (iOS: 44 pt rows in grouped sections, segmented choices, a chevron on rows that open a page).
/// A host sets it with `.environment(\.paletteGeometry, …)`; the shared palette views read only this.
public struct PaletteGeometry: Equatable, Sendable {
    /// How a form's choice field draws its options.
    public enum ChoiceStyle: Equatable, Sendable {
        /// A button per option, each with its own id (a segmented `Picker` exposes none on the Mac).
        case buttons
        case segmented
    }

    /// 0 = the row's own height.
    public var rowMinHeight: CGFloat
    public var rowHorizontalPadding: CGFloat
    public var rowVerticalPadding: CGFloat
    public var symbolWidth: CGFloat
    public var selectionCornerRadius: CGFloat
    /// Around the whole list.
    public var listPadding: CGFloat
    public var sectionHeaderHorizontalPadding: CGFloat
    public var sectionHeaderTopPadding: CGFloat
    /// Each section's rows on a rounded fill (inset grouped), separated by dividers.
    public var groupsSections: Bool
    public var sectionCornerRadius: CGFloat
    /// Between grouped sections' cards and the list's sides.
    public var sectionHorizontalInset: CGFloat
    public var formPadding: CGFloat
    public var choiceStyle: ChoiceStyle
    /// A trailing chevron on rows whose first action opens a page or a scope.
    public var showsPushChevron: Bool
    /// A long-press on a row lists every action in a context menu (touch: no ⌘K list without a keyboard, #1082).
    public var rowActionsMenu: Bool
    /// The least width and height of a field chip's hit area (scope and host chips; touch: 44 pt).
    public var chipMinSize: CGFloat

    public static let mac = PaletteGeometry(
        rowMinHeight: 0, rowHorizontalPadding: Spacing.l, rowVerticalPadding: Spacing.s, symbolWidth: 18,
        selectionCornerRadius: 6, listPadding: Spacing.xs, sectionHeaderHorizontalPadding: Spacing.l,
        sectionHeaderTopPadding: Spacing.m, groupsSections: false, sectionCornerRadius: 0, sectionHorizontalInset: 0,
        formPadding: Spacing.xl, choiceStyle: .buttons, showsPushChevron: false, rowActionsMenu: false, chipMinSize: 0
    )

    public static let touch = PaletteGeometry(
        rowMinHeight: 44, rowHorizontalPadding: 16, rowVerticalPadding: Spacing.m, symbolWidth: 24,
        selectionCornerRadius: 10, listPadding: 0, sectionHeaderHorizontalPadding: 32,
        sectionHeaderTopPadding: Spacing.xl, groupsSections: true, sectionCornerRadius: 12, sectionHorizontalInset: 16,
        formPadding: 16, choiceStyle: .segmented, showsPushChevron: true, rowActionsMenu: true, chipMinSize: 44
    )

    /// Whether `item`'s row draws a chevron: its first action (↵, the tap) pushes a page or enters a scope.
    public func showsChevron(for item: PaletteItem) -> Bool {
        guard showsPushChevron, let first = item.actions.first else { return false }
        switch first.effect {
        case .push, .pushPage, .enterScope: return true
        case .run, .apply, .setHostScope: return false
        }
    }
}

extension EnvironmentValues {
    @Entry public var paletteGeometry: PaletteGeometry = .mac
}
