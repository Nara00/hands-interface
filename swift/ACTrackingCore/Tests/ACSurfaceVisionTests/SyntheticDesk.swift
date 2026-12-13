// Synthetic desks, drawn with Core Graphics in the test: a wood-like desk, flat cards and discs, a textured cap, a
// note with large hand-like writing, a hand with its arm and its shadow, a camera looking down at an angle. No
// photographs, no camera, nothing from the network or from data/.
import CoreGraphics
import CoreText
import Foundation
import simd
import ACSurface
import ACSurfaceVision

struct SplitMix {
    var state: UInt64
    init(_ seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func uniform() -> Float { Float(next() >> 40) / Float(1 << 24) }
    /// Approximately normal (sum of four uniforms), unit variance.
    mutating func gaussian() -> Float { (uniform() + uniform() + uniform() + uniform() - 2) * 1.7320508 }
}

enum Item {
    case card(colour: SIMD3<Double>, size: SIMD2<Double>)
    case disc(colour: SIMD3<Double>, radius: Double)
    case cap(radius: Double)
    case note(size: SIMD2<Double>, lines: [String])
}

struct Placed {
    var item: Item
    var centre: SIMD2<Double>
    var angle = 0.0
}

struct Hand {
    /// The wrist, and the direction the fingers point (radians from +x).
    var wrist: SIMD2<Double>
    var angle = Double.pi / 2

    private func place(_ local: [SIMD2<Double>]) -> [SIMD2<Double>] {
        let c = cos(angle - .pi / 2), s = sin(angle - .pi / 2)
        return local.map { wrist + SIMD2($0.x * c - $0.y * s, $0.x * s + $0.y * c) }
    }
    /// The outline a hand-tracking module would give (the hand, not the arm).
    var outline: [SIMD2<Double>] {
        place([SIMD2(-0.040, 0), SIMD2(0.040, 0), SIMD2(0.050, 0.05), SIMD2(0.075, 0.075), SIMD2(0.068, 0.085), SIMD2(0.045, 0.075),
               SIMD2(0.040, 0.15), SIMD2(0.028, 0.155), SIMD2(0.018, 0.10), SIMD2(0.010, 0.17), SIMD2(-0.004, 0.17),
               SIMD2(-0.010, 0.10), SIMD2(-0.020, 0.16), SIMD2(-0.034, 0.155), SIMD2(-0.045, 0.06)])
    }
    var arm: [SIMD2<Double>] { place([SIMD2(-0.035, 0.005), SIMD2(0.035, 0.005), SIMD2(0.045, -0.45), SIMD2(-0.045, -0.45)]) }
}

struct Scene {
    var things: [Placed] = []
    var hands: [Hand] = []
    /// Global light, and its gradient across the desk (fraction per metre, x and y).
    var gain = 1.0
    var slope = SIMD2<Double>(0, 0)
    /// How much light a hand's shadow leaves.
    var shadow = 0.6
    var shadowOffset = SIMD2<Double>(0.035, 0.03)
    /// nil: wood.
    var plainDesk: SIMD3<Double>?
    var handOutlines: [[SIMD2<Double>]] { hands.map(\.outline) }
}

final class Painter {
    static let lo = SIMD2(-0.3, 0.1), hi = SIMD2(0.3, 0.5)
    static let woodLo = SIMD2(-0.7, -0.3), woodSize = SIMD2(1.4, 1.4)
    static let shared = Painter()
    let wood: CGImage
    let space = CGColorSpace(name: CGColorSpace.sRGB)!

    init() {
        // Procedural oak: grain along x, stripes that wander, knots of darker colour, fine fibre noise. 2 mm/px.
        let n = 700
        var rng = SplitMix(7)
        var bytes = [UInt8](repeating: 255, count: n * n * 4)
        for j in 0..<n {
            for i in 0..<n {
                let x = Double(i) * 0.002, y = Double(j) * 0.002
                let wander = 0.012 * sin(3.1 * x + 1.3 * sin(7 * y)) + 0.004 * sin(23 * x)
                let s = sin(2 * .pi * (y + wander) / 0.011)
                let ring = 0.07 * s + 0.03 * sin(2 * .pi * (y + wander) / 0.004)
                let f = 1 + ring + 0.03 * Double(rng.gaussian())
                let k = (j * n + i) * 4
                bytes[k] = UInt8(max(0, min(255, 255 * 0.64 * f)))
                bytes[k + 1] = UInt8(max(0, min(255, 255 * 0.46 * f)))
                bytes[k + 2] = UInt8(max(0, min(255, 255 * 0.30 * f)))
            }
        }
        let provider = CGDataProvider(data: Data(bytes) as CFData)!
        wood = CGImage(width: n, height: n, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: n * 4, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider, decode: nil,
                       shouldInterpolate: true, intent: .defaultIntent)!
    }

