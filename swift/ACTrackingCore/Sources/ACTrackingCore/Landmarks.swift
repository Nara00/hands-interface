import Foundation

/// One hand decoded from the landmark model. A fixed-size value type (no heap storage).
public struct TrackedHand: Equatable, Sendable {
    /// Hand-presence score of the landmark model (> 0.5 to be reported).
    public var presence: Float
    /// Raw handedness output `s` of the landmark model, before labelling. Downstream code stabilises this.
    public var handednessRaw: Float
    /// MediaPipe label convention (assumes a mirrored image): "Right" when s >= 0.5.
    public var isRight: Bool
    /// Score of the chosen label: s for Right, 1 - s for Left.
    public var handednessScore: Float
    /// 21 x (x, y, z), landmark i at lanes 3i..3i+2. x, y normalised to the image; z = (raw z / 224 / 0.4)
    /// scaled by the ROI width. Lane 63 is unused (0).
    public var landmarks: SIMD64<Float>
    /// 21 x (x, y, z) world landmarks (metres, as the model claims), rotated by the ROI rotation.
    public var worldLandmarks: SIMD64<Float>
    /// The ROI this hand was decoded from.
    public var roi: ROI

    public var handednessLabel: String { isRight ? "Right" : "Left" }

    @inline(__always) public func landmark(_ i: Int) -> SIMD3<Float> {
        SIMD3(landmarks[3 * i], landmarks[3 * i + 1], landmarks[3 * i + 2])
    }

    @inline(__always) public func worldLandmark(_ i: Int) -> SIMD3<Float> {
        SIMD3(worldLandmarks[3 * i], worldLandmarks[3 * i + 1], worldLandmarks[3 * i + 2])
    }
}

/// Mirrors `MPHandPipeline._decode`: raw landmark-model outputs for one ROI -> hand in image
/// coordinates, or nil when the presence score is not > 0.5.
///
/// - landmarks: the 63 raw screen landmarks (Identity), in crop pixels of the 224x224 input.
/// - presence: Identity_1. - handedness: Identity_2. - world: the 63 raw world landmarks (Identity_3).
public func decodeLandmarks(roi: ROI, landmarks: UnsafeBufferPointer<Float>, presence: Float, handedness: Float,
                            world: UnsafeBufferPointer<Float>) -> TrackedHand? {
    precondition(landmarks.count >= 63 && world.count >= 63)
    guard presence > MPConstants.minHandPresenceConfidence else { return nil }
    // MediaPipe label convention (assumes a mirrored image): Right = s, Left = 1 - s
    let s = handedness
    let isRight = s >= Float(0.5)
    let score = isRight ? s : Float(1.0) - s

    let size = Float(MPConstants.landmarkSize)
    let sinA = Float(sin(Double(roi.rotation))), cosA = Float(cos(Double(roi.rotation)))
    var lm = SIMD64<Float>(repeating: 0)
    var wl = SIMD64<Float>(repeating: 0)
    for i in 0..<MPConstants.numLandmarks {
        let x = landmarks[3 * i] / size - Float(0.5)
        let y = landmarks[3 * i + 1] / size - Float(0.5)
        let z = landmarks[3 * i + 2] / size / MPConstants.landmarksNormalizeZ
        let nx = cosA * x - sinA * y
        let ny = sinA * x + cosA * y
        lm[3 * i] = nx * roi.width + roi.cx
        lm[3 * i + 1] = ny * roi.height + roi.cy
        lm[3 * i + 2] = z * roi.width

        let w0 = world[3 * i], w1 = world[3 * i + 1]
        wl[3 * i] = cosA * w0 - sinA * w1
        wl[3 * i + 1] = sinA * w0 + cosA * w1
        wl[3 * i + 2] = world[3 * i + 2]
    }
    return TrackedHand(presence: presence, handednessRaw: s, isRight: isRight, handednessScore: score,
                       landmarks: lm, worldLandmarks: wl, roi: roi)
}

