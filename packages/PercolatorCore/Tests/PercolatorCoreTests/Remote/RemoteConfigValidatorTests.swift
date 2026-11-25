import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct RemoteConfigValidatorTests {
    private let base = ResolvedRemote(enabled: false, bind: ["127.0.0.1"], port: 7777, invitationOnly: false)

    private func resolve(_ params: RemoteConfigureParams) throws -> ResolvedRemote {
        try RemoteConfigValidator.resolve(params, over: base)
    }

    private func expectInvalid(_ params: RemoteConfigureParams, sourceLocation: SourceLocation = #_sourceLocation) {
        do {
            _ = try resolve(params)
            Issue.record("expected invalidRequest", sourceLocation: sourceLocation)
        } catch let error as ProtocolError {
            #expect(error.code == .invalidRequest, sourceLocation: sourceLocation)
        } catch {
            Issue.record("wrong error \(error)", sourceLocation: sourceLocation)
        }
    }

    @Test func omittedFieldsKeepCurrent() throws {
        #expect(try resolve(RemoteConfigureParams()) == base)
        let changed = try resolve(RemoteConfigureParams(enabled: true))
        #expect(changed == ResolvedRemote(enabled: true, bind: ["127.0.0.1"], port: 7777, invitationOnly: false))
        #expect(try resolve(RemoteConfigureParams(port: 9000, invitationOnly: true)).port == 9000)
    }

    @Test func acceptsAndNormalisesIPLiterals() throws {
        let result = try resolve(RemoteConfigureParams(bind: ["127.0.0.1", "::1", "[::1]", "192.168.1.5"]))
        #expect(result.bind == ["127.0.0.1", "::1", "192.168.1.5"])
    }

    @Test(arguments: ["example.com", "fe80::1%en0", "999.1.1.1", "", "[", "1.2.3", "localhost", " 127.0.0.1", "1.2.3.4:80", "127.0.0.1\n"])
    func rejectsHostileBindStrings(_ entry: String) {
        expectInvalid(RemoteConfigureParams(bind: [entry]))
    }

    @Test func rejectsPortZero() {
        expectInvalid(RemoteConfigureParams(port: 0))
    }

    @Test(arguments: ["0.0.0.0", "::", "[::]", "::ffff:0.0.0.0", "::ffff:0:0", "[::FFFF:0:0]"])
    func wildcardNeedsAllInterfaces(_ address: String) throws {
        #expect(RemoteConfigValidator.isWildcard(address))
        expectInvalid(RemoteConfigureParams(bind: [address]))
        expectInvalid(RemoteConfigureParams(bind: [address], allInterfaces: false))
        let result = try resolve(RemoteConfigureParams(bind: [address], allInterfaces: true))
        try #require(result.bind.count == 1)
        #expect(RemoteConfigValidator.isWildcard(result.bind[0]))
    }

    @Test func nonWildcardsAreNotWildcards() {
        #expect(!RemoteConfigValidator.isWildcard("127.0.0.1"))
        #expect(!RemoteConfigValidator.isWildcard("::1"))
        #expect(!RemoteConfigValidator.isWildcard("::ffff:127.0.0.1"))
    }

    @Test func existingWildcardNeedsNoConfirmationWhenBindOmitted() throws {
        let wide = ResolvedRemote(enabled: false, bind: ["0.0.0.0"], port: 7777, invitationOnly: false)
        #expect(try RemoteConfigValidator.resolve(RemoteConfigureParams(port: 8000), over: wide).bind == ["0.0.0.0"])
    }

    @Test func enablingWithEmptyBindIsRefused() throws {
        expectInvalid(RemoteConfigureParams(enabled: true, bind: []))
        let empty = ResolvedRemote(enabled: false, bind: [], port: 7777, invitationOnly: false)
        #expect(throws: ProtocolError.self) { try RemoteConfigValidator.resolve(RemoteConfigureParams(enabled: true), over: empty) }
        #expect(try RemoteConfigValidator.resolve(RemoteConfigureParams(bind: []), over: empty).bind.isEmpty)
    }

    @Test func enablingAWildcardBindNeedsAllInterfaces() throws {
        let wide = ResolvedRemote(enabled: false, bind: ["0.0.0.0"], port: 7777, invitationOnly: false)
        #expect(throws: ProtocolError.self) { try RemoteConfigValidator.resolve(RemoteConfigureParams(enabled: true), over: wide) }
        let on = try RemoteConfigValidator.resolve(RemoteConfigureParams(enabled: true, allInterfaces: true), over: wide)
        #expect(on.enabled && on.bind == ["0.0.0.0"])
        let alreadyOn = ResolvedRemote(enabled: true, bind: ["0.0.0.0"], port: 7777, invitationOnly: false)
        #expect(try RemoteConfigValidator.resolve(RemoteConfigureParams(port: 8000), over: alreadyOn).port == 8000)
        #expect(try RemoteConfigValidator.resolve(RemoteConfigureParams(invitationOnly: true), over: alreadyOn).invitationOnly)
    }

    @Test func bracketedIPv4IsRefused() {
        expectInvalid(RemoteConfigureParams(bind: ["[127.0.0.1]"]))
    }

    @Test func removesDuplicates() throws {
        let result = try resolve(RemoteConfigureParams(bind: ["::1", "127.0.0.1", "[::1]", "127.0.0.1"]))
        #expect(result.bind == ["::1", "127.0.0.1"])
    }

    // MARK: Allowed networks (#967)

    private let empty = ResolvedRemote(enabled: false, bind: [], port: 7777, invitationOnly: false)

    @Test func networksAreCanonicalAndDeduplicated() throws {
        let result = try resolve(RemoteConfigureParams(networks: ["10.6.10.7/24", "tailscale", "10.6.10.0/24", "2001:DB8::1/64"]))
        #expect(result.networks == ["10.6.10.0/24", "tailscale", "2001:db8::/64"])
        #expect(try resolve(RemoteConfigureParams(networks: [])).networks.isEmpty)
        #expect(try resolve(RemoteConfigureParams(port: 9000)).networks == base.networks)
    }

    @Test(arguments: ["0.0.0.0/0", "::/0", "Tailscale", "10.0.0.0", "10.0.0.0/33", "lan", "", "fe80::1%en0/64"])
    func refusesWhatIsNotANetwork(_ entry: String) {
        expectInvalid(RemoteConfigureParams(networks: [entry]))
    }

    @Test func enablingWithOnlyNetworksIsAllowed() throws {
        let on = try RemoteConfigValidator.resolve(RemoteConfigureParams(enabled: true, networks: ["tailscale"]), over: empty)
        #expect(on.enabled && on.bind.isEmpty && on.networks == ["tailscale"])
        #expect(throws: ProtocolError.self) {
            try RemoteConfigValidator.resolve(RemoteConfigureParams(enabled: true, networks: []), over: empty)
        }
    }

    /// First enable with nothing configured: the defaults (Tailscale + the current LANs), never all interfaces.
    @Test func enablingWithNothingConfiguredTakesTheDefaultNetworks() throws {
        let defaults = ["tailscale", "192.168.1.0/24"]
        let on = try RemoteConfigValidator.resolve(RemoteConfigureParams(enabled: true), over: empty, defaultNetworks: defaults)
        #expect(on.enabled && on.networks == defaults && on.bind.isEmpty)
        // Something configured, or chosen in the same request: no defaults.
        let configured = try RemoteConfigValidator.resolve(RemoteConfigureParams(enabled: true), over: base, defaultNetworks: defaults)
        #expect(configured.networks.isEmpty && configured.bind == ["127.0.0.1"])
        let chosen = try RemoteConfigValidator.resolve(
            RemoteConfigureParams(enabled: true, networks: ["10.0.0.0/8"]), over: empty, defaultNetworks: defaults
        )
        #expect(chosen.networks == ["10.0.0.0/8"])
        #expect(throws: ProtocolError.self) {
            try RemoteConfigValidator.resolve(RemoteConfigureParams(enabled: true, bind: []), over: empty, defaultNetworks: defaults)
        }
        // Turning off, or a change that doesn't enable, never adds them.
        #expect(try RemoteConfigValidator.resolve(RemoteConfigureParams(port: 9000), over: empty, defaultNetworks: defaults).networks.isEmpty)
        #expect(throws: ProtocolError.self) {
            try RemoteConfigValidator.resolve(RemoteConfigureParams(enabled: true), over: empty, defaultNetworks: [])
        }
    }

    @Test func clearingTheLastNetworkWhileOnIsRefused() {
        let on = ResolvedRemote(enabled: true, bind: [], port: 7777, invitationOnly: false, networks: ["tailscale"])
        #expect(throws: ProtocolError.self) { try RemoteConfigValidator.resolve(RemoteConfigureParams(networks: []), over: on) }
    }
}
