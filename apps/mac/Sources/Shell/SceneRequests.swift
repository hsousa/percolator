import PercolatorProtocol

/// One way into Add Project (#916): the group the added project joins (nil: none).
struct AddProjectRequest: Equatable {
    var group: GroupID?
}

/// One way into New Session (#866): the project it names (nil: the draft's or the window's) and a prompt to seed.
struct NewSessionRequest: Equatable {
    var project: ProjectID?
    var prompt: String
}
