// Tests of the camera-format paths of `FrameCropper` (`.nv12`, `.bgra8`) against the verified `.rgb8` path.
//
// Method. A synthetic RGB image is converted to NV12 here, with explicit BT.601 / BT.709 and full / video
// range formulae, row padding that differs per plane (padding bytes are filled with junk), and 2x2-averaged
// chroma. The same NV12 is then turned back into an 8-bit RGB image with the reference formulae and the
// sampling model documented below, and `crop(.nv12)` is compared with `crop(.rgb8)` of that reconstruction.
// The only remaining differences are therefore the cropper's own sampling choices:
//
//   * Chroma model (what the NV12 path implements and what the reconstruction assumes): chroma is
//     interpolated BILINEARLY at half resolution, sample i sitting at the centre of its 2x2 luma block
//     (luma coordinate 2i + 0.5, "center" chroma siting), edges replicated. The cropper interpolates chroma
//     once at the sample point; the reference interpolates it to luma pixels first and the RGB crop then
//     interpolates between those. The two piecewise-bilinear surfaces agree at luma pixel centres and
//     differ in between by a fraction of the chroma step across a chroma edge.
//   * Order of conversion and rounding: the reference rounds and clips RGB to 8 bits per pixel before
//     interpolating; the cropper interpolates Y'CbCr and rounds once. Where 4:2:0 chroma combined with a
//     sharp luma edge falls outside the RGB cube, clipping before vs after interpolation differs.
//
// Two references, because the second alone cannot be tight on hard content:
//   1. `NV12Image.modelCrop`: the documented sampling written out independently in double precision.
//      Every image, range/matrix, transform and border must match it to 1 level (1/255; float-vs-double
//      rounding at exact .5 ties). This is the test that pins the implementation.
//   2. The RGB path on the reconstructed image. Neutral images: max 1 level. Band-limited colour (gradient,
//      smooth hue + luma noise; what real 4:2:0 camera output looks like): max 2 levels, mean <= 0.3.
//      Hard saturated chroma edges, 1-pixel colour stripes and RGB noise differ by up to ~70 levels at
//      isolated pixels (the second difference of the chroma across a spike, plus gamut clipping) with a
//      mean of a few levels; those only get sanity bounds (max 96, mean 8-12), which a swapped plane,
//      wrong matrix or wrong range still breaks by far.
//   Constant colour: exact to 1 level in all four combinations. A chroma grid shifted by half a luma pixel
//   is detected by reference 1 (`testModelDetectsAHalfPixelChromaShift`).
//   Replicate border: the chroma sample position is clamped to the outermost luma centres, so the
//   replicated strip repeats the edge pixel's colour exactly like the RGB path.
import ACTracking
import ACTrackingCore
import XCTest

// MARK: - synthetic images

struct SplitMix64: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// Interleaved 8-bit image with row padding (`bpr > 3 * w`).
struct RGBImage {
    let w: Int, h: Int, bpr: Int, channels: Int
    var px: [UInt8]

    init(w: Int, h: Int, channels: Int = 3, pad: Int = 7, fill: (Int, Int) -> (UInt8, UInt8, UInt8)) {
        self.w = w; self.h = h; self.channels = channels
        bpr = w * channels + pad
        px = [UInt8](repeating: 0xA5, count: bpr * h)       // junk in the padding
        for y in 0..<h {
            for x in 0..<w {
                let (r, g, b) = fill(x, y)
                let o = y * bpr + x * channels
                if channels == 3 { px[o] = r; px[o + 1] = g; px[o + 2] = b } else { px[o] = b; px[o + 1] = g; px[o + 2] = r; px[o + 3] = 255 }
            }
        }
    }

    func rgb(_ x: Int, _ y: Int) -> (Double, Double, Double) {
        let o = y * bpr + x * channels
        return channels == 3 ? (Double(px[o]), Double(px[o + 1]), Double(px[o + 2])) : (Double(px[o + 2]), Double(px[o + 1]), Double(px[o]))
    }

