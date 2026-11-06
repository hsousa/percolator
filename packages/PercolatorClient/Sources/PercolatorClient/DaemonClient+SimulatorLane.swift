import Foundation
import PercolatorProtocol

extension DaemonClient {
    /// A lane on the video stream `streamID` (from `simulator.attach`) feeding `sink`. Not started: call `start()`.
    /// A lane already open on that id is replaced: it ends `.stopped(.superseded)` with nothing sent (the daemon keeps one
    /// stream per connection and id; the new lane's `start` supersedes it there). The new lane's epochs continue after the
    /// last lane's on that id (an ack straggling from the old stream never credits the new one). On a closed client the
    /// lane is returned finished.
    /// `restartOnDecodeFailure` false: 3 consecutive decode failures end it `.decodeFailed` (the owner falls back).
    public func openSimulatorLane(
        streamID: UInt32, sink: any SimulatorFrameSink, maxLongSide: UInt16, codecPrefs: [SimulatorCodec],
        clock: @escaping @Sendable () -> UInt64 = { DispatchTime.now().uptimeNanoseconds / 1000 },
        restartOnDecodeFailure: Bool = true
    ) -> SimulatorLane {
        let previousEpoch = simulatorLanes[streamID]?.lastEpoch ?? simulatorLaneEpochs[streamID] ?? 0
        let lane = SimulatorLane(
            streamID: streamID, sink: sink, maxLongSide: maxLongSide, codecPrefs: codecPrefs, clock: clock,
            send: { [weak self] message in
                guard let self else { return }
                try? await self.sendRaw(message.frame(streamID: streamID))
            },
            restartOnDecodeFailure: restartOnDecodeFailure,
            firstEpoch: previousEpoch &+ 1
        )
        if isClosed {
            lane.finish()
            return lane
        }
        if let replaced = simulatorLanes.removeValue(forKey: streamID) {
            replaced.finish(reason: .superseded)
        }
        simulatorLanes[streamID] = lane
        return lane
    }

    /// Stops the lane (`stop(.normal)` if it was running and still owns its id: a replaced lane's stream is the new
    /// lane's now), removes its routing and ends its state stream.
    public func closeSimulatorLane(_ lane: SimulatorLane) async {
        if simulatorLanes[lane.streamID] === lane {
            simulatorLanes[lane.streamID] = nil
            simulatorLaneEpochs[lane.streamID] = lane.lastEpoch
            await lane.stop()
        }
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
