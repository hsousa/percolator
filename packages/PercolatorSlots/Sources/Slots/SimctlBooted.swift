import Foundation

/// `xcrun simctl <subcommand> booted …` aimed at the checkout's booted private simulator (#1020, ADR 0027). Pure; I/O
/// in `Sources/xcslot`.
public enum SimctlBooted {
    /// Subcommands whose first positional argument is a device. The `xcrun` shim's `sh` lists the same.
    public static let deviceSubcommands = [
        "boot", "shutdown", "erase", "install", "uninstall", "launch", "terminate", "openurl", "io", "spawn", "addmedia",
        "get_app_container", "privacy", "push", "status_bar", "ui", "location", "keychain", "pbcopy", "pbpaste",
    ]

    /// Where the device `booted` sits in `command`; nil = leave the command alone.
    public static func deviceIndex(command: [String]) -> Int? {
        guard let first = command.first, BuildCommand.tool(first) == .xcrun, let tool = BuildCommand.xcrunToolIndex(command),
              URL(fileURLWithPath: command[tool]).lastPathComponent == "simctl", tool + 1 < command.count,
              deviceSubcommands.contains(command[tool + 1]) else { return nil }
        var index = tool + 2
        while index < command.count, command[index].hasPrefix("-") {
            index += architectureOptions.contains(command[index]) ? 2 : 1
        }
        return index < command.count && command[index] == "booted" ? index : nil
    }

    /// Of the options `launch` and `spawn` take before the device, those with the next argument as their value.
    private static let architectureOptions = ["-a", "--arch"]

    /// The registered private simulators (`name` set) that `catalog` lists as booted.
    public static func booted(entries: [SimRegistry.Entry], catalog: SimCatalog) -> [SimRegistry.Entry] {
        let running = Set(catalog.devices.filter(\.isBooted).map(\.udid))
        return entries.filter { $0.name != nil && running.contains($0.udid) }
    }

    /// Why `booted` stays, when the checkout doesn't have exactly one booted private simulator.
    public static func skipReason(booted count: Int) -> String {
        count == 0 ? "no booted simulator of this checkout" : "\(count) booted simulators of this checkout"
    }
}

extension WaitMessage {
    public static func bootedRewritten(udid: String, name: String) -> String { "xcslot: booted -> \(udid) (\(name))" }
}
