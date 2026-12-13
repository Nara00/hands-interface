// What was put on the desk: the difference between the desk now and the desk when it was empty.
//
// Method. The camera is fixed and the desk picture is already the desk seen from above, so every desk pixel always
// shows the same piece of desk. The finder keeps, per pixel, the colour of the empty desk and how much it
// flickers (mean and variance, learnt over the first hand-free second), and asks of each new picture, per pixel:
//
//   1. Light. A light change that reaches the whole desk (a cloud, the phone's auto-exposure, a lamp at the side)
//      multiplies brightness smoothly. Each frame a gain field exp(a + b·x + c·y) is fitted, robustly, to the
//      brightness ratio now/empty over pixels with no hand and no thing (block medians, outliers dropped), and
//      the picture is divided by it before anything else. The model then absorbs the gain slowly everywhere,
//      under things too, so that a thing taken away later reveals a desk that matches.
//   2. Difference. With r = brightness ratio and Δc the change of chromaticity (r, g of R:G:B, which a change of
//      light does not move): changed colour (Δc above tolerance), brighter, or much darker (r < `shadowFloor`) is a
//      THING pixel; darker with the same chromaticity (shadowFloor ≤ r < 1 − tolerance) is SHADOW-LIKE; anything
//      else is desk. Tolerances grow with the pixel's own learnt flicker (wood grain edges, noise).
//   3. Shadows. A shadow-like pixel near a hand (within `shadowReach` of it) is a hand's shadow and is ignored; far
//      from every hand it counts as a thing (a grey card on a white desk). See LIMITS.
//   4. Hands. Pixels within `handMargin` of a hand outline are not looked at, not learnt, and every blob that
//      touches them is flagged `touchesHand` (the tracker never creates a thing from such a blob: an arm, the part
//      of a thing peeking out from under the fingers).
//   5. Blobs. A 3×3 opening, 8-connected components, holes filled; at least `minSize` across. Each gives its
//      outline (boundary trace, Douglas-Peucker, counter-clockwise, metres), area centroid, oriented box (second
//      moments), mean colour (raw, eroded interior), area.
//   6. Ghosts. A thing that was on the desk while it was learnt is part of the "empty" desk; when it is taken
//      away, its place differs from the model. A blob whose inside now looks like the desk around it while the
//      model's inside did not is such a ghost: the model is healed there and nothing is reported.
//   7. Adapting. Desk pixels (no hand, no thing, no shadow) follow slow changes with time constant `adaptTime`.
//
// LIMITS, stated precisely:
//   - Keep hands out of view for the first second and when relearning. An undetected person can still be learnt.
//   - A new thing must be wholly inside the camera view and the desk grid. Move it clear of the edge to start it.
//   - Shadow-like and thing are told apart by chromaticity only. A thing of the desk's own hue and darker
//     (a grey card on a white desk, a dark walnut coaster on light oak) is shadow-like: it is found only while no
//     hand is within `shadowReach`, and is lost (not reported) while a hand is near it. A hand's shadow deeper than
//     `shadowFloor` (r < 0.4: a hard lamp close to the desk) is a THING pixel; it does not touch the hand, so it can
//     become a short-lived object; the tracker's confirmation delay and its stability test hide most of it.
//   - A thing within `brightnessTolerance` (10 %) of the desk's brightness and within `chromaTolerance` of its
//     chromaticity is invisible (brown cardboard on oak, white paper on a white desk show only their edges).
//   - A sudden light change that is not smooth over the desk (a sunbeam, one lamp switched on next to the desk)
//     makes things where the light changed until `relearn()`. Slow ones (minutes) are absorbed.
//   - Tall things. The picture is the desk PLANE: everything above it is projected along the camera's rays onto the
//     plane, away from the camera. A point at height z, seen by a camera at height H from horizontal distance d
//     from the camera's foot, lands d·z/(H − z) further away. A 10 cm mug 40 cm from the foot of a camera 50 cm up:
//     its rim lands 10 cm beyond its base. The blob is the base plus that smear, so the reported centre is pulled
//     away from the camera by roughly a third of the smear (3–4 cm for that mug), the outline is elongated along
//     the camera's line of sight, and the area is too large. The base is the part of the outline nearest the
//     camera's foot; for flat things (paper, cards, caps under ~1 cm) the error is below a few millimetres.
//   - Two things touching are one blob.
import Foundation
import simd