    /// RGBA8 bytes of the scene seen from straight above, row 0 the far edge.
    func paint(_ scene: Scene, lo: SIMD2<Double>, hi: SIMD2<Double>, res: Double) -> (Int, Int, [UInt8]) {
        let w = Int(((hi.x - lo.x) / res).rounded()), h = Int(((hi.y - lo.y) / res).rounded())
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        bytes.withUnsafeMutableBytes { raw in
            let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            ctx.interpolationQuality = .high
            ctx.scaleBy(x: CGFloat(1 / res), y: CGFloat(1 / res))
            ctx.translateBy(x: CGFloat(-lo.x), y: CGFloat(-lo.y))
            if let p = scene.plainDesk {
                ctx.setFillColor(red: p.x, green: p.y, blue: p.z, alpha: 1)
                ctx.fill(CGRect(x: lo.x, y: lo.y, width: hi.x - lo.x, height: hi.y - lo.y))
            } else {
                ctx.draw(wood, in: CGRect(x: Self.woodLo.x, y: Self.woodLo.y, width: Self.woodSize.x, height: Self.woodSize.y))
            }
            for t in scene.things { draw(t, ctx) }
            for hand in scene.hands {
                ctx.setFillColor(red: 0, green: 0, blue: 0, alpha: 1 - scene.shadow)
                for poly in [hand.outline, hand.arm] { fill(ctx, poly.map { $0 + scene.shadowOffset }) }
            }
            for hand in scene.hands {
                ctx.setFillColor(red: 0.80, green: 0.60, blue: 0.50, alpha: 1); fill(ctx, hand.arm)
                ctx.setFillColor(red: 0.88, green: 0.68, blue: 0.56, alpha: 1); fill(ctx, hand.outline)
            }
        }
        return (w, h, bytes)
    }

    private func fill(_ ctx: CGContext, _ poly: [SIMD2<Double>]) {
        ctx.beginPath()
        ctx.addLines(between: poly.map { CGPoint(x: $0.x, y: $0.y) })
        ctx.closePath()
        ctx.fillPath()
    }

    private func draw(_ t: Placed, _ ctx: CGContext) {
        ctx.saveGState()
        ctx.translateBy(x: t.centre.x, y: t.centre.y)
        ctx.rotate(by: t.angle)
        switch t.item {
        case .card(let c, let s):
            ctx.setFillColor(red: c.x, green: c.y, blue: c.z, alpha: 1)
            ctx.fill(CGRect(x: -s.x / 2, y: -s.y / 2, width: s.x, height: s.y))
        case .disc(let c, let r):
            ctx.setFillColor(red: c.x, green: c.y, blue: c.z, alpha: 1)
            ctx.fillEllipse(in: CGRect(x: -r, y: -r, width: 2 * r, height: 2 * r))
        case .cap(let r):
            ctx.setFillColor(red: 0.55, green: 0.12, blue: 0.10, alpha: 1)
            ctx.fillEllipse(in: CGRect(x: -r, y: -r, width: 2 * r, height: 2 * r))
            // Uneven wedges, a white mark, a ring: a print on a cap, with no symmetry.
            var a = 0.0
            let widths = [0.30, 0.18, 0.42, 0.22, 0.35, 0.15, 0.50, 0.25, 0.28, 0.20]
            for (n, wdt) in widths.enumerated() {
                if n % 2 == 0 {
                    ctx.setFillColor(red: 0.85, green: 0.45, blue: 0.30, alpha: 1)
                    ctx.beginPath(); ctx.move(to: .zero)
                    ctx.addArc(center: .zero, radius: r * 0.95, startAngle: a, endAngle: a + wdt, clockwise: false)
                    ctx.closePath(); ctx.fillPath()
                }
                a += wdt + 0.36
            }
            ctx.setFillColor(red: 0.95, green: 0.95, blue: 0.9, alpha: 1)
            ctx.beginPath(); ctx.addLines(between: [CGPoint(x: r * 0.15, y: r * 0.2), CGPoint(x: r * 0.6, y: r * 0.1), CGPoint(x: r * 0.3, y: r * 0.55)])
            ctx.closePath(); ctx.fillPath()
            ctx.setStrokeColor(red: 0.2, green: 0.05, blue: 0.05, alpha: 1)
            ctx.setLineWidth(r * 0.08)
            ctx.strokeEllipse(in: CGRect(x: -r * 0.45, y: -r * 0.45, width: r * 0.9, height: r * 0.9))
        case .note(let s, let lines):
            ctx.setFillColor(red: 0.98, green: 0.93, blue: 0.55, alpha: 1)
            ctx.fill(CGRect(x: -s.x / 2, y: -s.y / 2, width: s.x, height: s.y))
            ctx.scaleBy(x: 0.001, y: 0.001)   // millimetres
            let font = CTFontCreateWithName(("Chalkboard SE" as CFString), 16, nil)
            let colour = CGColor(srgbRed: 0.10, green: 0.12, blue: 0.40, alpha: 1)
            let lineHeight = 20.0
            for (n, line) in lines.enumerated() {
                let attrs: [NSAttributedString.Key: Any] = [NSAttributedString.Key(kCTFontAttributeName as String): font,
                                                            NSAttributedString.Key(kCTForegroundColorAttributeName as String): colour]
                let ct = CTLineCreateWithAttributedString(NSAttributedString(string: line, attributes: attrs))
                let width = CTLineGetTypographicBounds(ct, nil, nil, nil)
                let y = (Double(lines.count) / 2 - Double(n) - 0.8) * lineHeight
                ctx.textPosition = CGPoint(x: -width / 2, y: y)
                CTLineDraw(ct, ctx)
            }
        }
        ctx.restoreGState()
    }

