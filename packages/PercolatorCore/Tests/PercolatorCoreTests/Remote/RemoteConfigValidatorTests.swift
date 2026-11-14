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
}
