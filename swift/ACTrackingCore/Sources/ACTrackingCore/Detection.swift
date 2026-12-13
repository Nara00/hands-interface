import Foundation

/// One palm detection. In 192x192 tensor space after decoding/NMS (normalised to [0,1] of the
/// letterboxed square), in normalised image space after `projectDetection`.
public struct Detection: Equatable, Sendable {
    public var xmin: Float
    public var ymin: Float
    public var width: Float
    public var height: Float
    /// Keypoint k is (`keypoints[2k]`, `keypoints[2k+1]`), k < 7. Lanes 14 and 15 are unused (0).
    public var keypoints: SIMD16<Float>
    public var score: Float

    public init(xmin: Float, ymin: Float, width: Float, height: Float, keypoints: SIMD16<Float>, score: Float) {
        self.xmin = xmin
        self.ymin = ymin
        self.width = width
        self.height = height
        self.keypoints = keypoints
        self.score = score
    }

    @inline(__always) public func keypoint(_ k: Int) -> SIMD2<Float> {
        SIMD2(keypoints[2 * k], keypoints[2 * k + 1])
    }
}

/// Mirrors `generate_anchors`: SSD anchors (num_layers=4, strides 8,16,16,16) -> 2016 x (x, y, w, h).
public func generateAnchors() -> [SIMD4<Float>] {
    let numLayers = 4
    let strides = [8, 16, 16, 16]
    var anchors: [SIMD4<Float>] = []
    anchors.reserveCapacity(MPConstants.numAnchors)
    var layerID = 0
    while layerID < numLayers {
        var nScales = 0
        var last = layerID
        while last < numLayers && strides[last] == strides[layerID] {
            nScales += 2  // aspect-ratio-1 anchor + interpolated anchor, same centre
            last += 1
        }
        let fm = Int((Double(MPConstants.detectSize) / Double(strides[layerID])).rounded(.up))
        for y in 0..<fm {
            for x in 0..<fm {
                for _ in 0..<nScales {
                    // Python: F(x + 0.5) / F(fm)
                    anchors.append(SIMD4(Float(Double(x) + 0.5) / Float(fm), Float(Double(y) + 0.5) / Float(fm), 1.0, 1.0))
                }
            }
        }
        layerID = last
    }
    return anchors
}

/// Mirrors `decode_detections`: raw_boxes [2016,18], raw_scores [2016] -> detections in tensor space.
///
/// Appends to `out` (cleared first, capacity kept). Applies score clipping (+-100), the sigmoid in
/// float64, the confidence threshold (score >= 0.5), and drops boxes with negative extents or
/// non-finite xmin/ymin/keypoints, exactly as the Python reference.
///
/// The Core ML models output Float16; widen to Float before calling (the widening is exact, and is
/// what the Python reference does too).
public func decodeDetections(rawBoxes: UnsafeBufferPointer<Float>, rawScores: UnsafeBufferPointer<Float>,
                             anchors: [SIMD4<Float>], into out: inout [Detection]) {
    let n = MPConstants.numAnchors
    precondition(rawBoxes.count >= n * MPConstants.boxValuesPerAnchor && rawScores.count >= n && anchors.count == n)
    out.removeAll(keepingCapacity: true)
    let scale = Float(MPConstants.detectSize)
    let clip = MPConstants.scoreClippingThresh
    for i in 0..<n {
        var logit = rawScores[i]
        if logit < -clip { logit = -clip } else if logit > clip { logit = clip }  // NaN passes through, as np.clip
        let score = Float(1.0 / (1.0 + exp(-Double(logit))))
        let a = anchors[i]
        let rb = i * MPConstants.boxValuesPerAnchor
        let xc = rawBoxes[rb + 0] / scale * a.z + a.x
        let yc = rawBoxes[rb + 1] / scale * a.w + a.y
        let w = rawBoxes[rb + 2] / scale * a.z
        let h = rawBoxes[rb + 3] / scale * a.w
        let xmin = xc - w / Float(2.0)
        let ymin = yc - h / Float(2.0)
        let width = (xc + w / Float(2.0)) - xmin
        let height = (yc + h / Float(2.0)) - ymin
        // As MediaPipe's TensorsToDetectionsCalculator: boxes decoded with negative extents are dropped.
        // Non-finite values are dropped too, so nothing downstream has to defend against them.
        // DELIBERATE DIVERGENCE from upstream, as in the Python specification (review 02): a box with
        // zero width or height is dropped as well; as the best-scoring box it used to end the
        // suppression step and lose every real detection below it.
        guard score >= MPConstants.minDetectionConfidence, xmin.isFinite, ymin.isFinite,
              width.isFinite, height.isFinite, width > 0, height > 0 else {
            continue
        }
        var kp = SIMD16<Float>(repeating: 0)
        var finite = true
        for k in 0..<MPConstants.numKeypoints {
            let kx = rawBoxes[rb + 4 + 2 * k] / scale * a.z + a.x
            let ky = rawBoxes[rb + 5 + 2 * k] / scale * a.w + a.y
            finite = finite && kx.isFinite && ky.isFinite
            kp[2 * k] = kx
            kp[2 * k + 1] = ky
        }
        guard finite else { continue }
        out.append(Detection(xmin: xmin, ymin: ymin, width: width, height: height, keypoints: kp, score: score))
    }
}

