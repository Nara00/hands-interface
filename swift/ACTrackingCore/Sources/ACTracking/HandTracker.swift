import ACTrackingCore
import CoreML
import Foundation

/// Wall-clock cost of the stages of one frame, in milliseconds.
public struct FrameTimings: Sendable {
    public var detectorCrop = 0.0
    public var detectorInference = 0.0
    public var landmarkCrop = 0.0
    public var landmarkInference = 0.0
    /// Everything else: decoding, NMS, ROI geometry, de-duplication.
    public var logic = 0.0
    public var total = 0.0
    public var landmarkCalls = 0
}

/// The complete per-frame sequence on real pixels: crop, Core ML, and the state machine of
/// `ACTrackingCore`. Mirrors `MPHandPipeline.process` of the Python specification, including the
/// single batched landmark call when exactly two hands are tracked.
///
/// Not thread-safe: confine an instance to one thread (the capture pipeline's inference thread).
public final class HandTracker {
    public let core: HandTrackingCore
    private let detector: Network
    private let landmark: Network
    private let landmark2: Network?
    public private(set) var timings = FrameTimings()

    private static let landmarkOutputs = ["Identity", "Identity_1", "Identity_2", "Identity_3"]

    public init(models: HandModelURLs, computeUnits: MLComputeUnits, imageWidth: Int, imageHeight: Int,
                maxHands: Int = 2, policy: DetectorPolicy = .mediaPipe) throws {
        core = HandTrackingCore(imageWidth: imageWidth, imageHeight: imageHeight, maxHands: maxHands, policy: policy)
        detector = try Network(url: models.detector, computeUnits: computeUnits, batch: 1, side: MPConstants.detectSize,
                               outputNames: ["Identity", "Identity_1"])
        landmark = try Network(url: models.landmark, computeUnits: computeUnits, batch: 1, side: MPConstants.landmarkSize,
                               outputNames: Self.landmarkOutputs)
        if let u = models.landmarkBatch2, maxHands >= 2 {
            landmark2 = try Network(url: u, computeUnits: computeUnits, batch: 2, side: MPConstants.landmarkSize,
                                    outputNames: Self.landmarkOutputs)
        } else {
            landmark2 = nil
        }
    }

    public func reset() { core.reset() }

    /// Runs every network once on its current (blank) input and discards the result. The first prediction
    /// of a Core ML model pays for loading it onto its compute unit; without this the first hand to appear
    /// (landmark network) and the first pair of hands (batch-2 network) would each stall a live stream.
    /// Call once before the first frame, on the thread that will own the tracker. Tracking state is untouched.
    public func warmUp() throws {
        try detector.predict()
        try landmark.predict()
        try landmark2?.predict()
    }

    @inline(__always) private static func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) * 1e-6 }

    /// Process one frame. Hands are then available from `core.handCount` / `core.hand(at:)`.
    ///
    /// If a model call throws, the frame is abandoned (`HandTrackingCore.abortFrame`): no hands, nothing
    /// tracked into the next frame, and the tracker is ready for the next call. The error is rethrown.
    @discardableResult
    public func process(_ frame: PixelSource) throws -> FrameSummary {
        do { return try processFrame(frame) } catch {
            core.abortFrame()
            timings = FrameTimings()
            throw error
        }
    }

    private func processFrame(_ frame: PixelSource) throws -> FrameSummary {
        var t = FrameTimings()
        let start = Self.now()
        if frame.width != core.imageWidth || frame.height != core.imageHeight {
            core.setImageSize(width: frame.width, height: frame.height)
        }
        let plan = core.beginFrame()
        if plan.detectorDue {
            let a = Self.now()
            FrameCropper.crop(frame, transform: core.detectorCropTransform, size: MPConstants.detectSize,
                              border: .constantZero, into: detector.inputPointer)
            let b = Self.now()
            try detector.predict()
            let c = Self.now()
            core.submitDetectorOutput(rawBoxes: UnsafeBufferPointer(detector.outputs[0]),
                                      rawScores: UnsafeBufferPointer(detector.outputs[1]))
            t.detectorCrop = b - a
            t.detectorInference = c - b
        }
        let n = core.roiCount
        let side = MPConstants.landmarkSize
        if n == 2, let net = landmark2 {
            let a = Self.now()
            for i in 0..<2 {
                FrameCropper.crop(frame, transform: core.landmarkCropTransform(at: i), size: side, border: .replicate,
                                  into: net.inputPointer + i * side * side * 3)
            }
            let b = Self.now()
            try net.predict()
            let c = Self.now()
            for i in 0..<2 { submit(net, row: i, roi: i) }
            t.landmarkCrop = b - a
            t.landmarkInference = c - b
            t.landmarkCalls = 1
        } else {
            for i in 0..<n {
                let a = Self.now()
                FrameCropper.crop(frame, transform: core.landmarkCropTransform(at: i), size: side, border: .replicate,
                                  into: landmark.inputPointer)
                let b = Self.now()
                try landmark.predict()
                let c = Self.now()
                submit(landmark, row: 0, roi: i)
                t.landmarkCrop += b - a
                t.landmarkInference += c - b
                t.landmarkCalls += 1
            }
        }
        let summary = core.endFrame()
        t.total = Self.now() - start
        t.logic = t.total - t.detectorCrop - t.detectorInference - t.landmarkCrop - t.landmarkInference
        timings = t
        return summary
    }

    @inline(__always) private func submit(_ net: Network, row: Int, roi: Int) {
        let lm = UnsafeBufferPointer(rebasing: net.outputs[0][(row * 63)..<(row * 63 + 63)])
        let world = UnsafeBufferPointer(rebasing: net.outputs[3][(row * 63)..<(row * 63 + 63)])
        core.submitLandmarks(roiIndex: roi, landmarks: lm, presence: net.outputs[1][row], handedness: net.outputs[2][row], world: world)
    }
}
