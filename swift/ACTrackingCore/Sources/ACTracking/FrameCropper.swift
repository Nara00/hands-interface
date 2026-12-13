import ACTrackingCore
import Foundation

/// Coefficients of the YCbCr -> RGB conversion a pixel buffer declares.
public enum YCbCrMatrix: Sendable {
    case bt601, bt709

    /// (Cr -> R, Cb -> G, Cr -> G, Cb -> B) for full-swing chroma.
    @inline(__always) var coefficients: (Float, Float, Float, Float) {
        switch self {
        case .bt601: return (1.402, -0.344136, -0.714136, 1.772)
        case .bt709: return (1.5748, -0.187324, -0.468124, 1.8556)
        }
    }
}

/// A borrowed view of one 8-bit frame. The pointers must stay valid for the duration of the call
/// that receives the view (lock the pixel buffer around it).
public enum PixelSource {
    /// Interleaved R, G, B (what the Python benchmark decodes to).
    case rgb8(base: UnsafePointer<UInt8>, width: Int, height: Int, bytesPerRow: Int)
    /// Interleaved B, G, R, A.
    case bgra8(base: UnsafePointer<UInt8>, width: Int, height: Int, bytesPerRow: Int)
    /// Bi-planar 4:2:0 (camera `420f` / `420v`): full-resolution Y, half-resolution interleaved CbCr.
    case nv12(y: UnsafePointer<UInt8>, yBytesPerRow: Int, cbcr: UnsafePointer<UInt8>, cbcrBytesPerRow: Int,
              width: Int, height: Int, fullRange: Bool, matrix: YCbCrMatrix)

    public var width: Int {
        switch self {
        case .rgb8(_, let w, _, _), .bgra8(_, let w, _, _): return w
        case .nv12(_, _, _, _, let w, _, _, _): return w
        }
    }

    public var height: Int {
        switch self {
        case .rgb8(_, _, let h, _), .bgra8(_, _, let h, _): return h
        case .nv12(_, _, _, _, _, let h, _, _): return h
        }
    }
}

/// Bilinear crops for the two networks, mirroring `crop_rotated_rect(..., affine=True)` of the Python
/// specification: the output pixel (u, v) samples the image at `transform.apply(u, v)` in OpenCV's
/// convention (pixel centres at integer coordinates), each of the four taps is border-extended on its
/// own (replicate, or constant 0), the result is rounded to 8 bits and scaled by 1/255, as the
/// reference does by warping a uint8 image before converting it to float.
///
/// Output layout: `size * size * 3` floats, row-major, interleaved R, G, B — the NHWC tensor the
/// converted models take.
public enum FrameCropper {
    public static func crop(_ src: PixelSource, transform t: AffineTransform2x3, size: Int, border: CropBorder,
                            into dst: UnsafeMutablePointer<Float>) {
        switch src {
        case .rgb8(let base, let w, let h, let bpr):
            cropInterleaved(base, w, h, bpr, pixelBytes: 3, r: 0, g: 1, b: 2, t, size, border, dst)
        case .bgra8(let base, let w, let h, let bpr):
            cropInterleaved(base, w, h, bpr, pixelBytes: 4, r: 2, g: 1, b: 0, t, size, border, dst)
        case .nv12(let y, let ybpr, let c, let cbpr, let w, let h, let full, let matrix):
            cropNV12(y, ybpr, c, cbpr, w, h, full, matrix, t, size, border, dst)
        }
    }

    /// Tap index and weight along one axis: returns (i0, i1, f, valid0, valid1) after border handling.
    @inline(__always)
    private static func taps(_ p: Double, _ n: Int, _ replicate: Bool) -> (Int, Int, Float, Bool, Bool) {
        let fl = p.rounded(.down)
        let f = Float(p - fl)
        // Positions far outside the image are clamped before the Int conversion so it cannot trap.
        let i0 = Int(max(-4.0, min(Double(n) + 4.0, fl)))
        let i1 = i0 &+ 1
        if replicate {
            return (min(max(i0, 0), n &- 1), min(max(i1, 0), n &- 1), f, true, true)
        }
        return (min(max(i0, 0), n &- 1), min(max(i1, 0), n &- 1), f, i0 >= 0 && i0 < n, i1 >= 0 && i1 < n)
    }

    @inline(__always) private static func quantise(_ v: Float) -> Float {
        // round-half-to-even like OpenCV's saturate_cast<uchar>, then the reference's * (1 / 255)
        min(max(v.rounded(.toNearestOrEven), 0), 255) * Float(1.0 / 255.0)
    }

