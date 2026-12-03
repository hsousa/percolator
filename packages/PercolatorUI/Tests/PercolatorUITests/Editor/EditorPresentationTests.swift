import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// The status strip and notice bar for every state (#1170).
@Suite(.timeLimit(.minutes(1))) struct EditorPresentationTests {
    private typealias Editor = EditorPresentation.Editor

    private static let open = Editor(phase: .open, isEditable: true)

    private func strip(_ editor: Editor?, pending: Bool = false, selection: EditorSelection? = EditorSelection(location: 0),
                       text: String = "", bom: Bool = false, fallback: EditorLineEnding = .lf) -> EditorPresentation.Strip {
        EditorPresentation.strip(
            editor: editor, savePending: pending, selection: selection, lines: EditorLineIndex(text), bom: bom, fallback: fallback
        )
    }

    // MARK: Strip

    @Test func positionIsLineAndColumnWithTheSelectedCount() {
        #expect(strip(Self.open, selection: EditorSelection(location: 7), text: "abc\nde\r\nfgh").position == "Ln 2, Col 4")
        #expect(strip(Self.open, selection: EditorSelection(location: 0, length: 5), text: "abc\nde").position == "Ln 1, Col 1 (5 selected)")
        #expect(strip(nil, selection: nil, text: "abc").position == nil, "a read-only preview has no caret")
    }

    @Test func saveStateForEveryEditorState() {
        #expect(strip(Self.open).save == .saved)
        #expect(strip(Self.open, pending: true).save == .saving, "the autosave may not have landed")
        var pending = Self.open
        pending.hasPendingEdits = true
        #expect(strip(pending).save == .saving)
        var reconnecting = pending
        reconnecting.phase = .reconnecting
        #expect(strip(reconnecting).save == .saving, "edits wait for the reopen")
        var dropped = Self.open
        dropped.droppedEdits = "The file changed"
        #expect(strip(dropped).save == .cantSave("The file changed"))
        #expect(strip(Editor(phase: .open, isEditable: false, readOnlyReason: .outsideWorkspace)).save == .readOnly)
        #expect(strip(Editor(phase: .open, isEditable: false, readOnlyReason: .noWritePermission)).save == .readOnly)
        #expect(strip(Editor(phase: .open, isEditable: false, readOnlyReason: .noWritePermission, editedHere: true)).save
            == .cantSave("no write permission"))
        #expect(strip(Editor(phase: .open, isEditable: false, readOnlyReason: .deleted, editedHere: true)).save
            == .cantSave("the file was deleted"))
        #expect(strip(Editor(phase: .previewOnly(.tooLarge), isEditable: false)).save == .readOnly)
        #expect(strip(Editor(phase: .loading, isEditable: false)).save == nil, "not known yet: never a flash of Read-only")
        #expect(strip(Editor(phase: .failed, isEditable: false)).save == .readOnly)
        #expect(strip(nil).save == .readOnly)
        #expect(EditorPresentation.SaveState.cantSave("disk full").text == "Can't save: disk full")
        #expect(EditorPresentation.SaveState.saving.text == "Saving…")
    }

    /// #1204: a daemon reporting saves decides Saved/Saving and Can't save; the client's own timer no longer does.
    @Test func theDaemonsSaveReportDecidesTheStrip() {
        var reported = Self.open
        reported.saveReport = EditorSaveReport(saved: true)
        #expect(strip(reported, pending: true).save == .saved, "on disk: the timer doesn't hold Saved back")
        reported.saveReport = EditorSaveReport(saved: false)
        #expect(strip(reported).save == .saving, "not on disk: never Saved, however long ago the edit was")
        reported.saveReport = EditorSaveReport(saved: false, failure: "the disk is full")
        #expect(strip(reported).save == .cantSave("the disk is full"))
        reported.hasPendingEdits = true
        #expect(strip(reported, pending: true).save == .cantSave("the disk is full"), "until a later write lands")
        // What the client sees itself still comes first.
        reported.droppedEdits = "The file changed"
        #expect(strip(reported).save == .cantSave("The file changed"))
        var deleted = Editor(phase: .open, isEditable: false, readOnlyReason: .deleted, editedHere: true)
        deleted.saveReport = EditorSaveReport(saved: false, failure: "the disk is full")
        #expect(strip(deleted).save == .cantSave("the file was deleted"))
        var readOnly = Editor(phase: .open, isEditable: false, readOnlyReason: .outsideWorkspace)
        readOnly.saveReport = EditorSaveReport(saved: true)
        #expect(strip(readOnly).save == .readOnly)
    }

    @Test func lineEndingIsTheFilesOrMixed() {
        #expect(strip(Self.open, text: "a\nb\n").lineEnding == "LF")
        #expect(strip(Self.open, text: "a\r\nb\r\n").lineEnding == "CRLF")
        #expect(strip(Self.open, text: "a\rb").lineEnding == "CR")
        #expect(strip(Self.open, text: "a\r\nb\nc").lineEnding == "Mixed")
        #expect(strip(Self.open, text: "one line", fallback: .crlf).lineEnding == "CRLF", "no break: the editor's own")
    }

    @Test func encodingNamesTheBOM() {
        #expect(strip(Self.open).encoding == "UTF-8")
        #expect(strip(Self.open, bom: true).encoding == "UTF-8 BOM")
    }

    // MARK: Notice

    @Test func outsideTheWorkspaceOffersEditAnyway() throws {
        let notice = try #require(EditorPresentation.notice(
            editor: Editor(phase: .open, isEditable: false, readOnlyReason: .outsideWorkspace, canUnlock: true), deleted: false, size: 10
        ))
        #expect(notice.tint == .info)
        #expect(notice.symbol == "lock")
        #expect(notice.editAnyway)
        #expect(notice.text == "Outside this session's workspace. Read-only so a stray keystroke never saves here.")
        // Unlocked: editable, no notice.
        #expect(EditorPresentation.notice(editor: Self.open, deleted: false, size: 10) == nil)
    }

    /// #1175: a held read-only file the person can't write, or one outside the workspace, offers Save a Copy; a file the
    /// daemon can't hold (nothing to copy) or the host can't copy offers none.
    @Test func aHeldReadOnlyFileOffersSaveACopy() throws {
        for reason in [EditorReadOnlyReason.noWritePermission, .outsideWorkspace] {
            let held = Editor(phase: .open, isEditable: false, readOnlyReason: reason, canUnlock: reason == .outsideWorkspace, canSaveCopy: true)
            let notice = try #require(EditorPresentation.notice(editor: held, deleted: false, size: nil))
            #expect(notice.saveCopy, "\(reason)")
            #expect(notice.editAnyway == (reason == .outsideWorkspace))
            #expect(EditorPresentation.notice(editor: held, deleted: false, size: nil, offersSaveCopy: false)?.saveCopy == false)
        }
        let plain = try #require(EditorPresentation.notice(
            editor: Editor(phase: .open, isEditable: false, readOnlyReason: .noWritePermission), deleted: false, size: nil
        ))
        #expect(!plain.saveCopy)
        let large = EditorPresentation.notice(editor: Editor(phase: .previewOnly(.tooLarge), isEditable: false, canSaveCopy: true), deleted: false, size: 1)
        #expect(large?.saveCopy == false)
        // A file edited here that lost its write permission: the strip says "Can't save"; the bar shows only to offer
        // the copy that keeps those edits.
        let edited = Editor(phase: .open, isEditable: false, readOnlyReason: .noWritePermission, editedHere: true, canSaveCopy: true)
        #expect(EditorPresentation.notice(editor: edited, deleted: false, size: nil)?.saveCopy == true)
        #expect(EditorPresentation.notice(editor: edited, deleted: false, size: nil, offersSaveCopy: false) == nil)
    }

    @Test func cantEditReasonsAreWarningsWithTextOnly() throws {
        let large = try #require(EditorPresentation.notice(editor: Editor(phase: .previewOnly(.tooLarge), isEditable: false), deleted: false,
                                                           size: 6_501_171))
        #expect(large.tint == .warning)
        #expect(large.symbol == nil)
        #expect(!large.editAnyway)
        let size = EditorPresentation.sizeText(6_501_171)
        #expect(size.hasPrefix("6") && size.hasSuffix("2 MB"), "binary units: 6.2 MiB reads 6.2 MB")
        #expect(large.text == "Too large to edit (\(size), the limit is 4 MB). Showing the first 1 MB.")
        for reason in [EditorReadOnlyReason.noWritePermission, .binary, .notUTF8] {
            let held = try #require(EditorPresentation.notice(editor: Editor(phase: .open, isEditable: false, readOnlyReason: reason),
                                                              deleted: false, size: nil))
            #expect(held.tint == .warning && held.symbol == nil && !held.editAnyway, "\(reason)")
            #expect(held.id == "preview-notice-text")
        }
        let binary = EditorPresentation.notice(editor: Editor(phase: .previewOnly(.binary), isEditable: false), deleted: false, size: 3)
        #expect(binary?.text == "Read-only: this file holds binary data.")
        let latin1 = EditorPresentation.notice(editor: Editor(phase: .previewOnly(.notUTF8), isEditable: false), deleted: false, size: 3)
        #expect(latin1?.text == "Read-only: this file isn't UTF-8 text.")
    }

    /// An image or PDF named like text (no extension) opens a buffer the daemon refuses as binary: the rendered file
    /// shows without a warning about it; a deleted one still says so.
    @Test func aRenderedImageOrPDFGetsNoReadOnlyNotice() {
        let binary = Editor(phase: .previewOnly(.binary), isEditable: false)
        #expect(EditorPresentation.notice(editor: binary, deleted: false, size: 3, showsText: false) == nil)
        #expect(EditorPresentation.notice(editor: binary, deleted: true, size: 3, showsText: false)?.id == "preview-deleted-banner")
    }

    @Test func deletedKeepsItsBannerID() throws {
        let fromPreview = try #require(EditorPresentation.notice(editor: nil, deleted: true, size: nil))
        #expect(fromPreview.id == "preview-deleted-banner")
        #expect(fromPreview.text == "This file was deleted. Showing what it held last.")
        let fromEditor = try #require(EditorPresentation.notice(
            editor: Editor(phase: .open, isEditable: false, readOnlyReason: .deleted), deleted: false, size: nil
        ))
        #expect(fromEditor.id == "preview-deleted-banner")
        // Deleted wins over any other reason.
        let both = EditorPresentation.notice(
            editor: Editor(phase: .open, isEditable: false, readOnlyReason: .outsideWorkspace, canUnlock: true), deleted: true, size: nil
        )
        #expect(both?.id == "preview-deleted-banner")
    }

    @Test func noNoticeWithoutAReason() {
        #expect(EditorPresentation.notice(editor: nil, deleted: false, size: 1) == nil)
        #expect(EditorPresentation.notice(editor: Editor(phase: .loading, isEditable: false), deleted: false, size: 1) == nil)
        #expect(EditorPresentation.notice(editor: Editor(phase: .previewOnly(nil), isEditable: false), deleted: false, size: 1) == nil,
                "an older daemon: a plain preview")
        #expect(EditorPresentation.notice(editor: Editor(phase: .open, isEditable: false, readOnlyReason: .unknown), deleted: false,
                                          size: 1) == nil)
        // A permission lost after editing is the strip's "Can't save", not a notice.
        #expect(EditorPresentation.notice(
            editor: Editor(phase: .open, isEditable: false, readOnlyReason: .noWritePermission, editedHere: true), deleted: false, size: 1
        ) == nil)
    }
}