public struct OrientedBox: Equatable, Sendable {
    public var centre: SIMD2<Double>
    /// Length along its own axis, then width (length ≥ width), metres.
    public var size: SIMD2<Double>
    /// Direction of the long axis, radians, in (-π/2, π/2].
    public var angle: Double

    public init(centre: SIMD2<Double>, size: SIMD2<Double>, angle: Double) { self.centre = centre; self.size = size; self.angle = angle }
}

/// A blob that differs from the empty desk.
public struct Found: Sendable {
    /// Counter-clockwise, metres, simplified.
    public var outline: [SIMD2<Double>]
    /// Area centroid.
    public var centre: SIMD2<Double>
    public var box: OrientedBox
    /// Mean colour of its inside as the camera saw it (sRGB 0...1, not corrected for the light).
    public var colour: SIMD3<Double>
    /// Square metres, holes filled.
    public var area: Double
    /// It touches the margin round a hand: an arm, or a thing partly under the fingers.
    public var touchesHand: Bool
    /// Partly out of the camera picture, off the desk grid or against an unlearnt patch.
    public var touchesEdge: Bool
    /// The part of it that was darker with the desk's own colour.
    public var shadowFraction: Double

    /// Length over width of its oriented box.
    public var elongation: Double { box.size.x / max(box.size.y, 1e-9) }
}

public final class ObjectFinder {
    public struct Settings: Sendable {
        /// Seconds of frames that make the empty desk.
        public var learnTime = 1.0
        /// Time constant (s) of the slow adaptation of desk pixels.
        public var adaptTime = 10.0
        /// The smallest thing, metres across.
        public var minSize = 0.015
        /// Pixels this close to a hand outline are not looked at.
        public var handMargin = 0.015
        /// A shadow-like blob this close to a hand is that hand's shadow.
        public var shadowReach = 0.20
        /// Relative brightness change that counts, at least.
        public var brightnessTolerance: Float = 0.10
        /// Chromaticity change that counts, at least.
        public var chromaTolerance: Float = 0.025
        /// Darker than this ratio is never a shadow.
        public var shadowFloor: Float = 0.4
        /// The least flicker assumed for a pixel (0...1 brightness).
        public var noiseFloor: Float = 0.008
        public init() {}
    }


    public enum PixelClass: UInt8 { case desk = 0, thing = 1, shadow = 2, hand = 3, unlearnt = 4 }

    public var settings: Settings
    /// In setup, a card may already be lying on the desk when the camera starts.
    public var findInitialControls = false
    /// True until the empty desk has been learnt.
    public private(set) var isLearning = true
    /// The class of every pixel of the last picture (row-major, desk picture layout), for display and debugging.
    public var classes: [UInt8] { Array(UnsafeBufferPointer(start: cls.p, count: cls.count)) }
    /// The fitted light gain of the last frame: exp(a + b·x̂ + c·ŷ), x̂, ŷ in -1...1 across the picture.
    public private(set) var gain = SIMD3<Double>(0, 0, 0)

    private var w = 0, h = 0, lo = SIMD2<Double>.zero, res = 0.002
    // Per-pixel state on raw buffers: the loops below run every frame over every pixel.
    private var mR = Plane<Float>(0), mG = Plane<Float>(0), mB = Plane<Float>(0), vI = Plane<Float>(0), cnt = Plane<Float>(0)
    private var cR = Plane<Float>(0), cG = Plane<Float>(0), cB = Plane<Float>(0), seen = Plane<UInt8>(0)
    private var thingMask = Plane<UInt8>(0), cls = Plane<UInt8>(0), hand = Plane<UInt8>(0), cand = Plane<UInt8>(0), scratch = Plane<UInt8>(0)
    private var learnStart: Double?
    private var lastTime: Double?

    public init(settings: Settings = Settings()) { self.settings = settings }

    /// Forget the desk and learn it again from the next hand-free second (things lying there become desk).
    public func relearn() {
        learnStart = nil
        isLearning = true
        cnt.fill(0); thingMask.fill(0); seen.fill(0)
    }

