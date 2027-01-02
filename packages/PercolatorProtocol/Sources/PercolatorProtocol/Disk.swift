import Foundation

/// `disk.lowSpace` event (106, #803, ADR 0017): a volume holding Percolator's worktrees went below `disk.lowSpace`, and the
/// daemon either trashed free pool slots (`trashedSlots` > 0) or found nothing left to free (`stillLow`). Sent once per
/// episode (until the volume is above the threshold again). Carries no state; clients notify from it (no
/// `NotificationKind`: `HostNotification` needs a session).
public struct DiskLowSpace: Codable, Hashable, Sendable {
    /// The volume's mount point.
    public var volumePath: String
    /// Free bytes after the reclaim.
    public var freeBytes: Int64
    public var thresholdBytes: Int64
    /// Free bytes gained while trashing slots (0 when none were trashed).
    public var freedBytes: Int64
    public var trashedSlots: Int
    /// Still below the threshold with nothing left the daemon may free on its own.
    public var stillLow: Bool

    public init(volumePath: String, freeBytes: Int64, thresholdBytes: Int64, freedBytes: Int64, trashedSlots: Int, stillLow: Bool) {
        self.volumePath = volumePath
        self.freeBytes = freeBytes
        self.thresholdBytes = thresholdBytes
        self.freedBytes = freedBytes
        self.trashedSlots = trashedSlots
        self.stillLow = stillLow
    }
}

/// A watched volume below `disk.lowSpace` at the monitor's latest check (113, #806).
public struct DiskLowVolume: Codable, Hashable, Sendable {
    /// The volume's mount point.
    public var volumePath: String
    public var freeBytes: Int64
    public var thresholdBytes: Int64

    public init(volumePath: String, freeBytes: Int64, thresholdBytes: Int64) {
        self.volumePath = volumePath
        self.freeBytes = freeBytes
        self.thresholdBytes = thresholdBytes
    }
}

/// `disk.lowSpaceState` event (113, #806): the volumes below `disk.lowSpace` now (`Snapshot.lowSpaceVolumes`), sent when
/// the list or a volume's free space changes at a check. Carries state: a client replaces its list. Lossy: a bad entry
/// drops itself, a list that isn't one reads as none low.
public struct DiskLowSpaceState: Codable, Hashable, Sendable {
    public var volumes: [DiskLowVolume]

    public init(volumes: [DiskLowVolume]) {
        self.volumes = volumes
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        volumes = container.decodeLossyList(DiskLowVolume.self, forKey: .volumes) ?? []
    }
}

/// `disk.usage` (109, #804, ADR 0017): the project's disk use. Answered from the cache unless `refresh` or nothing is
/// cached; a request during a scan joins it. A tool connection may ask only with its own `sessionID` (111, ADR 0018).
public struct DiskUsageParams: Codable, Hashable, Sendable {
    public var projectID: ProjectID
    /// True: scan again even when a cached result exists.
    public var refresh: Bool?
    /// Set (111): only this session's checkout and the volume holding it, scanned now (never the project's cache).
    public var sessionID: SessionID?

    public init(projectID: ProjectID, refresh: Bool? = nil, sessionID: SessionID? = nil) {
        self.projectID = projectID
        self.refresh = refresh
        self.sessionID = sessionID
    }
}

/// Space of a volume holding the project's checkouts.
public struct DiskVolumeUsage: Codable, Hashable, Sendable {
    /// The volume's mount point.
    public var path: String
    public var freeBytes: Int64
    public var totalBytes: Int64
    /// The `disk.lowSpace` threshold for this volume (111); nil when the monitor is off (or an older daemon).
    public var lowSpaceBytes: Int64?

    public init(path: String, freeBytes: Int64, totalBytes: Int64, lowSpaceBytes: Int64? = nil) {
        self.path = path
        self.freeBytes = freeBytes
        self.totalBytes = totalBytes
        self.lowSpaceBytes = lowSpaceBytes
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        path = try container.decode(String.self, forKey: .path)
        freeBytes = try container.decode(Int64.self, forKey: .freeBytes)
        totalBytes = try container.decode(Int64.self, forKey: .totalBytes)
        lowSpaceBytes = (try? container.decodeIfPresent(Int64.self, forKey: .lowSpaceBytes)) ?? nil
    }
}

