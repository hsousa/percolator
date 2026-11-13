import Foundation
import os
import PercolatorProtocol
import Synchronization

/// OpenAI Codex (`codex app-server`) as an `AgentProvider` (#224): the binary, the capability check, `ProviderInfo`, the
/// launch, the connection, the hand-off program, the account overlay, and the thread's history (rebuild, hand-off mirror,
/// adoption, the resume check) and the catalog probe through a short-lived app-server (`CodexAppServer`, `CodexHistory`).
struct CodexProvider: AgentProvider {
    /// The `codex` versions the pinned schema bundle (`Fixtures/codex/schema/`) was generated from and the recordings were
    /// tested against (closed range). Informational: availability is the capability check (`info`), never the number; a
    /// version outside it stays available and is logged once per binary and version.
    static let testedVersions: ClosedRange<CodexVersion> = CodexVersion(0, 165, 0) ... CodexVersion(0, 165, 99)

    /// How long `codex --version` (and `codex app-server --help`) may take.
    static let defaultVersionTimeout: Duration = .seconds(5)

    /// The timeout of each capability check this provider runs (a seam for tests).
    var versionTimeout: Duration = Self.defaultVersionTimeout

    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "codex")

    var id: ProviderID { .codex }

    /// A `fileChange` item's `changes[].path`; an `imageView` item's `path`; a percolator `workspace_open kind:file`
    /// `mcpToolCall`'s `path` (#478) (ADR 0004).
    func touchedPaths(in use: ToolUse) -> [String] {
        switch use.name {
        case "fileChange": (use.input["changes"]?.arrayValue ?? []).compactMap { $0["path"]?.stringValue }
        case "imageView": use.input["path"]?.stringValue.map { [$0] } ?? []
        case "mcpToolCall":
            McpServerLaunch.openedFile(
                server: use.input["server"]?.stringValue ?? "", tool: use.input["tool"]?.stringValue ?? "", arguments: use.input["arguments"]
            ).map { [$0] } ?? []
        default: []
        }
    }

    /// Codex reads images by path: the stored file when its format is native and upright, else its cached PNG sibling.
    @concurrent func prepareAttachments(_ attachments: [ResolvedAttachment]) async -> [ResolvedAttachment] {
        attachments.map { attachment in
            guard attachment.info.kind == .image else { return attachment }
            var prepared = attachment
            prepared.image = ImageNormalizer.compatibleFile(for: attachment.path).map { .file($0) } ?? .unavailable
            return prepared
        }
    }

    /// The modes Codex offers: `read-only` (ask, read-only sandbox), `auto` (ask, workspace-write), `full-access` (never
    /// ask, no sandbox). The wire values are the ones config and `AgentSettings.permissionMode` carry.
    static let modes = [
        ModeInfo(value: "read-only", label: "Read only", dangerous: false),
        ModeInfo(value: "auto", label: "Auto", dangerous: false),
        ModeInfo(value: "full-access", label: "Full access", dangerous: true),
    ]
    /// The union of the reasoning effort levels Codex's models offer in the recorded `model/list` catalog. The per-model
    /// `supportedReasoningEfforts` of that catalog is the real source; narrowing by model comes later.
    static let efforts = ["low", "medium", "high", "xhigh", "max", "ultra"]

    func info(config: ResolvedConfig, environment: [String: String]) async -> ProviderInfo {
        func make(available: Bool, reason: String?, version: String?, kind: ProviderUnavailableKind? = .incompatible) -> ProviderInfo {
            ProviderInfo(
                id: id, displayName: "Codex", available: available, unavailableReason: reason,
                unavailableKind: available ? nil : kind,
                searchedPath: kind == .notFound ? ProviderSearchPath.searched(configured: config.codexBinaryPath, environment: environment) : nil,
                version: version,
                permissionModes: Self.modes, effortLevels: Self.efforts,
                terminalHandoff: true, liveSettings: false, backgroundTasks: false, slashCommands: false, askQuestion: false,
                cost: false, loginNeedsCode: false, usageWindows: true,
                icon: "codex"
            )
        }
        guard let binary = resolveBinary(config: config, environment: environment) else {
            return make(available: false, reason: missingBinaryMessage, version: nil, kind: .notFound)
        }
        // Availability is what the binary can do, never its version number: it must say a `codex-cli X.Y.Z` version and
        // have the `app-server` subcommand Percolator speaks to.
        guard let version = await Self.version(of: binary, environment: environment, timeout: versionTimeout) else {
            return make(available: false, reason: "Can't read codex's version (\(binary.path) --version); set codex.binaryPath in ~/.percolator/config.json", version: nil)
        }
        guard await Self.hasAppServer(binary, environment: environment, timeout: versionTimeout) else {
            return make(
                available: false,
                reason: "codex \(version) has no app-server (\(binary.path) app-server --help); Percolator needs a codex that has it",
                version: version.description
            )
        }
        if !Self.testedVersions.contains(version) { Self.noteUntested(version, at: binary) }
        return make(available: true, reason: nil, version: version.description)
    }

    // MARK: Capability check

    private struct CacheKey: Hashable {
        var path: String
        var modified: Date
    }

    private static let versionCache = Mutex<[CacheKey: CodexVersion]>([:])
    private static let appServerCache = Mutex<[CacheKey: Bool]>([:])
    /// The binaries (path and version) already logged as outside `testedVersions`.
    private static let notedUntested = Mutex<Set<String>>([])

    /// The binary's resolved path and modification time (a reinstall changes the latter); nil when it can't be read.
    private static func cacheKey(_ binary: URL) -> CacheKey? {
        let resolved = binary.resolvingSymlinksInPath()
        let modified = (try? FileManager.default.attributesOfItem(atPath: resolved.path)[.modificationDate] as? Date) ?? nil
        return modified.map { CacheKey(path: resolved.path, modified: $0) }
    }

    /// What `<binary> --version` says, cached by the binary's path and modification time. nil (not cached) when it can't
    /// run, times out, fails or prints something else.
    static func version(
        of binary: URL, environment: [String: String], timeout: Duration = defaultVersionTimeout
    ) async -> CodexVersion? {
        let key = cacheKey(binary)
        if let key, let cached = versionCache.withLock({ $0[key] }) { return cached }
        guard let run = await output(of: binary, ["--version"], environment: environment, timeout: timeout), run.status == .exited(0),
              let version = CodexVersion.parse(run.text) else { return nil }
        if let key { versionCache.withLock { $0[key] = version } }
        return version
    }

    /// Whether `<binary> app-server --help` exits 0 and describes the subcommand (its `Usage: codex app-server` line and
    /// the `--listen` option the launch uses). A codex without the subcommand would read `app-server` as a prompt and
    /// print its top-level help, so exit 0 alone isn't enough. Cached like `version(of:)`; a run that can't start or
    /// times out is false and not cached.
    static func hasAppServer(_ binary: URL, environment: [String: String], timeout: Duration = defaultVersionTimeout) async -> Bool {
        let key = cacheKey(binary)
        if let key, let cached = appServerCache.withLock({ $0[key] }) { return cached }
        guard let run = await output(of: binary, ["app-server", "--help"], environment: environment, timeout: timeout) else { return false }
        let found = run.status == .exited(0) && run.text.contains("Usage: codex app-server") && run.text.contains("--listen")
        if let key { appServerCache.withLock { $0[key] = found } }
        return found
    }

    /// Logs, once per binary and version, that `version` is outside `testedVersions` (it is used anyway).
    private static func noteUntested(_ version: CodexVersion, at binary: URL) {
        let path = binary.resolvingSymlinksInPath().path
        guard notedUntested.withLock({ $0.insert("\(path)\n\(version)").inserted }) else { return }
        let range = "\(testedVersions.lowerBound) to \(testedVersions.upperBound)"
        logger.notice("codex \(version.description, privacy: .public) at \(path, privacy: .public) is outside the tested range (\(range, privacy: .public)); using it anyway")
    }

    /// What `<binary> <arguments>` printed on stdout and how it ended; nil when it can't start or runs past `timeout`.
    private static func output(
        of binary: URL, _ arguments: [String], environment: [String: String], timeout: Duration
    ) async -> (text: String, status: Termination)? {
        let configuration = ProcessConfiguration(
            executable: binary, arguments: arguments, environment: environment, currentDirectory: URL(fileURLWithPath: "/")
        )
        // Short-lived and untracked by a `ProcessGroupRegistry` (`info(config:environment:)` is given none): its own
        // process group, killed by the watchdog below at `timeout` and always waited for before this returns.
        guard let process = try? ManagedProcess.launch(configuration) else { return nil }
        let timedOut = Mutex(false)
        let watchdog = Task {
            do { try await Task.sleep(for: timeout) } catch { return }
            timedOut.withLock { $0 = true }
            await process.terminate()
        }
        var text = ""
        for await output in process.output {
            if case .line(let line) = output { text += String(decoding: line, as: UTF8.self) + "\n" }
        }
        watchdog.cancel()
        let termination = await process.waitForExit()
        guard !timedOut.withLock({ $0 }) else { return nil }
        return (text, termination)
    }

    // MARK: Launch

    /// The configured path when set (nil if it isn't executable), else the first `codex` on `environment`'s `PATH`.
    func resolveBinary(config: ResolvedConfig, environment: [String: String]) -> URL? {
        if let configured = config.codexBinaryPath, !configured.isEmpty {
            let path = (configured as NSString).expandingTildeInPath
            return ProviderSearchPath.isRunnableFile(path) ? URL(fileURLWithPath: path) : nil
        }
        for directory in (environment["PATH"] ?? "").split(separator: ":") where !directory.isEmpty {
            let candidate = URL(fileURLWithPath: String(directory), isDirectory: true).appending(path: "codex")
            if ProviderSearchPath.isRunnableFile(candidate.path) { return candidate }
        }
        return nil
    }

    var missingBinaryMessage: String { "Can't find codex; set codex.binaryPath in ~/.percolator/config.json" }

    /// The shell's environment, then the account overlay (`CODEX_HOME`), config `env` and `agent.env` on top (Codex has
    /// no defaults of its own and no nesting markers to strip).
    func launchEnvironment(base: [String: String], config: ResolvedConfig, accountOverlay: [String: String]) -> [String: String] {
        base.merging(accountOverlay) { _, new in new }.merging(config.env) { _, new in new }.merging(config.agentEnv) { _, new in new }
    }

    /// `<binary> app-server --listen stdio://` in the workspace. Nothing about the conversation or the settings is in argv:
    /// the handshake starts or resumes the thread (`CodexConnection.handshake`) and every turn carries its settings.
    func launch( // swiftlint:disable:this function_parameter_count - the launch seam: one value per input (#258 added `mcp`)
        binary: URL, conversation: ConversationStart, config: ResolvedConfig, settings: AgentSettings?, projectPath: String,
        workspace: URL, baseEnvironment: [String: String], accountOverlay: [String: String], mcp: McpServerLaunch?
    ) -> ProcessConfiguration {
        ProcessConfiguration(
            executable: binary, arguments: ["app-server"] + CodexMcpOverrides.arguments(for: mcp) + ["--listen", "stdio://"],
            // The MCP token last: no config `env` replaces it.
            environment: launchEnvironment(base: baseEnvironment, config: config, accountOverlay: accountOverlay)
                .merging(CodexMcpOverrides.environment(for: mcp)) { _, new in new },
            currentDirectory: workspace
        )
    }

    func makeConnection() -> any ProviderConnection { CodexConnection() }

    /// Codex names its threads (`thread/start` answers the id).
    var mintsConversationID: Bool { false }

    /// Letters, digits, `-` and `_` (a thread id is a UUID), starting with a letter or digit, bounded: it goes into argv
    /// (`codex resume <id>`).
    static func isValidConversationID(_ id: String) -> Bool {
        let alphanumeric = { (byte: UInt8) in (48 ... 57).contains(byte) || (65 ... 90).contains(byte) || (97 ... 122).contains(byte) }
        // It goes into `codex resume <id>`: a leading `-` (or `_`) would read as a flag.
        guard let first = id.utf8.first, alphanumeric(first), id.utf8.count <= 64 else { return false }
        return id.utf8.allSatisfy { alphanumeric($0) || $0 == 45 || $0 == 95 }
    }

    func isValidConversationID(_ id: String) -> Bool { Self.isValidConversationID(id) }

    // MARK: Hand-off

    /// `codex resume [--model=<model>] -s <sandbox> -a <approval> -c approvals_reviewer="user"
    /// -c check_for_update_on_startup=false [-c model_reasoning_effort="<effort>"] -- <id>`: the TUI continuing the thread
    /// with the settings structured turns use (a Claude model or mode is left out or read as `auto`, as on a turn), the
    /// person reviewing approvals and no update prompt. Explicit argv, no shell; `--` keeps the id an operand. nil for an
    /// invalid id.
    func terminalProgram(
        binary: URL, conversationID: String, config: ResolvedConfig, settings: AgentSettings?, projectPath: String, workspace: URL,
        accountOverlay: [String: String], mcp: McpServerLaunch?
    ) -> TerminalProgram? {
        guard isValidConversationID(conversationID) else { return nil }
        return TerminalProgram(
            executable: binary, arguments: Self.resumeArguments(conversationID: conversationID, settings: settings, mcp: mcp),
            accountOverlay: accountOverlay, launchVariables: CodexMcpOverrides.environment(for: mcp), strippedVariables: strippedVariables
        )
    }

    static func resumeArguments(conversationID: String, settings: AgentSettings?, mcp: McpServerLaunch? = nil) -> [String] {
        let permissions = CodexPermissions.resolve(settings?.permissionMode)
        var arguments = ["resume"]
        // Attached, so a model id can never read as a flag of its own.
        if let model = CodexSettings.model(settings?.model) { arguments.append("--model=\(model)") }
        arguments += ["-s", permissions.sandbox, "-a", permissions.approvalPolicy]
        // The person reviews approvals in the TUI too, whatever their config's `approvals_reviewer`; and the TUI never
        // offers its self-update menu (its first entry runs `brew upgrade --cask codex` under a running daemon).
        arguments += ["-c", #"approvals_reviewer="\#(CodexWire.approvalsReviewer)""#, "-c", "check_for_update_on_startup=false"]
        // The value is parsed as TOML: only a level Codex offers is ever spliced into it.
        if let effort = CodexSettings.effort(settings?.effort), efforts.contains(effort) {
            arguments += ["-c", "model_reasoning_effort=\"\(effort)\""]
        }
        // Before `--`: the percolator MCP server (#258).
        arguments += CodexMcpOverrides.arguments(for: mcp)
        return arguments + ["--", conversationID]
    }

    // MARK: History

    /// How long each request of a short-lived app-server (history, mirror, thread check, adoption) may take by default.
    static let defaultHistoryTimeout: Duration = CodexConnection.defaultThreadTimeout

    /// The history requests' timeout this provider applies (a seam for tests).
    var historyTimeout: Duration = Self.defaultHistoryTimeout

    /// What a one-off read (rebuild, adoption lookup, resume check) may take in all on top of two request timeouts
    /// (a seam for tests): past `historyDeadline` its pending and later requests fail, so it ends with what it read.
    var historySlack: Duration = .seconds(10)

    /// `historyTimeout` twice (spawn + `initialize`, then the first request) plus `historySlack` for the rest.
    var historyDeadline: Duration { historyTimeout * 2 + historySlack }

    /// Times the history requests and `historyDeadline` (a seam for tests: a `ManualClock`).
    var historyClock: any Clock<Duration> = ContinuousClock()

    /// The hand-off mirror polls no more often than this, whatever interval the supervisor asks for (each poll is a
    /// request to Codex, not a file read; a seam for tests).
    var mirrorMinimumInterval: Duration = .seconds(1)

    /// One conversation window: a thread is paged from its end, never read whole.
    var historyByteBudget: Int { ConversationWindow.byteBudget }

    /// The short-lived app-server that reads `context`'s history: the agent's launch (binary, environment with the
    /// account overlay, workspace). nil without a binary.
    private func historyServer(_ context: HistoryContext) -> ProcessConfiguration? {
        guard let binary = context.binary else { return nil }
        return ProcessConfiguration(
            executable: binary, arguments: ["app-server", "--listen", "stdio://"], environment: context.environment, currentDirectory: context.workspace
        )
    }

    /// The thread's last `byteBudget` bytes of items (`CodexHistory.rebuild`), with its turns' results; nil when it can't
    /// be read.
    func rebuildHistory(conversationID: String, context: HistoryContext, byteBudget: Int) async -> RebuiltHistory? {
        guard isValidConversationID(conversationID), let configuration = historyServer(context) else { return nil }
        return await CodexAppServer.run(configuration, timeout: historyTimeout, deadline: historyDeadline, registry: context.registry, clock: historyClock) { server in
            await CodexHistory.rebuild(threadID: conversationID, server: server, byteBudget: byteBudget, attachmentDirectory: context.attachmentDirectory)
        }
    }

    /// `CodexHistoryMirror` (nothing spawned until it starts); one that mirrors nothing without a binary or a valid id.
    func makeMirror(
        conversationID: String, context: HistoryContext, interval: Duration, publish: @escaping @Sendable (AgentEvent) -> Void
    ) async -> any HistoryMirror {
        guard isValidConversationID(conversationID), let configuration = historyServer(context) else { return CodexNoMirror() }
        return CodexHistoryMirror(
            configuration: configuration, threadID: conversationID, interval: max(interval, mirrorMinimumInterval), timeout: historyTimeout,
            registry: context.registry, attachmentDirectory: context.attachmentDirectory,
            publish: publish
        )
    }

    /// The threads `thread/list` shows in the workspace (as given and with symlinks resolved) created since `since`;
    /// [] on any failure.
    func conversationsCreated(since: Date, excluding: Set<String>, context: HistoryContext) async -> [String] {
        guard let configuration = historyServer(context) else { return [] }
        var cwds = [context.workspace.path]
        let resolved = context.workspace.resolvingSymlinksInPath().path
        if resolved != cwds[0] { cwds.append(resolved) }
        return await CodexAppServer.run(configuration, timeout: historyTimeout, deadline: historyDeadline, registry: context.registry, clock: historyClock) { server in
            await CodexHistory.threadsCreated(since: since, cwds: cwds, excluding: excluding, server: server)
        } ?? []
    }

    /// Whether a launch should resume the thread rather than start a new one, asked of a short-lived app-server with a
    /// metadata-only `thread/read` (never a `thread/resume`: Codex refuses a second writer while the agent's own idle
    /// server or a `codex resume` TUI holds the thread, and a read works from any process). Only a definite "gone" is
    /// false: an error answer (`thread not loaded`), or Codex exiting during the check (a new thread then starts, the old
    /// id going to `previousConversationIDs`). Anything that leaves the thread possibly live is true (a timeout, a server
    /// that can't start or answer `initialize`, no binary): the launch then resumes, and fails visibly (`launchFailed`)
    /// if Codex really can't, so the next prompt checks again; a live thread is never silently given up. The supervisor
    /// skips the check for a thread this daemon run already started or resumed. `searchAllFolders` means nothing to Codex
    /// (a thread is found by its id).
    func hasConversation(_ conversationID: String, context: HistoryContext, searchAllFolders: Bool) async -> Bool {
        guard isValidConversationID(conversationID) else { return false }
        guard let configuration = historyServer(context) else { return true }
        let gone = await CodexAppServer.run(configuration, timeout: historyTimeout, deadline: historyDeadline, registry: context.registry, clock: historyClock) { server -> Bool? in
            switch await server.send(CodexWire.threadRead, params: CodexHistory.readParams(threadID: conversationID)) {
            case .success: return false
            case .failure(let failure): return failure.refused || server.hasExited
            }
        }
        return gone != true
    }

    // MARK: Catalog probe

    /// `<binary> app-server --listen stdio://` in the daemon home, under the probed account's environment.
    func probeConfiguration(
        binary: URL, config: ResolvedConfig, baseEnvironment: [String: String], accountOverlay: [String: String], home: URL
    ) -> ProcessConfiguration {
        ProcessConfiguration(
            executable: binary, arguments: ["app-server", "--listen", "stdio://"],
            environment: launchEnvironment(base: baseEnvironment, config: config, accountOverlay: accountOverlay), currentDirectory: home
        )
    }

    /// `initialize`, `model/list` (every page, hidden models skipped), `account/read` (the plan: a ChatGPT account's
    /// `planType`; another account type has none; signed out leaves the stored one), `account/rateLimits/read` (the usage windows), then the
    /// process ends (the recorded order). Codex offers no slash commands. Each part stands alone: a refused read leaves its part out (an
    /// unread plan is `planRead` false, not "no plan"; no visible model is an empty catalog, which records nothing). nil
    /// when the server doesn't start or answer `initialize` within `timeout`, or nothing at all could be read.
    func probe(_ configuration: ProcessConfiguration, timeout: Duration, registry: ProcessGroupRegistry) async -> CatalogProbeResult? {
        await CodexAppServer.run(configuration, timeout: timeout, registry: registry) { server in
            let models = await CodexHistory.catalog(server: server) ?? []
            let client = CodexAccountClient(server: server)
            let info = try? await client.read()
            let limits = try? await client.rateLimits()
            let usage = limits.flatMap { $0.fiveHour == nil && $0.sevenDay == nil ? nil : ProbedUsage(fiveHour: $0.fiveHour, sevenDay: $0.sevenDay) }
            guard info != nil || usage != nil || !models.isEmpty else { return nil }
            // Signed out says nothing about the plan the account had: it is left as stored (the account's identity
            // refresh or turn flags the sign-in).
            guard case .signedIn(_, let plan) = info else {
                return CatalogProbeResult(models: models, plan: nil, commands: [], usage: usage, planRead: false)
            }
            return CatalogProbeResult(models: models, plan: plan, commands: [], usage: usage)
        }
    }

    // MARK: Naming

    /// The naming model when the catalog names none (recorded #305): an unknown id only fails that one-shot (placeholder kept).
    static let fallbackNamingModel = "gpt-6-luna"

    /// The catalog entry described as affordable, else the first id ending `-luna`, else `fallbackNamingModel`.
    func namingModel(catalog: [ModelInfo]) -> String? {
        let cheap = catalog.first { ($0.description ?? "").lowercased().contains("affordable") }
            ?? catalog.first { $0.value.lowercased().hasSuffix("-luna") }
        return cheap?.value ?? Self.fallbackNamingModel
    }

    /// `CodexNameOneShot.generate` on `app-server --listen stdio://` in the request's directory and environment.
    func generateName(_ request: NameRequest, timeout: Duration, registry: ProcessGroupRegistry) async -> GeneratedName? {
        // A Claude model (legacy `haiku`, `claude-…`) can't run here: nothing launches.
        guard CodexSettings.model(request.model) != nil else { return nil }
        return await CodexNameOneShot.generate(
            request, configuration: CodexNameOneShot.configuration(for: request), timeout: timeout, registry: registry
        )
    }

    // MARK: Accounts

    /// The variable that points `codex` at an account's login and config (`~/.codex` by default).
    static let homeVariable = "CODEX_HOME"

    /// `[:]` for nil or the default account (the person's own `~/.codex`); `CODEX_HOME` = the account's directory
    /// (`<accounts>/codex/<id>/`) for a Codex account, created and seeded again if missing. `accountUnavailable` for an
    /// account the store no longer has or another provider's (never the default login instead).
    func accountOverlay(for account: AccountID?, store: AccountStore) async throws -> [String: String] {
        guard let id = account, id != Account.defaultID else { return [:] }
        guard let stored = await store.account(id) else {
            throw ProtocolError(code: .accountUnavailable, message: "Account \(id) no longer exists.")
        }
        guard stored.provider == ProviderID.codex.rawValue else {
            throw ProtocolError(code: .accountUnavailable, message: "Account \(id) isn't a Codex account.")
        }
        let directory: URL
        do { directory = try await store.ensureConfigDir(id) } catch let error as ProtocolError {
            throw error
        } catch {
            throw ProtocolError(
                code: .accountUnavailable, message: "Account \(id)'s Codex directory can't be prepared: \(error.localizedDescription)"
            )
        }
        return [Self.homeVariable: directory.path]
    }

    /// Drops an inherited `CODEX_HOME` that points under `accountsRoot`, so a daemon started from an account's terminal
    /// doesn't run every default-account agent under that account.
    func clearingInheritedAccount(_ environment: [String: String], accountsRoot: URL) -> [String: String] {
        guard let value = environment[Self.homeVariable] else { return environment }
        let root = accountsRoot.standardizedFileURL.path
        let prefix = root.hasSuffix("/") ? root : root + "/"
        let path = URL(fileURLWithPath: value).standardizedFileURL.path
        guard path.hasPrefix(prefix) || path + "/" == prefix else { return environment }
        var result = environment
        result[Self.homeVariable] = nil
        return result
    }
    /// ChatGPT sign-in through the app-server (`CodexAccountLogin`).
    func makeAccountLogin(
        store: AccountStore, launch: @escaping AccountLoginLaunch, registry: ProcessGroupRegistry
    ) -> (any AccountLoginRunning)? {
        CodexAccountLogin(store: store, provider: self, launch: launch, registry: registry)
    }

    /// How long the identity read's app-server may take per request (spawn + `initialize`, then `account/read`).
    var identityTimeout: Duration = .seconds(15)

    /// `account/read` (no token refresh) on a short-lived app-server under the account's `CODEX_HOME` (nil: the person's
    /// own `~/.codex`). A ChatGPT account's email and `planType` become `email`/`subscriptionType`; another account type
    /// is signed in with neither; `account: null` is signed out. An app-server that can't start or answer, a refusal, an
    /// unreadable answer, or an account that isn't a stored Codex one is `.unreadable`.
    func readIdentity(
        of account: AccountID?, store: AccountStore, binary: URL, environment: [String: String], directory: URL,
        registry: ProcessGroupRegistry
    ) async -> AccountAuthStatus? {
        var overlay: [String: String] = [:]
        if let account {
            guard let made = try? await accountOverlay(for: account, store: store) else { return .unreadable }
            overlay = made
        }
        let configuration = ProcessConfiguration(
            executable: binary, arguments: ["app-server", "--listen", "stdio://"],
            environment: environment.merging(overlay) { _, new in new }, currentDirectory: directory
        )
        let info = await CodexAppServer.run(
            configuration, timeout: identityTimeout, deadline: identityTimeout * 2, registry: registry
        ) { server in
            try? await CodexAccountClient(server: server).read()
        }
        switch info {
        case .signedIn(let email, let planType)?: return .signedIn(AccountIdentity(email: email, orgName: nil, subscriptionType: planType))
        case .signedOut?: return .signedOut
        case nil: return .unreadable
        }
    }

    var strippedVariables: Set<String> { [] }
    var authStatusArguments: [String] { [] }
    func authStatus(_ data: Data) -> AccountAuthStatus { .unreadable }
    func identity(fromConfigDirectory directory: URL) -> AccountIdentity? { nil }
}

/// Mirrors nothing: a thread with no binary to read it through, or an invalid id.
struct CodexNoMirror: HistoryMirror {
    func start() async {}
    func stop() async {}
}
