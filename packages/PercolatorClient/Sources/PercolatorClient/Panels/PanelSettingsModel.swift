import Foundation
import Observation
import PercolatorProtocol

/// One Settings > Panels page (#1429): the last `panel.catalog` answer of its scope. Reads may answer out of order (a
/// reload after an approval): only the newest request's answer is applied. Overrides are read from the store's mirror
/// (`PanelSettingsValues`) and written with `host.setSetting` or, in a project, `project.setPanelSetting` (ADR 0058); never kept here.
@MainActor @Observable
public final class PanelSettingsModel {
    public typealias Catalog = @MainActor () async throws -> [PanelInfo]
    /// Nil = nothing of the host's to list.
    public typealias HostCatalog = @MainActor () async throws -> [PanelInfo]?
    public typealias Approve = @MainActor (_ panel: String, _ hash: String) async throws -> Void
    public typealias Customize = @MainActor (_ panel: String) async throws -> PanelInfo
    public typealias Reset = @MainActor (_ panel: String) async throws -> Void
    /// Asks the panel's program for a prop's choices, given the form's values (#1569).
    public typealias Choices = PanelPropChoicesModel.Ask
    /// Takes back a host's images in the panel (#1663).
    public typealias RemoveImageHost = @MainActor (_ panel: String, _ host: String) async throws -> Void
    public typealias Level = PanelSettingsPresentation.Level
    /// Writes one value to `level`'s file alone.
    public typealias SetSetting = @MainActor (_ panel: String, _ field: PanelSettingField, _ value: HostSettingValue, _ level: Level) async throws -> Void

    public let scope: PanelSettingsPresentation.Scope
    /// Nil until the first answer.
    public private(set) var panels: [PanelInfo]?
    /// A project page's host and bundled panels, as the host lists them (#1516); nil until they arrive and for the other
    /// scopes.
    public private(set) var hostPanels: [PanelInfo]?
    /// The first read's refusal while nothing is shown; nil once an answer arrives.
    public private(set) var failure: (any Error)?
    /// Why `hostPanels` is missing; the project's own panels show all the same.
    public private(set) var hostFailure: (any Error)?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private let catalog: Catalog
    @ObservationIgnored private let hostCatalog: HostCatalog
    @ObservationIgnored private let approve: Approve
    @ObservationIgnored private let setSetting: SetSetting
    @ObservationIgnored private let sendCustomize: Customize
    @ObservationIgnored private let sendReset: Reset
    @ObservationIgnored private let sendChoices: Choices
    @ObservationIgnored private let sendRemoveImageHost: RemoveImageHost

    public init(
        scope: PanelSettingsPresentation.Scope, catalog: @escaping Catalog, hostCatalog: @escaping HostCatalog = { nil },
        approve: @escaping Approve, setSetting: @escaping SetSetting,
        customize: @escaping Customize = { _ in throw ClientError.unexpectedResponse }, reset: @escaping Reset = { _ in throw ClientError.unexpectedResponse },
        choices: @escaping Choices = { _, _, _, _ in throw ClientError.unexpectedResponse },
        removeImageHost: @escaping RemoveImageHost = { _, _ in throw ClientError.unexpectedResponse }
    ) {
        self.scope = scope
        self.catalog = catalog
        self.hostCatalog = hostCatalog
        self.approve = approve
        self.setSetting = setSetting
        sendCustomize = customize
        sendReset = reset
        sendChoices = choices
        sendRemoveImageHost = removeImageHost
    }

    /// `listsHostPanels`: whether a project's page also lists the host's (the list does, one panel's page doesn't). `session`: the
    /// one whose tab the settings were opened from; its panel lists the props' choices there.
    public convenience init(store: DaemonStore, scope: PanelSettingsPresentation.Scope, listsHostPanels: Bool = true, session: SessionID? = nil) {
        let project: ProjectID? = if case .project(let id) = scope { id } else { nil }
        self.init(
            scope: scope,
            catalog: { try await store.panelCatalog(project: project) },
            hostCatalog: {
                guard listsHostPanels, project != nil else { return nil }
                return try await store.panelCatalog(project: nil)
            },
            approve: { panel, hash in
                guard let project else { throw ProtocolError(code: .invalidRequest, message: "Only a project's panels need approval") }
                try await store.trustPanel(project: project, panel: panel, hash: hash)
            },
            setSetting: { panel, field, value, level in
                if level == .host { return try await store.setHostSetting(PanelSettingsPresentation.hostKey(panel, field), value) }
                guard let id = scope.project else { throw ProtocolError(code: .invalidRequest, message: "No project to save this in") }
                if level == .user {
                    try await store.setPanelSetting(id, panel: panel, field: field, user: value)
                } else {
                    try await store.setPanelSetting(id, panel: panel, field: field, shared: value)
                }
            },
            customize: { try await store.customizePanel($0) }, reset: { try await store.resetPanelToBundled($0) },
            choices: { panel, prop, values, ask in
                try await store.panelChoices(session: session, project: session == nil ? scope.project : nil, panel: panel, prop: prop, values: values, ask: ask)
            },
            removeImageHost: { try await store.setPanelImageHost(panel: $0, project: project, host: $1, allowed: false) })
    }

