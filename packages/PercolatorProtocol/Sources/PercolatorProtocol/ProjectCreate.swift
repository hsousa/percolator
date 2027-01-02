import Foundation

/// `project.create`: makes a new project's folder on the host and adds it. Answered with the project once it is there; a
/// refusal or failure leaves nothing behind. Added in 277 (#368).
public struct ProjectCreateParams: Codable, Hashable, Sendable {
    /// The project's name as the person typed it, and its folder's.
    public var name: String
    /// The folder the project's goes in, absolute (a leading `~` is the host's home); made when it doesn't exist.
    public var parent: String
    /// A git repository with an empty first commit; true when absent.
    public var git: Bool
    /// As `ProjectAddParams.space`.
    public var space: SpaceID?

    public init(name: String, parent: String, git: Bool = true, space: SpaceID? = nil) {
        self.name = name
        self.parent = parent
        self.git = git
        self.space = space
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        parent = try container.decode(String.self, forKey: .parent)
        git = try container.decodeIfPresent(Bool.self, forKey: .git) ?? true
        space = try? container.decodeIfPresent(SpaceID.self, forKey: .space)
    }
}
