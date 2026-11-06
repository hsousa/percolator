/// Which host the Settings window's host picker starts on.
public enum SettingsHostChoice {
    /// remembered if still known, else the window's selected host, else local (nil). `.local` is normalized to nil
    /// (This Mac is always available), like `ClientSceneState.selectedHost`.
    public static func resolve(remembered: HostRef?, selected: HostRef?, known: [HostRef]) -> HostRef? {
        for candidate in [remembered, selected] {
            guard let candidate else { continue }
            if candidate == .local { return nil }
            if known.contains(candidate) { return candidate }
        }
        return nil
    }
}
