import Foundation

/// The iOS background services a private simulator runs without (ADR 0045, #1321): groups and subgroups of launchd
/// labels, from the iOS 27 runtimes' `System/Library/{LaunchDaemons,LaunchAgents,LaunchAngels}`. A resolved set is a
/// list of off ids (`offList`); a label is disabled when an off id lists it and no kept id does. Labels CoreSimulator
/// writes itself (the paired-watch companion daemons) are never in the table.
public enum SlotsSimServices {
    public struct Subgroup: Sendable, Equatable {
        /// `<group>.<name>`.
        public var id: String
        public var name: String
        /// What stops working while it is off.
        public var effect: String
        public var labels: [String]
        /// Its own default; nil = its group's. Only a kept group's subgroup sets it (#1364: off inside a kept group).
        public var keptByDefault: Bool?

        public init(id: String, name: String, effect: String, labels: [String], keptByDefault: Bool? = nil) {
            self.id = id
            self.name = name
            self.effect = effect
            self.labels = labels
            self.keptByDefault = keptByDefault
        }
    }

    public struct Group: Sendable, Equatable {
        public var id: String
        public var name: String
        public var effect: String
        /// Measured saving with this group alone off (MB, 2 min after boot); nil = within the measurement's noise.
        public var memoryMB: Int?
        /// Kept running unless turned off.
        public var keptByDefault: Bool
        /// The group's own labels (its subgroups list theirs).
        public var labels: [String]
        public var subgroups: [Subgroup]
    }

    /// Every id, groups and subgroups, in table order.
    public static var ids: [String] { table.flatMap { [$0.id] + $0.subgroups.map(\.id) } }

    public static func isKnown(_ id: String) -> Bool { ids.contains(id) }

    /// The built-in set: every id of a group not kept by default, and the off-by-default subgroups of kept groups.
    public static var defaultOff: [String] { offList(overrides: [:]) }

    /// The off ids for per-id `overrides` (`true` = keep running, `false` = turn off) over the built-in defaults: a
    /// subgroup follows its own override, else its group's, else its own default, else the group's. Unknown ids are
    /// ignored.
    public static func offList(overrides: [String: Bool]) -> [String] {
        var off: [String] = []
        for group in table {
            let groupOverride = overrides[group.id]
            let groupOff = groupOverride.map { !$0 } ?? !group.keptByDefault
            if groupOff { off.append(group.id) }
            for subgroup in group.subgroups {
                let keep = overrides[subgroup.id] ?? groupOverride ?? subgroup.keptByDefault ?? !groupOff
                if !keep { off.append(subgroup.id) }
            }
        }
        return off
    }

    /// Labels an earlier table disabled that must now run: a device written then keeps them off until a write removes them
    /// (`SimServices.merged`). A label leaves the table only by moving here.
    public static let retiredLabels: Set<String> = ["com.apple.nanoregistryd", "com.apple.sleepd"]

    /// Every label the table knows.
    public static var allLabels: Set<String> { Set(table.flatMap { $0.labels + $0.subgroups.flatMap(\.labels) }) }

    /// The labels to disable for `off`: listed by an off id and by no kept id. Unknown ids (a newer writer's) are ignored.
    public static func disabledLabels(off: [String]) -> Set<String> {
        let off = Set(off)
        var disabled: Set<String> = [], kept: Set<String> = []
        for (id, labels) in table.flatMap({ [($0.id, $0.labels)] + $0.subgroups.map { ($0.id, $0.labels) } }) {
            if off.contains(id) { disabled.formUnion(labels) } else { kept.formUnion(labels) }
        }
        return disabled.subtracting(kept)
    }

    /// What the note names: the off groups, then off subgroups of groups left on, in table order.
    public static func offNames(_ off: [String]) -> [String] {
        let off = Set(off)
        return table.flatMap { group -> [String] in
            off.contains(group.id) ? [group.id] : group.subgroups.map(\.id).filter(off.contains)
        }
    }

    /// One line for an ensured or booted slimmed simulator; nil when nothing is off.
    public static func note(off: [String]) -> String? {
        let names = offNames(off)
        guard !names.isEmpty else { return nil }
        let groups = names.filter { !$0.contains(".") }.count
        let noun = groups == names.count ? "group" : "service group"
        let count = "\(names.count) \(noun)\(names.count == 1 ? "" : "s")"
        return "simulator slimmed: \(count) off (\(names.joined(separator: ", "))); keep one with simulator_services"
    }

