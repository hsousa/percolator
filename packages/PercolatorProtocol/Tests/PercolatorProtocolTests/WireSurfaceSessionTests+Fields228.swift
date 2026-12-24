import Foundation
@testable import PercolatorProtocol

/// Version 228's prompt-first field pins, unchanged from 227 (its table's file is at the length limit).
extension WireSurfaceTests {
    static let promptFirstFields228: [String: [String]] = [
        "Session": [
            "accountID", "agents", "browserTabs", "closedAgents", "createdAt", "git", "id", "lastActivityAt", "layout", "name", "namePending", "panelTabs", "parentAgentID", "previewTabs", "projectID",
            "retitle", "simulatorTabs", "status", "terminals", "unread", "workspace", "xcode",
        ],
        "SessionCreateParams": ["accountID", "agentID", "attachments", "autoName", "name", "projectID", "prompt", "provider", "settings", "workspace"],
        "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
        "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
        "SessionRenameParams": ["branch", "name", "sessionID"],
        "ProjectBranches": ["branches", "defaultBase"],
        "BranchInfo": ["checkedOutIn", "name"],
        "SetAccountParams": ["accountID", "agentID", "restart", "sessionID"],
    ]
}
