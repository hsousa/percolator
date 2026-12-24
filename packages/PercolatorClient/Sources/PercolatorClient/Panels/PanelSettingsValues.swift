import PercolatorProtocol

/// Every layer of the panels' saved settings a Settings > Panels page reads (ADR 0058): the host's own and, by project, its
/// two config files'.
public struct PanelSettingsValues: Equatable, Sendable {
    public var host: HostSettings?
    public var projects: [ProjectID: [String: PanelSettingLayers]]
    /// The page's project keeps its values in config files; false for one without git, whose are the host's to keep.
    public var hasProjectFiles: Bool

    public init(host: HostSettings? = nil, projects: [ProjectID: [String: PanelSettingLayers]] = [:], hasProjectFiles: Bool = true) {
        self.hasProjectFiles = hasProjectFiles
        self.host = host
        self.projects = projects
    }

    func layers(_ panel: String, in project: ProjectID) -> PanelSettingLayers { projects[project]?[panel] ?? PanelSettingLayers() }

    func ofHost(_ panel: String) -> PanelSettings {
        PanelSettings(refresh: host?.panelRefresh?[panel], every: host?.panelEvery?[panel], props: host?.panelProps?[panel])
    }

    /// The layer the page of `scope` writes: the host's, or the person's file in a project.
    func own(_ panel: String, in scope: PanelSettingsPresentation.Scope) -> PanelSettings {
        guard let project = scope.project else { return ofHost(panel) }
        return layers(panel, in: project).user ?? PanelSettings()
    }

    /// The panels `own` may set something for.
    func ownPanels(in scope: PanelSettingsPresentation.Scope) -> Set<String> {
        if let project = scope.project { return Set((projects[project] ?? [:]).filter { $0.value.user?.isEmpty == false }.keys) }
        return Set((host?.panelRefresh ?? [:]).keys).union((host?.panelEvery ?? [:]).keys).union((host?.panelProps ?? [:]).keys)
    }
}

extension DaemonStore {
    /// Whether `scope`'s page can write: a daemon before 228 takes no project values from this app (#1565).
    public func canSetPanelSettings(in scope: PanelSettingsPresentation.Scope) -> Bool {
        scope.project == nil || supports(method: "project.setPanelSetting")
    }

    /// The panels' saved settings as `scope`'s page reads them: a write's new value shows when its event or answer arrives.
    public func panelSettings(for scope: PanelSettingsPresentation.Scope) -> PanelSettingsValues {
        guard let id = scope.project else { return PanelSettingsValues(host: hostSettings) }
        let settings = projects.first { $0.id == id }?.settings
        return PanelSettingsValues(
            host: hostSettings, projects: settings?.panels.map { [id: $0] } ?? [:], hasProjectFiles: settings?.sharedAvailable ?? true)
    }
}