/// A worktree pool slot's state: held by a session, or free (warm, reusable).
public enum DiskSlotState: String, Codable, Hashable, Sendable {
    case free, held
}

/// One checkout of the project (its root, a session's worktree, or a pool slot) and what it costs. Allocated sizes in
/// bytes; nested checkouts are counted on their own, never in the enclosing one.
public struct DiskCheckoutUsage: Codable, Hashable, Sendable {
    /// Canonical path.
    public var path: String
    /// The non-archived sessions working in it (empty for a free slot).
    public var sessionIDs: [SessionID]
    /// Nil when the checkout isn't a pool slot (root, adopted or legacy worktree).
    public var slot: DiskSlotState?
    /// The whole folder, ignored files included.
    public var worktreeBytes: Int64
    /// Xcode DerivedData folders whose workspace lies in it.
    public var derivedDataBytes: Int64
    /// Simulators xcslot registered to it.
    public var simulatorBytes: Int64
    /// What the project's `disk.disposable` rules would delete now (part of `worktreeBytes`).
    public var disposableBytes: Int64
    /// Session-scoped answers only (111): those matches, outermost, relative to `path`, at most
    /// `DiskReclaimEntry.maxPaths`.
    public var disposablePaths: [String]?
    /// True (149, #1044): VM test results Percolator would prune stay, because git doesn't ignore them (`.build/`).
    public var vmResultsNotIgnored: Bool?
    /// Resident memory of the daemon's terminal mirrors (197, #1385, ADR 0049) for the terminals of `sessionIDs`; nil = none
    /// or an older daemon.
    public var terminalMemoryBytes: Int64?

    public init(
        path: String, sessionIDs: [SessionID], slot: DiskSlotState?, worktreeBytes: Int64, derivedDataBytes: Int64,
        simulatorBytes: Int64, disposableBytes: Int64, disposablePaths: [String]? = nil, vmResultsNotIgnored: Bool? = nil,
        terminalMemoryBytes: Int64? = nil
    ) {
        self.path = path
        self.sessionIDs = sessionIDs
        self.slot = slot
        self.worktreeBytes = worktreeBytes
        self.derivedDataBytes = derivedDataBytes
        self.simulatorBytes = simulatorBytes
        self.disposableBytes = disposableBytes
        self.disposablePaths = disposablePaths
        self.vmResultsNotIgnored = vmResultsNotIgnored
        self.terminalMemoryBytes = terminalMemoryBytes
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        path = try container.decode(String.self, forKey: .path)
        sessionIDs = try container.decode([SessionID].self, forKey: .sessionIDs)
        // An unknown state reads as "not a slot".
        slot = (try? container.decodeIfPresent(DiskSlotState.self, forKey: .slot)) ?? nil
        worktreeBytes = try container.decode(Int64.self, forKey: .worktreeBytes)
        derivedDataBytes = try container.decode(Int64.self, forKey: .derivedDataBytes)
        simulatorBytes = try container.decode(Int64.self, forKey: .simulatorBytes)
        disposableBytes = try container.decode(Int64.self, forKey: .disposableBytes)
        disposablePaths = (try? container.decodeIfPresent([String].self, forKey: .disposablePaths)) ?? nil
        vmResultsNotIgnored = (try? container.decodeIfPresent(Bool.self, forKey: .vmResultsNotIgnored)) ?? nil
        terminalMemoryBytes = (try? container.decodeIfPresent(Int64.self, forKey: .terminalMemoryBytes)) ?? nil
    }
}

/// A golden VM image of `xcslot vm image` (149, #1044, ADR 0029): one per Xcode build, shared by every project on the
/// host.
public struct DiskVMImage: Codable, Hashable, Sendable {
    /// The image's Xcode build.
    public var build: String
    public var name: String
    public var sizeBytes: Int64
    /// Whether it is the image of the host's current Xcode; nil when that build can't be told.
    public var current: Bool?

    public init(build: String, name: String, sizeBytes: Int64, current: Bool?) {
        self.build = build
        self.name = name
        self.sizeBytes = sizeBytes
        self.current = current
    }
}

