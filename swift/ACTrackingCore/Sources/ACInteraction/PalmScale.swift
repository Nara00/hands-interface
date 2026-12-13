import Foundation

/// The size of the hand in the image whatever the palm's tilt.
///
/// `HandGeometry.palmSize` (the longest side of the wrist / index-knuckle / little-finger-knuckle triangle)
/// shrinks when the palm tilts, so a hand that rolls in place reads as moving away. A flat, rigid shape seen
/// from far enough is its template under a 2x2 map A = s * (the upper-left block of a rotation), whose singular
/// values are s and s * |cos(tilt)|: the LARGER one is the scale whatever the tilt, and their ratio is the cosine
/// of the tilt. Here A is the least-squares map from a flat-palm template (wrist and the four knuckles) to the
/// same five points in the image. The template's longest triangle side is 1, so the scale is in the unit of
/// `palmSize`: the two agree for a palm that faces the camera.
///
/// What it does and does not do (ledger T-2 and T-3, takes of one person): the height read from it varies a
/// quarter to a half less while the hand pinches, half-pinches or rolls the wrist in place, and somewhat MORE
/// with the palm turned up and in a held fist (the knuckles are then not where a flat palm has them). What the
/// model assumes and a hand does not keep: a flat, rigid palm (the knuckles fold in a fist), all five points at
/// one distance (they are not, close to the camera and at a steep tilt), and a template that fits the user. The
/// template is ONE person's hand (the median shape over four takes, measured on the very takes it was then
/// tried on): for a hand of other proportions the scale carries an error that changes with the direction of
/// tilt, at most the difference in proportions. Fitting the template to each user needs a moment in which the
/// palm is known to be flat, which is not built.
public enum PalmScale {
    /// Wrist, index, middle, ring and little-finger knuckle of a flat palm, centred on their mean, in units of
    /// the longest side of the wrist / index-knuckle / little-finger-knuckle triangle. Image axes (y down).
    /// A mirrored hand needs no second template: the fit takes a reflection as it takes a rotation.
    public static let template: [SIMD2<Double>] = [
        SIMD2(-0.068, -0.748), SIMD2(-0.295, 0.226), SIMD2(-0.068, 0.265), SIMD2(0.129, 0.200), SIMD2(0.303, 0.057),
    ]
    public static let landmarks = [Landmark.wrist, Landmark.indexMCP, Landmark.middleMCP, Landmark.ringMCP, Landmark.pinkyMCP]

    /// `points`: the five landmarks in pixels, in the order of `landmarks`. Returns the scale in pixels and the
    /// cosine of the palm's tilt (1 facing the camera, 0 edge-on); nil when the numbers cannot be used.
    public static func fit(_ points: [SIMD2<Double>]) -> (scale: Double, flatness: Double)? {
        guard points.count == template.count else { return nil }
        let n = Double(points.count)
        let pc = points.reduce(SIMD2<Double>(0, 0), +) / n, tc = template.reduce(SIMD2<Double>(0, 0), +) / n
        // M = sum p t', G = sum t t' (both 2x2); A = M G^-1 maps the template onto the points
        var m00 = 0.0, m01 = 0.0, m10 = 0.0, m11 = 0.0, g00 = 0.0, g01 = 0.0, g11 = 0.0
        for (p0, t0) in zip(points, template) {
            let p = p0 - pc, t = t0 - tc
            m00 += p.x * t.x; m01 += p.x * t.y; m10 += p.y * t.x; m11 += p.y * t.y
            g00 += t.x * t.x; g01 += t.x * t.y; g11 += t.y * t.y
        }
        let det = g00 * g11 - g01 * g01
        guard det > 1e-12 else { return nil }
        let i00 = g11 / det, i01 = -g01 / det, i11 = g00 / det
        let a = m00 * i00 + m01 * i01, b = m00 * i01 + m01 * i11
        let c = m10 * i00 + m11 * i01, d = m10 * i01 + m11 * i11
        // singular values of [[a, b], [c, d]]
        let q = (a * a + b * b + c * c + d * d) / 2
        let h = (a * a + b * b - c * c - d * d) / 2, k = a * c + b * d
        let r = (h * h + k * k).squareRoot()
        let large = (q + r).squareRoot(), small = max(q - r, 0).squareRoot()
        guard large.isFinite, large > 0 else { return nil }
        return (large, small / large)
    }
}

extension HandGeometry {
    /// The hand's size in pixels as if the palm faced the camera (see `PalmScale`), and the cosine of its tilt.
    public var palmScale: (scale: Double, flatness: Double)? {
        PalmScale.fit(PalmScale.landmarks.map { SIMD2(Double(points[$0].x), Double(points[$0].y)) })
    }
}
