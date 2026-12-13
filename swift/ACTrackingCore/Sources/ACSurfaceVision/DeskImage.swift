// The desk seen from straight above: the picture every other part of this module works on.
//
// Conventions (the same everywhere in ACSurfaceVision):
//   - desk points are metres in the workspace frame of `ACSurface` (x to the person's right, y away from them);
//   - a desk picture is a grid of square pixels `metresPerPixel` wide; column 0 is at `lo.x`, row 0 is the FAR edge
//     (`hi.y`), so the picture reads like a photograph taken from above by someone sitting where the person sits;
//   - continuous pixel coordinates put the corner of pixel (0, 0) at (0, 0) and its centre at (0.5, 0.5);
//   - colours are sRGB, 0...1, as the camera delivered them (no linearisation: the camera's own curve is unknown).
import Foundation
import CoreGraphics
import simd

/// Anything that can show a piece of the desk from straight above, at a chosen resolution: the rectifier (from the
/// last camera picture, which is finer than the desk picture near the camera), or a desk picture itself.
public protocol DeskView {
    /// The desk between `lo` and `hi` (metres) at `metresPerPixel`; nil when none of it can be seen.
    func crop(lo: SIMD2<Double>, hi: SIMD2<Double>, metresPerPixel: Double) -> DeskImage?
}

public struct DeskImage: Sendable {
    public let width: Int
    public let height: Int
    /// The desk point at the left and near edges of the picture (metres).
    public let lo: SIMD2<Double>
    public let metresPerPixel: Double
    /// Planes, row-major, row 0 the far edge.
    public var red: [Float]
    public var green: [Float]
    public var blue: [Float]
    /// A rectified picture can contain padding outside the camera's view. A black pixel alone tells us nothing.
    var visible: [Bool]?

    public init(width: Int, height: Int, lo: SIMD2<Double>, metresPerPixel: Double, red: [Float], green: [Float], blue: [Float]) {
        precondition(width > 0 && height > 0 && red.count == width * height && green.count == red.count && blue.count == red.count)
        self.width = width; self.height = height; self.lo = lo; self.metresPerPixel = metresPerPixel
        self.red = red; self.green = green; self.blue = blue
    }

    /// A black picture.
    public init(width: Int, height: Int, lo: SIMD2<Double>, metresPerPixel: Double) {
        let z = [Float](repeating: 0, count: width * height)
        self.init(width: width, height: height, lo: lo, metresPerPixel: metresPerPixel, red: z, green: z, blue: z)
    }

    /// The desk point at the right and far edges of the picture.
    public var hi: SIMD2<Double> { lo + SIMD2(Double(width), Double(height)) * metresPerPixel }

    /// Continuous pixel coordinates of a desk point.
    @inlinable public func pixel(of q: SIMD2<Double>) -> SIMD2<Double> {
        SIMD2((q.x - lo.x) / metresPerPixel, Double(height) - (q.y - lo.y) / metresPerPixel)
    }

    /// The desk point at continuous pixel coordinates.
    @inlinable public func point(atPixel p: SIMD2<Double>) -> SIMD2<Double> {
        SIMD2(lo.x + p.x * metresPerPixel, lo.y + (Double(height) - p.y) * metresPerPixel)
    }

    /// The desk point at the centre of pixel (column i, row j).
    @inlinable public func centre(ofPixel i: Int, _ j: Int) -> SIMD2<Double> {
        SIMD2(lo.x + (Double(i) + 0.5) * metresPerPixel, lo.y + (Double(height - j) - 0.5) * metresPerPixel)
    }

    /// The colour at a desk point, bilinear; nil outside the picture.
    public func sample(_ q: SIMD2<Double>) -> SIMD3<Float>? { sample(pixel: pixel(of: q)) }

    /// The colour at continuous pixel coordinates, bilinear; nil outside the picture.
    public func sample(pixel p: SIMD2<Double>) -> SIMD3<Float>? {
        let fx = p.x - 0.5, fy = p.y - 0.5
        guard fx >= -0.5, fy >= -0.5, fx <= Double(width) - 0.5, fy <= Double(height) - 0.5 else { return nil }
        let x0 = max(0, min(width - 1, Int(fx.rounded(.down)))), y0 = max(0, min(height - 1, Int(fy.rounded(.down))))
        let x1 = min(x0 + 1, width - 1), y1 = min(y0 + 1, height - 1)
        let ax = Float(max(0, min(1, fx - Double(x0)))), ay = Float(max(0, min(1, fy - Double(y0))))
        let k00 = y0 * width + x0, k10 = y0 * width + x1, k01 = y1 * width + x0, k11 = y1 * width + x1
        func bl(_ c: [Float]) -> Float {
            let top = c[k00] + (c[k10] - c[k00]) * ax, bottom = c[k01] + (c[k11] - c[k01]) * ax
            return top + (bottom - top) * ay
        }
        return SIMD3(bl(red), bl(green), bl(blue))
    }

