import Foundation
import PercolatorClient
import PercolatorProtocol
import SafariServices

/// The native half of the Safari issue extension (#1710, ADR 0077), sandboxed: passes the scripts' questions to the app over the
/// app group's socket. Logic: Client `SafariIssueLink`.
final class SafariExtensionHandler: NSObject, NSExtensionRequestHandling {
    /// Shared: a newer request of the same scripts ends their older one.
    private static let link = SafariIssueLink(
        scheme: (PercolatorHome.isDebugBuild ? ExtensionFlavor.debug : .release).scheme,
        dial: {
            guard let socket = SafariIssueLink.socket() else { throw POSIXError(.EPERM) }
            return try await SocketTransport.connect(unixPath: socket.path)
        })

    /// `NSExtensionContext` may be completed from any thread; used once.
    private struct Request: @unchecked Sendable {
        let context: NSExtensionContext
    }

    func beginRequest(with context: NSExtensionContext) {
        let message = (context.inputItems.first as? NSExtensionItem)?.userInfo?[SFExtensionMessageKey]
        let data = message.flatMap { JSONSerialization.isValidJSONObject($0) ? try? JSONSerialization.data(withJSONObject: $0) : nil } ?? Data()
        let request = Request(context: context)
        Task {
            let answer = await Self.link.answer(data)
            let response = NSExtensionItem()
            response.userInfo = [SFExtensionMessageKey: (try? JSONSerialization.jsonObject(with: answer)) ?? [:]]
            request.context.completeRequest(returningItems: [response])
        }
    }
}
