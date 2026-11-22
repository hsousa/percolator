import Foundation
import PercolatorProtocol

/// The `attachment.*` requests of one connection (`ConnectionUploads` is the run loop's own state, passed in).
extension DaemonServer {
    /// `attachment.begin`: the upload's id, or why it was refused. Remote connections need the agent's session topic.
    static func beginUpload(
        _ params: AttachmentBeginParams, attachments: AttachmentService?, kind: ConnectionKind, topics: Set<SessionID>,
        uploads: inout ConnectionUploads
    ) async -> Response {
        do {
            guard let attachments else { throw ProtocolError(code: .invalidRequest, message: "Attachments aren't available here") }
            guard params.size >= 0 else { throw ProtocolError(code: .invalidRequest, message: "Negative upload size") }
            guard params.size <= AttachmentLimits.maxFileBytes else {
                throw ProtocolError(code: .attachmentTooLarge, message: "\(params.name) is larger than 512 MiB")
            }
            // A pending core agent (#907) has no session: no topic. `location` only names paths; nothing is created before
            // the checks pass. A pending directory is held before the rest is checked, so a move or discard can't slip between
            // the check and the hold (`makeUploadFile` would recreate the moved-away directory).
            let holds = attachments.store.holds
            let location: AttachmentLocation
            let session: SessionID?
            if let project = params.projectID {
                location = try attachments.pendingLocation(project: project, agent: params.agentID)
                session = nil
                holds.hold(location.directory)
            } else {
                let found = try await attachments.location(for: params.agentID)
                if kind.isRemote, !topics.contains(found.session) { throw notSubscribed(found.session) }
                (location, session) = (found.location, found.session)
                holds.hold(location.directory)
            }
            let uploadID: UInt32
            do {
                if params.projectID != nil { try await attachments.requireUnused(params.agentID) }
                try attachments.checkDiskSpace(for: params.size, name: params.name, in: location)
                let file = try attachments.store.makeUploadFile(in: location)
                uploadID = try uploads.begin(
                    agent: params.agentID, session: session, location: location, name: params.name,
                    mimeType: params.mimeType, size: params.size, file: file, holds: holds
                )
            } catch {
                holds.release(location.directory)
                throw error
            }
            return .attachmentUpload(AttachmentUpload(uploadID: uploadID))
        } catch let error as ProtocolError {
            return .failure(error)
        } catch {
            return .failure(ProtocolError(code: .internalError, message: "Can't start the upload"))
        }
    }

    /// `attachment.finish`, up to the hand-off: the finished upload, or the refusal. A remote connection that left the
    /// upload's topic loses the upload.
    static func takeUpload(
        _ target: AttachmentUploadTarget, kind: ConnectionKind, topics: Set<SessionID>, uploads: inout ConnectionUploads
    ) -> Result<ConnectionUploads.Finished, ProtocolError> {
        if kind.isRemote, let session = uploads.session(of: target.uploadID), !topics.contains(session) {
            uploads.cancel(target.uploadID)
            return .failure(notSubscribed(session))
        }
        do {
            return .success(try uploads.finish(target.uploadID))
        } catch {
            return .failure(error as? ProtocolError ?? ProtocolError(code: .internalError, message: "Can't finish the upload"))
        }
    }

    /// An `attachment.read`/`attachment.derive`'s work, run off the read loop; refused first (`readRefusal`), it answers that.
    static func storeWork(
        _ request: Request, attachments: AttachmentService?, kind: ConnectionKind, topics: Set<SessionID>
    ) async -> @Sendable () async -> Response {
        let agent: AgentID
        let work: @Sendable () async -> Response
        switch request {
        case .attachmentRead(let params): (agent, work) = (params.agentID, reading(params, attachments))
        case .attachmentDerive(let params): (agent, work) = (params.agentID, deriving(params, attachments))
        default:
            let refusal = ProtocolError(code: .invalidRequest, message: "\(request.method) is not a store read")
            return { .failure(refusal) }
        }
        if let refusal = await readRefusal(agent, attachments: attachments, kind: kind, topics: topics) { return { .failure(refusal) } }
        return work
    }

    /// Why an `attachment.read`/`attachment.derive` of `agent`'s store is refused before it runs: no store, or an agent
    /// whose session this remote connection hasn't joined.
    static func readRefusal(
        _ agent: AgentID, attachments: AttachmentService?, kind: ConnectionKind, topics: Set<SessionID>
    ) async -> ProtocolError? {
        guard let attachments else { return unavailable }
        guard kind.isRemote, let session = try? await attachments.session(of: agent), !topics.contains(session) else { return nil }
        return notSubscribed(session)
    }

    /// Why a `simulator.*` request is refused before it runs, or nil. A remote connection needs the request's session topic
    /// (like `diff.subscribe`); a screenshot's `attachTo` agent must belong to the request's session, for every connection,
    /// so nothing is captured for an agent of another session. Fails closed: one `simulatorSessionID` names no session for
    /// is `invalidRequest` for every connection.
    static func simulatorRefusal(
        _ request: Request, attachments: AttachmentService?, kind: ConnectionKind, topics: Set<SessionID>
    ) async -> ProtocolError? {
        guard let session = request.simulatorSessionID else {
            return ProtocolError(code: .invalidRequest, message: "simulator request without a session")
        }
        if kind.isRemote, !topics.contains(session) { return notSubscribed(session) }
        guard case .simulatorScreenshot(let params) = request, let agent = params.attachTo else { return nil }
        guard let attachments else { return unavailable }
        guard let owner = try? await attachments.session(of: agent), owner == session else {
            return ProtocolError(code: .notFound, message: "No such agent \(agent) in session \(session)")
        }
        return nil
    }

    /// The off-loop part of `attachment.finish`: hash, classify, commit.
    static func finishing(_ finished: ConnectionUploads.Finished, _ attachments: AttachmentService?) -> @Sendable () async -> Response {
        {
            guard let attachments else { return .failure(unavailable) }
            do { return .attachment(try await attachments.finish(finished)) } catch let error as ProtocolError {
                return .failure(error)
            } catch {
                return .failure(ProtocolError(code: .internalError, message: "Can't store the upload: \(error.localizedDescription)"))
            }
        }
    }

    /// The off-loop part of `attachment.read`.
    static func reading(_ params: AttachmentReadParams, _ attachments: AttachmentService?) -> @Sendable () async -> Response {
        {
            guard let attachments else { return .failure(unavailable) }
            do { return .attachmentData(try await attachments.read(params)) } catch let error as ProtocolError {
                return .failure(error)
            } catch {
                return .failure(ProtocolError(code: .internalError, message: error.localizedDescription))
            }
        }
    }

    /// `attachment.derive`'s work (#271), off the read loop like a read: resizing a large image takes a while.
    static func deriving(_ params: AttachmentDeriveParams, _ attachments: AttachmentService?) -> @Sendable () async -> Response {
        {
            guard let attachments else { return .failure(unavailable) }
            do { return .attachment(try await attachments.derive(params)) } catch let error as ProtocolError {
                return .failure(error)
            } catch {
                return .failure(ProtocolError(code: .internalError, message: error.localizedDescription))
            }
        }
    }

    private static let unavailable = ProtocolError(code: .invalidRequest, message: "Attachments aren't available here")
}
