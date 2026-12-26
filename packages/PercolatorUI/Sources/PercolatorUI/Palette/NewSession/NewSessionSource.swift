import Foundation
import PercolatorClient
import PercolatorProtocol

/// What New Session reads and asks of its host (#866): `DaemonStore` in the apps, a fake in tests.
@MainActor public protocol NewSessionSource: AnyObject {
    var projects: [Project] { get }
    var providers: [ProviderInfo] { get }
    var accounts: [Account] { get }
    var defaultAccountIDs: [ProviderID: AccountID] { get }
    var hostSettings: HostSettings? { get }
    var usage: [AccountID: AccountUsage] { get }
    var slashCommandUsageByProvider: [ProviderID: [String: SlashCommandUse]] { get }
    func providerInfo(for id: ProviderID?) -> ProviderInfo
    func settingsProvider(for id: ProviderID?) -> ProviderInfo?
    func modelCatalog(for id: ProviderID?) -> [ModelInfo]
    func slashCommands(for id: ProviderID?) -> [String]
    func slashCommandDetails(for id: ProviderID?) -> [String: SlashCommandDetail]
    func recordSlashCommandUse(_ name: String, provider: ProviderID?) async throws
    func projectBranches(_ projectID: ProjectID) async throws -> ProjectBranches
    // The wire's create fields, one by one (`DaemonStore.createSession`): a params struct would only repeat them.
    // swiftlint:disable:next function_parameter_count
    func createSession(
        projectID: ProjectID, name: String, prompt: String?, workspace: WorkspaceRequest?, accountID: AccountID?, autoName: Bool?,
        provider: ProviderID?, settings: AgentSettings?, agentID: AgentID?, attachments: [PromptAttachment]?,
        sessionID: SessionID?, workItem: WorkItem?, onListed: (@MainActor (Session) -> Void)?
    ) async throws -> CreatedSession
    func createAgent(_ params: AgentCreateParams, onListed: (@MainActor (Session) -> Void)?) async throws -> CreatedSession
    /// The connection staged attachments go over (#908): uploads, `attachment.movePending`, `attachment.discardPending`; nil = none.
    var attachmentTransport: (any AttachmentTransport)? { get }
}

extension DaemonStore: NewSessionSource {}
