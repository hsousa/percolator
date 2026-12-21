import Foundation
import PercolatorClient
import PercolatorProtocol

extension ComposerDraft.Hooks {
    /// A hosted agent draft's hooks (both apps): sends hold the agent's shared session for the call (the tab may be gone
    /// by then); `store`: the project's image size over this client's (#271) and `attachment.derive` on its connection.
    @MainActor public static func host(
        agent: AgentID, sessions: AgentSessionRegistry, store: DaemonStore?,
        clientImageSize: @escaping @MainActor () -> ImageSizePreset,
        persistText: @escaping @MainActor (String) -> Void,
        persistAttachments: @escaping @MainActor (ComposerAttachments) -> Void,
        didSend: @escaping @MainActor () -> Void = {}
    ) -> ComposerDraft.Hooks {
        weak let weakStore = store
        let imageSize: @MainActor () -> ImageSizePreset = {
            let client = clientImageSize()
            guard let store = weakStore else { return client }
            return ImageSizePolicy.effective(client: client, agent: agent, store: store)
        }
        var derive: (@MainActor (AttachmentID, ImageSizePreset) async throws -> AttachmentInfo)?
        if store != nil {
            derive = { id, preset in
                guard let store = weakStore else { throw ClientError.connectionClosed }
                return try await store.deriveAttachment(agent: agent, id: id, imageSize: preset)
            }
        }
        return ComposerDraft.Hooks(
            send: { text, attachments, terms in
                let lease = SessionLease.acquire(agent, from: sessions)
                defer { lease.release() }
                if await lease.session.sendTyped(
                    text, attachments: attachments, declining: terms.declining, delivery: terms.delivery
                ) { return .sent }
                return .refused(lease.session.lastSendError)
            },
            persistText: persistText, persistAttachments: persistAttachments, imageSize: imageSize, derive: derive,
            didSend: didSend)
    }
}

extension ComposerAttachmentsInput {
    /// The input over a host's registries: its previews, and Quick Look files in `files` (a local original as it is while
    /// the draft knows it, bytes written out, else the stored bytes, quarantined from a remote host, #536).
    @MainActor public static func hosted(
        draft: ComposerDraft, agent: AgentID, host: HostScope, files: AttachmentPreviewFiles = .shared, testAttachFile: URL? = nil
    ) -> ComposerAttachmentsInput {
        let previews = host.attachmentPreviews
        // The stored bytes of an attachment as a Quick Look file; the composer and the transcript share it. A remote host's
        // copy is quarantined (#536); one that can't be is no preview.
        let storedFile: @MainActor (AttachmentInfo) async -> URL? = { [weak host] info in
            guard case .data(let data) = await previews.outcome(agent: agent, id: info.id), let host else { return nil }
            return try? await files.file(for: data, from: host)
        }
        return ComposerAttachmentsInput(
            draft: draft, previews: previews,
            previewFile: { item, source in
                switch source {
                case .file(let url)?: return url
                case .data(let bytes, let name, _)?:
                    return try? await files.file(for: bytes, name: name, key: item.token?.rawValue.uuidString ?? "\(item.number)")
                case nil:
                    guard let info = item.info else { return nil }
                    return await storedFile(info)
                }
            },
            testAttachFile: testAttachFile, transcriptPreviewFile: storedFile)
    }
}