    /// The panel `name` of the last answer.
    public func panel(named name: String) -> PanelInfo? { panels?.first { $0.name == name } }

    /// A read (on appear, and after an approval).
    public func load() async {
        generation += 1
        let mine = generation
        do {
            let answer = try await catalog()
            guard mine == generation else { return }
            panels = answer
            failure = nil
        } catch {
            guard mine == generation, panels == nil else { return }
            failure = error
            return
        }
        do {
            let host = try await hostCatalog()
            guard mine == generation else { return }
            hostPanels = host
            hostFailure = nil
        } catch {
            guard mine == generation, hostPanels == nil else { return }
            hostFailure = error
        }
    }

    /// Approves `info`'s folder at the hash it was shown with, then lists again. Throws the daemon's refusal
    /// (`panelUntrusted`: it changed since; the reload shows the new one).
    public func approve(_ info: PanelInfo) async throws {
        guard let approval = info.approval else { return }
        do {
            try await approve(approval.panel, approval.hash)
        } catch {
            await load()
            throw error
        }
        await load()
    }

    /// The choices the panel's program lists for `prop` (#1569). A panel that changed since it was listed answers that it waits for
    /// approval: a page then lists again and shows the approval (a tab's sheet lists nothing here, its tab shows it).
    func askChoices(_ panel: String, _ prop: String, _ values: [String: JSONValue], _ ask: PanelChoicesAsk) async throws -> PanelChoices {
        let answer = try await sendChoices(panel, prop, values, ask)
        if answer.approval != nil, panels != nil { await load() }
        return answer
    }

    /// Copies the bundled `panel` to the host (#1430), then lists again: its page is the copy's.
    public func customize(_ panel: String) async throws {
        do { _ = try await sendCustomize(panel) } catch {
            await load()
            throw error
        }
        await load()
    }

    /// Moves the host's copy to the Trash (#1430), then lists again: the bundled panel is back.
    public func resetToBundled(_ panel: String) async throws {
        do { try await sendReset(panel) } catch {
            await load()
            throw error
        }
        await load()
    }

    /// Takes back `host`'s images in the panel (#1663), then lists again.
    public func removeImageHost(_ panel: String, _ host: String) async throws {
        do { try await sendRemoveImageHost(panel, host) } catch {
            await load()
            throw error
        }
        await load()
    }

    /// The panel's hidden-refresh override at `level` (nil: the page's first); a nil value removes it there: the next level or
    /// the manifest decides.
    public func setRefresh(_ panel: String, _ mode: PanelRefreshMode?, at level: Level? = nil) async throws {
        try await setSetting(panel, .refresh, mode.map { .string($0.rawValue) } ?? .unset, level ?? scope.startLevel)
    }

    /// The panel's interval override in seconds, as `setRefresh`.
    public func setInterval(_ panel: String, _ seconds: Int?, at level: Level? = nil) async throws {
        try await setSetting(panel, .every, seconds.map { .int($0) } ?? .unset, level ?? scope.startLevel)
    }

    /// The value of the panel's prop (#1486), as `setRefresh`.
    public func setProp(_ panel: String, _ prop: String, _ value: JSONValue?, at level: Level? = nil) async throws {
        try await setSetting(panel, .prop(prop), value.map { .json($0) } ?? .unset, level ?? scope.startLevel)
    }

    /// Removes the overrides of a panel that isn't there anymore.
    public func remove(_ missing: PanelSettingsPresentation.MissingOverride) async throws {
        for field in missing.fields { try await setSetting(missing.panel, field, .unset, scope.startLevel) }
    }
}