    private func reset(_ d: DeskImage) {
        // Only the bounds changed. Keep the empty desk in the overlapping
        // pixels so a control left in place is not learnt as background.
        let oldW = w, oldH = h
        let delta = (d.lo - lo) / res
        let copy = !isLearning && res == d.metresPerPixel && simd_reduce_max(simd_abs(delta - delta.rounded(.toNearestOrAwayFromZero))) < 0.001
            && abs(delta.x) < Double(max(w, d.width)) && abs(delta.y) < Double(max(h, d.height))
        let old = [mR, mG, mB, vI, cnt]
        w = d.width; h = d.height; lo = d.lo; res = d.metresPerPixel
        let n = w * h
        mR = Plane(n); mG = Plane(n); mB = Plane(n); vI = Plane(n); cnt = Plane(n); cR = Plane(n); cG = Plane(n); cB = Plane(n)
        seen = Plane(n); thingMask = Plane(n); cls = Plane(n); hand = Plane(n); cand = Plane(n); scratch = Plane(n)
        if copy {
            let dx = Int(delta.x.rounded()), dy = oldH - h - Int(delta.y.rounded())
            let x = max(0, -dx), count = min(w, oldW - dx) - x
            if count > 0 && max(0, -dy) < min(h, oldH - dy) {
                for (src, dst) in zip(old, [mR, mG, mB, vI, cnt]) {
                    for y in max(0, -dy)..<min(h, oldH - dy) {
                        (dst.p + y * w + x).update(from: src.p + (y + dy) * oldW + x + dx, count: count)
                    }
                }
                return
            }
        }
        learnStart = nil; lastTime = nil; isLearning = true
    }

    /// The colour of the desk picture at a place, from the last view of it with no hand over it (sRGB 0...1, a
    /// 3×3-pixel mean); nil outside the picture or for a place never seen clear.
    public func colour(at q: SIMD2<Double>) -> SIMD3<Double>? {
        guard w > 0 else { return nil }
        let p = SIMD2((q.x - lo.x) / res, Double(h) - (q.y - lo.y) / res)
        let i = Int(p.x.rounded(.down)), j = Int(p.y.rounded(.down))
        var s = SIMD3<Double>(0, 0, 0), n = 0.0
        for y in (j - 1)...(j + 1) where y >= 0 && y < h {
            for x in (i - 1)...(i + 1) where x >= 0 && x < w {
                let k = y * w + x
                if seen.p[k] != 0 { s += SIMD3(Double(cR.p[k]), Double(cG.p[k]), Double(cB.p[k])); n += 1 }
            }
        }
        return n > 0 ? s / n : nil
    }

    /// One frame: the desk picture, the hands' outlines on the desk (metres), the time (s). Returns nothing while
    /// learning.
    public func update(desk d: DeskImage, hands: [[SIMD2<Double>]], time: Double) -> [Found] {
        if d.width != w || d.height != h || d.lo != lo || d.metresPerPixel != res { reset(d) }
        let dt = lastTime.map { min(max(time - $0, 0), 0.25) } ?? 0
        lastTime = time
        // Sleeves and the body can extend well past the mask. Discard even the first samples of an
        // interrupted background so a late hand detection cannot leave a permanent outline.
        if isLearning && !hands.isEmpty {
            if learnStart != nil { relearn() }
            cls.fill(PixelClass.unlearnt.rawValue)
            return []
        }
        if learnStart == nil { learnStart = time }
        let learning = time - (learnStart ?? time) < settings.learnTime
        if isLearning && !learning && findInitialControls { revealInitialControls() }
        isLearning = learning
        return d.red.withUnsafeBufferPointer { r in
            d.green.withUnsafeBufferPointer { g in
                d.blue.withUnsafeBufferPointer { b in
                    frame(Pix(r: r.baseAddress!, g: g.baseAddress!, b: b.baseAddress!), d, hands: hands, learning: learning, dt: dt)
                }
            }
        }
    }

