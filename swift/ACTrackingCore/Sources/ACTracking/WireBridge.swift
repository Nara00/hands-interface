import ACTrackingCore
import ACWire
import Foundation

extension WireHand {
    /// The wire form of a tracked hand: same normalised image coordinates, no world landmarks.
    public init(_ hand: TrackedHand) {
        self.init(presence: hand.presence, handednessRaw: hand.handednessRaw, landmarks: hand.landmarks)
    }
}

extension HandTracker {
    /// The packet for the frame just processed. Times are the caller's (sender clock, nanoseconds);
    /// `deliveryMicros` is capture timestamp -> frame callback, `processMicros` callback -> now.
    public func packet(seq: UInt32, captureTimeNs: UInt64, sendTimeNs: UInt64, ranDetector: Bool,
                       deliveryMicros: UInt16 = 0, processMicros: UInt16 = 0) -> HandPacket {
        var p = HandPacket(seq: seq, captureTimeNs: captureTimeNs, sendTimeNs: sendTimeNs,
                           imageWidth: core.imageWidth, imageHeight: core.imageHeight, ranDetector: ranDetector,
                           deliveryMicros: deliveryMicros,
                           cropMicros: UInt16(clamping: Int((timings.detectorCrop + timings.landmarkCrop) * 1000)),
                           inferenceMicros: UInt16(clamping: Int((timings.detectorInference + timings.landmarkInference) * 1000)),
                           processMicros: processMicros)
        let n = min(core.handCount, 2)
        p.handCount = n
        if n > 0 { p.hand0 = WireHand(core.hand(at: 0)) }
        if n > 1 { p.hand1 = WireHand(core.hand(at: 1)) }
        return p
    }
}
