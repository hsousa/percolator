import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// The space a project being added lands in, and a menu of the host's others (#1725). `spaces` is
/// `ProjectPlacement.choices`: nothing shows without a choice.
public struct SpaceMenu: View {
    static let maxWidth: CGFloat = 180

    let spaces: [SidebarSpace]
    let selection: SpaceID?
    let accessibilityID: String
    let choose: @MainActor (SpaceID) -> Void

    public init(spaces: [SidebarSpace], selection: SpaceID?, accessibilityID: String, choose: @escaping @MainActor (SpaceID) -> Void) {
        self.spaces = spaces
        self.selection = selection
        self.accessibilityID = accessibilityID
        self.choose = choose
    }

    private var current: SidebarSpace? { spaces.first { $0.id == selection } }

    public var body: some View {
        if !spaces.isEmpty {
            Menu {
                Section(String(localized: "Add to Space", bundle: #bundle)) {
                    ForEach(spaces) { space in
                        Toggle(isOn: Binding(get: { space.id == selection }, set: { if $0 { choose(space.id) } })) { label(space) }
                            .accessibilityIdentifier("\(accessibilityID)-\(space.id.local)")
                    }
                }
            } label: {
                if let current { label(current).lineLimit(1).truncationMode(.tail) }
            }
            .menuStyle(.button)
            .buttonStyle(.borderless)
            .frame(maxWidth: Self.maxWidth, alignment: .leading)
            .fixedSize(horizontal: true, vertical: false)
            .help(Text("Choose the space the project goes in", bundle: #bundle))
            .accessibilityLabel(Text("Space", bundle: #bundle))
            .accessibilityValue(Text(verbatim: current?.name ?? ""))
            .accessibilityIdentifier(accessibilityID)
        }
    }

    @ViewBuilder private func label(_ space: SidebarSpace) -> some View {
        switch SpaceMark(icon: space.icon, name: space.name) {
        case .symbol(let symbol): Label { Text(verbatim: space.name) } icon: { Image(systemName: symbol) }
        case .emoji(let emoji): Text(verbatim: "\(emoji) \(space.name)")
        case .letter: Text(verbatim: space.name)
        }
    }
}