/// `disk.usage`'s answer: one scan of the project.
public struct DiskUsage: Codable, Hashable, Sendable {
    public var projectID: ProjectID
    /// When the scan finished.
    public var scannedAt: Date
    public var volumes: [DiskVolumeUsage]
    public var checkouts: [DiskCheckoutUsage]
    /// The host's daemon database (file + WAL; ADR 0026), host-wide, never reclaimable (143, #868); nil = none or an
    /// older daemon.
    public var databaseBytes: Int64?
    /// Its backups (143, #868); nil = none or an older daemon.
    public var databaseBackupBytes: Int64?
    /// The host's golden VM images (149, #1044), host-wide; nil = none, no Tart, a session-scoped answer or an older
    /// daemon.
    public var vmImages: [DiskVMImage]?

    public init(
        projectID: ProjectID, scannedAt: Date, volumes: [DiskVolumeUsage], checkouts: [DiskCheckoutUsage],
        databaseBytes: Int64? = nil, databaseBackupBytes: Int64? = nil, vmImages: [DiskVMImage]? = nil
    ) {
        self.projectID = projectID
        self.scannedAt = scannedAt
        self.volumes = volumes
        self.checkouts = checkouts
        self.databaseBytes = databaseBytes
        self.databaseBackupBytes = databaseBackupBytes
        self.vmImages = vmImages
    }

    /// A malformed volume, checkout or image entry is dropped alone.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        projectID = try container.decode(ProjectID.self, forKey: .projectID)
        scannedAt = try container.decode(Date.self, forKey: .scannedAt)
        volumes = container.decodeLossyList(DiskVolumeUsage.self, forKey: .volumes) ?? []
        checkouts = container.decodeLossyList(DiskCheckoutUsage.self, forKey: .checkouts) ?? []
        // Malformed or negative = nil.
        databaseBytes = (try? container.decodeIfPresent(Int64.self, forKey: .databaseBytes)).flatMap { $0.flatMap { $0 >= 0 ? $0 : nil } }
        databaseBackupBytes = (try? container.decodeIfPresent(Int64.self, forKey: .databaseBackupBytes))
            .flatMap { $0.flatMap { $0 >= 0 ? $0 : nil } }
        vmImages = container.decodeLossyList(DiskVMImage.self, forKey: .vmImages)
    }
}

/// `disk.usageProgress` event (109): a `disk.usage` scan of the project measured `done` of its `total` checkouts.
public struct DiskUsageProgress: Codable, Hashable, Sendable {
    public var projectID: ProjectID
    public var done: Int
    public var total: Int

    public init(projectID: ProjectID, done: Int, total: Int) {
        self.projectID = projectID
        self.done = done
        self.total = total
    }
}

/// What `disk.reclaim` may delete.
public enum DiskReclaimKind: String, Codable, Hashable, Sendable {
    /// The project's `disk.disposable` rules over its checkouts, as the daemon's own sweep.
    case automatic
    /// A free pool slot (`path`), trashed whole.
    case freeSlot
    /// The declared-disposable matches (retention ignored) and DerivedData of an idle held slot (`path`).
    case slotBuildOutput
    /// The `com.apple.coresymbolicationd` and `PRBPosterExtensionDataStore` caches of a shut-down simulator xcslot
    /// registered to one of the project's checkouts (`udid`).
    case simulatorCaches
    /// A golden VM image (`build`) other than the current Xcode's (149, #1044), deleted by `xcslot vm image delete`.
    case vmImage
}

/// One reclaimable thing: `path` for slots, `udid` for simulators, `build` for VM images, none for `automatic`.
public struct DiskReclaimItem: Codable, Hashable, Sendable {
    public var kind: DiskReclaimKind
    public var path: String?
    public var udid: String?
    /// A VM image's Xcode build (149).
    public var build: String?

    public init(kind: DiskReclaimKind, path: String? = nil, udid: String? = nil, build: String? = nil) {
        self.kind = kind
        self.path = path
        self.udid = udid
        self.build = build
    }
}

