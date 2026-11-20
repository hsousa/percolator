import Foundation
import PercolatorProtocol

/// What the person sees about low disk space (#806, ADR 0017): the menu bar helper's row from the host's live list
/// (`DaemonStore.lowSpaceVolumes`) and the notification for a `disk.lowSpace` report. Pure; `locale` only for tests.
public enum LowSpacePresentation {
    /// The helper's row: `Low disk space · 12 GB free` (the volume with least free space), `… on 2 volumes` when more
    /// than one is low; nil while none is.
    public static func menuLine(for volumes: [DiskLowVolume], locale: Locale = .current) -> String? {
        guard let lowest = volumes.min(by: { $0.freeBytes < $1.freeBytes }) else { return nil }
        let free = bytes(lowest.freeBytes, locale: locale)
        if volumes.count == 1 {
            return String(localized: "Low disk space · \(free) free", bundle: #bundle, locale: locale)
        }
        return String(localized: "Low disk space on \(volumes.count) volumes · \(free) free", bundle: #bundle, locale: locale)
    }

    /// The row's accessibility label: every low volume, by name, with its free space and threshold.
    public static func accessibilityLabel(for volumes: [DiskLowVolume], locale: Locale = .current) -> String {
        let parts = volumes.map { volume in
            String(
                localized: "\(volumeName(volume.volumePath, locale: locale)): \(bytes(volume.freeBytes, locale: locale)) free, below \(bytes(volume.thresholdBytes, locale: locale))",
                bundle: #bundle, locale: locale
            )
        }
        return ([String(localized: "Low disk space", bundle: #bundle, locale: locale)] + parts).joined(separator: ". ")
    }

    public struct Notice: Equatable, Sendable {
        /// `disk-low|<mount point>`: a later report for the volume replaces the delivered one; never a session's form
        /// (`<host>|<session>…`) nor a pairing's (`pairing-<id>`).
        public let identifier: String
        public let title: String
        public let body: String
    }

    public static func identifier(volumePath: String) -> String { "disk-low|\(volumePath)" }

    /// The notification for a report: free slots trashed (and whether that was enough), or still low with nothing the
    /// daemon may free on its own. The daemon sends one per episode; nothing here deduplicates.
    public static func notice(for report: DiskLowSpace, locale: Locale = .current) -> Notice {
        let name = volumeName(report.volumePath, locale: locale)
        let free = bytes(report.freeBytes, locale: locale)
        let threshold = bytes(report.thresholdBytes, locale: locale)
        let title: String
        var body: String
        if report.trashedSlots > 0 {
            title = String(localized: "Low disk space: freed \(bytes(report.freedBytes, locale: locale))", bundle: #bundle, locale: locale)
            body = report.trashedSlots == 1
                ? String(localized: "Percolator moved 1 free worktree slot to the trash. \(free) free on \(name).", bundle: #bundle, locale: locale)
                : String(
                    localized: "Percolator moved \(report.trashedSlots) free worktree slots to the trash. \(free) free on \(name).",
                    bundle: #bundle, locale: locale
                )
            if report.stillLow {
                body += " " + String(
                    localized: "Still below \(threshold): open Percolator to reclaim more.", bundle: #bundle, locale: locale
                )
            }
        } else {
            title = String(localized: "Low disk space", bundle: #bundle, locale: locale)
            body = String(
                localized: "\(free) free on \(name), below \(threshold). Percolator has nothing left to free on its own: open Percolator to reclaim more.",
                bundle: #bundle, locale: locale
            )
        }
        return Notice(identifier: identifier(volumePath: report.volumePath), title: title, body: body)
    }

    /// `/` (or nothing) is the startup disk; any other mount point by its last component (`/Volumes/Build` -> `Build`).
    public static func volumeName(_ path: String, locale: Locale = .current) -> String {
        let name = path.split(separator: "/").last.map(String.init) ?? ""
        return name.isEmpty ? String(localized: "the startup disk", bundle: #bundle, locale: locale) : name
    }

    /// The notices to take back when the live list changes: those of volumes listed before and not now (above the
    /// threshold again, or no longer watched). A report for a volume never listed stays (it says what was freed).
    public static func retracted(from old: [DiskLowVolume], to new: [DiskLowVolume]) -> [String] {
        let still = Set(new.map(\.volumePath))
        return Set(old.map(\.volumePath)).subtracting(still).sorted().map { identifier(volumePath: $0) }
    }

    static func bytes(_ count: Int64, locale: Locale) -> String {
        count.formatted(.byteCount(style: .file).locale(locale))
    }
}