    func crop(_ t: AffineTransform2x3, size: Int, border: CropBorder) -> [Float] {
        var out = [Float](repeating: -1, count: size * size * 3)
        px.withUnsafeBufferPointer { p in
            out.withUnsafeMutableBufferPointer { o in
                let src: PixelSource = channels == 3
                    ? .rgb8(base: p.baseAddress!, width: w, height: h, bytesPerRow: bpr)
                    : .bgra8(base: p.baseAddress!, width: w, height: h, bytesPerRow: bpr)
                FrameCropper.crop(src, transform: t, size: size, border: border, into: o.baseAddress!)
            }
        }
        return out
    }
}

enum Images {
    static func gradient(_ w: Int, _ h: Int) -> RGBImage {
        RGBImage(w: w, h: h) { x, y in
            (UInt8(x * 255 / (w - 1)), UInt8(y * 255 / (h - 1)), UInt8((w - 1 - x + y) * 255 / (w + h - 2)))
        }
    }

    /// Saturated and skin-tone patches; the 13-pixel size puts patch edges in the middle of chroma blocks.
    static func patches(_ w: Int, _ h: Int) -> RGBImage {
        let colours: [(UInt8, UInt8, UInt8)] = [(255, 0, 0), (0, 255, 0), (0, 0, 255), (255, 255, 0), (0, 255, 255), (255, 0, 255),
                                                (255, 255, 255), (0, 0, 0), (224, 172, 105), (141, 85, 36), (255, 219, 172), (128, 128, 128),
                                                (30, 60, 200), (200, 40, 90)]
        return RGBImage(w: w, h: h) { x, y in colours[(x / 13 + 3 * (y / 13)) % colours.count] }
    }

    static func noise(_ w: Int, _ h: Int, seed: UInt64 = 7) -> RGBImage {
        var g = SplitMix64(state: seed)
        return RGBImage(w: w, h: h) { _, _ in (UInt8.random(in: 0...255, using: &g), UInt8.random(in: 0...255, using: &g), UInt8.random(in: 0...255, using: &g)) }
    }

    /// One-pixel checkerboard in one quadrant, a zone plate elsewhere, coloured stripes at the bottom.
    static func detail(_ w: Int, _ h: Int) -> RGBImage {
        RGBImage(w: w, h: h) { x, y in
            if x < w / 2 && y < h / 2 { let v: UInt8 = (x + y) % 2 == 0 ? 235 : 20; return (v, v, v) }
            if y >= 3 * h / 4 { return x % 3 == 0 ? (250, 30, 30) : (x % 3 == 1 ? (30, 250, 30) : (30, 30, 250)) }
            let dx = Double(x - w / 2), dy = Double(y - h / 2)
            let v = 0.5 + 0.5 * cos((dx * dx + dy * dy) * 0.004)
            return (UInt8(v * 255), UInt8(v * 200 + 20), UInt8(255 - v * 255))
        }
    }

    /// Band-limited colour (slow hue changes) plus fine neutral luma detail: like real camera content.
    static func smoothColour(_ w: Int, _ h: Int) -> RGBImage {
        var g = SplitMix64(state: 5)
        return RGBImage(w: w, h: h) { x, y in
            let fx = Double(x) / Double(w), fy = Double(y) / Double(h)
            let d = Double(Int.random(in: -40...40, using: &g))
            func c(_ v: Double) -> UInt8 { UInt8(min(max(v + d, 0), 255)) }
            return (c(128 + 90 * sin(6 * fx + 1)), c(128 + 80 * cos(5 * fy)), c(128 + 90 * sin(4 * (fx + fy))))
        }
    }

    static func neutralNoise(_ w: Int, _ h: Int) -> RGBImage {
        var g = SplitMix64(state: 99)
        return RGBImage(w: w, h: h) { _, _ in let v = UInt8.random(in: 0...255, using: &g); return (v, v, v) }
    }
}

// MARK: - reference YCbCr formulae (written from the standards, independently of the cropper)

