import Foundation

/// A rotated region of interest: centre and size normalised to the image (x by width, y by height),
/// rotation in radians. Mirrors Python's `Rect = (cx, cy, w, h, rotation)`.
public struct ROI: Equatable, Sendable {
    public var cx: Float
    public var cy: Float
    public var width: Float
    public var height: Float
    public var rotation: Float

    public init(cx: Float, cy: Float, width: Float, height: Float, rotation: Float) {
        self.cx = cx
        self.cy = cy
        self.width = width
        self.height = height
        self.rotation = rotation
    }
}

/// Mirrors `normalize_radians` (Python float = Double).
@inline(__always) public func normalizeRadians(_ angle: Double) -> Double {
    angle - 2 * Double.pi * ((angle + Double.pi) / (2 * Double.pi)).rounded(.down)
}

/// Mirrors `compute_rotation`. Inputs are image-pixel coordinates (float32).
///
/// `MPConstants.rotationTargetAngle` (90) is used as RADIANS on purpose, as in MediaPipe's tasks
/// graph; see the comment on the constant.
@inline(__always) public func computeRotation(x0: Float, y0: Float, x1: Float, y1: Float) -> Float {
    let a = Float(MPConstants.rotationTargetAngle) - Float(atan2(Double(-(y1 - y0)), Double(x1 - x0)))
    return Float(normalizeRadians(Double(a)))
}

/// Mirrors `letterbox_projection`: tensor space -> normalised image space for the full-image
/// keep-aspect ROI.
public struct LetterboxProjection: Equatable, Sendable {
    public let m0: Float, m3: Float, m5: Float, m7: Float

    public init(imageWidth iw: Int, imageHeight ih: Int) {
        let side = Float(max(iw, ih))
        let e = Float(0.5) * Float(iw), f = Float(0.5) * Float(ih)
        let g = Float(1.0) / Float(iw), h = Float(1.0) / Float(ih)
        m0 = side * Float(1.0) * g
        m3 = (Float(-0.5) * side * Float(1.0) + e) * g
        m5 = side * Float(1.0) * h
        m7 = (Float(-0.5) * side * Float(1.0) + f) * h
    }

    /// Mirrors the inner `project(x, y)`.
    @inline(__always) public func project(_ x: Float, _ y: Float) -> SIMD2<Float> {
        SIMD2(x * m0 + m3, y * m5 + m7)
    }
}

/// Mirrors `project_detection`.
public func projectDetection(_ det: Detection, _ projection: LetterboxProjection) -> Detection {
    let p0 = projection.project(det.xmin, det.ymin)
    let p1 = projection.project(det.xmin + det.width, det.ymin)
    let p2 = projection.project(det.xmin + det.width, det.ymin + det.height)
    let p3 = projection.project(det.xmin, det.ymin + det.height)
    let xmin = pyMin(pyMin(pyMin(p0.x, p1.x), p2.x), p3.x)
    let ymin = pyMin(pyMin(pyMin(p0.y, p1.y), p2.y), p3.y)
    let xmax = pyMax(pyMax(pyMax(p0.x, p1.x), p2.x), p3.x)
    let ymax = pyMax(pyMax(pyMax(p0.y, p1.y), p2.y), p3.y)
    var kp = SIMD16<Float>(repeating: 0)
    for k in 0..<MPConstants.numKeypoints {
        let p = projection.project(det.keypoints[2 * k], det.keypoints[2 * k + 1])
        kp[2 * k] = p.x
        kp[2 * k + 1] = p.y
    }
    return Detection(xmin: xmin, ymin: ymin, width: xmax - xmin, height: ymax - ymin, keypoints: kp, score: det.score)
}

/// Mirrors the detection -> rect step inside `MPHandPipeline._detect_rects`
/// (DetectionsToRects + RectTransformation(2.6, shift_y -0.5, square_long)).
/// `det` must already be projected to normalised image space.
public func rectFromDetection(_ det: Detection, imageWidth: Int, imageHeight: Int) -> ROI {
    let fw = Float(imageWidth), fh = Float(imageHeight)
    var cx = det.xmin + det.width / Float(2.0)
    var cy = det.ymin + det.height / Float(2.0)
    let w = det.width, h = det.height
    let rotation = computeRotation(x0: det.keypoints[0] * fw, y0: det.keypoints[1] * fh,
                                   x1: det.keypoints[4] * fw, y1: det.keypoints[5] * fh)
    let sinA = Float(sin(Double(rotation))), cosA = Float(cos(Double(rotation)))
    if Double(rotation) == 0.0 {
        cx = cx + w * Float(0.0)
        cy = cy + h * MPConstants.rectShiftY
    } else {
        let xShift = (fw * w * Float(0.0) * cosA - fh * h * MPConstants.rectShiftY * sinA) / fw
        let yShift = (fw * w * Float(0.0) * sinA + fh * h * MPConstants.rectShiftY * cosA) / fh
        cx = cx + xShift
        cy = cy + yShift
    }
    let longSide = pyMax(w * fw, h * fh)
    return ROI(cx: cx, cy: cy, width: longSide / fw * MPConstants.rectScale,
               height: longSide / fh * MPConstants.rectScale, rotation: rotation)
}

