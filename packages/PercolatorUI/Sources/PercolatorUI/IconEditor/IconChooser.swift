import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// What the icon editor's Letter, Symbol and Emoji tabs pick.
public enum IconChoice: Equatable, Sendable {
    case letter
    case symbol(String)
    case emoji(String)

    /// A space's icon; nil for a kind this version doesn't know (kept until something is picked).
    public init?(_ icon: SpaceIcon) {
        switch icon {
        case .letter: self = .letter
        case .symbol(let name): self = .symbol(name)
        case .emoji(let emoji): self = .emoji(emoji)
        case .unknown: return nil
        }
    }

    /// A project's icon in use; nil for an image and for none.
    public init?(_ display: SettingsModel.IconDisplay) {
        switch display {
        case .symbol(let name): self = .symbol(name)
        case .emoji(let emoji): self = .emoji(emoji)
        case .image, .none: return nil
        }
    }

    public var spaceIcon: SpaceIcon {
        switch self {
        case .letter: .letter
        case .symbol(let name): .symbol(name)
        case .emoji(let emoji): .emoji(emoji)
        }
    }

    /// Nil for the letter, a space's only.
    public var projectIcon: PercolatorProtocol.ProjectIcon? {
        switch self {
        case .letter: nil
        case .symbol(let name): .symbol(name)
        case .emoji(let emoji): .emoji(emoji)
        }
    }
}

/// The icon editor's tabs and the shown one's content, for spaces and projects (#1583). Ids: `icon-picker-tabs` (its
/// segments are found by title: macOS exposes no ids for them).
public struct IconChooser<Images: View>: View {
    private let tabs: [IconPickerModel.Tab]
    @Binding private var tab: IconPickerModel.Tab
    private let current: IconChoice?
    private let tint: Color
    private let onPick: (IconChoice) -> Void
    private let images: Images

    public init(
        tabs: [IconPickerModel.Tab], tab: Binding<IconPickerModel.Tab>, current: IconChoice?, tint: Color, onPick: @escaping (IconChoice) -> Void,
        @ViewBuilder images: () -> Images
    ) {
        self.tabs = tabs
        _tab = tab
        self.current = current
        self.tint = tint
        self.onPick = onPick
        self.images = images()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            // The letter has nothing to pick on its tab: choosing the tab chooses it.
            Picker(selection: Binding(get: { tab }, set: { if $0 == .letter { onPick(.letter) }; tab = $0 })) {
                ForEach(tabs, id: \.self) { Text(verbatim: Self.title($0)).tag($0) }
            } label: { Text("Icon", bundle: #bundle) }
                .pickerStyle(.segmented)
                .buttonSizing(.flexible) // the editor's full width
                .labelsHidden()
                .accessibilityIdentifier("icon-picker-tabs")
            content
                #if os(macOS)
                // One height for every tab: the editor doesn't jump.
                .frame(maxWidth: .infinity, minHeight: 200, alignment: .top)
                #endif
        }
    }

    @ViewBuilder private var content: some View {
        switch tab {
        case .letter:
            Text("The first letter of the space's name.", bundle: #bundle).foregroundStyle(.secondary)
        case .symbol:
            SymbolGrid(current: { if case .symbol(let name) = current { name } else { nil } }(), tint: tint) { onPick(.symbol($0)) }
        case .emoji:
            EmojiGrid(current: { if case .emoji(let emoji) = current { emoji } else { nil } }(), tint: tint) { onPick(.emoji($0)) }
        case .image: images
        }
    }

    static func title(_ tab: IconPickerModel.Tab) -> String {
        switch tab {
        case .letter: String(localized: "Letter", bundle: #bundle)
        case .symbol: String(localized: "Symbol", bundle: #bundle)
        case .emoji: String(localized: "Emoji", bundle: #bundle)
        case .image: String(localized: "Image", bundle: #bundle)
        }
    }
}

extension IconChooser where Images == EmptyView {
    /// Without images: a space's.
    public init(
        tabs: [IconPickerModel.Tab], tab: Binding<IconPickerModel.Tab>, current: IconChoice?, tint: Color, onPick: @escaping (IconChoice) -> Void
    ) {
        self.init(tabs: tabs, tab: tab, current: current, tint: tint, onPick: onPick) { EmptyView() }
    }
}
