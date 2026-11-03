import CoreTransferable
import PercolatorClient
import PercolatorProtocol
import UniformTypeIdentifiers

extension UTType {
    /// A dragged tab (#265); exported by the app (`project.yml` `UTExportedTypeDeclarations`), conforms to `public.data`.
    static let percolatorSurface = UTType(exportedAs: "com.butitworks.percolator.surface", conformingTo: .data)
}

/// A tab drags as a `TabDragPayload` (its session + `Surface`, wire JSON: an unknown kind keeps its fields). Only this
/// app reads it; a payload without a session (or unreadable) fails to decode and drops nothing.
extension TabDragPayload: @retroactive Transferable {
    public static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .percolatorSurface)
    }
}
