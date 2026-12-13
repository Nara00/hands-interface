// From the camera's picture to the desk seen from straight above.
//
// The camera is fixed and another module gives the homography from image pixels to the desk plane (metres). The
// rectifier inverts it once and pulls every desk pixel from the camera picture (inverse mapping, bilinear, with
// `supersampling`² samples per desk pixel so that the near side of the desk, where the camera has three or four
// pixels per desk pixel, is averaged and not aliased). It keeps the last camera picture so that a finer view of a
// small piece of the desk (a cap's texture, a note's writing) can be taken from it at full camera resolution.
//
// Image coordinates: pixels, origin at the top-left corner of the picture, x to the right, y down, the centre of
// the top-left pixel at (0.5, 0.5).
import Foundation
import CoreGraphics
import CoreImage
import CoreVideo
import simd

public final class DeskRectifier: DeskView {
    /// Image pixels → desk metres, acting on (x, y, 1) as a column vector.
    public let homography: simd_double3x3
    /// Desk metres → image pixels.
    public let inverse: simd_double3x3
    /// The piece of desk the desk picture covers.
    public let lo: SIMD2<Double>
    public let hi: SIMD2<Double>
    public let metresPerPixel: Double
    /// Samples per desk pixel along each side.
    public var supersampling = 2
    public var width: Int { max(1, Int(((hi.x - lo.x) / metresPerPixel).rounded())) }
    public var height: Int { max(1, Int(((hi.y - lo.y) / metresPerPixel).rounded())) }