/// `disk.reclaim` (109): `dryRun` lists the candidates (`items` nil = every one) with sizes and deletes nothing; otherwise
/// each of `items` is re-checked for use and deleted. A tool connection may ask only with its own `sessionID` and
/// `automatic` items (111, ADR 0018).
public struct DiskReclaimParams: Codable, Hashable, Sendable {
    public var projectID: ProjectID
    public var dryRun: Bool
    public var items: [DiskReclaimItem]?
    /// Set (111): `automatic` only, applied to this session's checkout only; other kinds `invalidRequest`.
    public var sessionID: SessionID?

    public init(projectID: ProjectID, dryRun: Bool, items: [DiskReclaimItem]? = nil, sessionID: SessionID? = nil) {
        self.projectID = projectID
        self.dryRun = dryRun
        self.items = items
        self.sessionID = sessionID
    }
}

/// What became of one item.
public enum DiskReclaimOutcome: String, Codable, Hashable, Sendable {
    /// Dry run: would be deleted.
    case candidate
    case removed
    /// In use, gone, or no longer reclaimable when its turn came (`reason`).
    case skipped
}

public struct DiskReclaimEntry: Codable, Hashable, Sendable {
    public var item: DiskReclaimItem
    /// Size measured just before deleting (candidate: now; skipped: 0).
    public var bytes: Int64
    public var outcome: DiskReclaimOutcome
    public var reason: String?
    /// Session-scoped `automatic` entries only (111): what was (or would be) deleted, outermost, relative to the session's
    /// checkout, at most `maxPaths`.
    public var paths: [String]?

    /// Bound on `paths` and `DiskCheckoutUsage.disposablePaths` (keeps an answer well inside a frame).
    public static let maxPaths = 100

    public init(item: DiskReclaimItem, bytes: Int64, outcome: DiskReclaimOutcome, reason: String? = nil, paths: [String]? = nil) {
        self.item = item
        self.bytes = bytes
        self.outcome = outcome
        self.reason = reason
        self.paths = paths
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        item = try container.decode(DiskReclaimItem.self, forKey: .item)
        bytes = try container.decode(Int64.self, forKey: .bytes)
        outcome = try container.decode(DiskReclaimOutcome.self, forKey: .outcome)
        reason = try container.decodeIfPresent(String.self, forKey: .reason)
        paths = (try? container.decodeIfPresent([String].self, forKey: .paths)) ?? nil
    }
}

/// `disk.reclaim`'s answer.
public struct DiskReclaimResult: Codable, Hashable, Sendable {
    public var projectID: ProjectID
    public var dryRun: Bool
    public var entries: [DiskReclaimEntry]
    /// Sum of the removed entries' bytes (0 for a dry run).
    public var freedBytes: Int64

    public init(projectID: ProjectID, dryRun: Bool, entries: [DiskReclaimEntry], freedBytes: Int64) {
        self.projectID = projectID
        self.dryRun = dryRun
        self.entries = entries
        self.freedBytes = freedBytes
    }

    /// A malformed entry (an unknown kind or outcome) is dropped alone.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        projectID = try container.decode(ProjectID.self, forKey: .projectID)
        dryRun = try container.decode(Bool.self, forKey: .dryRun)
        entries = container.decodeLossyList(DiskReclaimEntry.self, forKey: .entries) ?? []
        freedBytes = try container.decode(Int64.self, forKey: .freedBytes)
    }
}

/// `disk.skipped` (273, #1734): what the project's cleanup rules match in its checkouts but cleanup never deletes, because
/// the project needs it. A tool connection may ask about its own session's project only.
public struct DiskSkippedParams: Codable, Hashable, Sendable {
    public var projectID: ProjectID

    public init(projectID: ProjectID) { self.projectID = projectID }
}

/// `disk.skipped`'s answer, read now. Added in 273 (#1734).
public struct DiskSkipped: Codable, Hashable, Sendable {
    /// Relative to the checkout, sorted, each once however many checkouts have it; at most `maxPaths`. Nil: the daemon can't tell
    /// (the project's settings, git or xcslot can't be read), and deletes nothing in the project meanwhile.
    public var paths: [String]?
    /// How many there are, those past `maxPaths` included.
    public var total: Int

    public static let maxPaths = 100

    public init(paths: [String]?) {
        self.paths = paths.map { Array($0.prefix(Self.maxPaths)) }
        total = paths?.count ?? 0
    }
}