    // MARK: table

    public static let table: [Group] = [
        Group(
            id: "widgets", name: "Widgets and wallpaper", effect: "Wallpaper posters don't render; the Home and Lock Screen show a plain background.",
            memoryMB: 2600, keptByDefault: false,
            labels: ["com.apple.PosterBoard", "com.apple.contacts.postersyncd"],
            subgroups: [
                Subgroup(id: "widgets.widgetkit", name: "WidgetKit", effect: "Widgets and controls don't render.", labels: ["com.apple.chronod"]),
                Subgroup(
                    id: "widgets.liveactivities", name: "Live Activities", effect: "ActivityKit Live Activities don't start.",
                    labels: ["com.apple.liveactivitiesd"]),
            ]),
        Group(
            id: "siri", name: "Siri and Apple Intelligence", effect: "Siri, dictation and speech services don't answer.",
            memoryMB: nil, keptByDefault: false,
            labels: [
                "com.apple.assistant_service", "com.apple.assistant_cdmd", "com.apple.corespeechd", "com.apple.siriactionsd",
                "com.apple.siriinferenced", "com.apple.siriknowledged", "com.apple.sirittsd", "com.apple.speechmaintenanced",
                "com.apple.announced", "com.apple.voicebankingd", "com.apple.callintelligenced", "com.apple.assistantd",
            ],
            subgroups: [
                Subgroup(
                    id: "siri.intelligence", name: "Apple Intelligence",
                    effect: "Writing Tools, Image Playground and intelligence context services don't answer.",
                    labels: [
                        "com.apple.intelligencecontextd", "com.apple.intelligenceflowd", "com.apple.intelligenceplatformd",
                        "com.apple.intelligencetasksd", "com.apple.generativeexperiencesd", "com.apple.GenerativeFunctions.agentstored",
                        "com.apple.imageplaygroundd", "com.apple.knowledgeconstructiond", "com.apple.textcomposerd",
                    ]),
                Subgroup(
                    id: "siri.models", name: "On-device models", effect: "Foundation Models and other on-device model requests fail.",
                    labels: ["com.apple.modelcatalogd", "com.apple.modelmanagerd", "com.apple.ModelCatalogAgent"]),
            ]),
        Group(
            id: "spotlight", name: "Spotlight and search", effect: "Spotlight search and suggestions return nothing.",
            memoryMB: nil, keptByDefault: false,
            labels: [
                "com.apple.spotlightknowledged", "com.apple.spotlightknowledged.updater", "com.apple.hybridsearchd",
                "com.apple.searchtoold", "com.apple.parsecd", "com.apple.parsec-fbf", "com.apple.suggestd",
            ],
            subgroups: [
                Subgroup(
                    id: "spotlight.index", name: "Core Spotlight index", effect: "Core Spotlight indexing and queries fail.",
                    labels: ["com.apple.searchd", "com.apple.corespotlightservice", "com.apple.fileindexerd"]),
            ]),
        Group(
            id: "icloud", name: "iCloud", effect: "iCloud settings, mail and photo sync don't run.",
            memoryMB: 3000, keptByDefault: false,
            labels: [
                "com.apple.cloudsettingssyncagent", "com.apple.icloudmailagent", "com.apple.icloudsubscriptionoptimizerd",
                "com.apple.cloudphotod", "com.apple.cloudphotod.sync", "com.apple.SafariBookmarksSyncAgent",
            ],
            subgroups: [
                Subgroup(
                    id: "icloud.cloudkit", name: "CloudKit and key-value storage",
                    effect: "CloudKit and NSUbiquitousKeyValueStore calls fail or never sync.",
                    labels: [
                        "com.apple.cloudd", "com.apple.cloudd.sync", "com.apple.ckdiscretionaryd", "com.apple.ckdiscretionaryd.sync",
                        "com.apple.cksharingmanagementd", "com.apple.syncdefaultsd", "com.apple.syncdefaultsd.sync",
                    ]),
                Subgroup(
                    id: "icloud.drive", name: "iCloud Drive", effect: "iCloud Drive documents don't sync.",
                    labels: ["com.apple.bird", "com.apple.cloudd"]),
                Subgroup(
                    id: "icloud.keychain", name: "iCloud Keychain", effect: "Keychain sync and account recovery don't run.",
                    labels: [
                        "com.apple.security.cloudkeychainproxy3", "com.apple.security.CircleJoinRequested", "com.apple.SecureBackupDaemon",
                        "com.apple.cdpd", "com.apple.EscrowSecurityAlert", "com.apple.keychainsharingmessagingd",
                        "com.apple.protectedcloudstorage.protectedcloudkeysyncing",
                    ]),
            ]),
        Group(
            id: "pim", name: "Contacts, calendars, reminders and mail", effect: "Exchange and account sync don't run.",
            memoryMB: nil, keptByDefault: false,
            labels: ["com.apple.dataaccess.dataaccessd", "com.apple.exchangesyncd", "com.apple.ABDatabaseDoctor"],
            subgroups: [
                Subgroup(id: "pim.contacts", name: "Contacts", effect: "Contacts (CNContactStore) requests fail.", labels: ["com.apple.contactsd"]),
                Subgroup(id: "pim.calendar", name: "Calendar", effect: "EventKit calendar requests fail.", labels: ["com.apple.calaccessd"]),
                Subgroup(id: "pim.reminders", name: "Reminders", effect: "EventKit reminder requests fail.", labels: ["com.apple.remindd"]),
                Subgroup(id: "pim.mail", name: "Mail", effect: "Mail doesn't fetch or send.", labels: ["com.apple.email.maild"]),
            ]),
        Group(
            id: "family", name: "Family Sharing and Screen Time", effect: "Family Sharing and Ask to Buy don't answer.",
            memoryMB: 2800, keptByDefault: false,
            labels: ["com.apple.familycircled", "com.apple.familynotification", "com.apple.asktod"],
            subgroups: [
                Subgroup(
                    id: "family.screentime", name: "Screen Time", effect: "FamilyControls, ManagedSettings and DeviceActivity don't work.",
                    labels: [
                        "com.apple.ScreenTimeAgent", "com.apple.ScreenTimeSettingsAgent", "com.apple.UsageTrackingAgent",
                        "com.apple.FamilyControlsAgent", "com.apple.ManagedSettingsAgent",
                    ]),
            ]),
        Group(
            id: "health", name: "Health, Home and Fitness", effect: "HealthKit and SensorKit requests fail.",
            memoryMB: nil, keptByDefault: false,
            labels: [
                "com.apple.healthd", "com.apple.healthappd", "com.apple.healthcontentd", "com.apple.healtheventsd",
                // Never "com.apple.sleepd": SpringBoard and mobiletimerd retry its lookup without pause (#1346).
                "com.apple.healthrecordsd", "com.apple.sensorkitd",
            ],
            subgroups: [
                Subgroup(id: "health.home", name: "Home", effect: "HomeKit requests fail.", labels: ["com.apple.homed", "com.apple.homeeventsd"]),
                Subgroup(
                    id: "health.fitness", name: "Fitness", effect: "Fitness, activity rings and awards don't update.",
                    labels: [
                        "com.apple.fitcore", "com.apple.fitcore.session", "com.apple.fitnesscoachingd", "com.apple.fitnessintelligenced",
                        "com.apple.activityawardsd", "com.apple.activitysharingd",
                    ]),
            ]),
        Group(
            id: "photos", name: "Photo analysis", effect: "Photos isn't analysed (faces, memories, search); shared albums don't sync.",
            memoryMB: nil, keptByDefault: false,
            labels: [
                "com.apple.photoanalysisd", "com.apple.photosface", "com.apple.mediaanalysisd", "com.apple.mediaanalysisd.service",
                "com.apple.mediastream.mstreamd",
            ],
            subgroups: []),
        Group(
            id: "apps", name: "First-party apps", effect: "News, Weather, Tips, Books and Shazam services don't run.",
            memoryMB: nil, keptByDefault: false,
            labels: [
                "com.apple.newsd", "com.apple.weatherd", "com.apple.tipsd", "com.apple.bookdatastored", "com.apple.shazamd",
                "com.apple.shazameventsd", "com.apple.videosubscriptionsd",
            ],
            subgroups: [
                Subgroup(
                    id: "apps.music", name: "Music and media library", effect: "MusicKit and the media library don't answer.",
                    labels: ["com.apple.musicd", "com.apple.itunescloudd", "com.apple.medialibraryd"]),
                Subgroup(
                    id: "apps.maps", name: "Maps", effect: "Maps sync and navigation don't run (MapKit tiles and search still work).",
                    labels: [
                        "com.apple.Maps.mapssyncd", "com.apple.Maps.mapspushd", "com.apple.maps.destinationd", "com.apple.navd",
                        "com.apple.Maps.geocorrectiond",
                    ]),
                Subgroup(
                    id: "apps.gamecenter", name: "Game Center", effect: "GameKit sign-in and saved games fail.",
                    labels: ["com.apple.gamed", "com.apple.gamesaved"]),
                Subgroup(
                    id: "apps.translation", name: "Translation", effect: "Translation framework requests fail.",
                    labels: ["com.apple.translationd"]),
                Subgroup(
                    id: "apps.wallet", name: "Wallet and Apple Pay", effect: "PassKit passes and Apple Pay sheets fail.",
                    labels: ["com.apple.passd", "com.apple.financed"]),
                Subgroup(id: "apps.clips", name: "App Clips", effect: "App Clips don't launch.", labels: ["com.apple.ClipServices.clipserviced"]),
            ]),
        Group(
            id: "messaging", name: "Messages and FaceTime", effect: "Messages history, transfers and shared-with-you don't run.",
            memoryMB: nil, keptByDefault: false,
            labels: [
                "com.apple.imautomatichistorydeletionagent", "com.apple.imcore.imtransferagent", "com.apple.facetimemessagestored",
                "com.apple.messagesescrowd", "com.apple.StatusKitAgent", "com.apple.sociallayerd", "com.apple.cmfsyncagent",
            ],
            subgroups: [
                Subgroup(
                    id: "messaging.calls", name: "Calls", effect: "CallKit and FaceTime calls don't start.",
                    labels: ["com.apple.telephonyutilities.callservicesd"]),
            ]),
        Group(
            id: "connectivity", name: "Connectivity", effect: "Watch, AirDrop, CarPlay, Find My, stickers and TV remote services don't run.",
            memoryMB: 3400, keptByDefault: false,
            labels: [],
            subgroups: [
                Subgroup(
                    id: "connectivity.watch", name: "Apple Watch", effect: "Watch pairing and WatchConnectivity sessions fail.",
                    // Never "com.apple.nanoregistryd": with it off, installing an app on an iPhone simulator hangs (the install
                    // waits for the watch registry; found in #1309, iPads don't ask it).
                    labels: [
                        "com.apple.nanoregistrylaunchd", "com.apple.nanoprefsyncd.2", "com.apple.nanobackupd",
                        "com.apple.nanotimekitcompaniond", "com.apple.wcd",
                    ]),
                Subgroup(
                    id: "connectivity.airdrop", name: "AirDrop and Continuity",
                    effect: "AirDrop and nearby-device discovery don't run (the share sheet still works).",
                    labels: ["com.apple.companiond", "com.apple.devicesharingd", "com.apple.rapportd"]),
                Subgroup(
                    id: "connectivity.carplay", name: "CarPlay", effect: "CarPlay doesn't start.",
                    labels: ["com.apple.carkitd", "com.apple.CarPlayApp"]),
                Subgroup(
                    id: "connectivity.findmy", name: "Find My", effect: "Find My location services don't run.",
                    labels: ["com.apple.findmy.findmylocated"]),
                Subgroup(
                    id: "connectivity.stickers", name: "Stickers and Memoji", effect: "Stickers and Memoji don't load.",
                    labels: ["com.apple.stickersd", "com.apple.avatarsd"]),
                Subgroup(
                    id: "connectivity.tvremote", name: "TV remote", effect: "The Apple TV remote doesn't connect.",
                    labels: ["com.apple.tvremoted"]),
                Subgroup(
                    id: "connectivity.push", name: "Push notifications",
                    effect: "Remote notifications from APNs don't arrive (simctl push and local notifications still work).",
                    labels: ["com.apple.apsd"]),
                Subgroup(
                    id: "connectivity.accessories", name: "Accessory setup", effect: "AccessorySetupKit pairing doesn't run.",
                    labels: ["com.apple.deviceaccessd"]),
            ]),
        Group(
            id: "telemetry", name: "Analytics and diagnostics", effect: "Experiments, feedback, diagnostics and ad attribution don't run.",
            memoryMB: nil, keptByDefault: false,
            labels: [
                "com.apple.triald", "com.apple.feedbackd", "com.apple.diagnosticextensionsd", "com.apple.rtcreportingd",
                "com.apple.geoanalyticsd", "com.apple.proactiveeventtrackerd", "com.apple.ap.adprivacyd", "com.apple.ap.promotedcontentd",
                "com.apple.securityuploadd", "com.apple.biomesyncd", "com.apple.amsengagementd",
            ],
            subgroups: []),
        Group(
            id: "other", name: "Other background services", effect: "Device management (MDM), Apple Card and handwriting services don't run.",
            memoryMB: nil, keptByDefault: false,
            labels: [
                "com.apple.finhealthd", "com.apple.businessservicesd", "com.apple.handwritingd", "com.apple.remotemanagementd",
                "com.apple.RemoteManagementAgent", "com.apple.devicemanagementclient.managedappsd",
                "com.apple.devicemanagementclient.mdmd", "com.apple.devicemanagementclient.mdmuserd",
                "com.apple.devicemanagementclient.teslad", "com.apple.managedappdistributiond", "com.apple.dmd",
            ],
            subgroups: [
                Subgroup(
                    id: "other.routine", name: "Significant locations",
                    effect: "Visit monitoring (CLVisit) and significant locations don't report.", labels: ["com.apple.routined"]),
            ]),
        Group(
            id: "storekit", name: "StoreKit and App Store", effect: "In-app purchases and StoreKit testing fail.",
            memoryMB: nil, keptByDefault: true,
            labels: [
                // appstored stays: unchecked whether StoreKit purchases or AppTransaction need it (#1364).
                "com.apple.storekitd", "com.apple.appstored", "com.apple.itunesstored", "com.apple.amsaccountsd",
                "com.apple.amsondevicestoraged", "com.apple.applicensedeliveryd", "com.apple.StoreKitUISceneService",
            ],
            subgroups: [
                Subgroup(
                    id: "storekit.appstore", name: "App Store app",
                    effect: "App Store components and StoreKit in-app messages don't run.",
                    labels: ["com.apple.appstorecomponentsd", "com.apple.amsengagementd"],
                    keptByDefault: false),
            ]),
        Group(
            id: "safari", name: "Safari and web", effect: "Safari history, bookmarks, Safe Browsing, web push and Web Inspector don't run.",
            memoryMB: nil, keptByDefault: true,
            labels: [
                "com.apple.Safari.History", "com.apple.Safari.SafeBrowsing.Service", "com.apple.WebBookmarks.webbookmarksd",
                "com.apple.webinspectord", "com.apple.browserkitd",
            ],
            subgroups: [
                Subgroup(
                    id: "safari.services", name: "Web services",
                    effect: "Web push, link tracking protection, ad attribution, password breach checks and bookmark sync don't run.",
                    labels: [
                        "com.apple.webkit.webpushd", "com.apple.webprivacyd", "com.apple.webkit.adattributiond",
                        "com.apple.Safari.passwordbreachd", "com.apple.safarifetcherd", "com.apple.SafariBookmarksSyncAgent",
                    ],
                    keptByDefault: false),
            ]),
    ]
}