    /// Recover small, isolated high-contrast controls from the first clear
    /// second. Leave the background alone unless the surrounding desk agrees.
    /// The normal finder and tracker still have to confirm a persistent object.
    private func revealInitialControls() {
        func rgb(_ k: Int) -> SIMD3<Float> { SIMD3(mR.p[k], mG.p[k], mB.p[k]) }
        func differs(_ p: SIMD3<Float>, _ q: SIMD3<Float>) -> Bool {
            let a = simd_reduce_add(p) + 0.06, b = simd_reduce_add(q) + 0.06
            return simd_length_squared(p / a - q / b) > 0.0064 || a > 1.65 * b || a < 0.56 * b
        }
        var samples = [SIMD3<Float>]()
        let strideSize = max(1, Int(0.012 / res))
        for y in stride(from: 0, to: h, by: strideSize) {
            for x in stride(from: 0, to: w, by: strideSize) where cnt.p[y * w + x] >= 3 {
                samples.append(rgb(y * w + x))
            }
        }
        guard samples.count >= 30 else { return }
        let mid = samples.count / 2
        let desk = SIMD3(samples.map(\.x).sorted()[mid], samples.map(\.y).sorted()[mid], samples.map(\.z).sorted()[mid])
        guard samples.filter({ !differs($0, desk) }).count * 2 > samples.count else { return }
        let mask = scratch.p
        for k in 0..<(w * h) { mask[k] = cnt.p[k] >= 3 && differs(rgb(k), desk) ? 1 : 0 }
        Mask.morph(mask, w, h, dilate: false)
        Mask.morph(mask, w, h, dilate: true)
        let gap = max(2, Int(0.008 / res))
        for blob in Mask.components(mask, w, h) {
            let area = Double(blob.count) * res * res
            guard area >= 0.00045, area <= 0.025 else { continue }
            var left = w, right = 0, top = h, bottom = 0
            for k in blob {
                left = min(left, k % w); right = max(right, k % w)
                top = min(top, k / w); bottom = max(bottom, k / w)
            }
            guard left >= gap, top >= gap, right + gap < w, bottom + gap < h,
                  Double(max(right - left, bottom - top)) * res < 0.22,
                  blob.count * 4 >= (right - left + 1) * (bottom - top + 1) else { continue }
            var ring = [Int]()
            for x in (left - gap)...(right + gap) {
                ring.append((top - gap) * w + x)
                ring.append((bottom + gap) * w + x)
            }
            for y in top...bottom {
                ring.append(y * w + left - gap)
                ring.append(y * w + right + gap)
            }
            let clear = ring.filter { cnt.p[$0] >= 3 && !differs(rgb($0), desk) }
            guard clear.count * 10 >= ring.count * 9 else { continue }
            let fill = clear.reduce(SIMD3<Float>.zero) { $0 + rgb($1) } / Float(clear.count)
            for k in blob {
                mR.p[k] = fill.x
                mG.p[k] = fill.y
                mB.p[k] = fill.z
                vI.p[k] = 0
            }
        }
    }

    struct Pix { let r: UnsafePointer<Float>, g: UnsafePointer<Float>, b: UnsafePointer<Float> }

