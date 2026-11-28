import Foundation
import os
import PercolatorProtocol
import Slots
import SlotsClient

/// The host's installed Xcodes, as xcslot reads them (ADR 0031: the daemon never scans for Xcodes itself).
protocol XcodeListing: Sendable {
    /// Newest first. Throws when xcslot couldn't answer.
    func xcodes() async throws -> [InstalledXcode]
}

/// `xcslot xcode list --json --api 1` through the bundled `xcslot` (ADR 0030: pinned api; another api or kind = a failure).
struct XcslotXcodes: XcodeListing {
    var binary: URL
    /// The agents' base environment (`XCSLOT_*` as in a terminal).
    var environment: @Sendable () async -> [String: String]
    var runner: any CommandRunning = ProcessRunner()

    static let timeout = Duration.seconds(10)

    struct Failed: Error, CustomStringConvertible {
        var description: String
    }

    private struct Header: Decodable {
        var api: Int
        var kind: String?
    }

    func xcodes() async throws -> [InstalledXcode] {
        let result = try await runner.run(
            binary, arguments: ["xcode", "list", "--json", "--api", "\(SlotsAPI.current)"], currentDirectory: nil,
            environment: await environment(), timeout: Self.timeout)
        guard result.status == 0 else {
            let line = result.stderr.split(whereSeparator: \.isNewline).last.map(String.init) ?? ""
            throw Failed(description: line.isEmpty ? "xcslot exited \(result.status)" : line)
        }
        let data = Data(result.stdout.utf8)
        let header = try JSONDecoder().decode(Header.self, from: data)
        guard header.api == SlotsAPI.current, header.kind == SlotsXcodes.kind else {
            throw Failed(description: "xcslot answered api \(header.api) kind \(header.kind ?? "none")")
        }
        return try JSONDecoder().decode(SlotsXcodes.self, from: data).xcodes
    }
}

/// A project's or session's Xcode choice (ADR 0031, #1066) turned into `DEVELOPER_DIR` at each agent and terminal launch.
/// Precedence: explicit `DEVELOPER_DIR` (inline, config `env`, `agent.env`: merged over the base this returns) > session >
/// project > nothing (the shims then read `.xcode-version`). A resolved choice replaces an inherited `DEVELOPER_DIR`;
/// an unresolved one leaves the base as it is and warns the session once per value until it resolves or changes.
/// One listing (or its failure) serves every launch for `listingLifetime`; concurrent launches share one lookup.
actor XcodeChoices {
    private static let logger = Logger(subsystem: "dev.percolator", category: "xcode")

    /// A restore of many terminals or a burst of agent launches costs one `xcode list` (up to `XcslotXcodes.timeout`).
    static let listingLifetime = Duration.seconds(30)

    private struct NoXcslot: Error, CustomStringConvertible { var description: String { "no xcslot" } }

    private let listing: (any XcodeListing)?
    /// Time since this instance started, on the injected clock.
    private let elapsed: @Sendable () -> Duration
    private var cached: (at: Duration, result: Result<[InstalledXcode], any Error>)?
    private var pending: Task<Result<[InstalledXcode], any Error>, Never>?
    /// Posts a warning notice on an agent of the session.
    private var warn: (@Sendable (AgentID, String) async -> Void)?
    /// The value each session was last warned about, until it resolves.
    private var warned: [SessionID: String] = [:]

    init<C: Clock<Duration> & Sendable>(listing: (any XcodeListing)?, clock: C) {
        self.listing = listing
        let start = clock.now
        elapsed = { start.duration(to: clock.now) }
    }

    init(listing: (any XcodeListing)?) {
        self.init(listing: listing, clock: ContinuousClock())
    }

    func setWarn(_ warn: @escaping @Sendable (AgentID, String) async -> Void) {
        self.warn = warn
    }

    /// The value a request stores: trimmed; empty = nil. A version or build `.xcode-version` would accept, at most
    /// `XcodeChoice.maxBytes`, else `invalidRequest`.
    static func validated(_ value: String?) throws -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        guard trimmed.utf8.count <= XcodeChoice.maxBytes, !trimmed.contains(where: \.isNewline), !trimmed.hasPrefix("#"),
              XcodeVersionFile.parse(trimmed) != nil
        else {
            throw ProtocolError(code: .invalidRequest, message: "Not an Xcode version or build: \(trimmed.prefix(XcodeChoice.maxBytes))")
        }
        return trimmed
    }

    /// The choice that applies to `session`'s launches: its own, else its project's.
    static func choice(session: Session, project: Project) -> (value: String, source: String)? {
        if let value = session.xcode { return (value, "this session's") }
        if let value = project.xcode { return (value, "the project's") }
        return nil
    }

    /// `base` for a launch in `session`: `DEVELOPER_DIR` set to the chosen Xcode's when one is chosen and installed.
    /// `notify` = the agent a failure notice goes to (the launching agent; nil = the session's first).
    func adding(to base: [String: String], session: Session, project: Project, notify: AgentID?) async -> [String: String] {
        guard let (value, source) = Self.choice(session: session, project: project) else { return base }
        let problem: String
        if let want = XcodeVersionFile.parse(value) {
            do {
                if let xcode = XcodeVersionFile.match(want, in: try await installed(fresh: false)) {
                    warned[session.id] = nil
                    var environment = base
                    environment["DEVELOPER_DIR"] = xcode.developerDir
                    return environment
                }
                problem = "isn't installed"
            } catch {
                problem = "couldn't be looked up (\(error))"
            }
        } else {
            problem = "isn't an Xcode version or build"
        }
        Self.logger.warning("Xcode \(value, privacy: .public) for \(session.id.description, privacy: .public) \(problem, privacy: .public)")
        // Recorded only once someone was told: a launch nobody could be told about leaves it to the next one.
        guard warned[session.id] != value, let agent = notify ?? session.coreAgentID, let warn else { return base }
        warned[session.id] = value
        await warn(agent, "Xcode \(value) (\(source) choice) \(problem): new agents and terminals use the default Xcode.")
        return base
    }

    /// The host's Xcodes: the last listing while younger than `listingLifetime` (unless `fresh`), else a new one,
    /// shared with any lookup already running.
    private func installed(fresh: Bool) async throws -> [InstalledXcode] {
        guard let listing else { throw NoXcslot() }
        if !fresh, let cached, elapsed() - cached.at < Self.listingLifetime { return try cached.result.get() }
        if let pending { return try await pending.value.get() }
        let task = Task<Result<[InstalledXcode], any Error>, Never> {
            do { return .success(try await listing.xcodes()) } catch { return .failure(error) }
        }
        pending = task
        let result = await task.value
        pending = nil
        cached = (elapsed(), result)
        return try result.get()
    }

    /// `xcode.list`'s answer; `internalError` when xcslot couldn't answer.
    func list() async throws -> XcodeList {
        guard listing != nil else { throw ProtocolError(code: .internalError, message: "xcslot isn't available") }
        do {
            return XcodeList(xcodes: try await installed(fresh: true).map {
                XcodeInstall(path: $0.path, version: $0.version, build: $0.build, beta: $0.beta, betaNumber: $0.betaNumber, selected: $0.selected)
            })
        } catch {
            throw ProtocolError(code: .internalError, message: "Couldn't list the installed Xcodes: \(error)")
        }
    }
}
