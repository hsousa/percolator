import Foundation
import PercolatorClient
import PercolatorProtocol

/// What the New Space / Edit Space form does (#1580).
public struct SpaceFormRequest: Identifiable, Hashable, Sendable {
    public enum Mode: Hashable, Sendable {
        case create
        /// Edits the space, as it was when the form opened.
        case edit(SidebarSpace)
    }

    public let id = UUID()
    public let mode: Mode

    public init(mode: Mode) { self.mode = mode }

    /// The edited space; nil for a new one.
    public var space: SidebarSpace? { if case .edit(let space) = mode { space } else { nil } }

    /// The space it edits is gone (removed here or by another client): the form closes.
    public func isStale(in layout: SidebarLayout) -> Bool {
        space.map { edited in !layout.spaces.contains { $0.id == edited.id } } ?? false
    }
}

/// The form's rules, mirroring the daemon's: a space's name is trimmed, not empty and unique on its host ignoring case.
public enum SpaceForm {
    public static func problem(_ name: String, for request: SpaceFormRequest, in layout: SidebarLayout) -> GroupNameRules.Problem? {
        GroupNameRules.problem(name, existing: layout.spaces.filter { $0.id != request.space?.id }.map(\.name))
    }

    /// The inline message; an empty name says nothing, the disabled button is enough.
    public static func message(for problem: GroupNameRules.Problem?) -> String? {
        switch problem {
        case .duplicate: String(localized: "A space with this name already exists.", bundle: #bundle)
        case .empty, nil: nil
        }
    }

    /// The colours offered: a daemon before 247 keeps only the named ones (`custom` = any colour, #1583).
    public static func palette(custom: Bool) -> [String] {
        ProjectTint.presets.map(\.hex).filter { hex in custom || SpaceColor.named.contains { $0.hex == hex } }
    }

    /// A new space's colour: the first named one no other space has, else blue.
    public static func suggestedColor(in layout: SidebarLayout) -> SpaceColor {
        SpaceColor.named.first { color in !layout.spaces.contains { $0.color == color } } ?? .blue
    }

    /// Creates the space or sends what changed of it (nothing changed: nothing is sent). The new space's id, nil for an
    /// edit; a refusal throws the daemon's error.
    @MainActor @discardableResult
    public static func save(
        _ request: SpaceFormRequest, name: String, icon: SpaceIcon, color: SpaceColor, store: DaemonStore
    ) async throws -> SpaceID? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let space = request.space else { return try await store.createSpace(name: name, icon: icon, color: color) }
        guard name != space.name || icon != space.icon || color != space.color else { return nil }
        // An icon kind this version doesn't know is kept unless another one was picked.
        try await store.applySidebar([.editSpace(
            space.id, name: name == space.name ? nil : name, icon: icon == space.icon ? nil : icon,
            color: color == space.color ? nil : color)])
        return nil
    }
}