    /// The desk picture at `res`, with light and sensor-like noise.
    func desk(_ scene: Scene, lo: SIMD2<Double> = Painter.lo, hi: SIMD2<Double> = Painter.hi, res: Double = 0.002, noise: Float = 0.01,
              rng: inout SplitMix) -> DeskImage {
        let (w, h, bytes) = paint(scene, lo: lo, hi: hi, res: res)
        var r = [Float](repeating: 0, count: w * h), g = r, b = r
        var gen = rng
        bytes.withUnsafeBufferPointer { src in
        r.withUnsafeMutableBufferPointer { R in g.withUnsafeMutableBufferPointer { G in b.withUnsafeMutableBufferPointer { B in
            for j in 0..<h {
                let y = lo.y + (Double(h - j) - 0.5) * res
                for i in 0..<w {
                    let x = lo.x + (Double(i) + 0.5) * res
                    let gain = Float(scene.gain * (1 + scene.slope.x * x + scene.slope.y * (y - 0.3))) / 255
                    let k = j * w + i
                    R[k] = max(0, min(1, Float(src[4 * k]) * gain + noise * gen.gaussian()))
                    G[k] = max(0, min(1, Float(src[4 * k + 1]) * gain + noise * gen.gaussian()))
                    B[k] = max(0, min(1, Float(src[4 * k + 2]) * gain + noise * gen.gaussian()))
                }
            }
        }}}}
        rng = gen
        return DeskImage(width: w, height: h, lo: lo, metresPerPixel: res, red: r, green: g, blue: b)
    }
}

/// A finer view of the scene, drawn on demand (what the rectifier gives from the camera picture in the app).
final class SceneView: DeskView {
    var scene = Scene()
    var rng = SplitMix(99)
    var noise: Float = 0.01
    func crop(lo: SIMD2<Double>, hi: SIMD2<Double>, metresPerPixel: Double) -> DeskImage? {
        Painter.shared.desk(scene, lo: lo, hi: hi, res: metresPerPixel, noise: noise, rng: &rng)
    }
}

/// A pinhole camera 45 cm above the desk, 10 cm behind its near edge, looking down at 48° below the horizon.
struct TestCamera {
    var width = 960, height = 720
    var focal = 630.0
    var position = SIMD3<Double>(0, -0.1, 0.45)
    var target = SIMD3<Double>(0, 0.3, 0)

    /// Desk metres → image pixels (top-left origin, y down).
    var deskToImage: simd_double3x3 {
        let z = simd_normalize(target - position)
        let x = simd_normalize(simd_cross(z, SIMD3(0, 0, 1)))
        let y = simd_cross(z, x)
        let R = simd_double3x3(rows: [x, y, z])
        let K = simd_double3x3(rows: [SIMD3(focal, 0, Double(width) / 2), SIMD3(0, focal, Double(height) / 2), SIMD3(0, 0, 1)])
        let t = -(R * position)
        let M = simd_double3x3(columns: (R.columns.0, R.columns.1, t))
        return K * M
    }
    var imageToDesk: simd_double3x3 { deskToImage.inverse }

