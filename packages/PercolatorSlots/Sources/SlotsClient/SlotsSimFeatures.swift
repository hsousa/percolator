import Foundation

/// App features -> the slimmed service ids they need (#1365): an agent asks for `push`, not `connectivity.push`. Lives
/// next to the service table (`SlotsSimServices.table`) so the two change together; `SimFeaturesTests` pins every id.
/// Each row was checked on a slimmed iPhone simulator (`docs/internals/simulators.md` Feature table); a row nobody
/// checked doesn't go in.
extension SlotsSimServices {
    public struct Feature: Sendable, Equatable {
        /// Lowercase letters and `-`, unique.
        public var id: String
        public var name: String
        /// Service ids (groups or subgroups) that must all run; empty = nothing slimmed serves it (always supported).
        public var services: [String]
        /// Entitlement keys (a key ending in `-` is a prefix) that say an app uses it: they turn its services on by default
        /// (ADR 0059) unless `suggestOnly`.
        public var entitlements: [String]
        /// Its entitlements only suggest its services: common, and rarely needed in a simulator.
        public var suggestOnly: Bool
        /// For an always-supported feature: the launchd labels that serve it, which the table must never list.
        public var unslimmedLabels: [String]

        public init(
            id: String, name: String, services: [String], entitlements: [String] = [], suggestOnly: Bool = false,
            unslimmedLabels: [String] = []
        ) {
            self.id = id
            self.name = name
            self.services = services
            self.entitlements = entitlements
            self.suggestOnly = suggestOnly
            self.unslimmedLabels = unslimmedLabels
        }
    }

    public static var featureIDs: [String] { features.map(\.id) }

    public static func feature(_ id: String) -> Feature? { features.first { $0.id == id } }

    /// The ids `feature` needs that `off` lists, in the feature's order: keeping them makes it work; empty = supported.
    public static func missing(_ feature: Feature, off: [String]) -> [String] {
        let off = Set(off)
        return feature.services.filter(off.contains)
    }

    // MARK: table

    public static let features: [Feature] = [
        Feature(
            id: "push", name: "Remote notifications from APNs (simctl push works without it)", services: ["connectivity.push"],
            entitlements: ["aps-environment"], suggestOnly: true),
        Feature(id: "storekit", name: "In-app purchases and StoreKit testing", services: ["storekit"]),
        Feature(
            id: "healthkit", name: "HealthKit and SensorKit", services: ["health"],
            entitlements: ["com.apple.developer.healthkit", "com.apple.developer.sensorkit.reader.allow"]),
        Feature(id: "homekit", name: "HomeKit", services: ["health.home"], entitlements: ["com.apple.developer.homekit"]),
        Feature(id: "contacts", name: "Contacts (CNContactStore)", services: ["pim.contacts"], entitlements: ["com.apple.developer.contacts.notes"]),
        Feature(id: "calendar", name: "EventKit calendars", services: ["pim.calendar"]),
        // Reminders reach calaccessd too: without it EventKit reports no access and no reminder lists.
        Feature(id: "reminders", name: "EventKit reminders", services: ["pim.reminders", "pim.calendar"]),
        Feature(id: "corespotlight", name: "Core Spotlight indexing and queries", services: ["spotlight.index"]),
        Feature(
            id: "cloudkit", name: "CloudKit and iCloud key-value storage", services: ["icloud.cloudkit"],
            entitlements: [
                "com.apple.developer.icloud-services", "com.apple.developer.icloud-container-identifiers",
                "com.apple.developer.ubiquity-kvstore-identifier",
            ]),
        Feature(
            id: "icloud-drive", name: "iCloud Drive documents", services: ["icloud.drive"],
            entitlements: ["com.apple.developer.ubiquity-container-identifiers"]),
        Feature(id: "siri", name: "SiriKit and speech", services: ["siri"], entitlements: ["com.apple.developer.siri"]),
        Feature(
            id: "foundation-models", name: "Foundation Models (on-device models)", services: ["siri.models"],
            entitlements: ["com.apple.developer.foundation-model-adapter"]),
        Feature(id: "gamecenter", name: "Game Center", services: ["apps.gamecenter"], entitlements: ["com.apple.developer.game-center"]),
        Feature(
            id: "wallet", name: "Wallet passes and Apple Pay", services: ["apps.wallet"],
            entitlements: ["com.apple.developer.in-app-payments", "com.apple.developer.pass-type-identifiers"]),
        Feature(
            id: "screentime", name: "Screen Time (FamilyControls, ManagedSettings, DeviceActivity)", services: ["family.screentime"],
            entitlements: ["com.apple.developer.family-controls"]),
        Feature(id: "widgets", name: "WidgetKit widgets and controls", services: ["widgets.widgetkit"]),
        Feature(id: "live-activities", name: "ActivityKit Live Activities", services: ["widgets.liveactivities"]),
        Feature(id: "mapkit", name: "MapKit maps and search", services: [], unslimmedLabels: ["com.apple.geod"]),
        Feature(id: "universal-links", name: "Universal links and associated domains", services: [], unslimmedLabels: ["com.apple.swcd"]),
        // The pickers run in their own view services, not a launchd job: they show contacts and photos with PIM and photo
        // analysis off (the photos grid took ~20 s to fill on a fresh device).
        Feature(id: "contacts-picker", name: "Contacts picker (CNContactPickerViewController)", services: []),
        Feature(id: "photos-picker", name: "Photos picker (PHPickerViewController)", services: []),
    ]
}
