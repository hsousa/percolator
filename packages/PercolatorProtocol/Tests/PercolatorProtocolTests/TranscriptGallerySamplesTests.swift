import Foundation
import Testing
@testable import PercolatorProtocol

/// #1439: the transcript gallery's samples, shared by the demo home and the UI's row gallery.
@Suite(.timeLimit(.minutes(1))) struct TranscriptGallerySamplesTests {
    @Test func everySampleFoldsIntoAConversationOfItsOwnName() {
        let samples = TranscriptGallerySamples.samples(now: Date(timeIntervalSince1970: 0))
        #expect(Set(samples.map(\.name)).count == samples.count)
        for sample in samples {
            var conversation = Conversation()
            for event in sample.events { conversation.apply(event) }
            #expect(!conversation.items.isEmpty, "\(sample.name)")
            // A waiting sample's pending request is the one its session's summary names.
            #expect(conversation.pendingRequests.map(\.id) == (sample.pending == nil ? [] : [TranscriptGallerySamples.requestID]),
                    "\(sample.name)")
        }
    }
}
