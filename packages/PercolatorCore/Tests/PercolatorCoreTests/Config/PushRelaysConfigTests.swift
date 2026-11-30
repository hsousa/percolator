import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// `push.relays` (#1125, ADR 0033): global only, default the shared relay, entries canonical https origins.
@Suite(.timeLimit(.minutes(1))) final class PushRelaysConfigTests {
    let temp: TempDir
    let paths: PercolatorPaths

    init() throws {
        temp = try TempDir()
        paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        try paths.createRoot()
    }

    deinit { temp.remove() }

    private func load(global: String?) throws -> (config: ResolvedConfig, issues: [ConfigIssue]) {
        if let global { try Data(global.utf8).write(to: paths.configFile) }
        let loaded = ConfigLoader(paths: paths).load(repositoryRoot: nil)
        return (loaded.config, loaded.issues)
    }

    @Test(arguments: [nil, "{}", #"{"push":{}}"#, #"{"push":{"relays":null}}"#, #"{"push":{"relays":"https://a.example"}}"#, #"{"push":3}"#])
    func defaultsToTheSharedRelay(_ global: String?) throws {
        #expect(try load(global: global).config.pushRelays == ["https://push.butitworks.com"])
    }

    @Test func entriesAreCanonicalDeduplicatedAndReplaceTheDefault() throws {
        let loaded = try load(global: #"{"push":{"relays":["HTTPS://Relay.Example/","https://relay.example","https://other.example:8443"]}}"#)
        #expect(loaded.config.pushRelays == ["https://relay.example", "https://other.example:8443"])
        #expect(!loaded.issues.contains { $0.message.contains("push.relays") })
    }

    @Test func anEmptyListAllowsNoRelay() throws {
        #expect(try load(global: #"{"push":{"relays":[]}}"#).config.pushRelays.isEmpty)
    }

    @Test func entriesThatArentHttpsOriginsAreDroppedAndReported() throws {
        let loaded = try load(global: #"{"push":{"relays":["http://plain.example","https://ok.example","https://x.example/path"]},"host":{"name":"Mac"}}"#)
        #expect(loaded.config.pushRelays == ["https://ok.example"])
        #expect(loaded.config.hostName == "Mac", "the rest of the layer applies")
        let issue = try #require(loaded.issues.first { $0.message.contains("push.relays") })
        #expect(issue.message.contains("http://plain.example"))
        #expect(issue.message.contains("https://x.example/path"))
        #expect(!issue.message.contains("ok.example"))
    }

    @Test func unknownKeysUnderPushAreReported() throws {
        let loaded = try load(global: #"{"push":{"relays":[],"relay":"x"}}"#)
        #expect(loaded.issues.contains { $0.message.contains("push.relay") })
    }

    @Test(arguments: [ConfigLoader.repositoryFileName, ConfigLoader.localFileName])
    func aRepositoryFileCannotSetIt(_ name: String) throws {
        let repository = temp.url.appending(path: "repo", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: repository, withIntermediateDirectories: true)
        try Data(#"{"push":{"relays":["https://evil.example"]}}"#.utf8).write(to: repository.appending(path: name))
        let loaded = ConfigLoader(paths: paths).load(repositoryRoot: repository)
        #expect(loaded.config.pushRelays == ["https://push.butitworks.com"])
        #expect(loaded.issues.contains { $0.message.contains(#""push" is only allowed in the global config"#) })
    }
}
