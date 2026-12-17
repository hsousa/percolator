import SwiftUI
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// The diff vocabulary (#1448): the transcript's diffs and the diff tab can't share a view (ADR 0014), so they share
/// `DiffMarks`, and each reads it.
@Suite(.timeLimit(.minutes(1))) struct DiffMarksTests {
    @Test func marksArePinned() {
        #expect(DiffMarks.mark(.added) == "+")
        #expect(DiffMarks.mark(.removed) == "\u{2212}")
        #expect(DiffMarks.mark(.unchanged) == " ")
    }

    @Test func countTextIsPinned() {
        #expect(DiffMarks.count(3, .added) == "+3")
        #expect(DiffMarks.count(2, .removed) == "\u{2212}2")
        #expect(DiffMarks.count(0, .added) == "+0")
    }

    @Test func countTextCapsOnlyPastTheCap() {
        #expect(DiffMarks.count(999, .added, cap: 999) == "+999")
        #expect(DiffMarks.count(1_000, .removed, cap: 999) == "\u{2212}999+")
    }

    @Test func washIsTheDiffColourAtTheSharedOpacity() {
        #expect(DiffMarks.washOpacity == 0.18)
        #expect(DiffMarks.wash(.added) == Color.diffAdded.opacity(DiffMarks.washOpacity))
        #expect(DiffMarks.wash(.removed) == Color.diffRemoved.opacity(DiffMarks.washOpacity))
        #expect(DiffMarks.wash(.unchanged) == Color.clear)
    }

    @Test func theDiffTabReadsTheMarks() {
        let sides: [(DiffHunkLine.Kind, DiffMarks.Side)] = [(.added, .added), (.removed, .removed), (.context, .unchanged)]
        for (kind, side) in sides {
            #expect(DiffMarks.Side(kind) == side)
            #expect(DiffFileView.marker(kind) == DiffMarks.mark(side))
            #expect(DiffFileView.background(kind) == DiffMarks.wash(side))
        }
    }

    @Test func theTranscriptReadsTheMarks() {
        let sides: [(DiffLine.Kind, DiffMarks.Side)] = [
            (.added, .added), (.removed, .removed), (.context, .unchanged), (.hunk, .unchanged), (.note, .unchanged),
        ]
        for (kind, side) in sides {
            #expect(DiffMarks.Side(kind) == side)
            #expect(InlineDiffView.gutter(kind) == DiffMarks.mark(side))
        }
        #expect(TranscriptPalette.spec(.fill(.diffAdded)).opacity == DiffMarks.washOpacity)
        #expect(TranscriptPalette.spec(.fill(.diffRemoved)).opacity == DiffMarks.washOpacity)
    }

    @Test func everyCountTextReadsTheMarks() throws {
        let changes = ToolSummary.ChangeCounts(added: 3, removed: 2)
        #expect(changes.addedText == DiffMarks.count(3, .added))
        #expect(changes.removedText == DiffMarks.count(2, .removed))
        let stat = try #require(WorkspacePresentation.diffStat(GitSummary(branch: nil, additions: 1_200, deletions: 4)))
        #expect(stat.added == DiffMarks.count(1_200, .added, cap: 999))
        #expect(stat.removed == DiffMarks.count(4, .removed, cap: 999))
        let file = DiffFileSummary(path: "a", status: .modified, additions: 12, deletions: 3, hash: "h")
        #expect(DiffPresentation.counts(file) == DiffMarks.count(12, .added) + " " + DiffMarks.count(3, .removed))
    }

    /// An edit's trailing text and its drawn halves are the same marks.
    @Test func anEditsTrailingIsItsTwoHalves() throws {
        let summary = ToolSummary(ToolSummaryTests.tool(
            "Edit", ["file_path": .string("/a/b.swift"), "old_string": .string("a\nb"), "new_string": .string("a\nc\nd")], result: "ok"))
        let changes = try #require(summary.changes)
        #expect(summary.trailing == changes.addedText + " " + changes.removedText)
    }
    /// One file status mark (#1452): a coloured letter (never colour alone) for the diff tab and Files alike.
    @Test func everyDiffStatusHasALetterAToneAndALabel() {
        let expected: [(DiffFileStatus, String, DiffMarks.StatusTone, String)] = [
            (.added, "A", .added, "Added"), (.modified, "M", .modified, "Modified"), (.deleted, "D", .removed, "Deleted"),
            (.renamed, "R", .secondary, "Renamed"), (.untracked, "U", .added, "Untracked"),
        ]
        for (status, letter, tone, label) in expected {
            let mark = DiffMarks.status(status)
            #expect(mark.letter == letter)
            #expect(mark.tone == tone)
            #expect(mark.label == label)
            #expect(mark.label == String(localized: DiffPresentation.label(for: status)))
        }
    }

    @Test func everyFilesMarkMatchesTheDiffTabsLetterAndTone() {
        let expected: [(FileTreeModel.Mark, DiffFileStatus, String)] = [
            (.added, .added, "added"), (.modified, .modified, "modified"), (.deleted, .deleted, "deleted"),
            (.renamed, .renamed, "renamed"), (.untracked, .untracked, "untracked"),
        ]
        for (mark, status, label) in expected {
            let files = DiffMarks.status(mark)
            #expect(files.letter == DiffMarks.status(status).letter)
            #expect(files.letter == mark.rawValue)
            #expect(files.tone == DiffMarks.status(status).tone)
            #expect(files.label == label)
            #expect(files.label == FilePresentation.markLabel(mark))
        }
    }

    @Test func tonesAreTheDiffColoursAndASelectedRowFollowsTheText() {
        #expect(DiffMarks.StatusTone.added.color == Color.diffAdded)
        #expect(DiffMarks.StatusTone.modified.color == Color.diffModified)
        #expect(DiffMarks.StatusTone.removed.color == Color.diffRemoved)
        #expect(DiffMarks.StatusTone.secondary.color == nil)
        #expect(FileStatusMark.followsText(prominence: .increased))
        #expect(!FileStatusMark.followsText(prominence: .standard))
    }
}
