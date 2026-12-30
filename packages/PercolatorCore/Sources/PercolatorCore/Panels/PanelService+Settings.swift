import Foundation
import PercolatorProtocol

/// Whose overrides and last runs a panel has (#1429): host and bundled panels share the host's, a project's own panels
/// have their project's, so a project panel never takes the host's override of a panel of the same name.
enum PanelScope: Hashable, Sendable {
    case host
    case project(ProjectID)

    init(_ definition: PanelDefinition, in project: ProjectID) {
        self = definition.source == .project ? .project(project) : .host
    }
}

/// The panel settings in force (#1418, #1429, #1486, ADR 0058): the host's (global config) by panel name and each project's own
/// layers. In a project a name means the panel in force there; a project's own panel never takes a host value.
struct PanelOverrideSet: Equatable, Sendable {
    var refresh: [String: PanelRefreshMode] = [:]
    var every: [String: Int] = [:]
    var props: [String: [String: JSONValue]] = [:]
    /// `ProjectSettings.panels` of each project a panel ran in or that changed since; empty = nothing set there.
    var projects: [ProjectID: [String: PanelSettingLayers]] = [:]

    /// THE order of what is set for `panel` of `scope`, nearest first: the project's layers, then (a host or bundled panel) the
    /// host's. `here` = the settings of the project the panel runs in, nil for the host's own values.
    func layers(for panel: String, in scope: PanelScope, here: [String: PanelSettingLayers]?) -> [PanelSettings] {
        var layers = here?[panel]?.inForce ?? []
        if scope == .host { layers.append(PanelSettings(refresh: refresh[panel], every: every[panel], props: props[panel])) }
        return layers
    }

    func layers(for panel: String, in scope: PanelScope, project: ProjectID?) -> [PanelSettings] {
        layers(for: panel, in: scope, here: project.flatMap { projects[$0] })
    }

    /// The interval (seconds) and mode set for `panel` of `scope`, each from the nearest layer that sets it; nil where none does.
    func values(for panel: String, in scope: PanelScope, project: ProjectID?) -> (every: Int?, mode: PanelRefreshMode?) {
        let layers = layers(for: panel, in: scope, project: project)
        return (layers.lazy.compactMap(\.every).first, layers.lazy.compactMap(\.refresh).first)
    }

    /// An override in seconds as the timer runs it: within `PanelRefreshSpec`'s 10 s to a day (a hand-edited file may say less).
    static func interval(_ seconds: Int) -> Duration {
        .seconds(min(max(seconds, Int(PanelRefreshSpec.minimumInterval.components.seconds)), 86_400))
    }
}

/// Settings > Panels (#1429): one scope's panels without running any, each with the refresh its manifest asks for, its
/// last run and (a project panel) the approval it waits for.
extension PanelService {
    /// The host's panels (bundled and host) when `projectID` is nil, else that project's own, from its root checkout.
    /// An unknown project `notFound`.
    func catalog(_ projectID: ProjectID?) async throws -> [PanelInfo] {
        var checkout: URL?
        var project: Project?
        if let projectID {
            guard let found = await store.project(projectID) else { throw ProtocolError(code: .notFound, message: "No such project \(projectID)") }
            project = found
            checkout = Self.rootCheckout(of: found)
        }
        let catalog = catalog
        let customizer = customizer
        let found = await BlockingIO.runToCompletion { [checkout] () -> [(PanelDefinition, PanelSource?, String?, PanelCustomization?)] in
            return catalog.scope(checkout: checkout).map { definition, shadows in
                (definition, shadows, definition.source == .project ? try? PanelFolderHash.hash(of: definition.folder) : nil,
                 customizer.customization(of: definition))
            }
        }
        let scope: PanelScope = project.map { .project($0.id) } ?? .host
        return found.map { definition, shadows, hash, customization in
            var info = PanelInfo(name: definition.name, source: PanelInfo.Source(rawValue: definition.source.rawValue), folder: definition.folder.path)
            info.shadows = shadows.flatMap { PanelInfo.Source(rawValue: $0.rawValue) }
            info.customization = customization
            switch definition.manifest {
            case .success(let manifest):
                info.title = manifest.title
                info.symbol = manifest.symbol
                info.refresh = Self.refreshInfo(of: manifest)
                info.capabilities = manifest.capabilities
                describeProps(of: manifest, named: definition.name, in: scope, project: project, on: &info)
            case .failure(let error):
                info.error = error.message
            }
            if definition.source == .project, let project {
                let approved = project.trustedPanels?[definition.name]
                info.needsApproval = hash == nil || approved != hash
                if let hash, approved != hash {
                    info.approval = PanelApproval(
                        panel: definition.name, path: definition.folder.path, hash: hash, changed: approved != nil, capabilities: info.capabilities)
                }
            }
            info.lastRun = lastRuns[scope]?[definition.name]
            info.imageHosts = images.hosts.hosts(of: PanelImageKey(scope: scope, panel: definition.name))
            return info
        }
    }

    /// The declared props and the values they have now, before any tab's own.
    func describeProps(of manifest: PanelManifest, named panel: String, in scope: PanelScope, project: Project?, on info: inout PanelInfo) {
        guard let props = manifest.props else { return }
        info.propFields = props
        let values = manifest.props(saved: savedProps(for: panel, in: scope, of: project), own: nil)
        info.propValues = values
        let asked = Set(props.filter(\.ask).map(\.name))
        info.props = asked.isEmpty ? nil : values.filter { asked.contains($0.key) }
    }

    /// The prop values set for `panel` in `project` as just read from the store (nil: the host's own values), nearest first:
    /// never behind a change the asking client was already answered.
    func savedProps(for panel: String, in scope: PanelScope, of project: Project?) -> [[String: JSONValue]] {
        overrides.layers(for: panel, in: scope, here: project.map { $0.settings?.panels ?? [:] }).map { $0.props ?? [:] }
    }

    static func refreshInfo(of manifest: PanelManifest) -> PanelRefreshInfo {
        PanelRefreshInfo(every: manifest.refresh.every.map(seconds), hidden: manifest.refresh.hidden)
    }

    /// Whole seconds, rounded up (a manifest's interval is kept in ms).
    private static func seconds(_ duration: Duration) -> Int {
        let (seconds, attoseconds) = duration.components
        return Int(seconds) + (attoseconds > 0 ? 1 : 0)
    }

    func recordRun(_ panel: String, scope: PanelScope, _ run: PanelLastRun) {
        guard !stopped else { return }
        lastRuns[scope, default: [:]][panel] = run
    }

    /// The project was removed: its panels' last runs and settings go.
    func forget(project: ProjectID) {
        forgetSettings(of: project)
        images.hosts.forget(project: project)
        images.cache.remove { $0.panel.scope == .project(project) }
        lastRuns[.project(project)] = nil
    }

    /// The last runs remembered, every scope (tests).
    var lastRunCount: Int { lastRuns.values.reduce(0) { $0 + $1.count } }
}