    private var frame: RGBA8?
    private lazy var ciContext = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB) as Any])

    public init?(homography: simd_double3x3, lo: SIMD2<Double>, hi: SIMD2<Double>, metresPerPixel: Double = 0.002) {
        guard abs(homography.determinant) > 1e-15, hi.x > lo.x, hi.y > lo.y, metresPerPixel > 0 else { return nil }
        self.homography = homography; self.inverse = homography.inverse
        self.lo = lo; self.hi = hi; self.metresPerPixel = metresPerPixel
    }

    /// The desk point seen at an image point; nil for a point at or above the horizon.
    public func deskPoint(ofImagePoint p: SIMD2<Double>) -> SIMD2<Double>? { Self.apply(homography, p) }

    /// Where a desk point appears in the image; nil for a point behind the camera.
    public func imagePoint(ofDeskPoint q: SIMD2<Double>) -> SIMD2<Double>? { Self.apply(inverse, q) }

    static func apply(_ m: simd_double3x3, _ p: SIMD2<Double>) -> SIMD2<Double>? {
        let v = m * SIMD3(p.x, p.y, 1)
        guard v.z > 1e-12 else { return nil }
        return SIMD2(v.x / v.z, v.y / v.z)
    }

    /// The desk picture from a camera picture.
    public func rectify(_ image: CGImage) -> DeskImage? {
        guard let f = RGBA8(image) else { return nil }
        frame = f
        return warp(f, lo: lo, width: width, height: height, res: metresPerPixel, ss: supersampling)
    }

    /// The desk picture from a camera buffer (32BGRA directly; any other format through Core Image).
    public func rectify(_ buffer: CVPixelBuffer) -> DeskImage? {
        guard let f = Self.rgba(buffer, ciContext) else { return nil }
        frame = f
        return warp(f, lo: lo, width: width, height: height, res: metresPerPixel, ss: supersampling)
    }

    /// A finer (or coarser) view of a piece of the desk, from the last camera picture.
    public func crop(lo a: SIMD2<Double>, hi b: SIMD2<Double>, metresPerPixel res: Double) -> DeskImage? {
        guard let f = frame else { return nil }
        let w = Int(((b.x - a.x) / res).rounded()), h = Int(((b.y - a.y) / res).rounded())
        guard w > 0, h > 0, w * h <= 4_000_000 else { return nil }
        return warp(f, lo: a, width: w, height: h, res: res, ss: 1)
    }

    private func warp(_ f: RGBA8, lo: SIMD2<Double>, width w: Int, height h: Int, res: Double, ss: Int) -> DeskImage {
        var out = DeskImage(width: w, height: h, lo: lo, metresPerPixel: res)
        let fw = f.width, fh = f.height, H = inverse
        let n = Float(ss * ss)
        var visible = [Bool](repeating: false, count: w * h)
        f.bytes.withUnsafeBufferPointer { src in
            out.red.withUnsafeMutableBufferPointer { R in
            out.green.withUnsafeMutableBufferPointer { G in
            out.blue.withUnsafeMutableBufferPointer { B in
                for j in 0..<h {
                    for i in 0..<w {
                        var acc = SIMD3<Float>(0, 0, 0)
                        var samples = 0
                        for b in 0..<ss {
                            let y = lo.y + (Double(h - j) - (Double(b) + 0.5) / Double(ss)) * res
                            for a in 0..<ss {
                                let x = lo.x + (Double(i) + (Double(a) + 0.5) / Double(ss)) * res
                                let v = H * SIMD3(x, y, 1)
                                guard v.z > 1e-12 else { continue }
                                let fx = v.x / v.z - 0.5, fy = v.y / v.z - 0.5
                                guard fx >= 0, fy >= 0, fx <= Double(fw - 1), fy <= Double(fh - 1) else { continue }
                                samples += 1
                                let x0 = min(Int(fx), fw - 2 < 0 ? 0 : fw - 2), y0 = min(Int(fy), fh - 2 < 0 ? 0 : fh - 2)
                                let ax = Float(fx - Double(x0)), ay = Float(fy - Double(y0))
                                let k00 = (y0 * fw + x0) * 4, k10 = k00 + 4, k01 = k00 + fw * 4, k11 = k01 + 4
                                for c in 0..<3 {
                                    let t = Float(src[k00 + c]) + (Float(src[k10 + c]) - Float(src[k00 + c])) * ax
                                    let u = Float(src[k01 + c]) + (Float(src[k11 + c]) - Float(src[k01 + c])) * ax
                                    acc[c] += t + (u - t) * ay
                                }
                            }
                        }
                        let k = j * w + i
                        visible[k] = samples == ss * ss
                        R[k] = acc.x / (255 * n); G[k] = acc.y / (255 * n); B[k] = acc.z / (255 * n)
                    }
                }
            }}}
        }
        out.visible = visible
        return out
    }

    static func rgba(_ buffer: CVPixelBuffer, _ ci: CIContext) -> RGBA8? {
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        if CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA {
            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
            let row = CVPixelBufferGetBytesPerRow(buffer)
            var bytes = [UInt8](repeating: 255, count: w * h * 4)
            let src = base.assumingMemoryBound(to: UInt8.self)
            for y in 0..<h {
                let s = src + y * row
                for x in 0..<w {
                    let k = (y * w + x) * 4
                    bytes[k] = s[4 * x + 2]; bytes[k + 1] = s[4 * x + 1]; bytes[k + 2] = s[4 * x]
                }
            }
            return RGBA8(width: w, height: h, bytes: bytes)
        }
        let image = CIImage(cvPixelBuffer: buffer)
        guard let cg = ci.createCGImage(image, from: image.extent) else { return nil }
        return RGBA8(cg)
    }

    /// The homography taking `from` points to `to` points (4 or more pairs, no three collinear), least squares on
    /// normalised coordinates. For calibration and for tests.
    public static func homography(from: [SIMD2<Double>], to: [SIMD2<Double>]) -> simd_double3x3? {
        guard from.count == to.count, from.count >= 4 else { return nil }
        func normaliser(_ p: [SIMD2<Double>]) -> simd_double3x3 {
            let c = p.reduce(.zero, +) / Double(p.count)
            let d = p.map { simd_length($0 - c) }.reduce(0, +) / Double(p.count)
            let s = d > 0 ? sqrt(2) / d : 1
            return simd_double3x3(rows: [SIMD3(s, 0, -s * c.x), SIMD3(0, s, -s * c.y), SIMD3(0, 0, 1)])
        }
        let ta = normaliser(from), tb = normaliser(to)
        var ata = [[Double]](repeating: [Double](repeating: 0, count: 8), count: 8)
        var atb = [Double](repeating: 0, count: 8)
        for (p0, q0) in zip(from, to) {
            let p3 = ta * SIMD3(p0.x, p0.y, 1), q3 = tb * SIMD3(q0.x, q0.y, 1)
            let u = p3.x, v = p3.y, x = q3.x, y = q3.y
            let rows: [([Double], Double)] = [([u, v, 1, 0, 0, 0, -u * x, -v * x], x), ([0, 0, 0, u, v, 1, -u * y, -v * y], y)]
            for (r, rhs) in rows {
                for a in 0..<8 { atb[a] += r[a] * rhs; for b in 0..<8 { ata[a][b] += r[a] * r[b] } }
            }
        }
        guard let hv = solve(ata, atb) else { return nil }
        let hn = simd_double3x3(rows: [SIMD3(hv[0], hv[1], hv[2]), SIMD3(hv[3], hv[4], hv[5]), SIMD3(hv[6], hv[7], 1)])
        let m = tb.inverse * hn * ta
        return m * (1 / m[2][2])
    }

    static func solve(_ a0: [[Double]], _ b0: [Double]) -> [Double]? {
        var a = a0, b = b0
        let n = b.count
        for c in 0..<n {
            var p = c
            for r in c..<n where abs(a[r][c]) > abs(a[p][c]) { p = r }
            guard abs(a[p][c]) > 1e-14 else { return nil }
            a.swapAt(c, p); b.swapAt(c, p)
            for r in (c + 1)..<n {
                let f = a[r][c] / a[c][c]
                if f == 0 { continue }
                for k in c..<n { a[r][k] -= f * a[c][k] }
                b[r] -= f * b[c]
            }
        }
        var x = [Double](repeating: 0, count: n)
        for r in stride(from: n - 1, through: 0, by: -1) {
            var s = b[r]
            for k in (r + 1)..<n { s -= a[r][k] * x[k] }
            x[r] = s / a[r][r]
        }
        return x
    }
}
