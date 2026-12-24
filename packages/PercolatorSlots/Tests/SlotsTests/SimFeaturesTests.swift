import SlotsClient
import Testing

/// App features -> slimmed service ids (#1365): the table stays in step with the service table, and `missing` names what
/// to keep.
@Suite(.timeLimit(.minutes(1))) struct SimFeaturesTests {
    @Test func featureIDsAreUniqueAndAgentTypable() {
        let ids = SlotsSimServices.featureIDs
        #expect(!ids.isEmpty)
        #expect(Set(ids).count == ids.count)
        for id in ids {
            #expect(!id.isEmpty && id.utf8.allSatisfy { (0x61...0x7A).contains($0) || $0 == UInt8(ascii: "-") }, "\(id)")
        }
        #expect(SlotsSimServices.feature("push")?.services == ["connectivity.push"])
        #expect(SlotsSimServices.feature("connectivity.push") == nil)
    }

    @Test func everyFeatureNamesOnlyKnownServicesOnce() {
        for feature in SlotsSimServices.features {
            #expect(Set(feature.services).count == feature.services.count, "\(feature.id)")
            for id in feature.services { #expect(SlotsSimServices.isKnown(id), "\(feature.id) needs unknown \(id)") }
        }
    }

    @Test func alwaysSupportedFeaturesNameLabelsTheTableNeverDisables() {
        let labels = SlotsSimServices.allLabels
        for feature in SlotsSimServices.features {
            if feature.services.isEmpty {
                // A view service (the pickers) has no launchd label to pin.
                for label in feature.unslimmedLabels { #expect(!labels.contains(label), "\(feature.id): \(label) is slimmed now") }
            } else {
                #expect(feature.unslimmedLabels.isEmpty, "\(feature.id)")
            }
        }
    }

    @Test func eachEntitlementSuggestsOneFeature() {
        let keys = SlotsSimServices.features.flatMap(\.entitlements)
        #expect(Set(keys).count == keys.count)
        #expect(keys.contains("aps-environment"))
    }

    /// ADR 0059: every verified entitlement turns its services on but push (`simctl push` works without `apsd`).
    @Test func onlyPushsEntitlementIsASuggestion() {
        #expect(SlotsSimServices.features.filter(\.suggestOnly).map(\.id) == ["push"])
    }

    @Test func missingIsWhatTheOffListTakesFromTheFeature() throws {
        let push = try #require(SlotsSimServices.feature("push"))
        let defaults = SlotsSimServices.defaultOff
        #expect(SlotsSimServices.missing(push, off: defaults) == ["connectivity.push"])
        // Keeping the subgroup alone is enough, its group stays off.
        let kept = SlotsSimServices.offList(overrides: ["connectivity.push": true])
        #expect(kept.contains("connectivity") && SlotsSimServices.missing(push, off: kept).isEmpty)
        // Keeping the group keeps its subgroups.
        #expect(SlotsSimServices.missing(push, off: SlotsSimServices.offList(overrides: ["connectivity": true])).isEmpty)
        // Kept by default: StoreKit, even with its App Store subgroup off (ADR 0046).
        let storekit = try #require(SlotsSimServices.feature("storekit"))
        #expect(defaults.contains("storekit.appstore") && SlotsSimServices.missing(storekit, off: defaults).isEmpty)
        #expect(SlotsSimServices.missing(storekit, off: SlotsSimServices.offList(overrides: ["storekit": false])) == ["storekit"])
        let links = try #require(SlotsSimServices.feature("universal-links"))
        #expect(SlotsSimServices.missing(links, off: SlotsSimServices.ids).isEmpty)
        // Checked on a device: reminders need calaccessd as well as remindd.
        let reminders = try #require(SlotsSimServices.feature("reminders"))
        #expect(SlotsSimServices.missing(reminders, off: SlotsSimServices.offList(overrides: ["pim.reminders": true])) == ["pim.calendar"])
    }

    @Test func missingKeepsTheFeaturesOrder() {
        let feature = SlotsSimServices.Feature(id: "two", name: "Two", services: ["pim.calendar", "health"])
        #expect(SlotsSimServices.missing(feature, off: ["health", "pim", "pim.calendar"]) == ["pim.calendar", "health"])
        #expect(SlotsSimServices.missing(feature, off: ["health"]) == ["health"])
    }
}
