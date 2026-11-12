import Foundation
import Testing
@testable import PercolatorClient

/// `HostRegistry.update`/`setHeaders`: several fields validated before anything is saved, header secrets with rollback,
/// and host names validated on input and on load.
@MainActor @Suite(.timeLimit(.minutes(1))) struct HostRegistryUpdateTests {
    private let url = URL(string: "wss://mac.example.com/percolator")!
    private let other = URL(string: "wss://other.example.com/percolator")!

    private func makeDirectory() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "percolator-hosts-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    private func make(_ directory: URL, secrets: any SecretStore) -> HostRegistry {
        HostRegistry(file: directory.appending(path: "hosts.json"), secrets: secrets)
    }

    private func cleanup(_ directory: URL) {
        _ = try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        try? FileManager.default.removeItem(at: directory)
    }

    private func writeFile(_ directory: URL, _ json: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(json.utf8).write(to: directory.appending(path: "hosts.json"))
    }

    // MARK: Headers

    @Test func setHeadersAddsReplacesAndClears() throws {
        let directory = makeDirectory()
        defer { cleanup(directory) }
        let secrets = InMemorySecretStore()
        let registry = make(directory, secrets: secrets)
        let host = try registry.add(name: "A", url: url)
        #expect(secrets.accounts.isEmpty)

        try registry.setHeaders(host.id, headers: ["CF-Access-Client-Id": "one"])
        #expect(registry.host(host.id)?.hasHeaderSecrets == true)
        #expect(try registry.headers(for: host.id) == ["CF-Access-Client-Id": "one"])
        #expect(make(directory, secrets: secrets).host(host.id)?.hasHeaderSecrets == true)

        try registry.setHeaders(host.id, headers: ["CF-Access-Client-Id": "two", "CF-Access-Client-Secret": "s"])
        #expect(try registry.headers(for: host.id) == ["CF-Access-Client-Id": "two", "CF-Access-Client-Secret": "s"])

        try registry.setHeaders(host.id, headers: nil)
        #expect(registry.host(host.id)?.hasHeaderSecrets == false)
        #expect(try registry.headers(for: host.id) == [:])
        #expect(secrets.accounts.isEmpty)
        #expect(make(directory, secrets: secrets).host(host.id)?.hasHeaderSecrets == false)

        try registry.setHeaders(host.id, headers: ["X-Token": "t"])
        try registry.setHeaders(host.id, headers: [:])
        #expect(registry.host(host.id)?.hasHeaderSecrets == false)
        #expect(secrets.accounts.isEmpty)
    }

    @Test func setHeadersValidatesLikeAdd() throws {
        let directory = makeDirectory()
        defer { cleanup(directory) }
        let secrets = InMemorySecretStore()
        let registry = make(directory, secrets: secrets)
        let host = try registry.add(name: "A", url: url, headers: ["X-Token": "t"])
        #expect(throws: HostRegistryError.invalidHeader) { try registry.setHeaders(host.id, headers: ["X-Token": "a\r\nInjected: 1"]) }
        #expect(throws: HostRegistryError.invalidHeader) { try registry.setHeaders(host.id, headers: ["Bad Name": "v"]) }
        #expect(try registry.headers(for: host.id) == ["X-Token": "t"])
        #expect(throws: HostRegistryError.unknownHost) { try registry.setHeaders("h-00000000", headers: ["X-Token": "t"]) }
    }

    @Test func aFailedSaveRestoresTheHeadersAsTheyWere() throws {
        let directory = makeDirectory()
        defer { cleanup(directory) }
        let secrets = InMemorySecretStore()
        let registry = make(directory, secrets: secrets)
        let with = try registry.add(name: "A", url: url, headers: ["X-Token": "old"])
        let without = try registry.add(name: "B", url: other)
        let before = registry.hosts
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)

        #expect(throws: (any Error).self) { try registry.setHeaders(with.id, headers: ["X-Token": "new"]) }
        #expect(throws: (any Error).self) { try registry.setHeaders(with.id, headers: nil) }
        #expect(throws: (any Error).self) { try registry.setHeaders(without.id, headers: ["X-Token": "t"]) }
        #expect(registry.hosts == before)
        #expect(try registry.headers(for: with.id) == ["X-Token": "old"])
        #expect(try secrets.get("headers.\(without.id)") == nil)
    }

    @Test func readOnlyRefusesHeaderAndCombinedChanges() throws {
        let directory = makeDirectory()
        defer { cleanup(directory) }
        let json = #"{"version":99,"hosts":[{"id":"h-00000001","name":"N","url":"ws://a:1"}]}"#
        try writeFile(directory, json)
        let registry = make(directory, secrets: InMemorySecretStore())
        #expect(throws: HostRegistryError.readOnly) { try registry.setHeaders("h-00000001", headers: ["X-Token": "t"]) }
        #expect(throws: HostRegistryError.readOnly) { try registry.update("h-00000001", name: "M") }
        #expect(String(decoding: try Data(contentsOf: directory.appending(path: "hosts.json")), as: UTF8.self) == json)
    }

    // MARK: Combined update

    @Test func anUpdateIsAllOrNothing() throws {
        let directory = makeDirectory()
        defer { cleanup(directory) }
        let secrets = InMemorySecretStore()
        let registry = make(directory, secrets: secrets)
        let a = try registry.add(name: "A", url: url)
        _ = try registry.add(name: "B", url: other)
        let before = registry.hosts

        // A good name with a taken URL: the name isn't saved either.
        #expect(throws: HostRegistryError.duplicateURL) { try registry.update(a.id, name: "Renamed", url: other) }
        #expect(throws: HostRegistryError.invalidName) { try registry.update(a.id, name: " ", url: URL(string: "wss://new.example.com")!) }
        #expect(throws: HostRegistryError.invalidURL) { try registry.update(a.id, name: "Renamed", url: URL(string: "https://x.example.com")!) }
        #expect(throws: HostRegistryError.invalidHeader) { try registry.update(a.id, name: "Renamed", headers: ["Bad Name": "v"]) }
        #expect(registry.hosts == before)
        #expect(make(directory, secrets: secrets).hosts == before)
        #expect(secrets.accounts.isEmpty)

        let moved = URL(string: "wss://new.example.com/p")!
        try registry.update(a.id, name: "Renamed", url: moved, headers: ["X-Token": "t"])
        let reloaded = make(directory, secrets: secrets).host(a.id)
        #expect(reloaded?.name == "Renamed")
        #expect(reloaded?.url == moved)
        #expect(reloaded?.hasHeaderSecrets == true)
        #expect(throws: HostRegistryError.unknownHost) { try registry.update("h-00000000", name: "x") }
    }

    // MARK: Names

    @Test func namesWithControlOrBidiCharactersAreRefused() throws {
        let directory = makeDirectory()
        defer { cleanup(directory) }
        let registry = make(directory, secrets: InMemorySecretStore())
        #expect(throws: HostRegistryError.invalidName) { try registry.add(name: "A\u{7}", url: url) }
        #expect(throws: HostRegistryError.invalidName) { try registry.add(name: "\u{202E}oiduts", url: url) }
        // Line/paragraph separators and invisible format characters (#533).
        for hostile in ["Stu\u{2028}dio", "Stu\u{2029}dio", "Stu\u{200B}dio", "\u{FEFF}Studio", "Studio\u{E0041}", "S\u{200D}tudio"] {
            #expect(throws: HostRegistryError.invalidName) { try registry.add(name: hostile, url: url) }
        }
        let host = try registry.add(name: "🧑‍💻 Studio", url: url)
        #expect(host.name == "🧑‍💻 Studio")
        #expect(throws: HostRegistryError.invalidName) { try registry.rename(host.id, name: "B\u{0}") }
        #expect(registry.host(host.id)?.name == "🧑‍💻 Studio")
    }

    @Test func anInvalidNameOnDiskFallsBackToTheURLsHost() throws {
        let directory = makeDirectory()
        defer { cleanup(directory) }
        let json = #"""
        {"version":1,"hosts":[
          {"id":"h-00000001","name":"","url":"ws://one.example.com:1"},
          {"id":"h-00000002","name":"Bell\u0007","url":"wss://two.example.com/p"},
          {"id":"h-00000003","name":"‮evil","url":"ws://three.example.com"},
          {"id":"h-00000004","name":"  Studio ","url":"ws://four.example.com"}
        ]}
        """#
        try writeFile(directory, json)
        let registry = make(directory, secrets: InMemorySecretStore())
        #expect(registry.hosts.map(\.name) == ["one.example.com", "two.example.com", "three.example.com", "Studio"])
        #expect(registry.loadProblem == nil)
    }
}
