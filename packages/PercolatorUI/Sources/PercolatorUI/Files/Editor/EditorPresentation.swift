import Foundation
import PercolatorClient
import PercolatorProtocol

/// What a text preview's status strip and notice bar say (#1170, ADR 0038). Pure: both hosts draw these, tests pin
/// every state.
public enum EditorPresentation {
    // MARK: Inputs

    /// The editor model as these rules read it (`EditorSession`'s fields), nil fields when the tab has no editor.
    public struct Editor: Equatable, Sendable {
        public enum Phase: Equatable, Sendable {
            case loading, open, reconnecting
            /// The daemon can't hold the file (or predates editing): a read-only preview shows.
            case previewOnly(EditorReadOnlyReason?)
            case failed
        }

        public var phase: Phase
        public var isEditable: Bool
        public var readOnlyReason: EditorReadOnlyReason?
        public var canUnlock: Bool
        /// Offers "Save a Copy…" (`EditorSession.canSaveCopy`, #1175).
        public var canSaveCopy: Bool
        public var hasPendingEdits: Bool
        /// The message of the error that made the model drop unsent edits.
        public var droppedEdits: String?
        /// The person edited this file through this model (a later loss of editability is a failed save, not a notice).
        public var editedHere: Bool
        /// The daemon's word on its autosave (#1204, `EditorSession.saveReport`); nil: derived from edits and the timer.
        public var saveReport: EditorSaveReport?

        public init(
            phase: Phase, isEditable: Bool, readOnlyReason: EditorReadOnlyReason? = nil, canUnlock: Bool = false,
            hasPendingEdits: Bool = false, droppedEdits: String? = nil, editedHere: Bool = false, saveReport: EditorSaveReport? = nil,
            canSaveCopy: Bool = false
        ) {
            self.canSaveCopy = canSaveCopy
            self.phase = phase
            self.isEditable = isEditable
            self.readOnlyReason = readOnlyReason
            self.canUnlock = canUnlock
            self.hasPendingEdits = hasPendingEdits
            self.droppedEdits = droppedEdits
            self.editedHere = editedHere
            self.saveReport = saveReport
        }

        /// The editor view shows (the buffer is held, or was and comes back).
        public var showsEditor: Bool { phase == .open || phase == .reconnecting }
    }

    // MARK: Status strip

    public enum SaveState: Equatable, Sendable {
        case saving, saved, cantSave(String), readOnly

