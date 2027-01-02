import PercolatorProtocol

/// One way into Add Project (#916): the group the added project joins (nil: none).
struct AddProjectRequest: Equatable {
    var group: GroupID?
    var clone: String?
}

/// One way into New Session (#866): the project it names (nil: the draft's or the window's) and a prompt to seed.
struct NewSessionRequest: Equatable {
    var project: ProjectID?
    var prompt: String
    /// The issue the session is to work on (#1617): its own draft, `project` the browser tab's (used when it matches).
    var issue: Issue?

    struct Issue: Equatable {
        var item: WorkItem
        var title: String?
    }
}
