#if os(macOS)
import Darwin
import Foundation
import PercolatorProtocol

/// `percolator-issue-link`'s run (#1709): stdin and stdout speak Chromium's native messaging, stderr goes to the browser's log.
public enum IssueLinkHelper {
    public static let name = "percolator-issue-link"
    public static let socketName = "issue-link.sock"

    public static func socket(root: URL = PercolatorHome.root()) -> URL { root.appending(path: socketName) }

    /// The browser that may use the helper: its extension is ours (the browser passes its origin first) and the process that
    /// started it is a browser we know.
    static func browser(
        arguments: [String], flavor: ExtensionFlavor, parentSatisfies: (String) -> Bool
    ) -> ChromiumBrowser? {
        guard arguments.dropFirst().first == flavor.origin else { return nil }
        return ChromiumBrowser.all.first { parentSatisfies($0.requirement) }
    }

    /// Returns the exit status: when stdin ends, on a message that isn't the extension's, or when the app refuses the helper.
    public static func run(arguments: [String] = CommandLine.arguments) async -> Int32 {
        let flavor: ExtensionFlavor = PercolatorHome.isDebugBuild ? .debug : .release
        let parent = getppid()
        guard let browser = browser(arguments: arguments, flavor: flavor, parentSatisfies: { CodeSignature.program(of: parent, satisfies: $0) }) else {
            FileHandle.standardError.write(Data("\(name): started by something else than Percolator's extension\n".utf8))
            return 1
        }
        // A browser that went away must not end a write with a signal.
        signal(SIGPIPE, SIG_IGN)
        let socket = socket().path
        let relay = IssueLinkRelay(
            browser: browser.id, scheme: flavor.scheme, dial: { try await SocketTransport.connect(unixPath: socket) },
            reply: { try? FileHandle.standardOutput.write(contentsOf: NativeMessageDecoder.encode($0)) })
        return await withTaskGroup(of: Int32.self) { group in
            group.addTask {
                await relay.run()
                return 0
            }
            group.addTask { await read(input(), into: relay) }
            let status = await group.next() ?? 0
            group.cancelAll()
            // stdin's reader may sit in a read no cancel ends.
            exit(status)
        }
    }

    static func read(_ input: AsyncStream<Data>, into relay: IssueLinkRelay) async -> Int32 {
        var decoder = NativeMessageDecoder()
        for await bytes in input {
            guard let messages = try? decoder.append(bytes) else { return 1 }
            for message in messages where await !relay.receive(message) { return 1 }
        }
        return 0
    }

    private static func input() -> AsyncStream<Data> {
        AsyncStream { continuation in
            let thread = Thread {
                while true {
                    let bytes = FileHandle.standardInput.availableData
                    if bytes.isEmpty { return continuation.finish() }
                    continuation.yield(bytes)
                }
            }
            thread.name = "percolator-issue-link.stdin"
            thread.start()
        }
    }
}
#endif