    /// What the camera sees: the scene, with sensor noise, and optional black dots drawn at desk points.
    func picture(_ scene: Scene, noise: Float = 0.01, rng: inout SplitMix, dots: [SIMD2<Double>] = [], dotRadius: Double = 2.5) -> CGImage {
        let lo = SIMD2(-0.7, -0.1), hi = SIMD2(0.7, 1.2), res = 0.001
        let (tw, th, top) = Painter.shared.paint(scene, lo: lo, hi: hi, res: res)
        let H = imageToDesk
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        top.withUnsafeBufferPointer { src in
            for v in 0..<height {
                for u in 0..<width {
                    let k = (v * width + u) * 4
                    var c = SIMD3<Float>(0.35, 0.38, 0.42) * 255   // the room beyond the desk
                    let q = H * SIMD3(Double(u) + 0.5, Double(v) + 0.5, 1)
                    if q.z > 0 {
                        let fx = (q.x / q.z - lo.x) / res - 0.5, fy = (hi.y - q.y / q.z) / res - 0.5
                        if fx >= 0, fy >= 0, fx < Double(tw - 1), fy < Double(th - 1) {
                            let x0 = Int(fx), y0 = Int(fy), ax = Float(fx - Double(x0)), ay = Float(fy - Double(y0))
                            for ch in 0..<3 {
                                let a = Float(src[(y0 * tw + x0) * 4 + ch]), b = Float(src[(y0 * tw + x0 + 1) * 4 + ch])
                                let cc = Float(src[((y0 + 1) * tw + x0) * 4 + ch]), d = Float(src[((y0 + 1) * tw + x0 + 1) * 4 + ch])
                                c[ch] = (a + (b - a) * ax) * (1 - ay) + (cc + (d - cc) * ax) * ay
                            }
                            let x = q.x / q.z, y = q.y / q.z
                            c *= Float(scene.gain * (1 + scene.slope.x * x + scene.slope.y * (y - 0.3)))
                        }
                    }
                    for ch in 0..<3 { bytes[k + ch] = UInt8(max(0, min(255, c[ch] + 255 * noise * rng.gaussian()))) }
                }
            }
        }
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        bytes.withUnsafeMutableBytes { raw in
            let ctx = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            ctx.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
            let D = deskToImage
            for d in dots {
                let p = D * SIMD3(d.x, d.y, 1)
                let u = p.x / p.z, v = p.y / p.z
                ctx.fillEllipse(in: CGRect(x: u - dotRadius, y: Double(height) - v - dotRadius, width: 2 * dotRadius, height: 2 * dotRadius))
            }
        }
        let provider = CGDataProvider(data: Data(bytes) as CFData)!
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider, decode: nil,
                       shouldInterpolate: false, intent: .defaultIntent)!
    }
}

/// A finder and a tracker fed by the painter at 30 frames a second.
final class Rig {
    let finder: ObjectFinder
    let tracker: ObjectTracker
    let view = SceneView()
    var scene: Scene { get { view.scene } set { view.scene = newValue } }
    var time = 0.0
    var rng = SplitMix(1)
    var noise: Float = 0.01
    var found: [Found] = []
    var objects: [SurfaceObject] = []

    init(finder: ObjectFinder.Settings = .init(), tracker: ObjectTracker.Settings = { var s = ObjectTracker.Settings(); s.synchronous = true; return s }()) {
        self.finder = ObjectFinder(settings: finder)
        self.tracker = ObjectTracker(settings: tracker)
    }

    @discardableResult
    func step(_ n: Int = 1) -> [SurfaceObject] {
        for _ in 0..<n {
            let desk = Painter.shared.desk(scene, noise: noise, rng: &rng)
            found = finder.update(desk: desk, hands: scene.handOutlines, time: time)
            objects = tracker.update(found: found, hands: scene.handOutlines, time: time, view: view)
            time += 1.0 / 30
        }
        return objects
    }

    /// Runs frames for `seconds`, calling `check` after each.
    func run(_ seconds: Double, _ check: ([SurfaceObject]) -> Void = { _ in }) {
        for _ in 0..<Int((seconds * 30).rounded()) { check(step()) }
    }

    func learn() { run(1.2) }
}
