import Foundation
import PercolatorProtocol

/// THE rule for which folders are warned about before they become a project (#544, ADR 0007). Lexical: it looks into
/// nothing, so it can't raise a privacy prompt. Pass the folder the project would have, symlinks resolved when that is
/// known: `project.add` turns a folder inside a git work tree into the work tree's root.
struct FolderRisks: Sendable {
    /// The host's home as given and resolved.
    private let homes: [String]
    private let syncedHomeFolders: Set<String>

    init(home: URL, syncedHomeFolders: Set<String>) {
        homes = [home.path, home.canonicalized.path]
        self.syncedHomeFolders = Set(syncedHomeFolders.map { $0.lowercased() })
    }

    func risk(of path: String) -> FolderRisk? {
        for home in homes {
            if let inside = HostBrowser.insideHome(path, home: home) {
                guard let first = inside.first else { return .home }
                return HostBrowser.isICloudDrive(inside) || syncedHomeFolders.contains(first) ? .iCloud : nil
            }
        }
        let components = HostBrowser.lowercasedComponents(path)
        // `/System/Volumes` holds the data volume, and so home.
        if HostBrowser.dataVolume.starts(with: components) { return .aboveHome }
        return homes.contains { HostBrowser.lowercasedComponents($0).starts(with: components) } ? .aboveHome : nil
    }

    /// The risk of a project made in `parent` before its name is known: home and what is above it are fine to put one in.
    func risk(ofProjectIn parent: String) -> FolderRisk? { risk(of: parent) == .iCloud ? .iCloud : nil }

    /// Home's folders that sync with iCloud Drive (Desktop and Documents, one switch in System Settings), as Finder keeps
    /// it. Never asked of the folders themselves: that could raise a privacy prompt on a host nobody is at.
    static func syncedHomeFolders() -> Set<String> {
        let finder = "com.apple.finder" as CFString
        CFPreferencesAppSynchronize(finder)
        return syncedHomeFolders { CFPreferencesCopyAppValue($0 as CFString, finder) }
    }

    static func syncedHomeFolders(finderPreference: (String) -> Any?) -> Set<String> {
        Set(["Desktop", "Documents"].filter { (finderPreference("FXICloudDrive\($0)") as? NSNumber)?.boolValue == true })
    }
}