/// `xcslot sim services <udid> --json` (`kind` `simServices`): a registered simulator's off-list and what was done with
/// it.
public struct SlotsSimServicesState: Codable, Sendable, Equatable {
    public static let kind = "simServices"

    public var api: Int
    public var udid: String
    /// The resolved off ids (`SlotsSimServices`); empty for a simulator that isn't private (never slimmed).
    public var off: [String]
    /// No off-list stored: the built-in defaults.
    public var isDefault: Bool
    /// Private (xcslot slims it).
    public var slimmed: Bool
    /// Its `disabled.plist` was written just now (it was shut down and the file differed).
    public var written: Bool
    /// Table labels its runtime has no launchd job for (drift); nil = its runtime wasn't checked yet.
    public var unknownLabels: [String]?
    /// Booted: labels that should be disabled and launchd reports enabled (a boot nobody prepared); nil = not checked.
    public var notApplied: [String]?
    /// Booted and changed (#1363): the labels the change turned on that launchd loaded now, without a reboot; nil = not
    /// tried (shut down, unchanged, or an older xcslot).
    public var started: [String]?
    /// Booted and changed: the labels the change turned on that didn't load now; they start at the device's next boot.
    public var startsAtNextBoot: [String]?

    public init(
        api: Int = SlotsAPI.current, udid: String, off: [String], isDefault: Bool, slimmed: Bool, written: Bool = false,
        unknownLabels: [String]? = nil, notApplied: [String]? = nil, started: [String]? = nil, startsAtNextBoot: [String]? = nil
    ) {
        self.api = api
        self.udid = udid
        self.off = off
        self.isDefault = isDefault
        self.slimmed = slimmed
        self.written = written
        self.unknownLabels = unknownLabels
        self.notApplied = notApplied
        self.started = started
        self.startsAtNextBoot = startsAtNextBoot
    }