struct Conversion {
    let matrix: YCbCrMatrix
    let fullRange: Bool
    var kr: Double { matrix == .bt601 ? 0.299 : 0.2126 }
    var kb: Double { matrix == .bt601 ? 0.114 : 0.0722 }
    var kg: Double { 1 - kr - kb }
    var name: String { "\(matrix == .bt601 ? "601" : "709")-\(fullRange ? "full" : "video")" }

    static let all = [Conversion(matrix: .bt601, fullRange: true), Conversion(matrix: .bt601, fullRange: false),
                      Conversion(matrix: .bt709, fullRange: true), Conversion(matrix: .bt709, fullRange: false)]

    /// R'G'B' (0...255) -> Y' (0...255) and colour differences (-127.5...127.5), unquantised.
    func analog(_ r: Double, _ g: Double, _ b: Double) -> (Double, Double, Double) {
        let y = kr * r + kg * g + kb * b
        return (y, (b - y) / (2 * (1 - kb)), (r - y) / (2 * (1 - kr)))
    }

    func codeY(_ y: Double) -> UInt8 { q(fullRange ? y : 16 + y * 219 / 255) }
    func codeC(_ c: Double) -> UInt8 { q(128 + (fullRange ? c : c * 224 / 255)) }

    /// Codes -> R'G'B' (0...255), unclipped.
    func rgb(y: Double, cb: Double, cr: Double) -> (Double, Double, Double) {
        let yn = fullRange ? y : (y - 16) * 255 / 219
        let s = fullRange ? 1 : 255.0 / 224
        let pb = (cb - 128) * s, pr = (cr - 128) * s
        let r = yn + 2 * (1 - kr) * pr, b = yn + 2 * (1 - kb) * pb
        return (r, (yn - kr * r - kb * b) / kg, b)
    }

    func q(_ v: Double) -> UInt8 { UInt8(min(max(v.rounded(.toNearestOrEven), 0), 255)) }
}

/// Bi-planar 4:2:0 with its own row padding per plane (padding filled with junk).
struct NV12Image {
    let w: Int, h: Int, yBpr: Int, cBpr: Int, conv: Conversion
    var y: [UInt8], c: [UInt8]
    var cw: Int { (w + 1) / 2 }
    var ch: Int { (h + 1) / 2 }

    init(_ img: RGBImage, _ conv: Conversion, yPad: Int = 13, cPad: Int = 22, junk: UInt8 = 0xEE) {
        w = img.w; h = img.h; self.conv = conv
        yBpr = w + yPad
        let cw = (w + 1) / 2, ch = (h + 1) / 2
        cBpr = 2 * cw + cPad
        y = [UInt8](repeating: junk, count: yBpr * h)
        c = [UInt8](repeating: junk, count: cBpr * ch)
        for j in 0..<h { for i in 0..<w { let (r, g, b) = img.rgb(i, j); y[j * yBpr + i] = conv.codeY(conv.analog(r, g, b).0) } }
        for j in 0..<ch {
            for i in 0..<cw {
                var sb = 0.0, sr = 0.0, n = 0.0
                for yy in (2 * j)...min(2 * j + 1, h - 1) {
                    for xx in (2 * i)...min(2 * i + 1, w - 1) {
                        let (r, g, b) = img.rgb(xx, yy); let a = conv.analog(r, g, b); sb += a.1; sr += a.2; n += 1
                    }
                }
                c[j * cBpr + 2 * i] = conv.codeC(sb / n)
                c[j * cBpr + 2 * i + 1] = conv.codeC(sr / n)
            }
        }
    }

    /// Constant colour given directly as codes.
    init(w: Int, h: Int, conv: Conversion, yCode: UInt8, cb: UInt8, cr: UInt8, yBpr: Int? = nil, cBpr: Int? = nil) {
        self.w = w; self.h = h; self.conv = conv
        self.yBpr = yBpr ?? w + 5; self.cBpr = cBpr ?? 2 * ((w + 1) / 2) + 9
        y = [UInt8](repeating: 0x11, count: self.yBpr * h)
        c = [UInt8](repeating: 0x33, count: self.cBpr * ((h + 1) / 2))
        for j in 0..<h { for i in 0..<w { y[j * self.yBpr + i] = yCode } }
        for j in 0..<((h + 1) / 2) { for i in 0..<((w + 1) / 2) { c[j * self.cBpr + 2 * i] = cb; c[j * self.cBpr + 2 * i + 1] = cr } }
    }

