import Foundation
import LightweightCodeRequirements
import Testing
@testable import PercolatorCore

/// Who may take a person ticket (ADR 0005, #489). The kernel-side check itself is verified by hand against a signed
/// build (`RealPersonRendezvousTests`).
@Suite(.timeLimit(.minutes(1))) struct PersonRequirementTests {
    struct NoHash: Error {}

    /// A bundle with only an Info.plist (no executable: never a fresh binary per test).
    static func bundle(in temp: TempDir, name: String, id: String?) throws -> URL {
        let bundle = temp.url.appending(path: "\(name).app")
        let contents = bundle.appending(path: "Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        var plist: [String: Any] = ["CFBundleName": name, "CFBundlePackageType": "APPL"]
        if let id { plist["CFBundleIdentifier"] = id }
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: contents.appending(path: "Info.plist"))
        return bundle
    }

    @Test func aTeamSignedDaemonRequiresItsTeamAndTheBundlesIdentifiers() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let app = try Self.bundle(in: temp, name: "App", id: "com.example.app")
        let menu = try Self.bundle(in: temp, name: "Menu", id: "com.example.app.menubar")
        let requirement = try PersonRequirement.resolve(
            bundles: [app, menu], own: .init(teamID: "TEAM123456", hardenedRuntime: false), cdhash: { _ in throw NoHash() }
        )
        #expect(requirement.identity == .team(id: "TEAM123456", signingIdentifiers: ["com.example.app", "com.example.app.menubar"], hardenedRuntime: false))
    }

    @Test func aHardenedDaemonRequiresAHardenedPeer() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let app = try Self.bundle(in: temp, name: "App", id: "com.example.app")
        let requirement = try PersonRequirement.resolve(bundles: [app], own: .init(teamID: "TEAM123456", hardenedRuntime: true))
        #expect(requirement.identity == .team(id: "TEAM123456", signingIdentifiers: ["com.example.app"], hardenedRuntime: true))
    }

    @Test func aBundleWithoutAnIdentifierFailsResolution() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let app = try Self.bundle(in: temp, name: "App", id: nil)
        #expect(throws: PersonRequirement.ResolveError.missingBundleIdentifier(app)) {
            try PersonRequirement.resolve(bundles: [app], own: .init(teamID: "TEAM123456", hardenedRuntime: false))
        }
    }

    @Test func anAdHocDaemonPinsEachBundlesCodeDirectoryHash() throws {
        let app = URL(fileURLWithPath: "/A.app"), menu = URL(fileURLWithPath: "/M.app")
        let hashes = [app: Data(repeating: 1, count: 20), menu: Data(repeating: 2, count: 20)]
        let requirement = try PersonRequirement.resolve(
            bundles: [app, menu], own: .init(teamID: nil, hardenedRuntime: false), cdhash: { try hashes[$0] ?? { throw NoHash() }() }
        )
        #expect(requirement.identity == .cdhashes([hashes[app]!, hashes[menu]!]))
    }

    @Test func anAdHocDaemonWhoseBundleIsUnreadableFailsResolution() {
        #expect(throws: NoHash.self) {
            try PersonRequirement.resolve(bundles: [URL(fileURLWithPath: "/A.app")], own: .init(teamID: nil, hardenedRuntime: false), cdhash: { _ in throw NoHash() })
        }
    }

    @Test func thePersonBundlesAreTheAppHoldingTheDaemonAndTheMenuBarHelper() {
        let bundles = PersonRequirement.personBundles(
            daemonDirectory: URL(fileURLWithPath: "/Applications/Percolator.app/Contents/Helpers", isDirectory: true),
            menuBarExecutable: URL(fileURLWithPath: "/Applications/Percolator.app/Contents/Helpers/Percolator Menu.app/Contents/MacOS/Percolator Menu")
        )
        #expect(bundles.map(\.path) == ["/Applications/Percolator.app", "/Applications/Percolator.app/Contents/Helpers/Percolator Menu.app"])
        #expect(PersonRequirement.personBundles(daemonDirectory: nil, menuBarExecutable: nil).isEmpty)
    }

    @Test func noBundlesFailsResolution() {
        #expect(throws: PersonRequirement.ResolveError.noBundles) {
            try PersonRequirement.resolve(bundles: [], own: .init(teamID: "TEAM123456", hardenedRuntime: false))
        }
    }

    @Test func theRealHashReaderReadsASignedBinary() throws {
        let hash = try PersonRequirement.cdhash(ofBundle: URL(fileURLWithPath: "/bin/ls"))
        #expect(hash.count == 20)
        #expect(throws: PersonRequirement.ResolveError.self) {
            try PersonRequirement.cdhash(ofBundle: URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)"))
        }
    }

    /// The default hash reader on a real signed bundle (the ad hoc path reads the bundle's main executable).
    @Test func anAdHocDaemonReadsARealBundlesHash() throws {
        let calculator = URL(fileURLWithPath: "/System/Applications/Calculator.app")
        let requirement = try PersonRequirement.resolve(bundles: [calculator], own: .init(teamID: nil, hardenedRuntime: false))
        guard case .cdhashes(let hashes) = requirement.identity else {
            Issue.record("expected a cdhash pin")
            return
        }
        #expect(hashes.map(\.count) == [20])
    }

    /// The daemon's entry point refuses before any listener exists when a person bundle can't be read (the test binary
    /// has no team, so it takes the cdhash path), and leaves no rendezvous behind. The gate is on all the same (#490):
    /// a daemon meant to have a person never falls back to every client's authority.
    @Test func theDaemonRefusesARendezvousWhoseBundlesCantBePinned() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let daemon = try await Daemon(
            paths: paths, version: "test", environment: StubClaude.environment, terminalShell: nil, registry: ProcessGroupRegistry(),
            ledger: ProcessGroupLedger(url: paths.processGroupsFile)
        )
        #expect(await !daemon.persons.isEnforcing)
        let missing = temp.url.appending(path: "Nope.app/Contents/Helpers", directoryHint: .isDirectory)
        await #expect(throws: PersonRequirement.ResolveError.self) {
            try await daemon.startPersonRendezvous(service: "com.butitworks.percolator.tests.none", daemonDirectory: missing, menuBarExecutable: nil)
        }
        await #expect(throws: PersonRequirement.ResolveError.noBundles) {
            try await daemon.startPersonRendezvous(service: "com.butitworks.percolator.tests.none", daemonDirectory: nil, menuBarExecutable: nil)
        }
        #expect(await daemon.persons.isEnforcing)
        await daemon.stop()
    }

    /// The UI-test switch (#492): only `PERCOLATOR_PERSON_GATE=1` turns the gate on without a rendezvous.
    @Test func theDebugSwitchTurnsTheGateOnOnlyWhenAskedFor() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let daemon = try await Daemon(
            paths: paths, version: "test", environment: StubClaude.environment, terminalShell: nil, registry: ProcessGroupRegistry(),
            ledger: ProcessGroupLedger(url: paths.processGroupsFile)
        )
        #expect(await !daemon.enforcePersonGateWithoutRendezvous(environment: [:], debug: true))
        #expect(await !daemon.enforcePersonGateWithoutRendezvous(environment: ["PERCOLATOR_PERSON_GATE": "0"], debug: true))
        #expect(await !daemon.persons.isEnforcing)
        #expect(await daemon.enforcePersonGateWithoutRendezvous(environment: ["PERCOLATOR_PERSON_GATE": "1"], debug: true))
        #expect(await daemon.persons.isEnforcing)
        await daemon.stop()
    }

    /// #541: a Release daemon started without `--person-service` still enforces the gate (no local person; paired
    /// devices still are), whatever the environment says.
    @Test func aReleaseDaemonEnforcesTheGateWithoutARendezvous() async throws {
        #expect(PersonGateSwitch.enforcedWithoutRendezvous(debug: false, environment: [:]))
        #expect(PersonGateSwitch.enforcedWithoutRendezvous(debug: false, environment: ["PERCOLATOR_PERSON_GATE": "0"]))
        #expect(!PersonGateSwitch.enforcedWithoutRendezvous(debug: true, environment: [:]))
        #expect(PersonGateSwitch.enforcedWithoutRendezvous(debug: true, environment: ["PERCOLATOR_PERSON_GATE": "1"]))
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let daemon = try await Daemon(
            paths: paths, version: "test", environment: StubClaude.environment, terminalShell: nil, registry: ProcessGroupRegistry(),
            ledger: ProcessGroupLedger(url: paths.processGroupsFile)
        )
        #expect(await daemon.enforcePersonGateWithoutRendezvous(environment: [:], debug: false))
        #expect(await daemon.persons.isEnforcing)
        await daemon.stop()
    }

    /// Tests run DEBUG: the default build switch leaves the gate open without the variable.
    @Test func theDefaultBuildSwitchIsDebugUnderTest() {
        #expect(PersonGateSwitch.isDebugBuild)
    }

    @Test func theRunningTestBinaryHasNoTeam() throws {
        // `swift test` builds linker-signed (ad hoc) binaries: the case the cdhash pin exists for.
        let own = try PersonRequirement.ownSignature()
        #expect(own.teamID == nil)
        #expect(!own.hardenedRuntime)
    }

    /// The constraint set the listener enforces, read back from its Codable form.
    static func encoded(_ requirement: PersonRequirement) throws -> String {
        let data = try JSONEncoder().encode(try requirement.codeRequirement())
        return try #require(String(bytes: data, encoding: .utf8))
    }

    @Test func theTeamRequirementNamesTeamIdentifiersAndCategory() throws {
        let plain = try Self.encoded(PersonRequirement(identity: .team(id: "TEAM123456", signingIdentifiers: ["com.example.app", "com.example.menu"], hardenedRuntime: false)))
        #expect(plain.contains("TEAM123456"))
        #expect(plain.contains("com.example.app"))
        #expect(plain.contains("com.example.menu"))
        #expect(plain.contains("validation-category"))
        #expect(!plain.contains("code-signing-flags"))
        #expect(!plain.contains("get-task-allow"))
        let hardened = try Self.encoded(PersonRequirement(identity: .team(id: "TEAM123456", signingIdentifiers: ["com.example.app"], hardenedRuntime: true)))
        #expect(hardened.contains("code-signing-flags"), "\(hardened)")
    }

    /// #542: a hardened (Release) daemon refuses debuggable peers. LWCR can't match an absent entitlement, so Release
    /// peers carry `get-task-allow` = false explicitly (`apps/mac/Release.entitlements`) and the requirement asks for it.
    @Test func aHardenedDaemonRequiresPeersToDenyGetTaskAllow() throws {
        let hardened = try Self.encoded(PersonRequirement(identity: .team(id: "TEAM123456", signingIdentifiers: ["com.example.app"], hardenedRuntime: true)))
        // Key query on get-task-allow, then a boolean match of false (LWCR's `$query` path; key order varies).
        #expect(hardened.contains(#"[[1,"com.apple.security.get-task-allow"],[5,false]]"#), "\(hardened)")
        #expect(hardened.contains(#""key":"entitlements""#), "\(hardened)")
    }

    @Test func theAdHocRequirementNamesOnlyTheHashes() throws {
        let encoded = try Self.encoded(PersonRequirement(identity: .cdhashes([Data(repeating: 0xAB, count: 20)])))
        #expect(encoded.contains("cdhash"))
        #expect(!encoded.contains("team-identifier"))
    }
}
