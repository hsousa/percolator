import PercolatorProtocol
import XCTest

extension PercolatorUITestCase {
    /// Rewrites `session`'s agents in the stopped daemon's `sessions.json` to run `provider`. No request makes a session
    /// of a provider the daemon doesn't register, so the state file is edited while the daemon is down. A
    /// `conversationID` marks the agents used (as after a first prompt), so a home's header is its full row.
    func setProvider(_ provider: String, of session: Session, in project: Project, conversationID: String? = nil) throws {
        let url = daemon.home.appending(path: "projects").appending(path: project.id.local).appending(path: "sessions.json")
        let data = try Data(contentsOf: url)
        var file = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any], "sessions.json isn't an object")
        var sessions = try XCTUnwrap(file["sessions"] as? [[String: Any]], "sessions.json has no sessions")
        let index = try XCTUnwrap(sessions.firstIndex { $0["id"] as? String == session.id.description }, "no such session in sessions.json")
        var agents = try XCTUnwrap(sessions[index]["agents"] as? [[String: Any]], "the session has no agents")
        XCTAssertFalse(agents.isEmpty, "the session has no agent")
        for agent in agents.indices {
            agents[agent]["provider"] = provider
            if let conversationID { agents[agent]["conversationID"] = conversationID }
        }
        sessions[index]["agents"] = agents
        file["sessions"] = sessions
        try JSONSerialization.data(withJSONObject: file).write(to: url)
    }
}

extension PercolatorUITestCase {
    /// Rewrites `project`'s default provider in the stopped daemon's `project.json`: no request sets a provider the daemon
    /// doesn't register, which is what a provider removed from the host leaves behind.
    func setDefaultProvider(_ provider: String, of project: Project) throws {
        let url = daemon.home.appending(path: "projects").appending(path: project.id.local).appending(path: "project.json")
        var file = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any], "project.json isn't an object")
        var stored = try XCTUnwrap(file["project"] as? [String: Any], "project.json has no project")
        stored["defaultProvider"] = provider
        file["project"] = stored
        try JSONSerialization.data(withJSONObject: file).write(to: url)
    }
}
