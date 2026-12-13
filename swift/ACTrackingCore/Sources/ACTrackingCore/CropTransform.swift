import Foundation

/// A 2x3 affine map  [x_img, y_img] = [[m00, m01, m02], [m10, m11, m12]] * [u, v, 1].
///
/// For the crop transforms below it maps a CROP pixel index (u = column, v = row) to the IMAGE
/// position that `cv2.warpAffine` samples for it, in OpenCV's pixel convention: image pixel (i, j)
/// has its centre at integer coordinates (i, j); there is no half-pixel offset. This is the matrix
/// OpenCV uses internally (it inverts the image->crop matrix in double precision), i.e. exactly what
/// `cv2.warpAffine(img, M_inverse, size, flags=INTER_LINEAR | WARP_INVERSE_MAP)` consumes.
///
/// Sampling notes for the image layer (not representable in a matrix): OpenCV's bilinear warp of an
/// 8-bit image quantises each sample position to 1/32 pixel and the bilinear weights to 15-bit fixed
/// point, then rounds to uint8, before the pipeline scales by 1/255. A float-precise warp (vImage,
/// Core Image, Metal) will therefore differ from the Python crop by up to about one grey level.
public struct AffineTransform2x3: Equatable, Sendable {
    public var m00: Double, m01: Double, m02: Double
    public var m10: Double, m11: Double, m12: Double

    public init(m00: Double, m01: Double, m02: Double, m10: Double, m11: Double, m12: Double) {
        self.m00 = m00; self.m01 = m01; self.m02 = m02
        self.m10 = m10; self.m11 = m11; self.m12 = m12
    }

    @inline(__always) public func apply(_ u: Double, _ v: Double) -> SIMD2<Double> {
        SIMD2(m00 * u + m01 * v + m02, m10 * u + m11 * v + m12)
    }

    /// Row-major [m00, m01, m02, m10, m11, m12].
    public var rowMajor: [Double] { [m00, m01, m02, m10, m11, m12] }
}

/// Border handling the Python crop uses for each model input.
public enum CropBorder: Sendable {
    /// cv2.BORDER_CONSTANT with value 0 (detector letterbox crop).
    case constantZero
    /// cv2.BORDER_REPLICATE (landmark ROI crop).
    case replicate
}

/// OpenCV `RotatedRect::points` (what `cv2.boxPoints` returns), float32 as in OpenCV.
/// The third point is `center + a*h + b*w`, as in OpenCV 5.1 (the version the fixtures were made with,
/// verified bit-exact on them); OpenCV 4.x computed it as `2*center - pt[0]`, which differs by 1 ulp.
@inline(__always) func boxPoints(cx: Float, cy: Float, w: Float, h: Float, angleDeg: Float)
    -> (SIMD2<Float>, SIMD2<Float>, SIMD2<Float>) {
    let angle = Double(angleDeg) * Double.pi / 180.0
    let b = Float(cos(angle)) * Float(0.5)
    let a = Float(sin(angle)) * Float(0.5)
    let p0 = SIMD2<Float>(cx - a * h - b * w, cy + b * h - a * w)
    let p1 = SIMD2<Float>(cx + a * h - b * w, cy - b * h - a * w)
    let p2 = SIMD2<Float>(cx + a * h + b * w, cy - b * h + a * w)
    return (p0, p1, p2)
}

/// Crop-pixel -> image-pixel transform of `crop_rotated_rect(..., affine=True)` (the mode the pipeline
/// uses: `fast_crop=True`). Arguments are the ones `crop_rotated_rect` receives: centre and size in
/// IMAGE PIXELS, rotation in radians, square output side.
///
/// Python: angle_deg = F(float64(F(rot) * F(180)) / pi); src = boxPoints(...); M = getAffineTransform(
/// src[:3], [[0, S], [0, 0], [S, 0]]); warpAffine samples at inverse(M). The inverse is computed here in
/// closed form: crop (0,0) -> p1, (S,0) -> p2, (0,S) -> p0.
public func cropRotatedRectTransform(cx: Float, cy: Float, width: Float, height: Float,
                                     rotation: Float, dstSize: Int) -> AffineTransform2x3 {
    let angleDeg = Float(Double(rotation * Float(180.0)) / Double.pi)
    let (p0, p1, p2) = boxPoints(cx: cx, cy: cy, w: width, h: height, angleDeg: angleDeg)
    let s = Double(dstSize)
    return AffineTransform2x3(
        m00: (Double(p2.x) - Double(p1.x)) / s, m01: (Double(p0.x) - Double(p1.x)) / s, m02: Double(p1.x),
        m10: (Double(p2.y) - Double(p1.y)) / s, m11: (Double(p0.y) - Double(p1.y)) / s, m12: Double(p1.y))
}

/// Mirrors `MPHandPipeline._crop`: the 224x224 landmark-model crop of `roi` (border: replicate).
public func landmarkCropTransform(_ roi: ROI, imageWidth: Int, imageHeight: Int) -> AffineTransform2x3 {
    let fw = Float(imageWidth), fh = Float(imageHeight)
    return cropRotatedRectTransform(cx: roi.cx * fw, cy: roi.cy * fh, width: roi.width * fw, height: roi.height * fh,
                                    rotation: roi.rotation, dstSize: MPConstants.landmarkSize)
}

/// Mirrors the crop inside `MPHandPipeline._detect_rects`: the 192x192 letterboxed full image
/// (border: constant 0).
public func detectorCropTransform(imageWidth: Int, imageHeight: Int) -> AffineTransform2x3 {
    let side = Float(max(imageWidth, imageHeight))
    return cropRotatedRectTransform(cx: Float(0.5) * Float(imageWidth), cy: Float(0.5) * Float(imageHeight),
                                    width: side, height: side, rotation: 0, dstSize: MPConstants.detectSize)
}