    /// A piece of this picture turned about `centre` by `angle` (radians, counter-clockwise on the desk), `size`
    /// metres, so that the piece's own x axis runs along the picture's rows. The result is in the piece's own
    /// frame: its `lo` is (-size/2), its centre is (0, 0); a desk point is `centre + R(angle) · local`.
    public func resampled(centre: SIMD2<Double>, size: SIMD2<Double>, angle: Double, metresPerPixel res: Double) -> DeskImage {
        let w = max(1, Int((size.x / res).rounded())), h = max(1, Int((size.y / res).rounded()))
        var out = DeskImage(width: w, height: h, lo: SIMD2(-Double(w) * res / 2, -Double(h) * res / 2), metresPerPixel: res)
        let c = cos(angle), s = sin(angle)
        for j in 0..<h {
            for i in 0..<w {
                let l = out.centre(ofPixel: i, j)
                let q = centre + SIMD2(l.x * c - l.y * s, l.x * s + l.y * c)
                if let v = sample(q) {
                    let k = j * w + i
                    out.red[k] = v.x; out.green[k] = v.y; out.blue[k] = v.z
                }
            }
        }
        return out
    }

    /// An sRGB picture for Vision.
    public func cgImage() -> CGImage? {
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for k in 0..<(width * height) {
            bytes[4 * k] = UInt8(max(0, min(255, red[k] * 255 + 0.5)))
            bytes[4 * k + 1] = UInt8(max(0, min(255, green[k] * 255 + 0.5)))
            bytes[4 * k + 2] = UInt8(max(0, min(255, blue[k] * 255 + 0.5)))
        }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider, decode: nil,
                       shouldInterpolate: true, intent: .defaultIntent)
    }

    /// A desk picture made from a CGImage that already shows the desk from above (row 0 the far edge).
    public init?(cgImage: CGImage, lo: SIMD2<Double>, metresPerPixel: Double) {
        guard let rgba = RGBA8(cgImage) else { return nil }
        let n = rgba.width * rgba.height
        var r = [Float](repeating: 0, count: n), g = r, b = r
        rgba.bytes.withUnsafeBufferPointer { p in
            for k in 0..<n { r[k] = Float(p[4 * k]) / 255; g[k] = Float(p[4 * k + 1]) / 255; b[k] = Float(p[4 * k + 2]) / 255 }
        }
        self.init(width: rgba.width, height: rgba.height, lo: lo, metresPerPixel: metresPerPixel, red: r, green: g, blue: b)
    }
}

extension DeskImage: DeskView {
    /// The desk between `lo` and `hi` resampled from this picture (finer than it was taken gains nothing).
    public func crop(lo: SIMD2<Double>, hi: SIMD2<Double>, metresPerPixel res: Double) -> DeskImage? {
        let w = Int(((hi.x - lo.x) / res).rounded()), h = Int(((hi.y - lo.y) / res).rounded())
        guard w > 0, h > 0, hi.x > self.lo.x, hi.y > self.lo.y, lo.x < self.hi.x, lo.y < self.hi.y else { return nil }
        var out = DeskImage(width: w, height: h, lo: lo, metresPerPixel: res)
        for j in 0..<h {
            for i in 0..<w {
                if let v = sample(out.centre(ofPixel: i, j)) {
                    let k = j * w + i
                    out.red[k] = v.x; out.green[k] = v.y; out.blue[k] = v.z
                }
            }
        }
        return out
    }
}

/// 8-bit RGBA pixels, sRGB, row 0 the top of the picture.
struct RGBA8: Sendable {
    var width: Int
    var height: Int
    var bytes: [UInt8]

    init(width: Int, height: Int, bytes: [UInt8]) { self.width = width; self.height = height; self.bytes = bytes }

    init?(_ image: CGImage) {
        let w = image.width, h = image.height
        guard w > 0, h > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let ok = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            ctx.interpolationQuality = .none
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        self.init(width: w, height: h, bytes: bytes)
    }
}
