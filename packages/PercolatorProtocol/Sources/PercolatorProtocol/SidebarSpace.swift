import Foundation

/// What a space draws in the sidebar's strip. Wire: an object whose one key names the kind (`{"symbol": name}`,
/// `{"letter": true}`), so a later version can add kinds. Added in 231 (#1579, ADR 0060).
public enum SpaceIcon: Codable, Hashable, Sendable {
    /// The first letter of the space's name.
    case letter
    /// An SF Symbol name.
    case symbol(String)
    /// A kind this version doesn't know: drawn as `letter`, refused by the daemon in an op.
    case unknown

    private enum CodingKeys: String, CodingKey { case letter, symbol }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let name = try? container.decode(String.self, forKey: .symbol) {
            self = .symbol(name)
        } else {
            self = container.contains(.letter) ? .letter : .unknown
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .letter: try container.encode(true, forKey: .letter)
        case .symbol(let name): try container.encode(name, forKey: .symbol)
        case .unknown: break
        }
    }
}

/// A space's colour. Never orange or red: those are the sidebar's waiting and error colours. An unknown raw value reads
/// as `gray`. Added in 231 (#1579, ADR 0060).
public enum SpaceColor: String, Codable, Hashable, Sendable, CaseIterable {
    case blue, teal, green, purple, pink, gray

    public init(from decoder: any Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .gray
    }
}

/// One of a host's spaces: a named part of its sidebar, shown one at a time. Which entries are in it is on the entries
/// (`SidebarLayout.projectSpaces`, `SidebarGroup.space`). Added in 231 (#1579, ADR 0060).
public struct SidebarSpace: Codable, Hashable, Sendable, Identifiable {
    /// The name of the space the daemon makes for a layout without any.
    public static let defaultName = "Main"

    public var id: SpaceID
    public var name: String
    public var icon: SpaceIcon
    public var color: SpaceColor

    public init(id: SpaceID, name: String, icon: SpaceIcon = .letter, color: SpaceColor = .gray) {
        self.id = id
        self.name = name
        self.icon = icon
        self.color = color
    }

    private enum CodingKeys: String, CodingKey { case id, name, icon, color }

    /// `id` and `name` are required (else `SidebarLayout` drops the space); a malformed icon or colour reads as the default.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(SpaceID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        icon = (try? container.decode(SpaceIcon.self, forKey: .icon)) ?? .letter
        color = (try? container.decode(SpaceColor.self, forKey: .color)) ?? .gray
    }
}

extension SidebarLayout {
    /// The space a top-level entry is in: the one it names, else (none, or a space that isn't there) the first; nil only
    /// in a layout without spaces (a daemon before 231).
    public func space(of entry: SidebarEntry) -> SpaceID? {
        let named: SpaceID? = switch entry {
        case .project(let id): projectSpaces[id]
        case .group(let group): group.space
        }
        if let named, spaces.contains(where: { $0.id == named }) { return named }
        return spaces.first?.id
    }

    /// The space project `id` is in, its group's when it is in one; nil for a project the layout lacks or without spaces.
    public func space(containing id: ProjectID) -> SpaceID? {
        entries.first { entry in
            switch entry {
            case .project(let project): project == id
            case .group(let group): group.projectIDs.contains(id)
            }
        }.flatMap(space(of:))
    }

    /// The top-level entries of `space`, in order. Without spaces every entry; for an unknown space none.
    public func entries(in space: SpaceID) -> [SidebarEntry] {
        spaces.isEmpty ? entries : entries.filter { self.space(of: $0) == space }
    }

    /// The layout with each space listed once and every top-level entry naming one of them (`space(of:)`); without spaces
    /// no entry names any.
    func resolvingSpaces() -> SidebarLayout {
        var seen = Set<SpaceID>()
        var result = self
        result.spaces = spaces.filter { seen.insert($0.id).inserted }
        result.projectSpaces = [:]
        result.entries = entries.map { entry in
            let space = space(of: entry)
            switch entry {
            case .project(let id):
                result.projectSpaces[id] = space
                return entry
            case .group(var group):
                group.space = space
                return .group(group)
            }
        }
        return result
    }
}