    enum CodingKeys: String, CodingKey {
        case api, kind, udid, off, isDefault, slimmed, written, unknownLabels, notApplied, started, startsAtNextBoot
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        api = try c.decode(Int.self, forKey: .api)
        udid = try c.decode(String.self, forKey: .udid)
        off = (try? c.decodeIfPresent(Lossy<String>.self, forKey: .off))?.values ?? []
        isDefault = (try? c.decodeIfPresent(Bool.self, forKey: .isDefault)) ?? false
        slimmed = (try? c.decodeIfPresent(Bool.self, forKey: .slimmed)) ?? false
        written = (try? c.decodeIfPresent(Bool.self, forKey: .written)) ?? false
        unknownLabels = (try? c.decodeIfPresent(Lossy<String>.self, forKey: .unknownLabels))?.values
        notApplied = (try? c.decodeIfPresent(Lossy<String>.self, forKey: .notApplied))?.values
        started = (try? c.decodeIfPresent(Lossy<String>.self, forKey: .started))?.values
        startsAtNextBoot = (try? c.decodeIfPresent(Lossy<String>.self, forKey: .startsAtNextBoot))?.values
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(api, forKey: .api)
        try c.encode(Self.kind, forKey: .kind)
        try c.encode(udid, forKey: .udid)
        try c.encode(off, forKey: .off)
        try c.encode(isDefault, forKey: .isDefault)
        try c.encode(slimmed, forKey: .slimmed)
        try c.encode(written, forKey: .written)
        try c.encodeIfPresent(unknownLabels, forKey: .unknownLabels)
        try c.encodeIfPresent(notApplied, forKey: .notApplied)
        try c.encodeIfPresent(started, forKey: .started)
        try c.encodeIfPresent(startsAtNextBoot, forKey: .startsAtNextBoot)
    }
}