/// Mirrors `rect_from_landmarks` (HandLandmarksToRectCalculator + RectTransformation(2.0, shift_y -0.1,
/// square_long)). `landmarks` is 21 x (x, y, z) normalised, as `TrackedHand.landmarks`.
public func rectFromLandmarks(_ landmarks: SIMD64<Float>, imageWidth: Int, imageHeight: Int) -> ROI {
    let fw = Float(imageWidth), fh = Float(imageHeight)
    @inline(__always) func lx(_ id: Int) -> Float { landmarks[3 * id] }
    @inline(__always) func ly(_ id: Int) -> Float { landmarks[3 * id + 1] }
    // PARTIAL_LANDMARK_IDS positions 0, 4, 8, 6 are landmarks 0, 5, 13, 9.
    let x0 = lx(0) * fw, y0 = ly(0) * fh
    var x1 = (lx(5) + lx(13)) / Float(2.0)
    var y1 = (ly(5) + ly(13)) / Float(2.0)
    x1 = (x1 + lx(9)) / Float(2.0) * fw
    y1 = (y1 + ly(9)) / Float(2.0) * fh
    let rotation = Float(normalizeRadians(Double(Float(Double.pi * 0.5) - Float(atan2(Double(-(y1 - y0)), Double(x1 - x0))))))
    let rev = -rotation

    var minX = Float.infinity, maxX = -Float.infinity, minY = Float.infinity, maxY = -Float.infinity
    for id in MPConstants.partialLandmarkIDs {
        minX = min(minX, lx(id)); maxX = max(maxX, lx(id))
        minY = min(minY, ly(id)); maxY = max(maxY, ly(id))
    }
    let cax = (maxX + minX) / Float(2.0)
    let cay = (maxY + minY) / Float(2.0)
    let cosRev = Float(cos(Double(rev))), sinRev = Float(sin(Double(rev)))
    var minPX = Float.infinity, maxPX = -Float.infinity, minPY = Float.infinity, maxPY = -Float.infinity
    for id in MPConstants.partialLandmarkIDs {
        let ox = (lx(id) - cax) * fw
        let oy = (ly(id) - cay) * fh
        let px = ox * cosRev - oy * sinRev
        let py = ox * sinRev + oy * cosRev
        minPX = min(minPX, px); maxPX = max(maxPX, px)
        minPY = min(minPY, py); maxPY = max(maxPY, py)
    }
    let pcx = (maxPX + minPX) / Float(2.0)
    let pcy = (maxPY + minPY) / Float(2.0)
    let cosR = Float(cos(Double(rotation))), sinR = Float(sin(Double(rotation)))
    var cx = (pcx * cosR - pcy * sinR + fw * cax) / fw
    var cy = (pcx * sinR + pcy * cosR + fh * cay) / fh
    let w = (maxPX - minPX) / fw
    let h = (maxPY - minPY) / fh

    let xShift = (-fh * h * MPConstants.trackRectShiftY * sinR) / fw
    let yShift = (fh * h * MPConstants.trackRectShiftY * cosR) / fh
    cx = cx + xShift
    cy = cy + yShift
    let longSide = pyMax(w * fw, h * fh)
    return ROI(cx: cx, cy: cy, width: longSide / fw * MPConstants.trackRectScale,
               height: longSide / fh * MPConstants.trackRectScale, rotation: rotation)
}

/// Mirrors `_rect_iou` (axis-aligned IoU of two ROIs, rotation ignored; float32).
@inline(__always) public func rectIoU(_ a: ROI, _ b: ROI) -> Float {
    let ax0 = a.cx - a.width / 2, ay0 = a.cy - a.height / 2
    let bx0 = b.cx - b.width / 2, by0 = b.cy - b.height / 2
    let xa = pyMax(ax0, bx0), ya = pyMax(ay0, by0)
    let xb = pyMin(ax0 + a.width, bx0 + b.width), yb = pyMin(ay0 + a.height, by0 + b.height)
    if xb <= xa || yb <= ya { return 0 }
    let inter = (xb - xa) * (yb - ya)
    return inter / (a.width * a.height + b.width * b.height - inter)
}