/// Mirrors `_iou` (float32, argument order matters for rounding).
@inline(__always) public func detectionIoU(_ a: Detection, _ b: Detection) -> Float {
    let xa = pyMax(a.xmin, b.xmin), ya = pyMax(a.ymin, b.ymin)
    let xb = pyMin(a.xmin + a.width, b.xmin + b.width)
    let yb = pyMin(a.ymin + a.height, b.ymin + b.height)
    if xb <= xa || yb <= ya { return 0 }
    let inter = (xb - xa) * (yb - ya)
    return inter / (a.width * a.height + b.width * b.height - inter)
}

/// Reusable buffers for `weightedNMS` so repeated calls do not allocate once warmed up.
public struct NMSScratch {
    var remained: [Int] = []
    public init() {
        remained.reserveCapacity(MPConstants.numAnchors)
    }
}

/// Mirrors `weighted_nms`: NonMaxSuppressionCalculator, algorithm=WEIGHTED, IoU > 0.3, float32 in
/// C++ order. One deliberate divergence: a degenerate box that overlaps nothing is discarded and the
/// loop continues, where upstream stops (and loses the detections below it).
///
/// Ordering: Python's `sorted(key=-score)` is stable, so equal scores keep decode (anchor) order;
/// here ties are broken explicitly by input index.
public func weightedNMS(_ dets: [Detection], into out: inout [Detection], scratch: inout NMSScratch) {
    out.removeAll(keepingCapacity: true)
    var remained = scratch.remained
    scratch.remained = []  // keep `remained` uniquely referenced while mutating
    defer { scratch.remained = remained }
    remained.removeAll(keepingCapacity: true)
    remained.append(contentsOf: dets.indices)
    remained.sort { i, j in
        let si = -dets[i].score, sj = -dets[j].score
        return si < sj || (si == sj && i < j)
    }
    while !remained.isEmpty {
        let top = dets[remained[0]]
        let before = remained.count
        var kept = 0
        var nCandidates = 0
        var wXmin: Float = 0, wYmin: Float = 0, wXmax: Float = 0, wYmax: Float = 0
        var kpAcc = SIMD16<Float>(repeating: 0)
        var total: Float = 0
        for r in 0..<before {
            let c = dets[remained[r]]
            if detectionIoU(c, top) > MPConstants.nmsThreshold {
                nCandidates += 1
                total = total + c.score
                wXmin = wXmin + c.xmin * c.score
                wYmin = wYmin + c.ymin * c.score
                wXmax = wXmax + (c.xmin + c.width) * c.score
                wYmax = wYmax + (c.ymin + c.height) * c.score
                for k in 0..<(2 * MPConstants.numKeypoints) {
                    kpAcc[k] = kpAcc[k] + c.keypoints[k] * c.score
                }
            } else {
                remained[kept] = remained[r]
                kept += 1
            }
        }
        // A degenerate box (zero area, or non-finite) overlaps nothing, not even itself, and would never
        // leave `remained`. Upstream stops there and loses everything below it; like the Python
        // specification this discards the degenerate box and goes on (deliberate divergence, review 02).
        if kept == before {
            remained.removeFirst()
            continue
        }
        remained.removeLast(before - kept)
        var merged = top
        if nCandidates > 0 {
            merged.xmin = wXmin / total
            merged.ymin = wYmin / total
            merged.width = (wXmax / total) - merged.xmin
            merged.height = (wYmax / total) - merged.ymin
            var kp = SIMD16<Float>(repeating: 0)
            for k in 0..<(2 * MPConstants.numKeypoints) { kp[k] = kpAcc[k] / total }
            merged.keypoints = kp
        }
        out.append(merged)
    }
}

/// Convenience allocating form of `weightedNMS(_:into:scratch:)`.
public func weightedNMS(_ dets: [Detection]) -> [Detection] {
    var out: [Detection] = []
    var scratch = NMSScratch()
    weightedNMS(dets, into: &out, scratch: &scratch)
    return out
}
