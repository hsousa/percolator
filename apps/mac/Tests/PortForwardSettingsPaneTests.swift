import Foundation
import PercolatorClient
import Testing

@testable import Percolator_Dev

@Suite(.timeLimit(.minutes(1))) struct PortForwardSettingsPaneTests {
    private typealias Key = PortForwardSettings.Key

    private func withDefaults(debug: Bool = true, _ body: (PortForwardSettingsPaneModel, UserDefaults) -> Void) {
        let name = "PortForwardSettingsPaneTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        body(PortForwardSettingsPaneModel(defaults: defaults, debug: debug), defaults)
    }

    @Test func absentKeysShowTheDebugDefaults() {
        withDefaults(debug: true) { model, _ in
            #expect(model.samePort == false)
            #expect(model.autoForward == true)
            #expect(model.deniedText == "")
            #expect(model.fallbackText == "49200-49299")
        }
    }

    @Test func absentKeysShowTheReleaseDefaults() {
        withDefaults(debug: false) { model, _ in
            #expect(model.samePort == true)
            #expect(model.autoForward == true)
            #expect(model.deniedText == "")
            #expect(model.fallbackText == "")
        }
    }

    @Test func storedTogglesWin() {
        withDefaults(debug: true) { model, _ in
            model.setSamePort(true)
            model.setAutoForward(false)
            #expect(model.samePort == true)
            #expect(model.autoForward == false)
        }
    }

    @Test func wrongTypedStoredValuesShowDefaults() {
        withDefaults(debug: true) { model, defaults in
            defaults.set("yes", forKey: Key.samePort)
            defaults.set(1, forKey: Key.auto)
            defaults.set(5, forKey: Key.denied)
            defaults.set(true, forKey: Key.fallback)
            #expect(model.samePort == false)
            #expect(model.autoForward == true)
            #expect(model.deniedText == "")
            #expect(model.fallbackText == "49200-49299")
        }
    }

    @Test func junkStoredTextIsShownAsStored() {
        withDefaults { model, defaults in
            defaults.set("not ports", forKey: Key.denied)
            defaults.set("zzz", forKey: Key.fallback)
            #expect(model.deniedText == "not ports")
            #expect(model.fallbackText == "zzz")
        }
    }

    @Test func aValidFallbackIsStoredTrimmed() {
        withDefaults { model, defaults in
            #expect(model.commitFallback("  50000-50100  ") == .stored)
            #expect(defaults.string(forKey: Key.fallback) == "50000-50100")
            #expect(model.fallbackText == "50000-50100")
        }
    }

    @Test func anInvalidFallbackIsNotStoredAndTheOldValueStays() {
        withDefaults { model, defaults in
            #expect(model.commitFallback("50000-50100") == .stored)
            #expect(model.commitFallback("abc") == .invalid)
            #expect(model.commitFallback("1-1000") == .invalid)
            #expect(model.commitFallback("5000 6000") == .invalid)
            #expect(defaults.string(forKey: Key.fallback) == "50000-50100")
            #expect(model.fallbackText == "50000-50100")
        }
    }

    @Test func aFirstInvalidFallbackStoresNothing() {
        withDefaults { model, defaults in
            #expect(model.commitFallback("nope") == .invalid)
            #expect(defaults.object(forKey: Key.fallback) == nil)
            #expect(model.fallbackText == "49200-49299")
        }
    }

    @Test func anEmptyFallbackStoresEmptyMeaningAnyPort() {
        withDefaults(debug: true) { model, defaults in
            #expect(model.commitFallback("") == .stored)
            #expect(defaults.string(forKey: Key.fallback) == "")
            #expect(model.fallbackText == "")
            #expect(PortForwardSettings.load(defaults, environment: [:], debug: true).fallback == nil)
        }
    }

    @Test func aWhitespaceOnlyFallbackIsTrimmedToEmpty() {
        withDefaults { model, defaults in
            #expect(model.commitFallback("   \t ") == .stored)
            #expect(defaults.string(forKey: Key.fallback) == "")
        }
    }

    @Test func deniedTextIsTrimmedAndRoundTrips() {
        withDefaults { model, defaults in
            model.commitDenied("  22, 5000-5100 ")
            #expect(defaults.string(forKey: Key.denied) == "22, 5000-5100")
            #expect(model.deniedText == "22, 5000-5100")
            #expect(PortForwardSettings.load(defaults, environment: [:], debug: true).denied.contains(5050))
        }
    }

    @Test func deniedWhitespaceOnlyStoresEmpty() {
        withDefaults { model, defaults in
            model.commitDenied("   ")
            #expect(defaults.string(forKey: Key.denied) == "")
        }
    }

    @Test func restoreRemovesTheFourKeysAndShowsDefaults() {
        withDefaults(debug: true) { model, defaults in
            model.setSamePort(true)
            model.setAutoForward(false)
            model.commitDenied("22")
            model.commitFallback("")
            model.restoreDefaults()
            for key in [Key.samePort, Key.auto, Key.denied, Key.fallback] {
                #expect(defaults.object(forKey: key) == nil)
            }
            #expect(model.samePort == false)
            #expect(model.autoForward == true)
            #expect(model.fallbackText == "49200-49299")
        }
    }

    @Test func toggleChoicesRoundTripThroughLoad() {
        withDefaults(debug: true) { model, defaults in
            model.setSamePort(true)
            model.setAutoForward(false)
            let loaded = PortForwardSettings.load(defaults, environment: [:], debug: true)
            #expect(loaded.sameLocalPort == true)
            #expect(loaded.autoForward == false)
            model.setSamePort(false)
            model.setAutoForward(true)
            let again = PortForwardSettings.load(defaults, environment: [:], debug: true)
            #expect(again.sameLocalPort == false)
            #expect(again.autoForward == true)
        }
    }

    @Test func aValidFallbackRoundTripsThroughLoad() {
        withDefaults(debug: true) { model, defaults in
            #expect(model.commitFallback("50000-50010") == .stored)
            #expect(PortForwardSettings.load(defaults, environment: [:], debug: true).fallback == 50000...50010)
        }
    }

    @Test func shownTogglesMatchLoadForEveryStoredShape() {
        let stored: [Any?] = [nil, true, false, "yes", 1, 0]
        for debug in [true, false] {
            for value in stored {
                for key in [Key.samePort, Key.auto] {
                    withDefaults(debug: debug) { model, defaults in
                        if let value { defaults.set(value, forKey: key) }
                        let loaded = PortForwardSettings.load(defaults, environment: [:], debug: debug)
                        #expect(model.samePort == loaded.sameLocalPort, "debug \(debug), \(key) = \(String(describing: value))")
                        #expect(model.autoForward == loaded.autoForward, "debug \(debug), \(key) = \(String(describing: value))")
                    }
                }
            }
        }
    }

    @Test func anInvalidCommitSetsTheRejectedTextAndTheRevertDoesNotClearIt() {
        var state = FallbackErrorState()
        state.reject("abc", revertedTo: "49200-49299")
        #expect(state.isShown)
        #expect(state.rejected == "abc")
        state.edited(to: "49200-49299")
        #expect(state.isShown)
    }

    @Test func editingAwayClearsTheError() {
        var state = FallbackErrorState()
        state.reject("abc", revertedTo: "49200-49299")
        state.edited(to: "49200-4929")
        #expect(!state.isShown)
        #expect(state.rejected == nil)
    }

    @Test func retypingTheStoredValueAfterEditingAwayStaysClear() {
        var state = FallbackErrorState()
        state.reject("abc", revertedTo: "49200-49299")
        state.edited(to: "")
        state.edited(to: "49200-49299")
        #expect(!state.isShown)
    }

    @Test func returnThenBlurKeepsTheError() {
        var state = FallbackErrorState()
        state.reject("abc", revertedTo: "49200-49299")
        // The blur's commit sees the reverted text unchanged: the view skips it, and a repeat change event is a no-op.
        state.edited(to: "49200-49299")
        state.edited(to: "49200-49299")
        #expect(state.isShown)
        #expect(state.rejected == "abc")
    }

    @Test func reappearingResetsTheError() {
        var state = FallbackErrorState()
        state.reject("abc", revertedTo: "49200-49299")
        state.reset()
        #expect(!state.isShown)
        #expect(state == FallbackErrorState())
    }

    @Test func restoreLeavesOtherKeysAlone() {
        withDefaults { model, defaults in
            defaults.set("x", forKey: "linkOpenMode")
            model.restoreDefaults()
            #expect(defaults.string(forKey: "linkOpenMode") == "x")
        }
    }
}
