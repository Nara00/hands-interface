import CoreGraphics
import Foundation
import simd

extension MapDemo {
    /// What a hand on the map should feel, on scripted pointers and the camera model alone (no map view is made):
    /// the grabbed point stays under the hand; two hands zoom and turn about their midpoint, which still pans;
    /// going from two hands to one does not jump; a moving release glides and comes to rest where the momentum
    /// formula says; a still release does not move; a pinch lost or taken back as a fist does not glide; the zoom
    /// button doubles the scale in 0.3 s; a flight lands exactly on its place without a jump on the way.
    static func selfCheck() -> [String: Any] {
        typealias S = DemoScript
        let size = S.size
        var out: [String: Any] = [:]
        var allPass = true
        func check(_ name: String, _ pass: Bool, _ seen: [String: Any]) {
            var r = seen; r["pass"] = pass; out[name] = r
            allPass = allPass && pass
        }
        func px(_ q: CGPoint) -> CGPoint { CGPoint(x: q.x * size.width, y: q.y * size.height) }
        func dist(_ a: CGPoint, _ b: CGPoint) -> Double { Double((a - b).length) }
        func r3(_ x: Double) -> Double { (x * 1000).rounded() / 1000 }
        var t = 0.0
        func step(_ m: MapDemo, _ p: [Pointer]) { m.step(S.frame(p, t), dt: 1.0 / 120, size: size); t += 1.0 / 120 }
        func idle(_ m: MapDemo, _ seconds: Double) { for _ in 0..<Int(seconds * 120) { step(m, []) } }
        func fresh() -> MapDemo { let m = MapDemo(); step(m, []); return m }
        /// A hand held at `q` with its palm at `sp`.
        func hand(_ id: Int, _ q: CGPoint, began: Bool = false, sp: SIMD3<Double> = SIMD3(0, 0.25, 0)) -> Pointer {
            S.pointer(id: id, at: q, pinching: true, began: began, space: sp)
        }
        /// Grabs at the centre and drags 10 × 1 % of the width to the right, the palm 1 cm per step.
        func drag(_ m: MapDemo) -> (q: CGPoint, sp: SIMD3<Double>) {
            var q = CGPoint(x: 0.45, y: 0.5), sp = SIMD3<Double>(0, 0.25, 0)
            step(m, [hand(1, q, began: true, sp: sp)])
            for _ in 0..<10 { q.x += 0.01; sp.x += 0.01; step(m, [hand(1, q, sp: sp)]) }
            return (q, sp)
        }

        // 1. The point under the hand when the fingers closed stays under it; the hand's own jolt while the
        //    fingers close (the cursor moved, the press point did not) moves nothing.
        do {
            let m = fresh()
            let q0 = CGPoint(x: 0.5, y: 0.45)
            let w = m.camera.toWorld(px(q0), in: size), c0 = m.camera
            var p = hand(1, CGPoint(x: q0.x + 0.03, y: q0.y), began: true)
            p.pressPos = q0; p.dragPos = q0
            step(m, [p])
            let jolt = dist(m.camera.toScreen(m.camera.center, in: size), c0.toScreen(m.camera.center, in: size))
            var q = q0, worst = 0.0
            for i in 0..<40 {
                q.x += 0.006; q.y += 0.003 * sin(Double(i) / 5)
                step(m, [hand(1, q)])
                worst = max(worst, dist(m.camera.toScreen(w, in: size), px(q)))
            }
            check("grabStaysUnderHand", worst < 0.01 && jolt < 0.01, ["worstPt": worst, "joltPt": jolt])
        }

        // 2. Two hands: zoom by the ratio of their distance, turn with them, about their midpoint; then the
        //    midpoint pans and its map point follows.
        var twoHand: MapDemo?
        var hands2: (CGPoint, CGPoint) = (.zero, .zero)
        do {
            let m = fresh()
            var l = CGPoint(x: 0.42, y: 0.5), r = CGPoint(x: 0.58, y: 0.5)
            step(m, [hand(1, l, began: true)])
            step(m, [hand(1, l), hand(2, r, began: true)])
            let mid0 = CGPoint(x: (l.x + r.x) / 2, y: (l.y + r.y) / 2)
            let w = m.camera.toWorld(px(mid0), in: size), s0 = m.camera.scale, h0 = m.camera.heading
            var worst = 0.0
            for _ in 0..<30 {                                   // apart and turning, the midpoint still
                l.x -= 0.002; r.x += 0.002; l.y -= 0.002; r.y += 0.002
                step(m, [hand(1, l), hand(2, r)])
                worst = max(worst, dist(m.camera.toScreen(w, in: size), px(mid0)))
            }
            let a = px(l), b = px(r), a0 = px(CGPoint(x: 0.42, y: 0.5)), b0 = px(CGPoint(x: 0.58, y: 0.5))
            let ratio = Double((b - a).length / (b0 - a0).length), turn = atan2(Double(b.y - a.y), Double(b.x - a.x))
            let zoomErr = abs(m.camera.scale / s0 - ratio), turnErr = abs((h0 - m.camera.heading) - turn)
            var worstPan = 0.0
            for _ in 0..<30 {                                   // both move the same way: the midpoint pans
                l.x += 0.003; r.x += 0.003; l.y -= 0.001; r.y -= 0.001
                step(m, [hand(1, l), hand(2, r)])
                let mid = CGPoint(x: (l.x + r.x) / 2, y: (l.y + r.y) / 2)
                worstPan = max(worstPan, dist(m.camera.toScreen(w, in: size), px(mid)))
            }
            check("twoHandsZoomAboutMidpoint", worst < 0.01 && worstPan < 0.01 && zoomErr < 1e-9 && turnErr < 1e-9 && ratio > 1.3,
                  ["midpointWorstPt": worst, "panWorstPt": worstPan, "zoom": r3(m.camera.scale / s0), "handRatio": r3(ratio),
                   "turnDeg": r3((h0 - m.camera.heading) * 180 / .pi)])
            twoHand = m; hands2 = (l, r)
        }

        // 3. Two to one: one hand opens (it was moving), the other holds still: nothing moves, nothing glides;
        //    then the remaining hand drags as one hand does.
        if let m = twoHand {
            let (l, r) = hands2
            let before = m.camera
            var open = S.pointer(id: 2, at: r, pinching: false, ended: true, release: SIMD3(0.5, 0, 0.2))
            open.pressPos = r; open.dragPos = r
            step(m, [hand(1, l), open])
            for _ in 0..<5 { step(m, [hand(1, l)]) }
            let jump = dist(m.camera.toScreen(before.center, in: size), before.toScreen(before.center, in: size))
            let w = m.camera.toWorld(px(l), in: size)
            var q = l, worst = 0.0
            for _ in 0..<20 { q.x -= 0.004; q.y += 0.002; step(m, [hand(1, q)]); worst = max(worst, dist(m.camera.toScreen(w, in: size), px(q))) }
            check("twoToOneNoJump", jump < 0.01 && m.momentum == .zero && worst < 0.01 && abs(m.camera.scale / before.scale - 1) < 1e-12,
                  ["jumpPt": jump, "thenWorstPt": worst])
        }

        // 4. A moving release glides on and rests where `v/1000 · d/(1-d)` says.
        do {
            let m = fresh()
            let (q, sp) = drag(m)
            let w = m.camera.toWorld(px(q), in: size)
            step(m, [S.pointer(id: 1, at: q, pinching: false, ended: true, release: SIMD3(0.4, 0, 0), space: sp)])
            let v = m.releasedWith
            var frames = 0
            while m.momentum != .zero && frames < 120 * 20 { step(m, []); frames += 1 }
            let rest = m.camera.toScreen(w, in: size)
            let k = Self.decay / (1 - Self.decay) / 1000
            let want = CGPoint(x: px(q).x + v.x * k, y: px(q).y + v.y * k)
            let err = dist(rest, want)
            let still = m.camera; idle(m, 0.5)
            check("releaseGlidesToFormula", v.x > 200 && err < 0.01 && m.camera == still,
                  ["releasePtPerS": r3(Double(v.x)), "glidePt": r3(Double(rest.x - px(q).x)), "formulaPt": r3(Double(v.x) * k),
                   "errorPt": err, "settledAfterS": r3(Double(frames) / 120)])
        }

        // 5. A release held still (the reader's velocity is noise) does not move the map.
        do {
            let m = fresh()
            let (q, sp) = drag(m)
            for _ in 0..<12 { step(m, [hand(1, q, sp: sp)]) }
            let before = m.camera
            step(m, [S.pointer(id: 1, at: q, pinching: false, ended: true, release: SIMD3(0.012, 0, -0.008), space: sp)])
            idle(m, 2)
            let moved = dist(m.camera.toScreen(before.center, in: size), before.toScreen(before.center, in: size))
            check("stillReleaseStays", moved < 0.01, ["movedPt": moved])
        }

        // 6. A pinch that ends cancelled lets go where the map is, however the hand was moving.
        for (name, fist) in [("lostHandNoGlide", false), ("fistNoGlide", true)] {
            let m = fresh()
            let (q, sp) = drag(m)
            let before = m.camera
            var p = S.pointer(id: 1, at: CGPoint(x: q.x + 0.05, y: q.y), pinching: false, ended: true, asFist: fist,
                              release: fist ? nil : SIMD3(0.6, 0, 0), space: sp)
            p.cancelled = true
            p.dragPos = CGPoint(x: q.x + 0.05, y: q.y)
            step(m, [p])
            idle(m, 2)
            let moved = dist(m.camera.toScreen(before.center, in: size), before.toScreen(before.center, in: size))
            check(name, moved < 0.01 && m.momentum == .zero, ["movedPt": moved])
        }

        // 7. The zoom button: twice the scale in 0.3 s, eased, about the centre.
        do {
            let m = fresh()
            let s0 = m.camera.scale, c0 = m.camera.center
            m.command("zoomIn")
            var scales: [Double] = []
            for _ in 0..<48 { step(m, []); scales.append(m.camera.scale) }
            let monotonic = zip(scales, scales.dropFirst()).allSatisfy { $0 <= $1 }
            let halfway = scales[17] / s0                    // 0.15 s in: past the middle (eased out)
            check("zoomButton", abs(m.camera.scale / s0 - 2) < 1e-9 && monotonic && halfway > 1.5 && m.camera.center == c0,
                  ["scale": r3(m.camera.scale / s0), "at0_15s": r3(halfway)])
        }

        // 8. A flight lands on its place, and no frame of it jumps.
        do {
            let m = fresh()
            m.command("ba")
            let duration = m.flight?.duration ?? 0
            var prev = m.camera, worstZoom = 0.0, worstPan = 0.0, frames = 0
            while m.flight != nil && frames < 120 * 5 {
                step(m, [])
                frames += 1
                worstZoom = max(worstZoom, abs(log2(m.camera.scale / prev.scale)))
                // how far the centre moved on screen, at the smaller of the two scales
                worstPan = max(worstPan, simd_length(m.camera.center - prev.center) * min(m.camera.scale, prev.scale))
                prev = m.camera
            }
            let p = MapDemo.places[0]   // Buenos Aires, from San Francisco: the longest of the flights
            let to = MapCamera.looking(at: p.lat, p.lon, span: p.span, width: Double(size.width))
            let landed = simd_length(m.camera.center - to.center) * to.scale < 0.01 && abs(m.camera.scale / to.scale - 1) < 1e-9
            check("flightLands", landed && worstZoom < 0.12 && worstPan < 60,
                  ["durationS": r3(duration), "worstZoomStepOctaves": r3(worstZoom), "worstPanStepPt": r3(worstPan)])
        }

        out["pass"] = allPass
        return out
    }
}
