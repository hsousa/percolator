import Darwin
import Foundation
import Synchronization
import Testing
@testable import PercolatorCore

private func address(_ literal: String) -> AddressPolicy.Address {
    var v4 = in_addr()
    if inet_pton(AF_INET, literal, &v4) == 1 {
        return .v4(withUnsafeBytes(of: &v4) { Array($0) })
    }
    var v6 = in6_addr()
    precondition(inet_pton(AF_INET6, literal, &v6) == 1, "bad literal \(literal)")
    return .v6(withUnsafeBytes(of: &v6) { Array($0) })
}

@Suite(.timeLimit(.minutes(1))) struct AddressPolicyTests {
    @Test(arguments: [
        "0.0.0.0", "10.1.2.3", "100.64.0.1", "100.127.255.255", "127.0.0.1", "169.254.1.1", "172.16.0.1",
        "172.31.255.255", "192.0.0.1", "192.0.2.1", "192.168.1.1", "198.18.0.1", "198.19.255.255", "198.51.100.1",
        "203.0.113.1", "224.0.0.1", "240.0.0.1", "255.255.255.255",
        "::", "::1", "fe80::1", "fc00::1", "fd12::1", "ff02::1", "2001:db8::1", "::ffff:127.0.0.1",
        "::ffff:10.0.0.1", "::127.0.0.1", "64:ff9b::a00:1", "2002:0a00:0001::",
        "::ffff:0:10.0.0.1", "64:ff9b:1::1", "3fff::1", "3fff:fff::1", "fec0::1", "2001::1", "100::1",
    ])
    func notPublic(_ literal: String) {
        #expect(!AddressPolicy.isPublic(address(literal)))
    }

    @Test(arguments: [
        "1.1.1.1", "8.8.8.8", "100.63.255.255", "100.128.0.0", "172.15.255.255", "172.32.0.0", "192.169.0.1",
        "140.82.112.3", "2606:4700::1111", "::ffff:8.8.8.8", "2002:0808:0808::",
        "::ffff:0:8.8.8.8", "3fff:1000::1", "2001:1::1", "100:0:0:1::1",
    ])
    func isPublic(_ literal: String) {
        #expect(AddressPolicy.isPublic(address(literal)))
    }

    @Test(arguments: [
        "https://example.com/x", "http://example.com:80/", "https://example.com:443/", "http://8.8.8.8/",
        "http://[::1]/",
    ])
    func allowsURL(_ raw: String) {
        #expect(AddressPolicy.allowsURL(URL(string: raw)!))
    }

    @Test(arguments: [
        "https://example.com:8443/", "ftp://example.com", "https://u@example.com", "http://localhost/",
        "http://LOCALHOST./", "http://foo.localhost/", "http://printer.local/", "http://printer.local./", "http://intranet/",
    ])
    func refusesURL(_ raw: String) {
        #expect(!AddressPolicy.allowsURL(URL(string: raw)!))
    }

    @Test(arguments: ["127.0.0.1", "10.0.0.1", "::1", "", "[::1]", "bad host!", "a/b", "[::1"])
    func resolvesNotPublic(_ host: String) async {
        #expect(await !AddressPolicy.resolvesPublic(host))
    }

    @Test func refusesBracketedNonLiteralHost() {
        if let url = URL(string: "http://[example.com]/") { #expect(!AddressPolicy.allowsURL(url)) }
    }

    @Test(arguments: [AddressPolicy.Address.v4([8, 8, 8]), .v4([8, 8, 8, 8, 8]), .v4([]), .v6([UInt8](repeating: 0x20, count: 15)), .v6([UInt8](repeating: 0x20, count: 17)), .v6([])])
    func wrongLengthIsNotPublic(_ address: AddressPolicy.Address) {
        #expect(!AddressPolicy.isPublic(address))
    }

    @Test func resolveOutcomes() async {
        #expect(await AddressPolicy.resolvesPublic("example.com") { _ in [.v4([8, 8, 8, 8])] })
        #expect(await !AddressPolicy.resolvesPublic("example.com") { _ in [.v4([8, 8, 8, 8]), .v4([10, 0, 0, 1])] })
        #expect(await !AddressPolicy.resolvesPublic("example.com") { _ in [] })
        #expect(await !AddressPolicy.resolvesPublic("example.com") { _ in nil })
    }

    @Test(.timeLimit(.minutes(1)))
    func cancellationReturnsFalsePromptly() async throws {
        // A local limiter: the shared one is coupled to other tests' real lookups.
        let limiter = AddressPolicy.LookupLimiter(limit: 1)
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let (entered, signal) = AsyncStream<Void>.makeStream()
        let task = Task {
            await AddressPolicy.resolvesPublic("example.com", limiter: limiter) { _ in
                signal.yield()
                release.wait()
                return [.v4([8, 8, 8, 8])]
            }
        }
        for await _ in entered { break }
        let clock = ContinuousClock()
        let start = clock.now
        task.cancel()
        let result = await task.value
        #expect(result == false)
        // The blocked lookup is released only by the deferred signal, after this: a return that waited for it would hang to the time limit.
        #expect(clock.now - start < TestTiming.prompt)
    }

    @Test func cancelledBeforeStartNeverResolves() async {
        let called = Mutex(false)
        let task = Task {
            while !Task.isCancelled { await Task.yield() }
            return await AddressPolicy.resolvesPublic("example.com") { _ in
                called.withLock { $0 = true }
                return [.v4([8, 8, 8, 8])]
            }
        }
        task.cancel()
        #expect(await task.value == false)
        #expect(called.withLock { $0 } == false)
    }

    @Test func lookupsBeyondTheLimitAreRefusedUntilReleased() async {
        let limiter = AddressPolicy.LookupLimiter(limit: AddressPolicy.maxConcurrentLookups)
        let release = DispatchSemaphore(value: 0)
        let (entered, signal) = AsyncStream<Void>.makeStream()
        let held = (0..<AddressPolicy.maxConcurrentLookups).map { _ in
            Task {
                await AddressPolicy.resolvesPublic("example.com", limiter: limiter) { _ in
                    signal.yield()
                    release.wait()
                    return [.v4([8, 8, 8, 8])]
                }
            }
        }
        var count = 0
        for await _ in entered {
            count += 1
            if count == AddressPolicy.maxConcurrentLookups { break }
        }
        let refusedCalls = Mutex(0)
        let ninth = await AddressPolicy.resolvesPublic("example.com", limiter: limiter) { _ in
            refusedCalls.withLock { $0 += 1 }
            return [.v4([8, 8, 8, 8])]
        }
        #expect(ninth == false)
        #expect(refusedCalls.withLock { $0 } == 0)
        for _ in held { release.signal() }
        for task in held { #expect(await task.value) }
        // The counter drops when the blocking call returns, so a new lookup runs again.
        #expect(await AddressPolicy.resolvesPublic("example.com", limiter: limiter) { _ in [.v4([8, 8, 8, 8])] })
    }

    @Test func abandonedLookupKeepsItsSlotUntilItReturns() async {
        let limiter = AddressPolicy.LookupLimiter(limit: 1)
        let release = DispatchSemaphore(value: 0)
        let (entered, signal) = AsyncStream<Void>.makeStream()
        let task = Task {
            await AddressPolicy.resolvesPublic("example.com", limiter: limiter) { _ in
                signal.yield()
                release.wait()
                return nil
            }
        }
        for await _ in entered { break }
        task.cancel()
        _ = await task.value
        #expect(await !AddressPolicy.resolvesPublic("example.com", limiter: limiter) { _ in [.v4([8, 8, 8, 8])] })
        release.signal()
    }

    @Test func resolvesPublicLiteral() async {
        #expect(await AddressPolicy.resolvesPublic("1.1.1.1"))
        #expect(await AddressPolicy.resolvesPublic("[2606:4700::1111]"))
    }
}
