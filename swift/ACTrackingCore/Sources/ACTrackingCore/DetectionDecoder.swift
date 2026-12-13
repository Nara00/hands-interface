import Foundation

/// The palm-detector post-processing of `MPHandPipeline._detect_rects` (everything after the model
/// call): decode -> weighted NMS -> letterbox projection -> detection-to-ROI.
///
/// Owns its anchors and scratch buffers, so a decoder can live on the detector's thread while the
/// tracker lives on another. Not thread-safe: one decoder per thread. After a warm-up call, `decode`
/// reuses its buffers (capacity is retained), except that a larger-than-ever detection count grows them.
public final class DetectionDecoder {
    public let anchors: [SIMD4<Float>]
    /// Results of the last `decode` call, per stage (inspectable for parity tests and debugging).
    public private(set) var decoded: [Detection] = []
    public private(set) var suppressed: [Detection] = []
    public private(set) var projected: [Detection] = []
    public private(set) var rois: [ROI] = []
    private var scratch = NMSScratch()

    public init() {
        anchors = generateAnchors()
        decoded.reserveCapacity(64)
        suppressed.reserveCapacity(16)
        projected.reserveCapacity(16)
        rois.reserveCapacity(16)
    }

    /// Raw detector outputs (Identity [1,2016,18] and Identity_1 [1,2016,1], widened to Float) ->
    /// candidate ROIs in normalised image coordinates, in NMS output order. Mirrors `_detect_rects`
    /// after the model call. Returns `rois`.
    @discardableResult
    public func decode(rawBoxes: UnsafeBufferPointer<Float>, rawScores: UnsafeBufferPointer<Float>,
                       imageWidth: Int, imageHeight: Int) -> [ROI] {
        decodeDetections(rawBoxes: rawBoxes, rawScores: rawScores, anchors: anchors, into: &decoded)
        weightedNMS(decoded, into: &suppressed, scratch: &scratch)
        let projection = LetterboxProjection(imageWidth: imageWidth, imageHeight: imageHeight)
        projected.removeAll(keepingCapacity: true)
        rois.removeAll(keepingCapacity: true)
        for d in suppressed {
            let p = projectDetection(d, projection)
            projected.append(p)
            rois.append(rectFromDetection(p, imageWidth: imageWidth, imageHeight: imageHeight))
        }
        return rois
    }
}