    private func frame(_ px: Pix, _ d: DeskImage, hands: [[SIMD2<Double>]], learning: Bool, dt: Double) -> [Found] {
        let n = w * h, S = settings, w = self.w, h = self.h
        let mR = self.mR.p, mG = self.mG.p, mB = self.mB.p, vI = self.vI.p, cnt = self.cnt.p
        let hand = self.hand.p, cls = self.cls.p, cand = self.cand.p, things = self.thingMask.p
        hand.update(repeating: 0, count: n)
        Mask.fill(hand, polygons: hands, margin: S.handMargin, on: d)
        // The camera footprint can move inside the fixed rectangular map. Never learn the black padding
        // as desk or use it to estimate the light. Newly revealed pixels need fresh samples.
        if let visible = d.visible {
            for k in 0..<n where !visible[k] { cnt[k] = 0; seen.p[k] = 0 }
        }
        let reach: [(SIMD2<Double>, Double)] = hands.filter { !$0.isEmpty }.map { poly in
            let c = poly.reduce(.zero, +) / Double(poly.count)
            return (c, (poly.map { simd_length($0 - c) }.max() ?? 0) + S.shadowReach)
        }

        gain = estimateGain(px)
        // Gain per column and per row: exp(a + b·x̂ + c·ŷ) = exp(a + b·x̂) · exp(c·ŷ).
        let gx = (0..<w).map { Float(exp(gain.x + gain.y * ((Double($0) + 0.5) / Double(w) * 2 - 1))) }
        let gy = (0..<h).map { Float(exp(gain.z * ((Double($0) + 0.5) / Double(h) * 2 - 1))) }
        let eps: Float = 0.02

        gx.withUnsafeBufferPointer { gxp in
            for j in 0..<h {
                let gyj = gy[j]
                for i in 0..<w {
                    let k = j * w + i
                    if d.visible?[k] == false { cls[k] = PixelClass.unlearnt.rawValue; continue }
                    if hand[k] != 0 { cls[k] = PixelClass.hand.rawValue; continue }
                    let gk = gxp[i] * gyj
                    let R = px.r[k] / gk, G = px.g[k] / gk, B = px.b[k] / gk
                    let I = (R + G + B) / 3
                    if learning || cnt[k] < 3 {
                        let c = cnt[k] + 1
                        cnt[k] = c
                        let old = (mR[k] + mG[k] + mB[k]) / 3
                        mR[k] += (R - mR[k]) / c; mG[k] += (G - mG[k]) / c; mB[k] += (B - mB[k]) / c
                        let new = (mR[k] + mG[k] + mB[k]) / 3
                        vI[k] += ((I - old) * (I - new) - vI[k]) / c
                        cls[k] = PixelClass.unlearnt.rawValue
                        continue
                    }
                    let Im = (mR[k] + mG[k] + mB[k]) / 3
                    let rho = (I + eps) / (Im + eps)
                    let Sm = mR[k] + mG[k] + mB[k] + 0.05, Sc = R + G + B + 0.05
                    let dr = R / Sc - mR[k] / Sm, dg = G / Sc - mG[k] / Sm
                    let dc = (dr * dr + dg * dg).squareRoot()
                    let sigma = max(vI[k].squareRoot(), S.noiseFloor)
                    let tb = max(S.brightnessTolerance, 4 * sigma / (Im + eps))
                    let tc = S.chromaTolerance + 1.2 * sigma / (Im + eps)
                    if dc > tc || rho > 1 + tb || rho < S.shadowFloor {
                        cls[k] = PixelClass.thing.rawValue
                    } else if rho < 1 - tb {
                        cls[k] = PixelClass.shadow.rawValue
                    } else {
                        cls[k] = PixelClass.desk.rawValue
                    }
                }
            }
        }

        var found: [Found] = []
        let newThings = self.scratch.p
        newThings.update(repeating: 0, count: n)
        if !learning {
            for k in 0..<n {
                if cls[k] == PixelClass.thing.rawValue { cand[k] = 1 }
                else if cls[k] == PixelClass.shadow.rawValue {
                    let q = d.centre(ofPixel: k % w, k / w)
                    cand[k] = reach.contains(where: { simd_length(q - $0.0) < $0.1 }) ? 0 : 1
                } else { cand[k] = 0 }
            }
            Mask.morph(cand, w, h, dilate: false)
            Mask.morph(cand, w, h, dilate: true)
            let minPixels = Double.pi / 4 * S.minSize * S.minSize / (res * res)
            for comp in Mask.components(cand, w, h) where Double(comp.count) >= minPixels * 0.5 {
                if let f = blob(comp, d, px, gx: gx, gy: gy, minPixels: minPixels, mark: newThings) { found.append(f) }
            }
        }

        // Adapt; keep the last clear view. Pixels under a hand or a thing only absorb the light's gain, so that the
        // model stays one consistent desk.
        let alpha = Float(learning ? 0 : dt / max(S.adaptTime, 1e-3))
        let cR = self.cR.p, cG = self.cG.p, cB = self.cB.p, seen = self.seen.p
        for j in 0..<h {
            for i in 0..<w {
                let k = j * w + i
                if hand[k] == 0 && cnt[k] > 0 { cR[k] = px.r[k]; cG[k] = px.g[k]; cB[k] = px.b[k]; seen[k] = 1 }
                guard alpha > 0, cnt[k] >= 3 else { continue }
                let gk = gx[i] * gy[j]
                if hand[k] == 0 && cls[k] == PixelClass.desk.rawValue && newThings[k] == 0 {
                    let Im = (mR[k] + mG[k] + mB[k]) / 3
                    mR[k] += alpha * (px.r[k] - mR[k]); mG[k] += alpha * (px.g[k] - mG[k]); mB[k] += alpha * (px.b[k] - mB[k])
                    let e = (px.r[k] + px.g[k] + px.b[k]) / 3 / gk - Im
                    vI[k] += alpha * (e * e - vI[k])
                } else {
                    let f = 1 + alpha * (gk - 1)
                    mR[k] *= f; mG[k] *= f; mB[k] *= f
                }
            }
        }
        things.update(from: newThings, count: n)
        return found
    }