    /// Chroma at a luma position under the documented model: bilinear, centre-sited, edges replicated.
    func chroma(_ x: Double, _ yPos: Double) -> (Double, Double) {
        let cx = (x - 0.5) / 2, cy = (yPos - 0.5) / 2
        let x0 = Int(cx.rounded(.down)), y0 = Int(cy.rounded(.down))
        let fx = cx - Double(x0), fy = cy - Double(y0)
        func at(_ i: Int, _ j: Int, _ k: Int) -> Double { Double(c[min(max(j, 0), ch - 1) * cBpr + 2 * min(max(i, 0), cw - 1) + k]) }
        func bil(_ k: Int) -> Double {
            (at(x0, y0, k) * (1 - fx) + at(x0 + 1, y0, k) * fx) * (1 - fy) + (at(x0, y0 + 1, k) * (1 - fx) + at(x0 + 1, y0 + 1, k) * fx) * fy
        }
        return (bil(0), bil(1))
    }

    /// The 8-bit RGB image this NV12 represents under the reference model (chroma upsampled at luma centres).
    func reconstructed(chromaShift: Double = 0) -> RGBImage {
        RGBImage(w: w, h: h, pad: 11) { i, j in
            let (cb, cr) = chroma(Double(i) + chromaShift, Double(j))
            let (r, g, b) = conv.rgb(y: Double(y[j * yBpr + i]), cb: cb, cr: cr)
            return (conv.q(r), conv.q(g), conv.q(b))
        }
    }

    /// The documented sampling, stated directly in double precision: luma bilinear over the four taps with
    /// the border rule (replicate: clamp; constant 0: taps outside contribute black), chroma bilinear at the
    /// sample point itself (centre siting, replicated edges), each tap converted to RGB and weighted, then
    /// rounded to 8 bits like the RGB path.
    func modelCrop(_ t: AffineTransform2x3, size: Int, border: CropBorder, chromaShift: Double = 0) -> [Float] {
        var out = [Float](repeating: 0, count: size * size * 3)
        for v in 0..<size {
            for u in 0..<size {
                let p = t.apply(Double(u), Double(v))
                let x0 = Int(p.x.rounded(.down)), y0 = Int(p.y.rounded(.down))
                let fx = p.x - Double(x0), fy = p.y - Double(y0)
                // chroma at the sample point clamped to the outermost pixel centres (replicate = edge pixel colour)
                let (cb, cr) = chroma(min(max(p.x, 0), Double(w - 1)) + chromaShift, min(max(p.y, 0), Double(h - 1)))
                var acc = (0.0, 0.0, 0.0)
                for (dx, dy, wgt) in [(0, 0, (1 - fx) * (1 - fy)), (1, 0, fx * (1 - fy)), (0, 1, (1 - fx) * fy), (1, 1, fx * fy)] {
                    var xi = x0 + dx, yi = y0 + dy
                    if border == .constantZero && (xi < 0 || xi >= w || yi < 0 || yi >= h) { continue }
                    xi = min(max(xi, 0), w - 1); yi = min(max(yi, 0), h - 1)
                    let c = conv.rgb(y: Double(y[yi * yBpr + xi]), cb: cb, cr: cr)
                    acc.0 += wgt * c.0; acc.1 += wgt * c.1; acc.2 += wgt * c.2
                }
                let o = (v * size + u) * 3
                out[o] = Float(conv.q(acc.0)) / 255; out[o + 1] = Float(conv.q(acc.1)) / 255; out[o + 2] = Float(conv.q(acc.2)) / 255
            }
        }
        return out
    }