/// `baseline` inside `deduplicate_hands` (float64: float32 coords * int image size).
@inline(__always) func dedupBaseline(_ lm: SIMD64<Float>, _ fw: Double, _ fh: Double) -> Double {
    @inline(__always) func px(_ i: Int) -> SIMD2<Double> { SIMD2(Double(lm[3 * i]) * fw, Double(lm[3 * i + 1]) * fh) }
    @inline(__always) func norm(_ d: SIMD2<Double>) -> Double { (d.x * d.x + d.y * d.y).squareRoot() }
    let a = norm(px(0) - px(5)), b = norm(px(5) - px(17)), c = norm(px(17) - px(0))
    return pyMax(pyMax(a, b), c)
}

/// `bbox_iou` inside `deduplicate_hands` (float32, over all 21 landmarks' x, y).
@inline(__always) func dedupBoxIoU(_ a: SIMD64<Float>, _ b: SIMD64<Float>) -> Float {
    var ax0 = Float.infinity, ay0 = Float.infinity, ax1 = -Float.infinity, ay1 = -Float.infinity
    var bx0 = Float.infinity, by0 = Float.infinity, bx1 = -Float.infinity, by1 = -Float.infinity
    for i in 0..<MPConstants.numLandmarks {
        ax0 = min(ax0, a[3 * i]); ax1 = max(ax1, a[3 * i]); ay0 = min(ay0, a[3 * i + 1]); ay1 = max(ay1, a[3 * i + 1])
        bx0 = min(bx0, b[3 * i]); bx1 = max(bx1, b[3 * i]); by0 = min(by0, b[3 * i + 1]); by1 = max(by1, b[3 * i + 1])
    }
    let xa = pyMax(ax0, bx0), ya = pyMax(ay0, by0), xb = pyMin(ax1, bx1), yb = pyMin(ay1, by1)
    if xb <= xa || yb <= ya { return 0 }
    let inter = (xb - xa) * (yb - ya)
    return inter / ((ax1 - ax0) * (ay1 - ay0) + (bx1 - bx0) * (by1 - by0) - inter)
}

/// Whether `lm` duplicates `kept` under HandLandmarksDeduplicationCalculator's rule.
@inline(__always) func isDuplicate(_ lm: SIMD64<Float>, of klm: SIMD64<Float>, _ fw: Double, _ fh: Double) -> Bool {
    let thresh = pyMax(dedupBaseline(lm, fw, fh), dedupBaseline(klm, fw, fh)) * MPConstants.dedupBaselineFraction
    var close = 0
    for i in 0..<MPConstants.numLandmarks {
        // Python: (lm[:, :2] - klm[:, :2]) * (iw, ih) -- the difference is float32, the scaling float64.
        let dx = Double(lm[3 * i] - klm[3 * i]) * fw
        let dy = Double(lm[3 * i + 1] - klm[3 * i + 1]) * fh
        if (dx * dx + dy * dy).squareRoot() < thresh { close += 1 }
    }
    return close >= MPConstants.dedupMinCloseLandmarks && dedupBoxIoU(lm, klm) > MPConstants.dedupMinBoxIoU
}

/// Mirrors `deduplicate_hands` (HandLandmarksDeduplicationCalculator), in place: keeps the first of
/// every duplicate group, preserving order. Does not allocate.
public func deduplicateHands(_ hands: inout [TrackedHand], imageWidth: Int, imageHeight: Int) {
    let fw = Double(imageWidth), fh = Double(imageHeight)
    var kept = 0
    for i in 0..<hands.count {
        var dup = false
        for k in 0..<kept where isDuplicate(hands[i].landmarks, of: hands[k].landmarks, fw, fh) {
            dup = true
            break
        }
        if !dup {
            if kept != i { hands[kept] = hands[i] }
            kept += 1
        }
    }
    hands.removeLast(hands.count - kept)
}

/// Index form of `deduplicate_hands` for arbitrary landmark sets (used by tests): returns the
/// indices of the kept hands.
public func deduplicateLandmarkSets(_ sets: [SIMD64<Float>], imageWidth: Int, imageHeight: Int) -> [Int] {
    let fw = Double(imageWidth), fh = Double(imageHeight)
    var kept: [Int] = []
    for i in sets.indices where !kept.contains(where: { isDuplicate(sets[i], of: sets[$0], fw, fh) }) {
        kept.append(i)
    }
    return kept
}
