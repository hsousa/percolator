import CoreGraphics
import Foundation
import ObjectiveC

// Live accessibility tree (thin: the walk and every rule live in `UITreeBuilder`). Mechanism: macOS's private
// AccessibilityPlatformTranslation `AXPTranslator` turns the simulator's iOS accessibility into `AXPMacPlatformElement`s;
// each element read becomes an `AXPTranslatorRequest` the translator hands to our token delegate, which forwards it
// with `-[SimDevice sendAccessibilityRequestAsync:completionQueue:completionHandler:]` (approach as idb's
// FBSimulatorAccessibilityCommands, MIT; selectors re-found by runtime introspection on Xcode 27 / iOS 27.0).

/// The classes, protocol and selectors the live tree reads.
enum AXTranslatorAPI {
    static let frameworkPath =
        "/System/Library/PrivateFrameworks/AccessibilityPlatformTranslation.framework/AccessibilityPlatformTranslation"
    static let sharedInstance = sel_registerName("sharedInstance")
    static let setBridgeTokenDelegate = sel_registerName("setBridgeTokenDelegate:")
    static let frontmost = sel_registerName("frontmostApplicationWithDisplayId:bridgeDelegateToken:")
    static let platformElement = sel_registerName("macPlatformElementFromTranslation:")
    static let setToken = sel_registerName("setBridgeDelegateToken:")
    static let emptyResponse = sel_registerName("emptyResponse")
    static let sendRequest = sel_registerName("sendAccessibilityRequestAsync:completionQueue:completionHandler:")
    static let delegateProtocol = "AXPTranslationTokenDelegateHelper"

    /// dlopen once (a system framework: always present on a Mac that has it, never unloaded).
    static let loaded: Bool = dlopen(frameworkPath, RTLD_NOW) != nil

    /// Framework loads and every class/selector/protocol resolves with the shapes the casts below assume.
    static func resolves() -> Bool {
        guard loaded,
              let translator = NSClassFromString("AXPTranslator"), class_getClassMethod(translator, sharedInstance) != nil,
              class_getInstanceMethod(translator, setBridgeTokenDelegate) != nil,
              class_getInstanceMethod(translator, platformElement) != nil,
              let front = class_getInstanceMethod(translator, frontmost),
              let object = NSClassFromString("AXPTranslationObject"), class_getInstanceMethod(object, setToken) != nil,
              let response = NSClassFromString("AXPTranslatorResponse"), class_getClassMethod(response, emptyResponse) != nil,
              let device = NSClassFromString("SimDevice"), let send = class_getInstanceMethod(device, sendRequest),
              objc_getProtocol(delegateProtocol) != nil
        else { return false }
        return encoding(front) == "@28@0:8I16@20" && encoding(send) == "v40@0:8@16@24@?32"
    }

    private static func encoding(_ method: Method) -> String? { method_getTypeEncoding(method).map { String(cString: $0) } }

    /// Immutable code address.
    nonisolated(unsafe) static let msgSend = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "objc_msgSend")
}

/// The live provider: probe = CoreSimulator device lookup + `AXTranslatorAPI.resolves()`.
public struct AXTranslatorProvider: AccessibilityProvider {
    public init() {}

    public func isAccessibilityAvailable(_ frameworks: LoadedFrameworks?) -> Bool {
        frameworks?.coreSimulator != nil && SimDisplayAPI.resolvesDeviceLookup() && AXTranslatorAPI.resolves()
    }

    public func frontmostTree(udid: String, developerDir: String, orientation: DeviceOrientation, contentFollows: Bool)
        async throws(UITreeError) -> UITreeSnapshot {
        guard UUID(uuidString: udid) != nil else { throw .unavailable("invalid udid") }
        guard !developerDir.isEmpty else { throw .unavailable("no developer directory") }
        return try await AXTreeReader.shared.read(udid: udid, developerDir: developerDir, orientation: orientation,
                                               contentFollows: contentFollows)
    }
}