    func crop(_ t: AffineTransform2x3, size: Int, border: CropBorder) -> [Float] {
        var out = [Float](repeating: -1, count: size * size * 3)
        y.withUnsafeBufferPointer { yp in
            c.withUnsafeBufferPointer { cp in
                out.withUnsafeMutableBufferPointer { o in
                    let src = PixelSource.nv12(y: yp.baseAddress!, yBytesPerRow: yBpr, cbcr: cp.baseAddress!, cbcrBytesPerRow: cBpr,
                                               width: w, height: h, fullRange: conv.fullRange, matrix: conv.matrix)
                    FrameCropper.crop(src, transform: t, size: size, border: border, into: o.baseAddress!)
                }
            }
        }
        return out
    }
}

// MARK: - comparison

struct Diff: CustomStringConvertible {
    var maxLevels = 0.0, sumLevels = 0.0, n = 0, overOne = 0
    var worst = (u: 0, v: 0, ch: 0)
    var mean: Double { n > 0 ? sumLevels / Double(n) : 0 }
    var description: String { String(format: "max %.2f levels at (u %d, v %d, ch %d), mean %.3f, >1 level: %d of %d", maxLevels, worst.u, worst.v, worst.ch, mean, overOne, n) }

    init(_ a: [Float], _ b: [Float], size: Int) {
        precondition(a.count == b.count)
        for k in 0..<a.count {
            let d = Double(abs(a[k] - b[k])) * 255
            sumLevels += d; n += 1
            if d > 1.001 { overOne += 1 }
            if d > maxLevels { maxLevels = d; worst = ((k / 3) % size, (k / 3) / size, k % 3) }
        }
    }
}

func axis(_ x0: Double, _ y0: Double, scale: Double = 1) -> AffineTransform2x3 {
    AffineTransform2x3(m00: scale, m01: 0, m02: x0, m10: 0, m11: scale, m12: y0)
}

final class FrameCropperNV12Tests: XCTestCase {
    let W = 161, H = 103   // odd sizes: the last chroma column / row covers a single luma column / row

    /// Crops that exercise the sampling: odd and fractional offsets, scaling, rotation, every border.
    func transforms(w: Int, h: Int, size: Int) -> [(String, AffineTransform2x3)] {
        let s = Double(size)
        var out: [(String, AffineTransform2x3)] = [
            ("identity-odd-offset", axis(37, 21)),
            ("fractional-offset", axis(12.37, 9.81)),
            ("downscale-0.73", axis(5.5, 3.25, scale: 0.73)),
            ("upscale-1.61", axis(-0.3, 1.7, scale: 1.61)),
            ("landmark-rotated", landmarkCropTransform(ROI(cx: 0.43, cy: 0.57, width: 0.31, height: 0.47, rotation: 0.71), imageWidth: w, imageHeight: h)),
            ("landmark-rotated-neg", landmarkCropTransform(ROI(cx: 0.6, cy: 0.4, width: 0.5, height: 0.8, rotation: -2.3), imageWidth: w, imageHeight: h)),
            ("detector-letterbox", detectorCropTransform(imageWidth: w, imageHeight: h)),
        ]
        // Hanging off each edge and corner, half a pixel and a fraction out of phase with the pixel grid.
        let sc = 0.9
        let span = s * sc
        let left = -span / 2 - 0.37, right = Double(w) - span / 2 + 0.41
        let top = -span / 2 - 0.29, bottom = Double(h) - span / 2 + 0.53
        let midX = Double(w) / 2 - span / 2 + 0.5, midY = Double(h) / 2 - span / 2 + 0.5
        out += [("off-left", axis(left, midY, scale: sc)), ("off-right", axis(right, midY, scale: sc)),
                ("off-top", axis(midX, top, scale: sc)), ("off-bottom", axis(midX, bottom, scale: sc)),
                ("off-top-left", axis(left, top, scale: sc)), ("off-bottom-right", axis(right, bottom, scale: sc)),
                ("edge-half-pixel", axis(-0.5, -0.5, scale: 1.0))]
        return out
    }

    // MARK: BGRA