    /// Robust smooth gain: block medians of log(now / empty), a plane through them with outliers dropped.
    private func estimateGain(_ px: Pix) -> SIMD3<Double> {
        let bx = 6, by = 4
        let mR = self.mR.p, mG = self.mG.p, mB = self.mB.p, cnt = self.cnt.p, hand = self.hand.p, things = self.thingMask.p
        var blocks = [[Float]](repeating: [], count: bx * by)
        var all: [Float] = []
        all.reserveCapacity(w * h / 4)
        for j in stride(from: 0, to: h, by: 2) {
            let row = min(by - 1, j * by / h) * bx
            for i in stride(from: 0, to: w, by: 2) {
                let k = j * w + i
                guard hand[k] == 0, things[k] == 0, cnt[k] >= 3 else { continue }
                let Im = (mR[k] + mG[k] + mB[k]) / 3
                guard Im > 0.03 else { continue }
                let I = (px.r[k] + px.g[k] + px.b[k]) / 3
                let l = log((I + 0.01) / (Im + 0.01))
                all.append(l)
                blocks[row + min(bx - 1, i * bx / w)].append(l)
            }
        }
        guard all.count >= 20 else { return SIMD3(0, 0, 0) }
        func median(_ a: [Float]) -> Double { let s = a.sorted(); return Double(s[s.count / 2]) }
        let global = median(all)
        var pts: [SIMD3<Double>] = []
        for b in 0..<(bx * by) where blocks[b].count >= 10 {
            let xn = (Double(b % bx) + 0.5) / Double(bx) * 2 - 1, yn = (Double(b / bx) + 0.5) / Double(by) * 2 - 1
            pts.append(SIMD3(xn, yn, median(blocks[b])))
        }
        guard pts.count >= 6 else { return SIMD3(global, 0, 0) }
        var keep = pts.map { abs($0.z - global) < 0.25 }
        var plane = SIMD3(global, 0, 0)
        for _ in 0..<3 {
            var m = simd_double3x3(0), v = SIMD3<Double>(0, 0, 0), used = 0
            for (p, k) in zip(pts, keep) where k {
                let a = SIMD3(1, p.x, p.y)
                m += simd_double3x3(columns: (a * a.x, a * a.y, a * a.z)); v += a * p.z; used += 1
            }
            guard used >= 4, abs(m.determinant) > 1e-9 else { return SIMD3(global, 0, 0) }
            plane = m.inverse * v
            keep = pts.map { abs($0.z - (plane.x + plane.y * $0.x + plane.z * $0.y)) < 0.05 }
        }
        return plane
    }

