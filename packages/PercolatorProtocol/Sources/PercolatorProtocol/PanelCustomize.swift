import Foundation

/// How a host or bundled panel stands to the bundled one of its name (#1430): what Settings and the tab's menu offer.
/// Nil on the wire = nothing to offer: a panel only the host defines, a project's own, an older daemon, or a value this
/// peer doesn't know. Added in 224.
public enum PanelCustomization: String, Codable, Hashable, Sendable, CaseIterable {
    /// The bundled panel itself: Customize.
    case bundled
    /// A host panel replacing a bundled one, not made by Customize (its bundled version isn't known): Reset to Bundled.
    case replaced
    /// A Customize copy of the bundled version in force: Reset to Bundled.
    case customized
    /// A Customize copy whose bundled panel has changed since: Compare and Reset to Bundled.
    case outdated
}

/// `panel.customize`, `panel.compare` and `panel.resetToBundled`: the bundled panel's name. Person only: never from a tool
/// connection. Added in 224 (#1430).
///
/// - customize copies the bundled panel to the host under its name, answered `.panels` with the copy (as `panel.catalog`
///   lists it). `panelNotFound`: no such bundled panel; `fileExists`: the host has a panel of that name.
/// - compare answers `.panelComparison`: what changed in the bundled panel since it was copied. `invalidRequest`: the
///   host's panel isn't a Customize copy.
/// - resetToBundled moves the host's copy to the host's Trash. `panelNotFound`: no copy, or no bundled panel to go back to.
public struct PanelBundledParams: Codable, Hashable, Sendable {
    public var panel: String

    public init(panel: String) {
        self.panel = panel
    }
}

/// `panel.keepCustomized`: the person saw the bundled panel at `version` (`PanelComparison.version`) and keeps their copy as
/// it is: it is `customized` again until the bundled panel's next change. `invalidRequest`: the bundled panel is no longer
/// at that version (compare again). Person only. Added in 224 (#1430).
public struct PanelKeepCustomizedParams: Codable, Hashable, Sendable {
    public var panel: String
    public var version: String

    public init(panel: String, version: String) {
        self.panel = panel
        self.version = version
    }
}

/// What changed in a bundled panel between the version a Customize copy came from and the one in force, never the copy's
/// own edits. Added in 224 (#1430).
public struct PanelComparison: Codable, Hashable, Sendable {
    public var panel: String
    /// The bundled version in force, opaque.
    public var version: String
    /// By path; empty when nothing changed.
    public var files: [PanelFileChange]

    public init(panel: String, version: String, files: [PanelFileChange]) {
        self.panel = panel
        self.version = version
        self.files = files
    }
}

/// One changed file of a `PanelComparison`; no hunks when it is binary or `tooLarge` to compare. Added in 224 (#1430).
public struct PanelFileChange: Codable, Hashable, Sendable, Identifiable {
    public var path: String
    public var status: DiffFileStatus
    public var isBinary: Bool
    public var tooLarge: Bool
    public var hunks: [DiffHunk]
    public var id: String { path }

    public init(path: String, status: DiffFileStatus, isBinary: Bool = false, tooLarge: Bool = false, hunks: [DiffHunk] = []) {
        self.path = path
        self.status = status
        self.isBinary = isBinary
        self.tooLarge = tooLarge
        self.hunks = hunks
    }
}