    func testBGRAEqualsRGB() {
        for img in [Images.noise(W, H), Images.patches(W, H), Images.detail(W, H)] {
            let bgra = RGBImage(w: img.w, h: img.h, channels: 4, pad: 9) { x, y in
                let (r, g, b) = img.rgb(x, y); return (UInt8(r), UInt8(g), UInt8(b))
            }
            for (name, t) in transforms(w: W, h: H, size: 64) {
                for border in [CropBorder.constantZero, .replicate] {
                    XCTAssertEqual(img.crop(t, size: 64, border: border), bgra.crop(t, size: 64, border: border), "\(name) \(border)")
                }
            }
        }
    }

    // MARK: constant colour

    func testConstantColourIsExactInAllRangesAndMatrices() {
        let colours: [(Double, Double, Double)] = [(255, 0, 0), (0, 255, 0), (0, 0, 255), (224, 172, 105), (128, 128, 128),
                                                   (255, 255, 255), (0, 0, 0), (40, 90, 200), (250, 250, 10)]
        for conv in Conversion.all {
            for (r, g, b) in colours {
                let a = conv.analog(r, g, b)
                let yc = conv.codeY(a.0), cb = conv.codeC(a.1), cr = conv.codeC(a.2)
                let img = NV12Image(w: 41, h: 27, conv: conv, yCode: yc, cb: cb, cr: cr)
                // What those codes mean, by the reference formulae.
                let e = conv.rgb(y: Double(yc), cb: Double(cb), cr: Double(cr))
                let expected = [conv.q(e.0), conv.q(e.1), conv.q(e.2)].map { Float($0) / 255 }
                // The codes themselves round-trip to within a level of the colour we started from.
                XCTAssertEqual(e.0, r, accuracy: 1.6, "\(conv.name) R"); XCTAssertEqual(e.2, b, accuracy: 1.6, "\(conv.name) B")
                for (name, t) in transforms(w: 41, h: 27, size: 24) {
                    // replicate: every output pixel is the colour; constant 0: those fully inside the image.
                    let out = img.crop(t, size: 24, border: .replicate)
                    for k in 0..<out.count where abs(out[k] - expected[k % 3]) > 1.001 / 255 {
                        XCTFail("\(conv.name) colour \((r, g, b)) \(name): pixel \(k / 3) ch \(k % 3) = \(out[k] * 255), expected \(expected[k % 3] * 255)")
                        break
                    }
                }
                let out = img.crop(axis(3.3, 2.1, scale: 0.7), size: 24, border: .constantZero)
                for k in 0..<out.count { XCTAssertEqual(out[k], expected[k % 3], accuracy: 1.001 / 255, "\(conv.name) constantZero inside") }
            }
        }
    }

    func testRedAndBlueAreNotSwapped() {
        for conv in Conversion.all {
            for (r, g, b, ch) in [(255.0, 0.0, 0.0, 0), (0.0, 0.0, 255.0, 2), (0.0, 255.0, 0.0, 1)] {
                let img = NV12Image(RGBImage(w: 20, h: 14) { _, _ in (UInt8(r), UInt8(g), UInt8(b)) }, conv)
                let out = img.crop(axis(2.5, 1.5, scale: 0.5), size: 16, border: .replicate)
                for k in stride(from: 0, to: out.count, by: 3) {
                    for c in 0..<3 {
                        if c == ch { XCTAssertGreaterThan(out[k + c], 0.97, "\(conv.name) channel \(c)") } else { XCTAssertLessThan(out[k + c], 0.03, "\(conv.name) channel \(c)") }
                    }
                }
            }
        }
    }

    // MARK: against the RGB path

    /// Neutral content: only luma matters, so the two paths must agree to one level everywhere,
    /// including both border modes on every edge. Catches stride, offset and border bugs in luma.
    func testNeutralImagesMatchRGBPathToOneLevel() {
        let img = Images.neutralNoise(W, H)
        for conv in Conversion.all {
            let nv = NV12Image(img, conv)
            let ref = nv.reconstructed()
            for (name, t) in transforms(w: W, h: H, size: 48) {
                for border in [CropBorder.constantZero, .replicate] {
                    let d = Diff(nv.crop(t, size: 48, border: border), ref.crop(t, size: 48, border: border), size: 48)
                    XCTAssertLessThanOrEqual(d.maxLevels, 1.001, "\(conv.name) \(name) \(border): \(d)")
                }
            }
        }
    }

