import Foundation
import Testing
@testable import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct PortForwardSettingsTests {
    @Test func defaultsDifferPerBuild() {
        #expect(PortForwardSettings.defaults(debug: false).sameLocalPort)
        #expect(!PortForwardSettings.defaults(debug: true).sameLocalPort)
        #expect(PortForwardSettings.defaults(debug: false).fallback == nil)
        #expect(PortForwardSettings.defaults(debug: true).fallback == 49200...49299)
        #expect(PortForwardSettings.defaults(debug: true).autoForward)
    }

    @Test func parsesPortsAndRanges() {
        let set = PortSet(parsing: "22, 5000-5100 8080")
        #expect(set.contains(22) && set.contains(5000) && set.contains(5100) && set.contains(8080))
        #expect(!set.contains(23) && !set.contains(5101))
    }

    @Test(arguments: ["", "abc", "0", "70000", "-", "1-", "a-b", "5-x", "22abc", "+22", "1e3", "٢٢"])
    func hostileDeniedTextIsDroppedNotThrown(_ text: String) {
        #expect(PortSet(parsing: text).isEmpty)
    }

    @Test func junkTokensAreDroppedAroundValidOnes() {
        let set = PortSet(parsing: "22, junk, 0, 80 70000 9-x 443")
        #expect(set.contains(22) && set.contains(80) && set.contains(443))
        #expect(set.ranges.count == 3)
    }

    @Test func reversedRangeIsNormalisedAndClamped() {
        #expect(PortSet(parsing: "5100-5000").contains(5050))
        #expect(PortSet(parsing: "60000-99999").contains(65535))
        #expect(PortSet(parsing: "0-10").contains(1))
        #expect(!PortSet(parsing: "0-10").contains(11))
    }

    @Test func rangeCountIsCapped() {
        let text = (0..<100).map { "\($0 * 10 + 1000)" }.joined(separator: ",")
        #expect(PortSet(parsing: text).ranges.count == 64)
    }

    @Test func fallbackParsing() {
        #expect(PortForwardSettings.parseFallback("49200-49299") == 49200...49299)
        #expect(PortForwardSettings.parseFallback("49299-49200") == 49200...49299)
        #expect(PortForwardSettings.parseFallback("80-90") == nil)
        #expect(PortForwardSettings.parseFallback("500-2000") == 1024...2000)
        #expect(PortForwardSettings.parseFallback("junk") == nil)
    }

    @Test func fallbackSingleValueAndEdgeJunk() {
        #expect(PortForwardSettings.parseFallback("8080") == 8080...8080)
        #expect(PortForwardSettings.parseFallback("  49200-49299  ") == 49200...49299)
        #expect(PortForwardSettings.parseFallback("") == nil)
        #expect(PortForwardSettings.parseFallback("1-") == nil)
        #expect(PortForwardSettings.parseFallback("49200-49299-50000") == nil)
        #expect(PortForwardSettings.parseFallback("70000-80000") == nil)
    }

    @Test func loadReadsStoredValuesAndFallsBackToDefaults() throws {
        let suite = "PortForwardSettingsTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(PortForwardSettings.load(defaults, environment: [:], debug: false) == .defaults(debug: false))
        defaults.set(false, forKey: PortForwardSettings.Key.samePort)
        defaults.set("22", forKey: PortForwardSettings.Key.denied)
        defaults.set("", forKey: PortForwardSettings.Key.fallback)
        let loaded = PortForwardSettings.load(defaults, environment: [:], debug: true)
        #expect(!loaded.sameLocalPort && loaded.denied.contains(22) && loaded.fallback == nil)
        defaults.set("junk", forKey: PortForwardSettings.Key.fallback)
        #expect(PortForwardSettings.load(defaults, environment: [:], debug: true).fallback == 49200...49299)
        defaults.set(7, forKey: PortForwardSettings.Key.auto) // wrong type
        #expect(PortForwardSettings.load(defaults, environment: [:], debug: true).autoForward)
    }

    @Test func wrongTypedStoredValuesFallBackToBuildDefaults() throws {
        let suite = "PortForwardSettingsTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("1", forKey: PortForwardSettings.Key.samePort) // string, not a Bool
        defaults.set(22, forKey: PortForwardSettings.Key.denied) // number, not text
        defaults.set(["49200-49299"], forKey: PortForwardSettings.Key.fallback) // array, not text
        defaults.set(false, forKey: PortForwardSettings.Key.auto)
        let loaded = PortForwardSettings.load(defaults, environment: [:], debug: true)
        #expect(!loaded.sameLocalPort)
        #expect(loaded.denied.isEmpty)
        #expect(loaded.fallback == 49200...49299)
        #expect(!loaded.autoForward) // a real stored Bool wins over the default
    }

    @Test func envOverridesOnlyInDebug() throws {
        let suite = "PortForwardSettingsTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let env = ["PERCOLATOR_PORT_FORWARD_SAME_PORT": "1", "PERCOLATOR_PORT_FORWARD_FALLBACK_RANGE": "50000-50010"]
        let debug = PortForwardSettings.load(defaults, environment: env, debug: true)
        #expect(debug.sameLocalPort && debug.fallback == 50000...50010)
        #expect(PortForwardSettings.load(defaults, environment: env, debug: false) == .defaults(debug: false))
    }

    @Test func unparseableEnvOverridesAreIgnored() throws {
        let suite = "PortForwardSettingsTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let env = ["PERCOLATOR_PORT_FORWARD_SAME_PORT": "yes", "PERCOLATOR_PORT_FORWARD_FALLBACK_RANGE": "junk"]
        #expect(PortForwardSettings.load(defaults, environment: env, debug: true) == .defaults(debug: true))
    }
}
