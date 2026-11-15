import Darwin
@testable import Slots
import Testing

@Suite(.timeLimit(.minutes(1)))
struct RunQoSTests {
    /// Opt-in: utility cost 1.4-2.5x throughput in the #686 benchmark (`docs/internals/xcslot.md` QoS data).
    @Test func defaultUnlessAsked() {
        #expect(RunQoS.decide(environment: [:], prioritized: false) == RunQoS.Decision(qos: .default, ignored: nil))
    }

    @Test(arguments: ["utility", " Utility ", "UTILITY"])
    func optIn(_ value: String) {
        #expect(RunQoS.decide(environment: ["XCSLOT_QOS": value], prioritized: false) == .init(qos: .utility, ignored: nil))
    }

    @Test(arguments: ["default", " Default\n", "DEFAULT"])
    func explicitDefault(_ value: String) {
        #expect(RunQoS.decide(environment: ["XCSLOT_QOS": value], prioritized: false) == .init(qos: .default, ignored: nil))
    }

    @Test func prioritizedKeepsDefault() {
        #expect(RunQoS.decide(environment: ["XCSLOT_QOS": "utility"], prioritized: true) == .init(qos: .default, ignored: nil))
    }

    /// Background is never an option (E-cores only on Apple silicon): an unknown value falls back to default, reported.
    /// `XCSLOT_QOS=${QOS:-}` in a wrapper: empty or blank means unset, no warning.
    @Test(arguments: ["", "  "])
    func blankIsUnset(_ value: String) {
        #expect(RunQoS.decide(environment: ["XCSLOT_QOS": value], prioritized: false) == .init(qos: .default, ignored: nil))
    }

    @Test(arguments: ["background", "fast"])
    func invalidFallsBackToDefault(_ value: String) {
        #expect(RunQoS.decide(environment: ["XCSLOT_QOS": value], prioritized: false) == .init(qos: .default, ignored: value))
        #expect(RunQoS.decide(environment: ["XCSLOT_QOS": value], prioritized: true) == .init(qos: .default, ignored: value))
    }

    @Test func warningNamesTheValue() {
        #expect(RunQoS.invalidWarning("fast") == "xcslot: ignoring invalid XCSLOT_QOS 'fast' (want utility or default), using default")
    }

    /// The clamp setter is private SPI looked up at runtime: fail loudly here if a macOS release drops it.
    @Test func utilitySetsTheClampAndTheMainThreadQoS() {
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        #expect(RunQoS.applyUtility(&attributes))
        var qos = QOS_CLASS_UNSPECIFIED
        posix_spawnattr_get_qos_class_np(&attributes, &qos)
        #expect(qos == QOS_CLASS_UTILITY)
    }
}
