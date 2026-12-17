import Darwin
import Foundation
import PercolatorProtocol
import UniformTypeIdentifiers

extension AttachmentService {
    /// A session file committed as if uploaded for `agent` (#1425, a panel's `composer.insert` of a path): `url` (already
    /// through the read scope) opened `O_NOFOLLOW_ANY|O_NONBLOCK`, a regular file of at most `AttachmentLimits.maxFileBytes`
    /// (a file still growing past it while copied is refused too), copied into `.uploads/` from that descriptor on the I/O
    /// queue to completion (the descriptor is always closed, even for a caller gone meanwhile), then hashed and committed
    /// like `finish` (unsent: swept like any unsent upload). Missing or behind a symlink `notFound`; unreadable
    /// `permissionDenied`; not a regular file `invalidRequest`; too large `attachmentTooLarge`.
    func ingest(file url: URL, agent: AgentID) async throws -> AttachmentInfo {
        var name = url.lastPathComponent
        while name.utf8.count > AttachmentLimits.maxNameBytes { name.removeLast() }
        let shown = name
        let (location, session) = try await location(for: agent)
        let staged = try store.makeUploadFile(in: location)
        let service = self
        let copied = await BlockingIO.runToCompletion { () -> Result<Int64, ProtocolError> in
            Result { () throws(ProtocolError) -> Int64 in
                try Self.copyRegular(url, name: shown, to: staged) { size throws(ProtocolError) in
                    do { try service.checkDiskSpace(for: size, name: shown, in: location) } catch let error as ProtocolError {
                        throw error
                    } catch {
                        throw ProtocolError(code: .internalError, message: error.localizedDescription)
                    }
                }
            }
        }
        let size: Int64
        do { size = try copied.get() } catch {
            try? FileManager.default.removeItem(at: staged)
            throw error
        }
        let mimeType = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        let upload = ConnectionUploads.Finished(
            agent: agent, session: session, location: location, name: shown, mimeType: mimeType, size: size, file: staged, holds: nil)
        return try await finish(upload)
    }

    /// Copies the regular file at `url` into `staged`, never through a symlink and never blocking on a FIFO; `room` is asked
    /// with the file's size before a byte is copied. At most `maxFileBytes` are copied: more is `attachmentTooLarge`.
    /// Returns the bytes copied.
    static func copyRegular(
        _ url: URL, name: String, to staged: URL, room: (Int64) throws(ProtocolError) -> Void
    ) throws(ProtocolError) -> Int64 {
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else {
            let code = errno
            if code == EACCES || code == EPERM { throw ProtocolError(code: .permissionDenied, message: "\(name) can't be read") }
            throw ProtocolError(code: .notFound, message: "No file \(name)")
        }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            throw ProtocolError(code: .invalidRequest, message: "Only a file can be attached")
        }
        let tooLarge = ProtocolError(code: .attachmentTooLarge, message: "\(name) is too large to attach")
        guard Int64(info.st_size) <= AttachmentLimits.maxFileBytes else { throw tooLarge }
        try room(Int64(info.st_size))
        return try copy(from: FileHandle(fileDescriptor: descriptor, closeOnDealloc: false), to: staged, limit: AttachmentLimits.maxFileBytes) {
            tooLarge
        } failed: { error in
            ProtocolError(code: .internalError, message: "Couldn't copy \(name): \(error.localizedDescription)")
        }
    }

    /// `reader` to its end into `staged`; more than `limit` bytes is `tooLarge()`, any other failure `failed`.
    static func copy(
        from reader: FileHandle, to staged: URL, limit: Int64, tooLarge: () -> ProtocolError, failed: (any Error) -> ProtocolError
    ) throws(ProtocolError) -> Int64 {
        let writer: FileHandle
        do { writer = try FileHandle(forWritingTo: staged) } catch { throw failed(error) }
        defer { try? writer.close() }
        var total: Int64 = 0
        while true {
            let chunk: Data
            do { chunk = try reader.read(upToCount: 1 << 20) ?? Data() } catch { throw failed(error) }
            if chunk.isEmpty { return total }
            total += Int64(chunk.count)
            guard total <= limit else { throw tooLarge() }
            do { try writer.write(contentsOf: chunk) } catch { throw failed(error) }
        }
    }
}