/// `xcslot sim services --worktree <path> --json` (`kind` `simCheckoutServices`, #1517, ADR 0059): the off-list a private
/// simulator xcslot creates for this checkout starts with.
public struct SlotsSimCheckoutServices: Codable, Sendable, Equatable {
    public static let kind = "simCheckoutServices"

    public var api: Int
    /// The checkout, as xcslot resolved it.
    public var worktree: String
    /// The resolved off ids (`SlotsSimServices`).
    public var off: [String]
    /// No off-list stored: the built-in defaults.
    public var isDefault: Bool

    public init(api: Int = SlotsAPI.current, worktree: String, off: [String], isDefault: Bool) {
        self.api = api
        self.worktree = worktree
        self.off = off
        self.isDefault = isDefault
    }

    enum CodingKeys: String, CodingKey { case api, kind, worktree, off, isDefault }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        api = try c.decode(Int.self, forKey: .api)
        worktree = try c.decode(String.self, forKey: .worktree)
        off = (try? c.decodeIfPresent(Lossy<String>.self, forKey: .off))?.values ?? []
        isDefault = (try? c.decodeIfPresent(Bool.self, forKey: .isDefault)) ?? false
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(api, forKey: .api)
        try c.encode(Self.kind, forKey: .kind)
        try c.encode(worktree, forKey: .worktree)
        try c.encode(off, forKey: .off)
        try c.encode(isDefault, forKey: .isDefault)
    }
}
