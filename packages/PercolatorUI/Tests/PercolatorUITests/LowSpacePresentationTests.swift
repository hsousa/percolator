import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #806: the menu bar helper's low-space row and the `disk.lowSpace` notification.
@Suite(.timeLimit(.minutes(1))) struct LowSpacePresentationTests {
    static let gb: Int64 = 1_000_000_000
    static let locale = Locale(identifier: "en_US_POSIX")

    func volume(_ path: String, free: Int64, threshold: Int64 = 50) -> DiskLowVolume {
        DiskLowVolume(volumePath: path, freeBytes: free * Self.gb, thresholdBytes: threshold * Self.gb)
    }

    func report(trashed: Int, stillLow: Bool, freed: Int64 = 0, path: String = "/") -> DiskLowSpace {
        DiskLowSpace(
            volumePath: path, freeBytes: 40 * Self.gb, thresholdBytes: 50 * Self.gb, freedBytes: freed * Self.gb, trashedSlots: trashed,
            stillLow: stillLow
        )
    }

    @Test func noRowWhileNothingIsLow() {
        #expect(LowSpacePresentation.menuLine(for: [], locale: Self.locale) == nil)
    }

    @Test func oneVolumeShowsItsFreeSpace() {
        #expect(LowSpacePresentation.menuLine(for: [volume("/", free: 12)], locale: Self.locale) == "Low disk space · 12 GB free")
    }

    @Test func severalVolumesShowTheCountAndTheLeastFree() {
        let line = LowSpacePresentation.menuLine(for: [volume("/", free: 30), volume("/Volumes/Build", free: 8)], locale: Self.locale)
        #expect(line == "Low disk space on 2 volumes · 8 GB free")
    }

    @Test func theLabelNamesEveryVolume() {
        let label = LowSpacePresentation.accessibilityLabel(
            for: [volume("/", free: 30), volume("/Volumes/Build", free: 8, threshold: 20)], locale: Self.locale
        )
        #expect(label == "Low disk space. the startup disk: 30 GB free, below 50 GB. Build: 8 GB free, below 20 GB")
    }

    @Test func trashedSlotsThatWereEnoughSayWhatWasFreed() {
        let notice = LowSpacePresentation.notice(for: report(trashed: 2, stillLow: false, freed: 12), locale: Self.locale)
        #expect(notice.title == "Low disk space: freed 12 GB")
        #expect(notice.body == "Percolator moved 2 free worktree slots to the trash. 40 GB free on the startup disk.")
        #expect(notice.identifier == "disk-low|/")
    }

    @Test func oneTrashedSlotStillLowAsksForAReclaim() {
        let notice = LowSpacePresentation.notice(for: report(trashed: 1, stillLow: true, freed: 3, path: "/Volumes/Build"), locale: Self.locale)
        #expect(notice.title == "Low disk space: freed 3 GB")
        #expect(notice.body == "Percolator moved 1 free worktree slot to the trash. 40 GB free on Build. Still below 50 GB: open Percolator to reclaim more.")
        #expect(notice.identifier == "disk-low|/Volumes/Build")
    }

    @Test func stillLowWithNothingTrashedSaysNothingIsLeft() {
        let notice = LowSpacePresentation.notice(for: report(trashed: 0, stillLow: true), locale: Self.locale)
        #expect(notice.title == "Low disk space")
        #expect(notice.body == "40 GB free on the startup disk, below 50 GB. Percolator has nothing left to free on its own: open Percolator to reclaim more.")
    }

    @Test func volumeNames() {
        #expect(LowSpacePresentation.volumeName("/") == "the startup disk")
        #expect(LowSpacePresentation.volumeName("/Volumes/Build") == "Build")
        #expect(LowSpacePresentation.volumeName("") == "the startup disk")
    }

    @Test func aVolumeThatLeavesTheListHasItsNoticeTakenBack() {
        let root = volume("/", free: 10)
        let build = volume("/Volumes/Build", free: 5)
        #expect(LowSpacePresentation.retracted(from: [root, build], to: [volume("/", free: 12)]) == ["disk-low|/Volumes/Build"])
        #expect(LowSpacePresentation.retracted(from: [root, build], to: []) == ["disk-low|/", "disk-low|/Volumes/Build"])
        #expect(LowSpacePresentation.retracted(from: [], to: [root]).isEmpty, "a newly low volume takes nothing back")
        #expect(LowSpacePresentation.retracted(from: [root], to: [root]).isEmpty)
    }
}