    /// Every image, every range/matrix, every transform and border, against `NV12Image.modelCrop`: an
    /// independent double-precision statement of the documented sampling. One level of slack covers float
    /// vs double rounding at exact .5 ties. Any slip (Cb/Cr order, stride, siting, border weights) fails.
    func testMatchesDocumentedSamplingModel() {
        let images: [(String, RGBImage)] = [("gradient", Images.gradient(W, H)), ("patches", Images.patches(W, H)),
                                            ("noise", Images.noise(W, H)), ("detail", Images.detail(W, H)),
                                            ("smooth", Images.smoothColour(W, H))]
        for (iname, img) in images {
            for conv in Conversion.all {
                let nv = NV12Image(img, conv)
                for (name, t) in transforms(w: W, h: H, size: 48) {
                    for border in [CropBorder.constantZero, .replicate] {
                        let d = Diff(nv.crop(t, size: 48, border: border), nv.modelCrop(t, size: 48, border: border), size: 48)
                        XCTAssertLessThanOrEqual(d.maxLevels, 1.001, "\(iname) \(conv.name) \(name) \(border): \(d)")
                    }
                }
            }
        }
    }

    /// The model test can see a chroma grid that is off by half a luma pixel (co-sited instead of centred).
    func testModelDetectsAHalfPixelChromaShift() {
        let nv = NV12Image(Images.patches(W, H), Conversion(matrix: .bt709, fullRange: false))
        let t = axis(10.5, 7.5, scale: 1.3)
        let d = Diff(nv.crop(t, size: 64, border: .replicate), nv.modelCrop(t, size: 64, border: .replicate, chromaShift: 0.5), size: 64)
        XCTAssertGreaterThan(d.maxLevels, 8, "\(d)")
        XCTAssertGreaterThan(d.overOne, 100, "\(d)")
    }

    /// Against the verified RGB path, on the reconstructed 8-bit image. Content with band-limited chroma
    /// (what a camera's 4:2:0 output is) agrees within 2 levels; hard saturated chroma edges and RGB noise
    /// differ more at isolated pixels for the two reasons in the header, so they get a looser bound.
    func testMatchesRGBPathOnReconstructedImage() {
        let images: [(String, RGBImage, Double, Double)] = [
            ("gradient", Images.gradient(W, H), 2.001, 0.3), ("smooth", Images.smoothColour(W, H), 2.001, 0.3),
            ("patches", Images.patches(W, H), 96, 8), ("noise", Images.noise(W, H), 96, 12), ("detail", Images.detail(W, H), 96, 8),
        ]
        var worst: [String: (Double, Double)] = [:]
        for (iname, img, maxTol, meanTol) in images {
            for conv in Conversion.all {
                let nv = NV12Image(img, conv)
                let ref = nv.reconstructed()
                for (name, t) in transforms(w: W, h: H, size: 48) {
                    for border in [CropBorder.constantZero, .replicate] {
                        let d = Diff(nv.crop(t, size: 48, border: border), ref.crop(t, size: 48, border: border), size: 48)
                        let w = worst[iname] ?? (0, 0)
                        worst[iname] = (max(w.0, d.maxLevels), max(w.1, d.mean))
                        XCTAssertLessThanOrEqual(d.maxLevels, maxTol, "\(iname) \(conv.name) \(name) \(border): \(d)")
                        XCTAssertLessThanOrEqual(d.mean, meanTol, "\(iname) \(conv.name) \(name) \(border): \(d)")
                    }
                }
            }
        }
        for (k, v) in worst.sorted(by: { $0.key < $1.key }) {
            print(String(format: "NV12 vs RGB path on reconstructed %@: worst max %.2f levels, worst mean %.3f levels", k, v.0, v.1))
        }
    }

