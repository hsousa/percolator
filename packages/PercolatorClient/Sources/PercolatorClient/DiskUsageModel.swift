import Foundation
import Observation
import PercolatorProtocol

/// The project Settings' Disk section (#805, ADR 0017): asks `disk.usage` only when the section opens (the daemon's
/// cached answer, or a scan), again on Rescan. One per shown section; works for any host's store.
@MainActor @Observable
public final class DiskUsageModel {
    public enum Phase: Equatable, Sendable {
        /// Not opened: nothing asked.
        case idle
        case scanning
        case loaded
        /// The last ask failed (`failure`); `usage` keeps the answer before it, if any.
        case failed
    }

    public let projectID: ProjectID
    public private(set) var phase: Phase = .idle
    /// The newest answer; kept while a rescan runs or after it fails.
    public private(set) var usage: DiskUsage?
    public private(set) var failure: (any Error)?
    @ObservationIgnored private let store: DaemonStore
    /// Only the newest ask's answer lands.
    @ObservationIgnored private var generation = 0

    public init(projectID: ProjectID, store: DaemonStore) {
        self.projectID = projectID
        self.store = store
    }

    /// The section opened: asks once (the cache answers if it can). Later opens of the same model ask nothing.
    public func open() async {
        guard phase == .idle else { return }
        await load(refresh: false)
    }

    /// Scans again, whatever the cache holds.
    public func rescan() async { await load(refresh: true) }

    /// The project's scan count while this model scans and the count isn't done: a scan this one joined shows its
    /// count at once; a finished one's last count (`done == total`) doesn't.
    public var progress: DiskUsageProgress? {
        guard phase == .scanning, let current = store.diskScanProgress[projectID], current.done < current.total else { return nil }
        return current
    }

    /// The scanning line: the count when known, else a bare "Scanning…"; nil when not scanning.
    public var progressText: String? {
        guard phase == .scanning else { return nil }
        guard let progress else { return String(localized: "Scanning…") }
        return String(localized: "Scanning \(progress.done) of \(progress.total)…")
    }

    private func load(refresh: Bool) async {
        generation += 1
        let mine = generation
        phase = .scanning
        do {
            let answer = try await store.diskUsage(projectID, refresh: refresh)
            guard mine == generation else { return }
            usage = answer
            failure = nil
            phase = .loaded
        } catch {
            guard mine == generation else { return }
            failure = error
            phase = .failed
        }
    }
}

/// The Disk section's rows from one `disk.usage` answer (#805): each volume's space, each checkout biggest first with its
/// parts, the free worktree count and the total.
public struct DiskUsagePresentation: Equatable, Sendable {
    public struct Volume: Equatable, Sendable, Identifiable {
        public let id: String
        /// The volume's name (last path component; `/` for the startup volume).
        public let title: String
        public let text: String
        /// Below the daemon's `disk.lowSpace` threshold.
        public let isLow: Bool
    }

    public struct Checkout: Equatable, Sendable, Identifiable {
        public let id: String
        public let title: String
        public let detail: String
        public let totalBytes: Int64
        public let totalText: String
    }

    /// A golden VM image on the host (#1044): host-wide, never part of the project's total.
    public struct VMImage: Equatable, Sendable, Identifiable {
        /// The Xcode build.
        public let id: String
        public let title: String
        public let detail: String
        public let totalText: String
    }

    public let volumes: [Volume]
    public let vmImages: [VMImage]
    public let checkouts: [Checkout]
    public let freeSlots: Int
    public let totalBytes: Int64
    public let scannedAt: Date
    /// Each checkout's title by path (the Reclaim sheet names slots with them).
    public let titles: [String: String]

