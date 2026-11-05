import Foundation
import PercolatorProtocol

extension DaemonClient {
    /// A lane on the video stream `streamID` (from `simulator.attach`) feeding `sink`. Not started: call `start()`.
    /// A lane already open on that id is finished and replaced. On a closed client the lane is returned finished.
    public func openSimulatorLane(
        streamID: UInt32, sink: any SimulatorFrameSink, maxLongSide: UInt16, codecPrefs: [SimulatorCodec],
        clock: @escaping @Sendable () -> UInt64 = { DispatchTime.now().uptimeNanoseconds / 1000 }
    ) -> SimulatorLane {
        let lane = SimulatorLane(
            streamID: streamID, sink: sink, maxLongSide: maxLongSide, codecPrefs: codecPrefs, clock: clock,
            send: { [weak self] message in
                guard let self else { return }
                try? await self.sendRaw(message.frame(streamID: streamID))
            }
        )
        if isClosed {
            lane.finish()
            return lane
        }
        simulatorLanes.removeValue(forKey: streamID)?.finish()
        simulatorLanes[streamID] = lane
        return lane
    }

    /// Stops the lane (`stop(.normal)` if it was running), removes its routing and ends its state stream.
    public func closeSimulatorLane(_ lane: SimulatorLane) async {
        if simulatorLanes[lane.streamID] === lane { simulatorLanes[lane.streamID] = nil }
        await lane.stop()
        lane.finish()
    }

    /// A data frame on a video stream: to its lane; unknown ids and undecodable bytes are ignored.
    func deliverSimulatorLane(_ data: TerminalData) {
        guard let lane = simulatorLanes[data.streamID], let message = SimulatorLaneMessage(data: data) else { return }
        lane.enqueue(message)
    }

    /// Connection teardown: every lane's state ends `.stopped`.
    func finishSimulatorLanes() {
        let lanes = simulatorLanes.values
        simulatorLanes.removeAll()
        for lane in lanes { lane.finish() }
    }
}
