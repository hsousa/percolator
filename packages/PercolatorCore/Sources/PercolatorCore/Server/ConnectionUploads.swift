import Foundation
import PercolatorProtocol

/// One connection's uploads in progress (`attachment.begin` … chunks … `finish`/`cancel`). Owned by `DaemonServer.run`'s read
/// loop, so chunks are written in order with no locking; `discardAll` runs when the connection ends.
struct ConnectionUploads {
    static let maxOpen = 16

    struct Finished: Sendable {
        let agent: AgentID
        let session: SessionID
        let location: AttachmentLocation
        let name: String
        let mimeType: String
        let size: Int64
        let file: URL
    }

    private struct Pending {
        let finished: Finished
        let handle: FileHandle
        var received: Int64 = 0
        var failure: String?
    }

    private var nextID: UInt32 = 1
    private var pending: [UInt32: Pending] = [:]

    mutating func begin(agent: AgentID, session: SessionID, location: AttachmentLocation, name: String, mimeType: String, size: Int64, file: URL) throws -> UInt32 {
        guard pending.count < Self.maxOpen else {
            try? FileManager.default.removeItem(at: file)
            throw ProtocolError(code: .invalidRequest, message: "Too many uploads at once")
        }
        let handle: FileHandle
        do {
            handle = try FileHandle(forWritingTo: file)
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
        let id = nextID
        nextID &+= 1
        pending[id] = Pending(
            finished: Finished(agent: agent, session: session, location: location, name: name, mimeType: mimeType, size: size, file: file),
            handle: handle
        )
        return id
    }

    func session(of uploadID: UInt32) -> SessionID? { pending[uploadID]?.finished.session }

    /// Appends a chunk. Unknown ids are ignored; a wrong offset, bytes past `size` or a failed write fail the upload (its
    /// bytes are dropped now; `finish` reports why).
    mutating func receive(_ chunk: UploadChunk) {
        guard var upload = pending[chunk.uploadID], upload.failure == nil else { return }
        if chunk.offset != UInt64(upload.received) {
            upload.failure = "Upload chunk at offset \(chunk.offset), expected \(upload.received)"
        } else if upload.received + Int64(chunk.bytes.count) > upload.finished.size {
            upload.failure = "Upload is longer than its announced \(upload.finished.size) bytes"
        } else {
            do {
                try upload.handle.write(contentsOf: chunk.bytes)
                upload.received += Int64(chunk.bytes.count)
            } catch {
                upload.failure = "Can't store the upload: \(error.localizedDescription)"
            }
        }
        if upload.failure != nil { Self.drop(upload) }
        pending[chunk.uploadID] = upload
    }

    /// Removes the upload; returns it when every announced byte arrived, else throws `invalidRequest` (its file is gone).
    mutating func finish(_ uploadID: UInt32) throws -> Finished {
        guard let upload = pending.removeValue(forKey: uploadID) else {
            throw ProtocolError(code: .invalidRequest, message: "No upload \(uploadID)")
        }
        if let failure = upload.failure { throw ProtocolError(code: .invalidRequest, message: failure) }
        try? upload.handle.close()
        guard upload.received == upload.finished.size else {
            try? FileManager.default.removeItem(at: upload.finished.file)
            throw ProtocolError(code: .invalidRequest, message: "Upload incomplete: \(upload.received) of \(upload.finished.size) bytes")
        }
        return upload.finished
    }

    mutating func cancel(_ uploadID: UInt32) {
        if let upload = pending.removeValue(forKey: uploadID) { Self.drop(upload) }
    }

    mutating func discardAll() {
        for upload in pending.values { Self.drop(upload) }
        pending.removeAll()
    }

    private static func drop(_ upload: Pending) {
        try? upload.handle.close()
        try? FileManager.default.removeItem(at: upload.finished.file)
    }
}
