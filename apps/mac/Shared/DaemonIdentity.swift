import Foundation

/// Which LaunchAgent this build registers and where its embedded daemon lives. The label is compile-time per
/// configuration (like `PercolatorHome`), so a Debug app can only ever register and reach the Debug daemon.
enum DaemonIdentity {
    #if DEBUG
    static let label = "com.butitworks.percolator.daemon.debug"
    #else
    static let label = "com.butitworks.percolator.daemon"
    #endif

    static var plistName: String { "\(label).plist" }
    /// The plist's MachService the daemon's person rendezvous listens on (ADR 0005); `embed-daemon.sh` writes the same.
    static var personServiceName: String { "\(label).person" }
    static let helperPath = "Contents/Helpers/percolatord"

    /// The menu bar helper (#110) embedded at `Contents/Helpers/<name>.app`, per configuration like the label.
    #if DEBUG
    static let menuBarName = "Percolator Dev Menu"
    static let menuBarBundleID = "com.butitworks.percolator.debug.menubar"
    #else
    static let menuBarName = "Percolator Menu"
    static let menuBarBundleID = "com.butitworks.percolator.menubar"
    #endif

    /// The menu bar helper's executable relative to `Contents/Helpers`: what the plist passes as `percolatord --menu-bar`.
    static var menuBarExecutablePath: String { "\(menuBarName).app/Contents/MacOS/\(menuBarName)" }
}