/// Owns the process-wide translator delegate and the one serial queue every AX call runs on.
final class AXTreeReader: @unchecked Sendable {
    static let shared = AXTreeReader()
    /// Whole walk; then `.timedOut`. Each request waits at most `requestWait` (a hung one turns into an empty answer).
    static let walkBudget: TimeInterval = 10
    static let requestWait: DispatchTimeInterval = .seconds(2)

    private let queue = DispatchQueue(label: "percolator-sim-worker.ax")
    private let bridge = AXTokenBridge()
    // Confined to `queue`.
    private var devices: [String: AnyObject] = [:]
    private var installed = false

    func read(udid: String, developerDir: String, orientation: DeviceOrientation, contentFollows: Bool)
        async throws(UITreeError) -> UITreeSnapshot {
        let stop = StopFlag()
        let result: Result<UITreeSnapshot, UITreeError> = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queue.async { [self] in
                    let outcome = autoreleasepool {
                        Result { () throws(UITreeError) in try walk(udid, developerDir, orientation, contentFollows, stop) }
                    }
                    continuation.resume(returning: outcome)
                }
            }
        } onCancel: {
            stop.cancel()
        }
        return try result.get()
    }

    private func walk(_ udid: String, _ developerDir: String, _ orientation: DeviceOrientation, _ contentFollows: Bool,
                      _ stop: StopFlag) throws(UITreeError) -> UITreeSnapshot {
        if stop.cancelled { throw .cancelled }
        let device = try bootedDevice(udid, developerDir)
        guard let msgSend = AXTranslatorAPI.msgSend,
              let translatorClass = NSClassFromString("AXPTranslator") as? NSObject.Type,
              let translator = translatorClass.perform(AXTranslatorAPI.sharedInstance)?.takeUnretainedValue() as? NSObject
        else { throw .unavailable("no AXPTranslator") }
        if !installed {
            // The translator holds its delegate weakly: `bridge` lives as long as this reader (the process).
            translator.perform(AXTranslatorAPI.setBridgeTokenDelegate, with: bridge)
            installed = true
        }
        let token = UUID().uuidString
        let deadline = Date().addingTimeInterval(Self.walkBudget)
        bridge.register(token, device: device, deadline: deadline, stop: stop)
        defer { bridge.unregister(token) }

        typealias Frontmost = @convention(c) (AnyObject, Selector, UInt32, NSString) -> Unmanaged<AnyObject>?
        guard let translation = unsafeBitCast(msgSend, to: Frontmost.self)(
            translator, AXTranslatorAPI.frontmost, 0, token as NSString)?.takeUnretainedValue() as? NSObject
        else {
            if stop.cancelled { throw .cancelled }
            throw Date() > deadline ? .timedOut : .noFrontmostApp
        }
        translation.perform(AXTranslatorAPI.setToken, with: token)
        guard let element = translator.perform(AXTranslatorAPI.platformElement, with: translation)?
            .takeUnretainedValue() as? NSObject
        else { throw .noFrontmostApp }
        do {
            return try UITreeBuilder.build(root: LiveAXNode(element, token: token), orientation: orientation,
                                         contentFollows: contentFollows) {
                stop.cancelled || Date() > deadline
            }
        } catch .timedOut where stop.cancelled {
            throw .cancelled
        }
    }

    private func bootedDevice(_ udid: String, _ developerDir: String) throws(UITreeError) -> AnyObject {
        let device: AnyObject
        if let cached = devices[udid] {
            device = cached
        } else {
            do {
                device = try SimDisplayAPI.device(udid: udid, developerDir: developerDir)
            } catch {
                throw .unavailable(error.why)
            }
            devices[udid] = device
        }
        guard SimDisplayAPI.uint64(device, SimDisplayAPI.deviceState) == SimDisplayAPI.booted else {
            throw .unavailable("device not booted")
        }
        return device
    }
}

/// Cancellation seen by the queue-confined walk.
final class StopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    var cancelled: Bool { lock.withLock { flag } }
    func cancel() { lock.withLock { flag = true } }
}

/// `AXPTranslationTokenDelegateHelper`: the translator asks it, per token, for a block that answers one request. The
/// block runs synchronously on the reader's queue; it forwards to the token's SimDevice and waits (bounded) for the
/// reply on a separate queue. Past the deadline or after cancel it answers empty without asking the device.
final class AXTokenBridge: NSObject, @unchecked Sendable {
    private struct Entry {
        var device: AnyObject
        var deadline: Date
        var stop: StopFlag
    }

    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private let replies = DispatchQueue(label: "percolator-sim-worker.ax-replies")

