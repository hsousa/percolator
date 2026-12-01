import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct AccountModelTests {
    static let host = HostID(rawValue: "studio")
    static let date = Date(timeIntervalSince1970: 1_700_000_000)
    static let account = Account(
        id: "work", label: "Work", email: "a@b.c", orgName: "Org", subscriptionType: "max", needsReauth: true, createdAt: date
    )
    static let project = ProjectID(host: host, local: "p1")
    static let session = SessionID(host: host, local: "s1")

    static func roundTrip(_ envelope: Envelope) throws -> Envelope {
        try PercolatorJSON.decoder().decode(Envelope.self, from: PercolatorJSON.encoder().encode(envelope))
    }

    @Test func accountRoundTripsAndOlderJSONGetsDefaults() throws {
        let data = try PercolatorJSON.encoder().encode(Self.account)
        #expect(try PercolatorJSON.decoder().decode(Account.self, from: data) == Self.account)
        let minimal = try PercolatorJSON.decoder().decode(Account.self, from: Data(#"{"createdAt":"2026-10-14T17:46:40Z","id":"default","label":"Default"}"#.utf8))
        #expect(minimal.provider == "claude")
        #expect(minimal.needsReauth == false)
        #expect(minimal.email == nil)
        #expect(Account.defaultID == "default")
    }

    @Test func olderModelsDecodeWithoutAccountFields() throws {
        let session = try PercolatorJSON.decoder().decode(Session.self, from: Data(
            #"{"agents":[],"createdAt":"2026-10-14T17:46:40Z","id":"studio:s1","lastActivityAt":"2026-10-14T17:46:40Z","name":"n","projectID":"studio:p1","status":"idle","workspace":{"root":{}}}"#.utf8
        ))
        #expect(session.accountID == nil)
        let project = try PercolatorJSON.decoder().decode(Project.self, from: Data(#"{"id":"studio:p1","isGitRepository":true,"name":"snout","path":"/s"}"#.utf8))
        #expect(project.defaultAccountID == nil)
        let snapshot = try PercolatorJSON.decoder().decode(Snapshot.self, from: Data(#"{"projects":[],"sessions":[]}"#.utf8))
        #expect(snapshot.accounts == [])
        let params = try PercolatorJSON.decoder().decode(SessionCreateParams.self, from: Data(#"{"name":"n","projectID":"studio:p1"}"#.utf8))
        #expect(params.accountID == nil)
    }

    @Test func accountFieldsRoundTrip() throws {
        var session = Session(
            id: Self.session, projectID: Self.project, name: "n", workspace: .root, status: .idle, agents: [],
            createdAt: Self.date, lastActivityAt: Self.date, accountID: "work"
        )
        #expect(try PercolatorJSON.decoder().decode(Session.self, from: PercolatorJSON.encoder().encode(session)).accountID == "work")
        session.accountID = nil
        let project = Project(id: Self.project, name: "n", path: "/", isGitRepository: false, defaultAccountID: "work")
        #expect(try PercolatorJSON.decoder().decode(Project.self, from: PercolatorJSON.encoder().encode(project)) == project)
        let snapshot = Snapshot(projects: [project], sessions: [session], accounts: [Self.account])
        #expect(try PercolatorJSON.decoder().decode(Snapshot.self, from: PercolatorJSON.encoder().encode(snapshot)) == snapshot)
        let create = SessionCreateParams(projectID: Self.project, name: "n", workspace: nil, accountID: "work")
        #expect(try PercolatorJSON.decoder().decode(SessionCreateParams.self, from: PercolatorJSON.encoder().encode(create)) == create)
    }

    @Test func systemIDsNameTheProvider() {
        #expect(Account.systemID(for: .claude) == "default")
        #expect(Account.systemID(for: "codex") == "default:codex")
        #expect(Account.isSystem("default"))
        #expect(Account.isSystem("default:codex"))
        #expect(!Account.isSystem("work"))
        #expect(!Account.isSystem("defaults"))
        #expect(!Account.isSystem("default:"))
        #expect(Account.systemProvider(of: "default") == nil)
        #expect(Account.systemProvider(of: "default:codex") == "codex")
        #expect(Account.systemProvider(of: "work") == nil)
    }

    @Test func usageIsKeyedByThePinElseTheProvidersSystemAccount() {
        #expect(Account.usageKey(pin: nil, provider: .claude) == "default")
        #expect(Account.usageKey(pin: nil, provider: "codex") == "default:codex")
        #expect(Account.usageKey(pin: "default", provider: "codex") == "default:codex", "a System pin is the provider's own")
        #expect(Account.usageKey(pin: "default:codex", provider: "codex") == "default:codex")
        #expect(Account.usageKey(pin: "work", provider: "codex") == "work")
        #expect(Account.usageKey(pin: "work", provider: .claude) == "work")
    }

    @Test func accountRequestsRoundTrip() throws {
        let terminalSession = Self.session
        let requests: [Request] = [
            .accountList,
            .accountCreate(AccountCreateParams(label: "Work")),
            .accountRename(AccountRenameParams(accountID: "work", label: "W")),
            .accountRemove(AccountRemoveParams(accountID: "work", force: true)),
            .accountRefresh(AccountTarget(accountID: "work")),
            .accountLogin(AccountLoginParams(accountID: "work", isNewAccount: true)),
            .accountLoginSubmitCode(AccountLoginCodeParams(accountID: "work", code: "abc#123")),
            .accountLoginCancel(AccountTarget(accountID: "work")),
            .sessionSetAccount(SetAccountParams(sessionID: terminalSession, accountID: "work")),
            .sessionSetAccount(SetAccountParams(sessionID: terminalSession, accountID: nil)),
            .projectSetDefaultAccount(SetProjectAccountParams(projectID: Self.project, accountID: "work")),
        ]
        for request in requests {
            let envelope = Envelope.request(id: 3, request)
            #expect(try Self.roundTrip(envelope) == envelope)
        }
    }

    private static func keys(_ data: Data) throws -> [String]? {
        (try JSONSerialization.jsonObject(with: data) as? [String: Any])?.keys.sorted()
    }

    @Test func setAccountWithoutRestartDecodesAsNil() throws {
        let old = try PercolatorJSON.decoder().decode(SetAccountParams.self, from: Data(#"{"accountID":"work","sessionID":"studio:s1"}"#.utf8))
        #expect(old.restart == nil)
        #expect(old.accountID == "work")
    }

    @Test func setAccountRestartRoundTrips() throws {
        let restart = SetAccountParams(sessionID: Self.session, accountID: "work", restart: true)
        let data = try PercolatorJSON.encoder().encode(restart)
        #expect(try Self.keys(data) == ["accountID", "restart", "sessionID"])
        #expect(try PercolatorJSON.decoder().decode(SetAccountParams.self, from: data) == restart)
        let envelope = Envelope.request(id: 5, .sessionSetAccount(restart))
        #expect(try Self.roundTrip(envelope) == envelope)
    }

    @Test func setAccountOmitsANilRestart() throws {
        let plain = try PercolatorJSON.encoder().encode(SetAccountParams(sessionID: Self.session, accountID: "work"))
        #expect(try Self.keys(plain) == ["accountID", "sessionID"])
    }

    @Test func accountResultsAndEventRoundTrip() throws {
        let envelopes: [Envelope] = [
            .response(id: 1, .accounts([Self.account])),
            .response(id: 2, .account(Self.account)),
            .event(SequencedEvent(seq: 4, event: .accountsUpdated([Self.account]))),
        ]
        for envelope in envelopes { #expect(try Self.roundTrip(envelope) == envelope) }
        #expect(Event.accountsUpdated([]).name == "accounts")
    }

    @Test func accountErrorCodesRoundTrip() throws {
        for code in [ProtocolError.Code.accountLocked, .accountUnavailable, .accountExists, .accountInUse] {
            let data = try PercolatorJSON.encoder().encode(ProtocolError(code: code, message: "m"))
            #expect(try PercolatorJSON.decoder().decode(ProtocolError.self, from: data).code == code)
        }
    }

    @Test func loginResultsAndEventsRoundTrip() throws {
        let envelopes: [Envelope] = [
            .response(id: 5, .accountLoginURL("https://claude.ai/oauth/authorize?code=true&state=s")),
            .event(SequencedEvent(seq: 6, event: .accountLoginNeedsCode(AccountTarget(accountID: "work")))),
            .event(SequencedEvent(seq: 7, event: .accountLoginResult(AccountLoginResult(accountID: "work", ok: true)))),
            .event(SequencedEvent(seq: 8, event: .accountLoginResult(AccountLoginResult(accountID: "work", ok: false, error: "Invalid code")))),
        ]
        for envelope in envelopes { #expect(try Self.roundTrip(envelope) == envelope) }
    }

    @Test func loginParamsAndResultsDecodeWithoutTheirOptionalFields() throws {
        let params = try PercolatorJSON.decoder().decode(AccountLoginParams.self, from: Data(#"{"accountID":"work"}"#.utf8))
        #expect(params == AccountLoginParams(accountID: "work", isNewAccount: false))
        let result = try PercolatorJSON.decoder().decode(AccountLoginResult.self, from: Data(#"{"accountID":"work","ok":true}"#.utf8))
        #expect(result == AccountLoginResult(accountID: "work", ok: true, error: nil))
    }

    @Test func theLoginTerminalRequestIsGone() {
        let json = Data(#"{"type":"req","id":1,"method":"account.loginTerminal","params":{"accountID":"work"}}"#.utf8)
        #expect(throws: UnknownRequestMethod(method: "account.loginTerminal")) { try PercolatorJSON.decoder().decode(Envelope.self, from: json) }
    }
}