        public var text: String {
            switch self {
            case .saving: String(localized: "Saving…", bundle: #bundle)
            case .saved: String(localized: "Saved", bundle: #bundle)
            case .cantSave(let reason): String(localized: "Can't save: \(reason)", bundle: #bundle)
            case .readOnly: String(localized: "Read-only", bundle: #bundle)
            }
        }
    }

    public struct Strip: Equatable, Sendable {
        /// `Ln X, Col Y` (+ `(N selected)`); nil without a caret (a read-only preview's text).
        public var position: String?
        /// Nil while the buffer is still opening (not known yet).
        public var save: SaveState?
        public var lineEnding: String
        public var encoding: String
    }

    /// The strip under every text preview. `savePending`: the daemon's autosave of the last edit may not have landed yet
    /// (`EditorDocument.savePending`; only read when the daemon doesn't report saves, `Editor.saveReport` nil); `selection` nil without a caret; `bom` the file's BOM (`EditorSession.hasBOM`); `fallback`
    /// the line ending the editor reports for a text without breaks.
    public static func strip(
        editor: Editor?, savePending: Bool, selection: EditorSelection?, lines: EditorLineIndex, bom: Bool,
        fallback: EditorLineEnding = .lf
    ) -> Strip {
        Strip(
            position: selection.map { position($0, lines: lines) },
            save: saveState(editor, savePending: savePending),
            lineEnding: lineEnding(lines.breakCounts, fallback: fallback),
            encoding: bom ? "UTF-8 BOM" : "UTF-8"
        )
    }

    static func position(_ selection: EditorSelection, lines: EditorLineIndex) -> String {
        let (line, column) = lines.position(of: selection.location)
        let caret = String(localized: "Ln \(line), Col \(column)", bundle: #bundle)
        guard selection.length > 0 else { return caret }
        return caret + " " + String(localized: "(\(selection.length) selected)", bundle: #bundle)
    }

    static func saveState(_ editor: Editor?, savePending: Bool) -> SaveState? {
        if editor?.phase == .loading { return nil }
        guard let editor, editor.showsEditor else { return .readOnly }
        if let dropped = editor.droppedEdits { return .cantSave(dropped) }
        guard editor.isEditable else {
            guard editor.editedHere, let reason = editor.readOnlyReason else { return .readOnly }
            switch reason {
            case .deleted: return .cantSave(String(localized: "the file was deleted", bundle: #bundle))
            case .noWritePermission: return .cantSave(String(localized: "no write permission", bundle: #bundle))
            default: return .readOnly
            }
        }
        // The daemon says what is on disk: Saved only then, and a failed write until a later one lands.
        if let report = editor.saveReport {
            if let failure = report.failure { return .cantSave(failure) }
            return report.saved && !editor.hasPendingEdits ? .saved : .saving
        }
        return editor.hasPendingEdits || savePending ? .saving : .saved
    }

    /// `LF`/`CRLF`/`CR`, `Mixed` when the file has more than one kind, the editor's own without any break.
    static func lineEnding(_ counts: [EditorLineIndex.Break: Int], fallback: EditorLineEnding) -> String {
        let kinds = counts.filter { $0.value > 0 }.map(\.key)
        if kinds.count > 1 { return String(localized: "Mixed", bundle: #bundle) }
        let kind: EditorLineIndex.Break = kinds.first ?? {
            switch fallback {
            case .lf: .lf
            case .crlf: .crlf
            case .cr: .cr
            }
        }()
        switch kind {
        case .lf: return "LF"
        case .crlf: return "CRLF"
        case .cr: return "CR"
        }
    }

    // MARK: Notice bar

    public struct Notice: Equatable, Sendable {
        public enum Tint: Equatable, Sendable { case info, warning }

        public var tint: Tint
        /// SF Symbol before the text; nil = the severity's own.
        public var symbol: String?
        public var text: String
        /// Offers "Edit Anyway" (`EditorSession.unlock`).
        public var editAnyway: Bool
        /// Offers "Save a Copy…" (#1175).
        public var saveCopy: Bool = false
        /// Accessibility id of the text (the bar itself is `preview-notice`).
        public var id: String
    }

    /// The bar under the toolbar: the file was deleted, can be unlocked, or can't be edited (why). `deleted` is the
    /// preview's own `isDeleted`; `size` the file's size (the preview's content), for "too large"; `showsText` false when
    /// the preview renders an image or PDF (a buffer refused as binary needs no warning over it); `offersSaveCopy` false when
    /// the host has no Save a Copy sheet.
    public static func notice(editor: Editor?, deleted: Bool, size: Int64?, showsText: Bool = true, offersSaveCopy: Bool = true) -> Notice? {
        if deleted || editor?.readOnlyReason == .deleted && editor?.showsEditor == true {
            return Notice(
                tint: .warning, symbol: "trash", text: String(localized: "This file was deleted. Showing what it held last.", bundle: #bundle),
                editAnyway: false, id: "preview-deleted-banner"
            )
        }
        guard let editor, showsText else { return nil }
        let reason: EditorReadOnlyReason? = switch editor.phase {
        case .previewOnly(let reason): reason
        case .open, .reconnecting: editor.isEditable ? nil : editor.readOnlyReason
        case .loading, .failed: nil
        }
        guard let reason else { return nil }
        let saveCopy = offersSaveCopy && editor.canSaveCopy
        // A file the person edited that then lost editability says so in the strip ("Can't save"); the bar stays only
        // to offer the copy that keeps those edits (#1175).
        if editor.editedHere, reason == .noWritePermission, !saveCopy { return nil }
        switch reason {
        case .outsideWorkspace:
            return Notice(
                tint: .info, symbol: "lock",
                text: String(localized: "Outside this session's workspace. Read-only so a stray keystroke never saves here.", bundle: #bundle),
                editAnyway: editor.canUnlock, saveCopy: saveCopy, id: "preview-notice-text"
            )
        case .tooLarge:
            let limit = sizeText(Int64(EditorLimits.maxBytes))
            let shown = sizeText(Int64(FileContent.maxTextBytes))
            let text = size.map {
                String(localized: "Too large to edit (\(sizeText($0)), the limit is \(limit)). Showing the first \(shown).", bundle: #bundle)
            } ?? String(localized: "Too large to edit (the limit is \(limit)). Showing the first \(shown).", bundle: #bundle)
            return warning(text)
        case .noWritePermission:
            var notice = warning(String(localized: "Read-only: Percolator has no permission to write this file.", bundle: #bundle))
            notice.saveCopy = saveCopy
            return notice
        case .binary:
            return warning(String(localized: "Read-only: this file holds binary data.", bundle: #bundle))
        case .notUTF8:
            return warning(String(localized: "Read-only: this file isn't UTF-8 text.", bundle: #bundle))
        case .deleted, .unknown:
            return nil
        }
    }

    private static func warning(_ text: String) -> Notice {
        Notice(tint: .warning, symbol: nil, text: text, editAnyway: false, id: "preview-notice-text")
    }

    /// Binary units (the limits are MiB) under the familiar names: 4 MiB reads "4 MB".
    static func sizeText(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .memory)
    }
}

extension EditorPresentation.Editor {
    /// `session`'s state for the rules; `editedHere` is the host's.
    @MainActor
    public init(_ session: EditorSession, editedHere: Bool) {
        let phase: Phase = switch session.phase {
        case .loading: .loading
        case .open: .open
        case .reconnecting: .reconnecting
        case .previewOnly(let reason): .previewOnly(reason)
        case .unsupported: .previewOnly(nil)
        case .failed: .failed
        }
        self.init(
            phase: phase, isEditable: session.isEditable, readOnlyReason: session.readOnlyReason, canUnlock: session.canUnlock,
            hasPendingEdits: session.hasPendingEdits, droppedEdits: session.droppedEdits?.message, editedHere: editedHere,
            saveReport: session.saveReport,
            canSaveCopy: session.canSaveCopy
        )
    }
}