    override init() {
        super.init()
        if let proto = objc_getProtocol(AXTranslatorAPI.delegateProtocol) { class_addProtocol(Self.self, proto) }
    }

    func register(_ token: String, device: AnyObject, deadline: Date, stop: StopFlag) {
        lock.withLock { entries[token] = Entry(device: device, deadline: deadline, stop: stop) }
    }

    func unregister(_ token: String) { _ = lock.withLock { entries.removeValue(forKey: token) } }

    @objc(accessibilityTranslationDelegateBridgeCallbackWithToken:)
    func callback(_ token: NSString) -> @convention(block) (AnyObject) -> AnyObject? {
        let entry = lock.withLock { entries[token as String] }
        let replies = self.replies
        return { request in
            guard let entry, !entry.stop.cancelled, Date() < entry.deadline, let msgSend = AXTranslatorAPI.msgSend else {
                return Self.empty()
            }
            let answer = ReplyBox()
            let done = DispatchSemaphore(value: 0)
            typealias Send = @convention(c) (AnyObject, Selector, AnyObject, DispatchQueue,
                                             @escaping @convention(block) (AnyObject?) -> Void) -> Void
            unsafeBitCast(msgSend, to: Send.self)(entry.device, AXTranslatorAPI.sendRequest, request, replies) { response in
                answer.set(response)
                done.signal()
            }
            _ = done.wait(timeout: .now() + AXTreeReader.requestWait)
            return answer.get() ?? Self.empty()
        }
    }

    /// Frames are already in the app's points; nothing to convert.
    @objc(accessibilityTranslationConvertPlatformFrameToSystem:withToken:)
    func convert(_ rect: CGRect, token: NSString) -> CGRect { rect }

    @objc(accessibilityTranslationRootParentWithToken:)
    func rootParent(_ token: NSString) -> AnyObject? { nil }

    private static func empty() -> AnyObject? {
        (NSClassFromString("AXPTranslatorResponse") as? NSObject.Type)?.perform(AXTranslatorAPI.emptyResponse)?
            .takeUnretainedValue()
    }
}

private final class ReplyBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: AnyObject?
    func set(_ response: AnyObject?) { lock.withLock { value = response } }
    func get() -> AnyObject? { lock.withLock { value } }
}

/// One `AXPMacPlatformElement` (an NSAccessibilityElement): attributes read by KVC, each guarded by `responds(to:)`
/// (KVC on a missing key would raise). Children get the walk's token before they are read.
struct LiveAXNode: AXNodeReading {
    let element: NSObject
    let token: String

    init(_ element: NSObject, token: String) {
        self.element = element
        self.token = token
        if let translation = read("translation") as? NSObject { translation.perform(AXTranslatorAPI.setToken, with: token) }
    }

    var role: String { read("accessibilityRole") as? String ?? "" }
    var label: String? { Self.text(read("accessibilityLabel")) }
    var value: String? { Self.text(read("accessibilityValue")) }
    var identifier: String? { read("accessibilityIdentifier") as? String }
    var frame: CGRect { (read("accessibilityFrame") as? NSValue)?.rectValue ?? .zero }
    var enabled: Bool { (read("accessibilityEnabled") as? Bool) ?? true }
    var children: [LiveAXNode] {
        ((read("accessibilityChildren") as? [Any]) ?? []).compactMap { ($0 as? NSObject).map { LiveAXNode($0, token: token) } }
    }

    private func read(_ key: String) -> Any? {
        guard element.responds(to: NSSelectorFromString(key)) else { return nil }
        return element.value(forKey: key)
    }

    /// Strings as is, attributed strings as their text, numbers (switches, sliders) as their description.
    private static func text(_ raw: Any?) -> String? {
        switch raw {
        case let string as String: string
        case let attributed as NSAttributedString: attributed.string
        case let number as NSNumber: number.stringValue
        default: nil
        }
    }
}
