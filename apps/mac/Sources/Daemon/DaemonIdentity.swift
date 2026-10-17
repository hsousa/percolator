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
    static let helperPath = "Contents/Helpers/percolatord"
}