    /// `rootSessionIDs` (the project's root sessions) name the root when the daemon's canonical path differs from
    /// `projectPath` (a symlink, `/var` -> `/private/var`).
    public init(usage: DiskUsage, projectPath: String, rootSessionIDs: Set<SessionID> = [], sessionName: (SessionID) -> String?) {
        volumes = usage.volumes.map { volume in
            let name = (volume.path as NSString).lastPathComponent
            return Volume(
                id: volume.path, title: name.isEmpty ? volume.path : name,
                text: String(localized: "\(Self.bytes(volume.freeBytes)) free of \(Self.bytes(volume.totalBytes))"),
                isLow: volume.lowSpaceBytes.map { volume.freeBytes < $0 } ?? false)
        }
        // The current Xcode's first, then newest build first.
        vmImages = (usage.vmImages ?? [])
            .sorted { lhs, rhs in
                if (lhs.current == true) != (rhs.current == true) { return lhs.current == true }
                return lhs.build.compare(rhs.build, options: .numeric) == .orderedDescending
            }
            .map(Self.vmImage)
        let root = (projectPath as NSString).standardizingPath
        let rows = usage.checkouts.map { checkout in
            let isRoot = checkout.slot == nil
                && ((checkout.path as NSString).standardizingPath == root || checkout.sessionIDs.contains(where: rootSessionIDs.contains))
            return Self.checkout(checkout, isRoot: isRoot, sessionName: sessionName)
        }
        checkouts = rows.sorted { $0.totalBytes != $1.totalBytes ? $0.totalBytes > $1.totalBytes : $0.id < $1.id }
        freeSlots = usage.checkouts.count { $0.slot == .free }
        totalBytes = rows.reduce(0) { $0 + $1.totalBytes }
        scannedAt = usage.scannedAt
        titles = Dictionary(rows.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
    }

    public var isEmpty: Bool { checkouts.isEmpty }
    public var totalText: String { Self.bytes(totalBytes) }

    public var freeSlotsText: String {
        switch freeSlots {
        case 0: String(localized: "No free worktrees")
        case 1: String(localized: "1 free worktree")
        default: String(localized: "\(freeSlots) free worktrees")
        }
    }

    public static func bytes(_ value: Int64) -> String { value.formatted(.byteCount(style: .file)) }

    static func vmImageTitle(build: String) -> String { String(localized: "VM image for Xcode \(build)") }

    private static func vmImage(_ image: DiskVMImage) -> VMImage {
        let detail = switch image.current {
        case true?: String(localized: "Current Xcode")
        case false?: String(localized: "Another Xcode")
        case nil: String(localized: "Shared by every project on this host")
        }
        return VMImage(id: image.build, title: vmImageTitle(build: image.build), detail: detail, totalText: bytes(image.sizeBytes))
    }

    private static func checkout(
        _ checkout: DiskCheckoutUsage, isRoot: Bool, sessionName: (SessionID) -> String?
    ) -> Checkout {
        let folder = (checkout.path as NSString).lastPathComponent
        let names = checkout.sessionIDs.compactMap(sessionName)
        let title: String = if isRoot {
            String(localized: "Project folder")
        } else if !names.isEmpty {
            names.joined(separator: ", ")
        } else if checkout.slot == .free {
            String(localized: "Free worktree")
        } else if checkout.slot == .held {
            String(localized: "Worktree in use")
        } else {
            folder
        }
        var parts = isRoot || title == folder ? [] : [folder]
        parts.append(String(localized: "Worktree \(bytes(checkout.worktreeBytes))"))
        if checkout.derivedDataBytes > 0 { parts.append(String(localized: "DerivedData \(bytes(checkout.derivedDataBytes))")) }
        if checkout.simulatorBytes > 0 { parts.append(String(localized: "Simulators \(bytes(checkout.simulatorBytes))")) }
        if checkout.disposableBytes > 0 { parts.append(String(localized: "\(bytes(checkout.disposableBytes)) disposable")) }
        if checkout.vmResultsNotIgnored == true { parts.append(String(localized: "VM test results kept: git doesn't ignore .build/")) }
        let total = checkout.worktreeBytes + checkout.derivedDataBytes + checkout.simulatorBytes
        return Checkout(id: checkout.path, title: title, detail: parts.joined(separator: " · "), totalBytes: total,
                        totalText: bytes(total))
    }
}