    private static func cropInterleaved(_ base: UnsafePointer<UInt8>, _ w: Int, _ h: Int, _ bpr: Int, pixelBytes: Int,
                                        r: Int, g: Int, b: Int, _ t: AffineTransform2x3, _ size: Int,
                                        _ border: CropBorder, _ dst: UnsafeMutablePointer<Float>) {
        let replicate = border == .replicate
        var o = 0
        for v in 0..<size {
            let fv = Double(v)
            let rowX = t.m01 * fv + t.m02, rowY = t.m11 * fv + t.m12
            for u in 0..<size {
                let fu = Double(u)
                let (x0, x1, fx, vx0, vx1) = taps(t.m00 * fu + rowX, w, replicate)
                let (y0, y1, fy, vy0, vy1) = taps(t.m10 * fu + rowY, h, replicate)
                let w00 = (1 - fx) * (1 - fy) * ((vx0 && vy0) ? 1 : 0), w10 = fx * (1 - fy) * ((vx1 && vy0) ? 1 : 0)
                let w01 = (1 - fx) * fy * ((vx0 && vy1) ? 1 : 0), w11 = fx * fy * ((vx1 && vy1) ? 1 : 0)
                let p00 = base + (y0 &* bpr &+ x0 &* pixelBytes), p10 = base + (y0 &* bpr &+ x1 &* pixelBytes)
                let p01 = base + (y1 &* bpr &+ x0 &* pixelBytes), p11 = base + (y1 &* bpr &+ x1 &* pixelBytes)
                dst[o] = quantise(Float(p00[r]) * w00 + Float(p10[r]) * w10 + Float(p01[r]) * w01 + Float(p11[r]) * w11)
                dst[o &+ 1] = quantise(Float(p00[g]) * w00 + Float(p10[g]) * w10 + Float(p01[g]) * w01 + Float(p11[g]) * w11)
                dst[o &+ 2] = quantise(Float(p00[b]) * w00 + Float(p10[b]) * w10 + Float(p01[b]) * w01 + Float(p11[b]) * w11)
                o &+= 3
            }
        }
    }

    /// Luma is sampled at full resolution; chroma at half resolution with samples centred on each 2x2
    /// luma block. The RGB value is converted after interpolation and then quantised like the 8-bit path.
    private static func cropNV12(_ yp: UnsafePointer<UInt8>, _ ybpr: Int, _ cp: UnsafePointer<UInt8>, _ cbpr: Int,
                                 _ w: Int, _ h: Int, _ fullRange: Bool, _ matrix: YCbCrMatrix,
                                 _ t: AffineTransform2x3, _ size: Int, _ border: CropBorder,
                                 _ dst: UnsafeMutablePointer<Float>) {
        let replicate = border == .replicate
        let cw = (w &+ 1) / 2, ch = (h &+ 1) / 2
        let (crR, cbG, crG, cbB) = matrix.coefficients
        let yScale: Float = fullRange ? 1 : 255.0 / 219.0, yOff: Float = fullRange ? 0 : 16
        let cScale: Float = fullRange ? 1 : 255.0 / 224.0
        var o = 0
        for v in 0..<size {
            let fv = Double(v)
            let rowX = t.m01 * fv + t.m02, rowY = t.m11 * fv + t.m12
            for u in 0..<size {
                let fu = Double(u)
                let x = t.m00 * fu + rowX, y = t.m10 * fu + rowY
                let (x0, x1, fx, vx0, vx1) = taps(x, w, replicate)
                let (y0, y1, fy, vy0, vy1) = taps(y, h, replicate)
                // Same weights and summation order as the interleaved path, so neutral content matches it.
                let w00 = (1 - fx) * (1 - fy) * ((vx0 && vy0) ? 1 : 0), w10 = fx * (1 - fy) * ((vx1 && vy0) ? 1 : 0)
                let w01 = (1 - fx) * fy * ((vx0 && vy1) ? 1 : 0), w11 = fx * fy * ((vx1 && vy1) ? 1 : 0)
                let luma = Float(yp[y0 &* ybpr &+ x0]) * w00 + Float(yp[y0 &* ybpr &+ x1]) * w10
                    + Float(yp[y1 &* ybpr &+ x0]) * w01 + Float(yp[y1 &* ybpr &+ x1]) * w11
                // Constant-zero border: taps outside the image are black RGB, so the video-range luma offset
                // and the chroma must be scaled by the weight that falls inside (not by an all-or-nothing flag;
                // that made pixels straddling the edge too bright or tinted).
                let inside: Float = replicate ? 1 : w00 + w10 + w01 + w11
                // chroma sample i covers luma columns 2i and 2i+1: its centre is at luma coordinate 2i + 0.5.
                // The position is clamped to the outermost luma centres first, so a replicated border repeats
                // the edge PIXEL's colour (as the RGB path does), not the edge chroma sample's.
                let xc = min(max(x, 0), Double(w &- 1)), yc = min(max(y, 0), Double(h &- 1))
                let (cx0, cx1, cfx, _, _) = taps((xc - 0.5) * 0.5, cw, true)
                let (cy0, cy1, cfy, _, _) = taps((yc - 0.5) * 0.5, ch, true)
                let q00 = cp + (cy0 &* cbpr &+ cx0 &* 2), q10 = cp + (cy0 &* cbpr &+ cx1 &* 2)
                let q01 = cp + (cy1 &* cbpr &+ cx0 &* 2), q11 = cp + (cy1 &* cbpr &+ cx1 &* 2)
                let cb = (Float(q00[0]) * (1 - cfx) + Float(q10[0]) * cfx) * (1 - cfy) + (Float(q01[0]) * (1 - cfx) + Float(q11[0]) * cfx) * cfy
                let cr = (Float(q00[1]) * (1 - cfx) + Float(q10[1]) * cfx) * (1 - cfy) + (Float(q01[1]) * (1 - cfx) + Float(q11[1]) * cfx) * cfy
                let yy = (luma - yOff * inside) * yScale
                let pb = (cb - 128) * cScale * inside, pr = (cr - 128) * cScale * inside
                dst[o] = quantise(yy + crR * pr)
                dst[o &+ 1] = quantise(yy + cbG * pb + crG * pr)
                dst[o &+ 2] = quantise(yy + cbB * pb)
                o &+= 3
            }
        }
    }
}
