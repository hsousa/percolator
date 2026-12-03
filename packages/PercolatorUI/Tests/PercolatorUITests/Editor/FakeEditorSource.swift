import Foundation
import PercolatorClient
import PercolatorProtocol

/// A daemon holding one buffer, as `EditorSession` sees it: edits apply and come back as this holder's push; `push`
/// sends another author's ops.
actor FakeEditorSource: EditorSource {
    private(set) var text: String
    private(set) var revision = 0
    private(set) var edits: [[TextOp]] = []
    /// `editor.select` reports (#1174), in order.
    private(set) var selects: [EditorSelectParams] = []
    private var continuation: AsyncStream<EditorEvent>.Continuation?
    private let editable: Bool
    private let reason: EditorReadOnlyReason?
    private var refuseEdits = false
    static let me = TextAuthor("c1")

    private let lineEnding: EditorLineEnding
    /// Reports save outcomes (#1204) from the first revision; nil = an older daemon.
    private let savedRevision: Int?

    init(
        text: String, editable: Bool = true, reason: EditorReadOnlyReason? = nil, lineEnding: EditorLineEnding = .lf, reportsSaves: Bool = false
    ) {
        self.lineEnding = lineEnding
        savedRevision = reportsSaves ? 0 : nil
        self.text = text
        self.editable = editable
        self.reason = reason
    }

    /// Set by `drop`: opens fail like a lost connection (the session stays reconnecting, backing off).
    private var opensFail = false

    /// The hold's stream ends and later opens fail: the session keeps its text, reconnecting.
    func drop() {
        opensFail = true
        continuation?.finish()
    }

    func openEditor(session: SessionID, path: String, unlock: Bool) async throws -> EditorOpening {
        if opensFail { throw URLError(.networkConnectionLost) }
        let (stream, continuation) = AsyncStream.makeStream(of: EditorEvent.self)
        self.continuation = continuation
        let editable = editable || unlock
        let buffer = EditorBuffer(
            bufferID: "b", epoch: "e", revision: revision, text: text, author: Self.me, lineEnding: lineEnding, savedRevision: savedRevision
        )
        return EditorOpening(opened: EditorOpened(editable: editable, reason: editable ? nil : reason, buffer: buffer), events: stream)
    }

    func editEditor(_ params: EditorEditParams) async throws -> Int {
        if refuseEdits { throw ProtocolError(code: .invalidRequest, message: "refused") }
        edits.append(params.ops)
        text = try TextOT.apply(params.ops, to: text)
        revision += 1
        continuation?.yield(.ops(EditorOps(sessionID: params.sessionID, bufferID: "b", epoch: "e", revision: revision, ops: params.ops,
                                           author: Self.me)))
        return revision
    }

    func closeEditor(session: SessionID, bufferID: String) async throws {}

    func selectEditor(_ params: EditorSelectParams) async throws { selects.append(params) }

    /// Another holder's edit.
    func push(_ ops: [TextOp], session: SessionID) throws {
        text = try TextOT.apply(ops, to: text)
        revision += 1
        continuation?.yield(.ops(EditorOps(sessionID: session, bufferID: "b", epoch: "e", revision: revision, ops: ops,
                                           author: TextAuthor("c2"))))
    }

    func refuse() { refuseEdits = true }

    /// The daemon's save outcome push.
    func saved(revision: Int, failure: String? = nil, session: SessionID) {
        continuation?.yield(.saved(EditorSaved(sessionID: session, bufferID: "b", epoch: "e", revision: revision, failure: failure)))
    }
}
