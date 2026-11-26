import Foundation
import Slots
import Testing

@Suite(.timeLimit(.minutes(1))) struct SimctlBootedTests {
    private func index(_ command: String) -> Int? {
        SimctlBooted.deviceIndex(command: command.split(separator: " ").map(String.init))
    }

    @Test(arguments: [
        "boot", "shutdown", "erase", "install", "uninstall", "launch", "terminate", "openurl", "io", "spawn", "addmedia",
        "get_app_container", "privacy", "push", "status_bar", "ui", "location", "keychain", "pbcopy", "pbpaste",
    ])
    func aBootedDeviceIsFound(subcommand: String) {
        #expect(index("/usr/bin/xcrun simctl \(subcommand) booted x") == 3)
    }

    /// `simctl help <subcommand>`: where each puts its options.
    @Test(arguments: [
        ("xcrun simctl io booted screenshot x.png", 3),
        ("xcrun simctl launch --console booted id", 4),
        ("xcrun simctl launch -w --terminate-running-process --stdout=/tmp/o booted id", 6),
        ("xcrun simctl launch -a arm64 booted id", 5),
        ("xcrun simctl spawn --arch arm64 -s booted log", 6),
        ("xcrun simctl spawn --arch=arm64 booted log", 4),
        ("xcrun simctl pbcopy -v booted", 4),
        ("xcrun --sdk iphonesimulator simctl boot booted", 5),
        ("xcrun -r /x/simctl openurl booted https://example.com", 4),
    ])
    func optionsBeforeTheDeviceAreSkipped(command: String, expected: Int) {
        #expect(index(command) == expected)
    }

    @Test(arguments: [
        "xcrun simctl list devices booted", "xcrun simctl list booted", "xcrun simctl delete booted",
        "xcrun simctl help boot", "xcrun simctl diagnose booted",
        // Only the first positional argument.
        "xcrun simctl spawn U-1 booted", "xcrun simctl erase U-1 booted", "xcrun simctl launch U-1 booted",
        // The arch is `-a`'s value, not the device.
        "xcrun simctl spawn -a booted U-1 log",
        "xcrun simctl boot Booted", "xcrun simctl boot", "xcrun simctl boot --arch=arm64",
        "xcrun simctl --set testing boot booted", "xcrun simctl", "xcrun --find simctl boot booted",
        "xcrun xcodebuild simctl boot booted", "simctl boot booted", "xcrun", "",
    ])
    func anythingElseIsLeftAlone(command: String) {
        #expect(index(command) == nil)
    }

    @Test func onlyTheNamedBootedEntriesCount() throws {
        let catalog = try SimCatalog.parse(Data("""
        {"devices":{"rt":[
            {"name":"a","udid":"ON","state":"Booted"},{"name":"b","udid":"OFF","state":"Shutdown"},
            {"name":"c","udid":"BARE","state":"Booted"},{"name":"d","udid":"OTHER","state":"Booted"},
            {"name":"e","udid":"NOSTATE"}]}}
        """.utf8))
        func entry(_ udid: String, _ name: String?) -> SimRegistry.Entry {
            SimRegistry.Entry(udid: udid, worktree: "/w", registeredAt: .distantPast, name: name)
        }
        let entries = [entry("ON", "ptr-ON"), entry("OFF", "ptr-OFF"), entry("BARE", nil), entry("NOSTATE", "n"), entry("MISSING", "m")]
        #expect(SimctlBooted.booted(entries: entries, catalog: catalog).map(\.udid) == ["ON"])
    }

    @Test func theLines() {
        #expect(SimctlBooted.skipReason(booted: 0) == "no booted simulator of this checkout")
        #expect(SimctlBooted.skipReason(booted: 3) == "3 booted simulators of this checkout")
        #expect(WaitMessage.bootedRewritten(udid: "U-1", name: "ptr-a-iPhone 17") == "xcslot: booted -> U-1 (ptr-a-iPhone 17)")
    }
}