    private func blob(_ comp: [Int], _ d: DeskImage, _ px: Pix, gx: [Float], gy: [Float], minPixels: Double,
                      mark: UnsafeMutablePointer<UInt8>) -> Found? {
        let w = self.w, h = self.h, res = self.res
        let mR = self.mR.p, mG = self.mG.p, mB = self.mB.p, cnt = self.cnt.p, hand = self.hand.p, cls = self.cls.p
        var i0 = Int.max, i1 = Int.min, j0 = Int.max, j1 = Int.min
        for k in comp { let i = k % w, j = k / w; i0 = min(i0, i); i1 = max(i1, i); j0 = min(j0, j); j1 = max(j1, j) }
        // Local grid with a one-pixel border; holes are what the outside cannot reach.
        let P = 5   // padding: room for the hole fill's outside and for the ghost test's ring
        let lw = i1 - i0 + 1 + 2 * P, lh = j1 - j0 + 1 + 2 * P
        var g = [UInt8](repeating: 0, count: lw * lh)
        for k in comp { g[(k / w - j0 + P) * lw + (k % w - i0 + P)] = 1 }
        var outside = [UInt8](repeating: 0, count: lw * lh)
        var stack = [0]; outside[0] = 1
        while let k = stack.popLast() {
            let x = k % lw, y = k / lw
            if x > 0, g[k - 1] == 0, outside[k - 1] == 0 { outside[k - 1] = 1; stack.append(k - 1) }
            if x < lw - 1, g[k + 1] == 0, outside[k + 1] == 0 { outside[k + 1] = 1; stack.append(k + 1) }
            if y > 0, g[k - lw] == 0, outside[k - lw] == 0 { outside[k - lw] = 1; stack.append(k - lw) }
            if y < lh - 1, g[k + lw] == 0, outside[k + lw] == 0 { outside[k + lw] = 1; stack.append(k + lw) }
        }
        var members: [Int] = []
        members.reserveCapacity(comp.count)
        for y in P..<(lh - P) {
            for x in P..<(lw - P) where outside[y * lw + x] == 0 {
                g[y * lw + x] = 1
                members.append((y - P + j0) * w + (x - P + i0))
            }
        }
        guard Double(members.count) >= minPixels else { return nil }

        // Moments in desk metres.
        let ox = d.lo.x + 0.5 * res, oy = d.lo.y + (Double(h) - 0.5) * res   // centre of pixel (0, 0)
        var sx = 0.0, sy = 0.0
        for k in members { sx += ox + Double(k % w) * res; sy += oy - Double(k / w) * res }
        let cnum = Double(members.count)
        let c = SIMD2(sx / cnum, sy / cnum)
        var sxx = 0.0, syy = 0.0, sxy = 0.0
        for k in members {
            let qx = ox + Double(k % w) * res - c.x, qy = oy - Double(k / w) * res - c.y
            sxx += qx * qx; syy += qy * qy; sxy += qx * qy
        }
        var theta = 0.5 * atan2(2 * sxy, sxx - syy)
        var u = SIMD2(cos(theta), sin(theta)), v = SIMD2(-sin(theta), cos(theta))
        let ux = u.x, uy = u.y
        var umin = Double.infinity, umax = -Double.infinity, vmin = Double.infinity, vmax = -Double.infinity
        for k in members {
            let qx = ox + Double(k % w) * res - c.x, qy = oy - Double(k / w) * res - c.y
            let a = qx * ux + qy * uy, b = -qx * uy + qy * ux
            umin = min(umin, a); umax = max(umax, a); vmin = min(vmin, b); vmax = max(vmax, b)
        }
        var size = SIMD2(umax - umin + res, vmax - vmin + res)
        let boxCentre = c + u * (umin + umax) / 2 + v * (vmin + vmax) / 2
        if size.y > size.x { size = SIMD2(size.y, size.x); theta += .pi / 2; swap(&u, &v) }
        if theta > .pi / 2 { theta -= .pi } else if theta <= -.pi / 2 { theta += .pi }
        guard size.y >= 0.6 * settings.minSize else { return nil }

        var touchesHand = false, shadow = 0
        var touchesEdge = i0 == 0 || j0 == 0 || i1 == w - 1 || j1 == h - 1
        for k in members {
            if cls[k] == PixelClass.shadow.rawValue { shadow += 1 }
            if touchesHand && touchesEdge { continue }
            let i = k % w, j = k / w
            for y in max(0, j - 1)...min(h - 1, j + 1) {
                for x in max(0, i - 1)...min(w - 1, i + 1) {
                    if hand[y * w + x] != 0 { touchesHand = true }
                    if cls[y * w + x] == PixelClass.unlearnt.rawValue { touchesEdge = true }
                }
            }
        }

        // Colour of the inside (members whose four neighbours are members), raw.
        var cr = 0.0, cg = 0.0, cb = 0.0, ncol = 0.0
        var ir = 0.0, ig = 0.0, ib = 0.0, mr = 0.0, mg = 0.0, mb = 0.0
        for k in members {
            let x = k % w - i0 + P, y = k / w - j0 + P
            let r = Double(px.r[k]), gg = Double(px.g[k]), b = Double(px.b[k])
            if g[y * lw + x - 1] != 0 && g[y * lw + x + 1] != 0 && g[(y - 1) * lw + x] != 0 && g[(y + 1) * lw + x] != 0 { cr += r; cg += gg; cb += b; ncol += 1 }
            let gk = Double(gx[k % w] * gy[k / w])
            ir += r / gk; ig += gg / gk; ib += b / gk
            mr += Double(mR[k]); mg += Double(mG[k]); mb += Double(mB[k])
        }
        var col = SIMD3(cr, cg, cb), curIn = SIMD3(ir, ig, ib), modIn = SIMD3(mr, mg, mb)
        if ncol == 0 {
            for k in members { col += SIMD3(Double(px.r[k]), Double(px.g[k]), Double(px.b[k])) }
            ncol = cnum
        }
        curIn /= cnum; modIn /= cnum

        // Ghost: the inside now looks like the desk around it, while the model's inside did not.
        if !touchesHand {
            // The ring: pixels 3 to 5 away from the blob.
            var near = g
            for _ in 0..<2 { Self.dilate(&near, lw, lh) }
            var curRing = SIMD3<Double>(0, 0, 0), modRing = SIMD3<Double>(0, 0, 0), nr = 0.0
            for y in max(0, j0 - P)...min(h - 1, j1 + P) {
                for x in max(0, i0 - P)...min(w - 1, i1 + P) {
                    let k = y * w + x
                    let lx = x - i0 + P, ly = y - j0 + P
                    guard near[ly * lw + lx] == 0, hand[k] == 0, cnt[k] >= 3 else { continue }
                    curRing += SIMD3(Double(px.r[k]), Double(px.g[k]), Double(px.b[k])) / Double(gx[x] * gy[y])
                    modRing += SIMD3(Double(mR[k]), Double(mG[k]), Double(mB[k]))
                    nr += 1
                }
            }
            if nr >= 20 {
                curRing /= nr; modRing /= nr
                if simd_length(curIn - curRing) < 0.05 && simd_length(modIn - modRing) > 0.10 {
                    for k in members {
                        let gk = gx[k % w] * gy[k / w]
                        mR[k] = px.r[k] / gk; mG[k] = px.g[k] / gk; mB[k] = px.b[k] / gk
                    }
                    return nil
                }
            }
        }

        for k in members { mark[k] = 1 }

        // Outline.
        let ring = Mask.trace(g, lw, lh)
        var outline = ring.map { p in d.centre(ofPixel: p.x - P + i0, p.y - P + j0) }
        outline = Geometry.simplify(outline, tolerance: 0.75 * res)
        if Geometry.signedArea(outline) < 0 { outline.reverse() }

        return Found(outline: outline, centre: c, box: OrientedBox(centre: boxCentre, size: size, angle: theta),
                     colour: col / ncol, area: cnum * res * res, touchesHand: touchesHand, touchesEdge: touchesEdge,
                     shadowFraction: Double(shadow) / cnum)
    }

    private static func dilate(_ m: inout [UInt8], _ w: Int, _ h: Int) {
        m.withUnsafeMutableBufferPointer { Mask.morph($0.baseAddress!, w, h, dilate: true) }
    }
}

/// A fixed-size buffer of pixels that the per-pixel loops can use without copy-on-write or exclusivity checks.
final class Plane<T> {
    let p: UnsafeMutablePointer<T>
    let count: Int
    init(_ n: Int, _ v: T) { count = n; p = .allocate(capacity: max(n, 1)); p.initialize(repeating: v, count: n) }
    func fill(_ v: T) { p.update(repeating: v, count: count) }
    deinit { p.deinitialize(count: count); p.deallocate() }
}

extension Plane where T: Numeric {
    convenience init(_ n: Int) { self.init(n, 0) }
}