    /// Bytes past the end of each row (the planes' padding) must never be read.
    func testRowPaddingIsNeverRead() {
        let img = Images.detail(W, H)
        for conv in Conversion.all {
            let a = NV12Image(img, conv, yPad: 3, cPad: 6, junk: 0)
            let b = NV12Image(img, conv, yPad: 29, cPad: 2, junk: 255)
            for (name, t) in transforms(w: W, h: H, size: 40) {
                for border in [CropBorder.constantZero, .replicate] {
                    XCTAssertEqual(a.crop(t, size: 40, border: border), b.crop(t, size: 40, border: border), "\(conv.name) \(name) \(border)")
                }
            }
        }
    }

    /// Partial coverage at the edge with a constant-zero border (the detector letterbox): the part of the
    /// bilinear footprint outside the image is black, as in the RGB path, also for video range and colour.
    func testConstantZeroPartialCoverageMatchesRGB() {
        for conv in Conversion.all {
            let nv = NV12Image(RGBImage(w: 30, h: 20) { _, _ in (200, 120, 40) }, conv)
            let ref = nv.reconstructed()
            for t in [axis(-0.5, 5, scale: 1), axis(5, -0.25, scale: 1), axis(29.5 - 15, 19.75 - 15, scale: 1)] {
                let d = Diff(nv.crop(t, size: 16, border: .constantZero), ref.crop(t, size: 16, border: .constantZero), size: 16)
                XCTAssertLessThanOrEqual(d.maxLevels, 1.001, "\(conv.name): \(d)")
            }
        }
    }

    // MARK: cost

    /// Prints the cost of one landmark crop and one detector crop from a 1920x1080 NV12 frame.
    /// Not asserted on; meaningful in a release build (`swift test -c release`).
    func testCropCostOn1080p() {
        let w = 1920, h = 1080
        var g = SplitMix64(state: 3)
        let conv = Conversion(matrix: .bt709, fullRange: true)
        var y = [UInt8](repeating: 0, count: (w + 64) * h), c = [UInt8](repeating: 128, count: (w + 64) * h / 2)
        for i in 0..<y.count { y[i] = UInt8(truncatingIfNeeded: g.next()) }
        for i in 0..<c.count { c[i] = UInt8(truncatingIfNeeded: g.next() >> 8) }
        let lm = landmarkCropTransform(ROI(cx: 0.45, cy: 0.55, width: 0.3, height: 0.53, rotation: 0.4), imageWidth: w, imageHeight: h)
        let det = detectorCropTransform(imageWidth: w, imageHeight: h)
        let out = UnsafeMutablePointer<Float>.allocate(capacity: 224 * 224 * 3)
        defer { out.deallocate() }
        func time(_ t: AffineTransform2x3, _ size: Int, _ border: CropBorder) -> Double {
            var best = Double.infinity, all: [Double] = []
            y.withUnsafeBufferPointer { yp in
                c.withUnsafeBufferPointer { cp in
                    let src = PixelSource.nv12(y: yp.baseAddress!, yBytesPerRow: w + 64, cbcr: cp.baseAddress!, cbcrBytesPerRow: w + 64,
                                               width: w, height: h, fullRange: conv.fullRange, matrix: conv.matrix)
                    for _ in 0..<30 {
                        let a = DispatchTime.now().uptimeNanoseconds
                        FrameCropper.crop(src, transform: t, size: size, border: border, into: out)
                        let ms = Double(DispatchTime.now().uptimeNanoseconds - a) / 1e6
                        best = min(best, ms); all.append(ms)
                    }
                }
            }
            return all.sorted()[all.count / 2]
        }
        #if DEBUG
        let build = "debug"
        #else
        let build = "release"
        #endif
        let a = time(lm, 224, .replicate), b = time(det, 192, .constantZero)
        print(String(format: "NV12 crop cost (%@ build, median of 30): landmark 224x224 %.3f ms, detector 192x192 %.3f ms", build, a, b))
    }
}
