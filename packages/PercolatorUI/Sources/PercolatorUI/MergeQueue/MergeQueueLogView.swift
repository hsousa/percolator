import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// Which output to show (#1592): a landing's, or (`entry` nil) the last check of the target branch alone.
public struct MergeQueueLogRequest: Hashable, Identifiable, Sendable {
    public let project: ProjectID
    public let entry: QueuedLanding.ID?
    /// The session's name, or the target branch's.
    public let title: String

    public init(project: ProjectID, entry: QueuedLanding.ID?, title: String) {
        self.project = project
        self.entry = entry
        self.title = title
    }

    public var id: String { "\(project.description)-\(entry ?? "target")" }
}

/// The output of a landing, read again while it runs.
@MainActor @Observable
public final class MergeQueueLogModel {
    static let interval = Duration.seconds(2)
    /// After a landing the project's own command may still print.
    static let landedInterval = Duration.seconds(10)

    public struct Part: Equatable, Identifiable, Sendable {
        public let name: String
        public let lines: [String]
        public let isCut: Bool
        /// Which of the lines ever read comes first: grows as a cut log loses its beginning, so new output is appended and a
        /// selection stays.
        public let firstLineNumber: Int
        public var id: String { name }

        init(_ part: MergeQueueLog.Part, after old: Part?) {
            var lines = part.text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            // Text ending in a newline has no line after it.
            if lines.last?.isEmpty == true { lines.removeLast() }
            // Cut inside a line, most likely.
            if part.isCut == true, lines.count > 1 { lines.removeFirst() }
            name = part.name
            self.lines = lines
            isCut = part.isCut == true
            firstLineNumber = old.map { $0.firstLineNumber + Self.dropped(from: $0.lines, in: lines) } ?? 0
        }

        /// How many of `old`'s first lines `new` no longer has; all of them when the two don't overlap.
        private static func dropped(from old: [String], in new: [String]) -> Int {
            guard let first = new.first else { return old.count }
            return old.indices.first { index in
                old[index] == first && new.count >= old.count - index && new.prefix(old.count - index).elementsEqual(old[index...])
            } ?? old.count
        }
    }

    public let request: MergeQueueLogRequest
    /// Nil until first read.
    public private(set) var parts: [Part]?
    public private(set) var error: String?
    /// The part shown; nil: the newest.
    public var picked: String?

    @ObservationIgnored private let load: @MainActor () async throws -> MergeQueueLog
    /// When to read again; nil: the output is complete.
    @ObservationIgnored private let next: @MainActor () -> Duration?
    @ObservationIgnored private let clock: any Clock<Duration>

    init(
        request: MergeQueueLogRequest, clock: any Clock<Duration> = ContinuousClock(), next: @escaping @MainActor () -> Duration?,
        load: @escaping @MainActor () async throws -> MergeQueueLog
    ) {
        self.request = request
        self.clock = clock
        self.next = next
        self.load = load
    }

    public convenience init(request: MergeQueueLogRequest, store: DaemonStore) {
        self.init(
            request: request,
            next: { [weak store] in Self.next(request, in: store?.mergeQueue(of: request.project)) },
            load: { [weak store] in
                guard let store else { throw ClientError.connectionClosed }
                return try await store.mergeQueueLog(request.project, entry: request.entry)
            })
    }

    static func next(_ request: MergeQueueLogRequest, in queue: ProjectMergeQueue?) -> Duration? {
        guard let entry = request.entry, let queue else { return nil }
        if queue.entries.contains(where: { $0.id == entry && $0.state != .waiting }) { return interval }
        return queue.recent.contains { $0.id == entry && $0.state == .landed } ? landedInterval : nil
    }

    public var shown: Part? { parts?.first { $0.name == picked } ?? parts?.last }

    /// Until cancelled or nothing more can come: one more read after a run, for its last lines.
    public func follow() async {
        while !Task.isCancelled {
            let next = next()
            await read()
            guard let next else { return }
            do { try await clock.sleep(for: next) } catch { return }
        }
    }

    private func read() async {
        do {
            let log = try await load()
            let read = log.parts.map { part in Part(part, after: parts?.first { $0.name == part.name }) }
            if read != parts { parts = read }
            error = nil
        } catch is CancellationError {
        } catch {
            // What was read stays: a lost connection doesn't take it away.
            if parts == nil { self.error = ErrorMessage.text(for: error) }
        }
    }
}

/// A landing's output, one part at a time. The host gives it its frame and the way out.
/// Ids: `merge-queue-log`, `merge-queue-log-part`, `merge-queue-log-empty`.
public struct MergeQueueLogView: View {
    @Bindable var model: MergeQueueLogModel

    public init(model: MergeQueueLogModel) { self.model = model }

    public var body: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            Text(verbatim: model.request.title).font(.headline).lineLimit(1).truncationMode(.middle)
            if let parts = model.parts, parts.count > 1 {
                Picker(selection: Binding(get: { model.shown?.name ?? "" }, set: { model.picked = $0 })) {
                    ForEach(parts) { Text(verbatim: MergeQueueWords.logPart($0.name)).tag($0.name) }
                } label: {
                    Text("Output", bundle: .module)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityIdentifier("merge-queue-log-part")
            }
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .task { await model.follow() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("merge-queue-log")
    }

    @ViewBuilder private var content: some View {
        if let part = model.shown {
            if part.isCut {
                Text("The beginning is left out.", bundle: .module).font(.caption).foregroundStyle(.secondary)
            }
            // Another part is another text: neither its lines nor its scroll position carry over.
            SlotOutputTextView(lines: part.lines, firstLineNumber: part.firstLineNumber).id(part.name)
        } else if let error = model.error {
            ContentUnavailableView { Label { Text(verbatim: error) } icon: { Image(systemName: "exclamationmark.triangle") } }
                .emptyStateFill()
        } else if model.parts == nil {
            DelayedProgressView()
        } else {
            ContentUnavailableView {
                Label { Text("No Output", bundle: .module) } icon: { Image(systemName: "text.alignleft") }
            }
            .emptyStateFill()
            .accessibilityIdentifier("merge-queue-log-empty")
        }
    }
}
