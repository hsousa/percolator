import PercolatorProtocol
import PercolatorSimWorkerKit
import Testing

/// The worker kit duplicates the ring layout (it may not import Protocol); these pin it to `SimulatorRingLayout`.
@Suite(.timeLimit(.minutes(1))) struct RingLayoutCompatibilityTests {
    @Test func constantsMatch() {
        #expect(RingConstants.magic == SimulatorRingLayout.magic)
        #expect(RingConstants.version == SimulatorRingLayout.version)
        #expect(RingConstants.headerSize == SimulatorRingLayout.headerSize)
        #expect(RingConstants.slotCount == SimulatorRingLayout.slotCount)
    }

    @Test func headerOffsetsMatch() {
        #expect(RingConstants.magicOffset == SimulatorRingLayout.magicOffset)
        #expect(RingConstants.versionOffset == SimulatorRingLayout.versionOffset)
        #expect(RingConstants.widthOffset == SimulatorRingLayout.widthOffset)
        #expect(RingConstants.heightOffset == SimulatorRingLayout.heightOffset)
        #expect(RingConstants.bytesPerRowOffset == SimulatorRingLayout.bytesPerRowOffset)
        #expect(RingConstants.slotCountOffset == SimulatorRingLayout.slotCountOffset)
        #expect(RingConstants.latestOffset == SimulatorRingLayout.latestOffset)
        #expect(RingConstants.orientationOffset == SimulatorRingLayout.orientationOffset)
        #expect(RingConstants.epochOffset == SimulatorRingLayout.epochOffset)
        #expect(RingConstants.frameCounterOffset == SimulatorRingLayout.frameCounterOffset)
        #expect(RingConstants.slotSeqOffset == SimulatorRingLayout.slotSeqOffset)
    }

    @Test(arguments: [(16, 2), (4_864, 2_622), (4_096, 1)])
    func slotMathMatches(bytesPerRow: Int, height: Int) {
        #expect(RingConstants.slotSize(bytesPerRow: bytesPerRow, height: height)
            == SimulatorRingLayout.slotSize(bytesPerRow: bytesPerRow, height: height))
        #expect(RingConstants.totalSize(bytesPerRow: bytesPerRow, height: height)
            == SimulatorRingLayout.totalSize(bytesPerRow: bytesPerRow, height: height))
        for index in 0..<SimulatorRingLayout.slotCount {
            #expect(RingConstants.slotOffset(index, bytesPerRow: bytesPerRow, height: height)
                == SimulatorRingLayout.slotOffset(index, bytesPerRow: bytesPerRow, height: height))
        }
    }
}
