// What the canvas promises, checked offscreen: models with their own clock, pictures decoded from the PNG the
// model exports, an SVG read back as XML, and the paper view rendered into an image (no window).
import ACSurface
import AppKit
import Foundation
import ImageIO
import SwiftUI
import simd

extension CanvasModel {
    @MainActor static func selfCheck() -> [String: Any] {
        var out: [String: Any] = [:]
        var ok = true
        func check(_ name: String, _ pass: Bool, _ seen: Any) { out[name] = ["pass": pass, "seen": "\(seen)"]; ok = ok && pass }

        let hz = 120.0
        /// One stroke along `path` at `hz`, from `t0`; returns the time it ended.
        @discardableResult func draw(_ m: CanvasModel, key: Int = 1, _ path: [SIMD2<Double>], t0: Double = 0, end: Bool = true) -> Double {
            var t = t0
            m.strokeBegan(key, at: path[0], time: t)
            for p in path.dropFirst() { t += 1 / hz; m.strokeMoved(key, to: p, time: t) }
            if end { m.strokeEnded(key) }
            return t
        }
        /// From a to b at `speed` (unit square per second), then still at b for `dwell` seconds.
        func segment(_ a: SIMD2<Double>, _ b: SIMD2<Double>, speed: Double = 0.4, dwell: Double = 0.25) -> [SIMD2<Double>] {
            let n = max(Int(simd_length(b - a) / speed * hz), 1)
            return (0...n).map { a + (b - a) * Double($0) / Double(n) } + Array(repeating: b, count: Int(dwell * hz))
        }
        func model(_ tool: CanvasTool = .pen, _ c: CanvasColour = CanvasColour(red: 1, green: 0, blue: 0), size: Double = 0.3) -> CanvasModel {
            let m = CanvasModel()
            m.clock = { 0 }
            m.setTool(tool); m.setColour(red: c.red, green: c.green, blue: c.blue); m.brushSize = size
            return m
        }

        // 1. a red stroke: red on its path in the PNG, none anywhere else
        do {
            let m = model()
            draw(m, segment(SIMD2(0.2, 0.5), SIMD2(0.8, 0.5)))
            let px = Pixels(m.png(width: 800))
            let r = CanvasModel.penWidth(size: 0.3) * 800 / 2
            var on = 0, onRed = 0, redOutside = 0, redTotal = 0
            for k in 0...10 {
                on += 1
                if px?.isRed(at: SIMD2(0.22 + 0.056 * Double(k), 0.5)) == true { onRed += 1 }
            }
            if let px {
                let y0 = Double(px.height) * 0.5
                for y in 0..<px.height { for x in 0..<px.width where px.redness(x, y) > 30 {
                    redTotal += 1
                    let dx = max(160 - Double(x), Double(x) - 640, 0), dy = abs(Double(y) + 0.5 - y0)
                    if (dx * dx + dy * dy).squareRoot() > r + 2.5 { redOutside += 1 }
                } }
            }
            check("redStroke", px != nil && onRed == on && redOutside == 0 && redTotal > 1000,
                  "red at \(onRed)/\(on) places along it, \(redTotal) red pixels, \(redOutside) beyond its width (half-width \(String(format: "%.1f", r)) px + 2.5)")
        }

        // 2. two strokes drawn at once (interleaved samples) stay two
        do {
            let m = model()
            m.strokeBegan(1, at: SIMD2(0.1, 0.3), time: 0); m.strokeBegan(2, at: SIMD2(0.1, 0.7), time: 0)
            for k in 1...60 {
                let t = Double(k) / hz, x = 0.1 + 0.6 * Double(k) / 60
                m.strokeMoved(1, to: SIMD2(x, 0.3), time: t); m.strokeMoved(2, to: SIMD2(x, 0.7), time: t)
            }
            let liveDuring = m.liveStrokes.count
            m.strokeEnded(2); m.strokeEnded(1)
            let ys = m.strokes.map { s in s.points.map(\.p.y) }
            let apart = ys.count == 2 && ys[0].allSatisfy { abs($0 - 0.7) < 0.01 } && ys[1].allSatisfy { abs($0 - 0.3) < 0.01 }
            check("twoAtOnce", liveDuring == 2 && m.strokes.count == 2 && apart && m.strokes.allSatisfy { $0.points.count > 40 },
                  "\(liveDuring) live, \(m.strokes.count) finished with \(m.strokes.map(\.points.count)) samples, each on its own line: \(apart)")
        }

        // 3. a colour and size change mid-stroke affect the next stroke only
        do {
            let m = model()
            let path = segment(SIMD2(0.1, 0.4), SIMD2(0.9, 0.4))
            var t = 0.0
            m.strokeBegan(1, at: path[0], time: t)
            for (i, p) in path.enumerated().dropFirst() {
                if i == path.count / 2 { m.setColour(red: 0, green: 0, blue: 1); m.brushSize = 1 }
                t += 1 / hz; m.strokeMoved(1, to: p, time: t)
            }
            m.strokeEnded(1)
            draw(m, segment(SIMD2(0.1, 0.7), SIMD2(0.9, 0.7)), t0: t + 1)
            let a = m.strokes.first, b = m.strokes.last
            let px = Pixels(m.png(width: 800))
            let firstAllRed = (0...10).allSatisfy { px?.isRed(at: SIMD2(0.12 + 0.07 * Double($0), 0.4)) == true }
            check("colourMidStroke", m.strokes.count == 2 && a?.colour == CanvasColour(red: 1, green: 0, blue: 0)
                    && a?.width == CanvasModel.penWidth(size: 0.3) && b?.colour == CanvasColour(red: 0, green: 0, blue: 1)
                    && b?.width == CanvasModel.penWidth(size: 1) && firstAllRed,
                  "first \(a?.colour.hex ?? "-") width \(a?.width ?? 0), second \(b?.colour.hex ?? "-") width \(b?.width ?? 0); first red all along in the PNG: \(firstAllRed)")
        }

        // 4. the eraser removes the ink it crosses (and nothing else); undo brings it back
        do {
            let m = model()
            draw(m, segment(SIMD2(0.2, 0.5), SIMD2(0.8, 0.5)))
            m.setTool(.eraser)
            let tEnd = draw(m, key: 2, segment(SIMD2(0.5, 0.2), SIMD2(0.5, 0.8)), t0: 5)
            let px = Pixels(m.png(width: 800))
            let crossedGone = px?.isPaper(at: SIMD2(0.5, 0.5)) == true
            let elsewhereKept = px?.isRed(at: SIMD2(0.3, 0.5)) == true && px?.isRed(at: SIMD2(0.7, 0.5)) == true
            m.undo()
            let back = Pixels(m.png(width: 800))?.isRed(at: SIMD2(0.5, 0.5)) == true
            m.redo()
            let againGone = Pixels(m.png(width: 800))?.isPaper(at: SIMD2(0.5, 0.5)) == true
            let before = m.strokes.count
            draw(m, key: 3, segment(SIMD2(0.1, 0.9), SIMD2(0.9, 0.9)), t0: tEnd + 1)     // over bare paper: no undo step
            check("eraser", crossedGone && elsewhereKept && back && againGone && m.strokes.count == before,
                  "crossing gone \(crossedGone), rest kept \(elsewhereKept), back after undo \(back), gone after redo \(againGone), "
                    + "erasing bare paper added \(m.strokes.count - before) steps")
        }

        // 5. undo, redo and clear
        do {
            let m = model()
            for k in 0..<3 { draw(m, segment(SIMD2(0.1, 0.2 + 0.2 * Double(k)), SIMD2(0.8, 0.2 + 0.2 * Double(k))), t0: Double(k) * 10) }
            var seen: [Int] = [m.strokes.count]
            m.undo(); seen.append(m.strokes.count)
            m.redo(); seen.append(m.strokes.count)
            m.clear(); seen.append(m.strokes.count)
            m.undo(); seen.append(m.strokes.count)
            m.redo(); seen.append(m.strokes.count)
            m.undo(); m.undo(); seen.append(m.strokes.count)
            draw(m, segment(SIMD2(0.1, 0.9), SIMD2(0.5, 0.9)), t0: 100)
            seen.append(m.strokes.count)
            let redoGone = !m.canRedo
            for _ in 0..<10 { m.undo() }
            seen.append(m.strokes.count)
            check("undoRedoClear", seen == [3, 2, 3, 0, 3, 0, 2, 3, 0] && redoGone,
                  "counts \(seen) (expected [3, 2, 3, 0, 3, 0, 2, 3, 0]); redo emptied by a new stroke: \(redoGone)")
        }

        // 6. line, rectangle and ellipse: two places define each, and the PNG has ink where the shape is
        do {
            let a = SIMD2(0.2, 0.25), b = SIMD2(0.7, 0.75)
            var parts: [String] = []
            var pass = true
            for tool in [CanvasTool.line, .rectangle, .ellipse] {
                let m = model(tool, CanvasColour(red: 0, green: 0, blue: 0))
                // through a detour: only the first and the last place count
                draw(m, segment(a, SIMD2(0.9, 0.1), dwell: 0) + segment(SIMD2(0.9, 0.1), b))
                guard let s = m.strokes.first, let px = Pixels(m.png(width: 800)) else { pass = false; continue }
                let geo = s.points.count == 2 && simd_length(s.points[0].p - a) < 1e-9 && simd_length(s.points[1].p - b) < 0.002
                let c = (a + b) / 2, h = (b - a) / 2
                let inked: [SIMD2<Double>], bare: [SIMD2<Double>]
                switch tool {
                case .line: inked = [a + (b - a) * 0.25, c, a + (b - a) * 0.75]; bare = [SIMD2(a.x, b.y), SIMD2(b.x, a.y)]
                case .rectangle: inked = [SIMD2(c.x, a.y), SIMD2(c.x, b.y), SIMD2(a.x, c.y), SIMD2(b.x, c.y), a, b]; bare = [c]
                default: inked = [SIMD2(c.x, a.y), SIMD2(c.x, b.y), SIMD2(a.x, c.y), SIMD2(b.x, c.y), c + h * SIMD2(0.7071, 0.7071)]; bare = [c, a, b]
                }
                let inkOK = inked.allSatisfy { px.isDark(at: $0) }, bareOK = bare.allSatisfy { px.isPaper(at: $0) }
                pass = pass && geo && inkOK && bareOK
                parts.append("\(tool.rawValue): places \(geo ? "ok" : "off") ink \(inkOK) bare \(bareOK)")
            }
            check("shapes", pass, parts.joined(separator: "; "))
        }

        // 7. the guide: a stroke begun near it runs along it, one begun far away is left alone
        do {
            let m = model()
            m.guide = (SIMD2(0.1, 0.4), SIMD2(0.9, 0.4))
            let wobble: [SIMD2<Double>] = (0...90).map { (k: Int) -> SIMD2<Double> in
                let x: Double = 0.2 + 0.006 * Double(k)
                let y: Double = 0.41 + 0.008 * sin(Double(k) * 0.3)
                return SIMD2(x, y)
            }
            draw(m, wobble)
            draw(m, key: 2, wobble.map { $0 + SIMD2(0, 0.25) }, t0: 5)
            let near = m.strokes.first, far = m.strokes.last
            let nearOn = near.map { $0.guided && $0.points.allSatisfy { abs($0.p.y - 0.4) < 1e-9 } } ?? false
            let farSpread = far.map { s in (s.points.map(\.p.y).max() ?? 0) - (s.points.map(\.p.y).min() ?? 0) } ?? 0
            check("guide", nearOn && far?.guided == false && farSpread > 0.005,
                  "near stroke on the ruler: \(nearOn); far stroke guided \(far?.guided ?? true), its y spans \(String(format: "%.4f", farSpread))")
        }

        // 8. SVG: a path per stroke, the eraser as a mask, and it parses as XML
        do {
            let m = model()
            var t = 0.0
            for (i, tool) in CanvasTool.allCases.enumerated() {
                m.setTool(tool)
                t = draw(m, key: i, segment(SIMD2(0.1, 0.1 + 0.13 * Double(i)), SIMD2(0.85, 0.2 + 0.13 * Double(i))), t0: t + 1)
            }
            let s = m.svg()
            let paths = s.components(separatedBy: "<path").count - 1, masks = s.components(separatedBy: "<mask").count - 1
            var parsed = "no"
            if let doc = try? XMLDocument(xmlString: s, options: []) {
                let n = (try? doc.nodes(forXPath: "//*[local-name()='path']").count) ?? -1
                parsed = "yes, \(n) path elements"
            }
            check("svg", m.strokes.count == 6 && paths == 6 && masks == 1 && parsed == "yes, 6 path elements",
                  "\(m.strokes.count) strokes, \(paths) paths, \(masks) mask, parsed: \(parsed), \(s.utf8.count) bytes")
        }

        // 9. brush size 0 and 1: the documented widths, measured in the PNG (a line, across it, 1000 px wide)
        do {
            var seen: [String] = []
            var pass = true
            for size in [0.0, 1.0] {
                let m = model(.line, CanvasColour(red: 0, green: 0, blue: 0), size: size)
                draw(m, segment(SIMD2(0.1, 0.5), SIMD2(0.9, 0.5)))
                let want = CanvasModel.penWidth(size: size) * 1000
                let px = Pixels(m.png(width: 1000))
                let got = px.map { p in (0..<p.height).reduce(0.0) { $0 + p.coverage(500, $1) } } ?? -1
                pass = pass && abs(got - want) <= 1.0
                seen.append("size \(Int(size)): documented \(String(format: "%.1f", want)) px, measured \(String(format: "%.2f", got)) px")
            }
            pass = pass && CanvasModel.penWidth(size: 0) == 0.002 && CanvasModel.penWidth(size: 1) == 0.030
            check("brushWidths", pass, seen.joined(separator: "; "))
        }

        // 10. smoothing: 1 mm of noise (sd per axis, 30 cm canvas) on a line drawn at 15 cm/s, 120 Hz; a corner
        do {
            var rng = SplitMix(seed: 11)
            func gauss() -> Double { (-2 * log(max(rng.next(), 1e-12))).squareRoot() * cos(2 * .pi * rng.next()) }
            let noise = 1.0 / 300, m = model()
            m.aspect = 1
            var raw = 0.0, smooth = 0.0, lag = 0.0, n = 0
            m.strokeBegan(1, at: SIMD2(0.1, 0.5), time: 0)
            for k in 1...72 {
                let t = Double(k) / hz, truth = SIMD2(0.1 + 0.5 * t, 0.5), e = SIMD2(noise * gauss(), noise * gauss())
                m.strokeMoved(1, to: truth + e, time: t)
                if k > 24, let p = m.liveStrokes.first?.points.last?.p {
                    raw += e.y * e.y; smooth += (p.y - 0.5) * (p.y - 0.5); lag += truth.x - p.x; n += 1
                }
            }
            m.strokeEnded(1)
            // still: a finger resting on the desk for a second
            let r = model()
            r.aspect = 1
            r.smoothing = true
            var rest = 0.0, restRaw = 0.0, rn = 0
            r.strokeBegan(1, at: SIMD2(0.5, 0.5), time: 0)
            for k in 1...120 {
                let e = SIMD2(noise * gauss(), noise * gauss())
                r.strokeMoved(1, to: SIMD2(0.5, 0.5) + e, time: Double(k) / hz)
                if k > 30, let p = r.liveStrokes.first?.points.last?.p {
                    rest += simd_length_squared(p - SIMD2(0.5, 0.5)); restRaw += simd_length_squared(e); rn += 1
                }
            }
            let restMM = (rest / Double(rn)).squareRoot() * 300, restRawMM = (restRaw / Double(rn)).squareRoot() * 300
            let rawMM = (raw / Double(n)).squareRoot() * 300, smoothMM = (smooth / Double(n)).squareRoot() * 300, lagMM = lag / Double(n) * 300
            // a sharp corner drawn without slowing, 15 cm/s, noise-free: how far the ink cuts it
            let c = model()
            c.aspect = 1
            draw(c, segment(SIMD2(0.2, 0.2), SIMD2(0.6, 0.2), speed: 0.5, dwell: 0) + segment(SIMD2(0.6, 0.2), SIMD2(0.6, 0.6), speed: 0.5))
            let cut = c.strokes.first?.points.map { simd_length($0.p - SIMD2(0.6, 0.2)) }.min() ?? 1
            // still, the noise goes to a third; moving, the filter opens and lets more through (it keeps the lag
            // under the 1.6 mm bound): less than three quarters of it is the bar
            check("smoothing", restMM < restRawMM / 3 && smoothMM < rawMM * 0.75 && abs(lagMM) < 1.6 && cut * 300 < 1.6,
                  String(format: "still: %.2f mm raw, %.2f mm smoothed (kept samples); moving at 15 cm/s: %.2f mm raw across the stroke, %.2f mm smoothed, lag along it %.2f mm; a corner taken at 15 cm/s without slowing cut by %.2f mm",
                         restRawMM, restMM, rawMM, smoothMM, lagMM, cut * 300))
        }

        // 11. 20,000 points to PNG, timed; and a long stroke in progress drawn as a frame would draw it
        do {
            let m = model()
            var rng = SplitMix(seed: 5)
            var t = 0.0
            var k = 0
            while m.pointCount < 20_000 {
                defer { k += 1 }
                var p = SIMD2(0.1 + 0.8 * rng.next(), 0.1 + 0.8 * rng.next()), dir = rng.next() * 2 * .pi
                m.setColour(red: rng.next(), green: rng.next(), blue: rng.next())
                m.brushSize = rng.next(); m.opacity = 0.5 + 0.5 * rng.next(); m.setTool(k % 10 == 9 ? .marker : .pen)
                m.strokeBegan(k, at: p, time: t)
                for _ in 1..<200 {
                    dir += (rng.next() - 0.5) * 0.5
                    p += SIMD2(cos(dir), sin(dir)) * 0.004
                    p = simd_clamp(p, SIMD2(0.02, 0.02), SIMD2(0.98, 0.98))
                    t += 1 / hz
                    m.strokeMoved(k, to: p, time: t)
                }
                m.strokeEnded(k)
            }
            let points = m.pointCount
            let t0 = CACurrentMediaTime()
            let data = m.png(width: 2000)
            let ms = (CACurrentMediaTime() - t0) * 1000
            // a frame: the cached ink of all of it, plus one 2,000-sample stroke in progress, at 2400 x 1800
            let live = CanvasStroke(id: -1, tool: .pen, points: (0..<2000).map { i in
                CanvasPoint(p: SIMD2(0.5 + 0.4 * cos(Double(i) * 0.01), 0.5 + 0.3 * sin(Double(i) * 0.013)), t: 0, width: 0.01) },
                                    colour: CanvasColour(red: 0, green: 0, blue: 0), opacity: 1, width: 0.01)
            let ink = CanvasInk(width: 2400, height: 1800)
            _ = ink?.sync(m.strokes, epoch: 0)
            let f0 = CACurrentMediaTime()
            if let frame = CanvasInk.bitmap(2400, 1800), let img = ink?.image() {
                frame.draw(img, in: CGRect(x: 0, y: 0, width: 2400, height: 1800))
                frame.translateBy(x: 0, y: 1800); frame.scaleBy(x: 1, y: -1)
                CanvasRenderer.draw(live, in: frame, size: CGSize(width: 2400, height: 1800))
                _ = frame.makeImage()
            }
            let frameMS = (CACurrentMediaTime() - f0) * 1000
            check("render20k", data != nil && points >= 19_000 && ms < 1500,
                  String(format: "%d points in %d strokes to a 2000 x 1500 PNG (%d bytes) in %.0f ms; one frame (cached ink + a 2000-sample stroke in progress, 2400 x 1800) in %.1f ms",
                         points, m.strokes.count, data?.count ?? 0, ms, frameMS))
        }

        // 12. the paper view, rendered offscreen: an eraser still in progress already clears the cached ink
        do {
            let m = model()
            draw(m, segment(SIMD2(0.2, 0.5), SIMD2(0.8, 0.5)))
            m.setTool(.eraser)
            draw(m, key: 2, segment(SIMD2(0.5, 0.2), SIMD2(0.5, 0.8)), t0: 5, end: false)
            let r = ImageRenderer(content: CanvasPaper(model: m).frame(width: 800, height: 600))
            r.scale = 1
            let px = r.cgImage.flatMap { Pixels($0) }
            let gone = px?.isPaper(at: SIMD2(0.5, 0.5)) == true, kept = px?.isRed(at: SIMD2(0.3, 0.5)) == true
            check("paperView", gone && kept, "rendered \(px.map { "\($0.width) x \($0.height)" } ?? "nothing"): crossing cleared by the live eraser \(gone), ink beside it \(kept)")
        }

        // A tap ends as a finger lands on a 30 x 13 cm sheet. At 30 cm/s the finger
        // travels 5 mm per picture, with 1 mm of sideways jitter and one missing picture.
        do {
            let desk = SurfaceModel(defaults: nil), log = EffectLog()
            let hub = SurfaceHub(model: desk, effects: .recording(into: log))
            hub.frontApp = { nil }
            let m = hub.canvas
            m.clock = { 0 }  // Deliver the whole burst together. Only capture times should matter.
            let sheet = Region(id: "sheet", name: "Sheet", kind: .canvas, shape: .rect(centre: .zero, size: SIMD2(0.30, 0.13), angle: 0))
            let slider = Region(id: "hue", name: "Hue", kind: .slider, shape: .rect(centre: SIMD2(0, -0.12), size: SIMD2(0.30, 0.04), angle: 0))
            let paper = SurfaceObject(id: 9, identity: "red", outline: [], centre: SIMD2(0.2, 0), colour: SIMD3(1, 0, 0))
            desk.workspace = Workspace(name: "Ink", regions: [sheet, slider], things: [Thing(id: "red", name: "Red")], mappings: [
                Mapping(target: "red", trigger: .tap(count: 1, fingers: 1), action: .canvas(.pickColour)),
                Mapping(target: "hue", trigger: .slide, drives: .canvasHue)
            ])
            var frame = 0
            func feed(_ tips: [SurfaceTouch]) {
                frame += 1
                hub.step(time: Double(frame) / 60, touches: tips, objects: [paper])
            }
            func tip(_ i: Int, height: Double = -0.002) -> SurfaceTouch {
                let y = 0.0325 + (i.isMultiple(of: 2) ? 0.001 : -0.001)
                return SurfaceTouch(id: 1, at: SIMD2(-0.105 + Double(i) * 0.005, y), height: height)
            }
            for i in (0..<24).reversed() { feed([tip(i, height: 0.05)]) }
            check("hoverLeavesNoInk", desk.canvasStrokes().isEmpty, desk.canvasStrokes().count)
            // Keep the paper pressed through the descent. A clean landing starts ink
            // on the fifth reading at rest, in the same picture as the paper release.
            let onPaper = SurfaceTouch(id: 2, at: paper.centre)
            for height in [0.04, 0.03, 0.02, 0.01] { feed([tip(0, height: height), onPaper]) }
            for _ in 0..<4 { feed([tip(0), onPaper]) }
            feed([tip(0)])
            let first = m.liveStrokes.first?.points.first
            let start = sheet.shape.unit(tip(0).at)!
            check("deskInkStartsOnPaperRelease", first?.t == desk.frame.time && first.map { simd_distance($0.p, start) < 1e-9 } == true,
                  "first \(String(describing: first)), expected \(start) at \(desk.frame.time)")
            for i in 1...42 {
                var tips = i == 21 ? [] : [tip(i)]
                if i == 12 { tips.append(SurfaceTouch(id: 3, at: SIMD2(-0.05, -0.12))) }
                feed(tips)
            }
            let live = desk.canvasStrokes()
            let end = desk.frame.touches.first.flatMap { sheet.shape.unit($0.at) }
            let endTime = desk.frame.time
            for _ in 0..<2 { feed([tip(2, height: 0.05)]) }
            let points = m.strokes.first?.points ?? []
            // Measure the moving brush, including the first sample back after the gap.
            // Lift deliberately finishes at the last contact, which is checked separately.
            let jitter = live.first?.points.dropFirst(5).map { abs($0.p.y - 0.75) * 130 }.max() ?? .infinity
            let px = Pixels(m.png(width: 900))
            let joined = (0...40).allSatisfy { px?.isRed(at: SIMD2(0.46 + Double($0) * 0.002, 0.75)) == true }
            check("deskStroke60Hz", live.count == 1 && m.liveStrokes.isEmpty && m.strokes.count == 1 && points.count == 42
                  && points.last?.p == end && points.last?.t == endTime && jitter < 0.8 && joined,
                  "\(points.count) points, peak jitter \(jitter) mm, joined \(joined), last time \(points.last?.t ?? -1)")

            let size = CGSize(width: 600, height: 260)
            let map = EditorDeskMapper(lo: SIMD2(-0.15, -0.065), hi: SIMD2(0.15, 0.065), size: size)
            let memory = EditorDeskMemory()
            func inkAtFinger(_ strokes: [CanvasStroke]) -> Bool {
                let view = Canvas { ctx, _ in
                    EditorDesk.drawing(strokes, in: ctx, on: sheet.shape, clip: Path(map.rect), map, memory: memory, scale: 1)
                }.frame(width: size.width, height: size.height)
                let rendered = ImageRenderer(content: view).cgImage.flatMap { Pixels($0) }
                return rendered?.isRed(at: SIMD2(0.5, 0.75)) == true && rendered?.isPaper(at: SIMD2(0.5, 0.5)) == true
            }
            check("deskInkAtFinger", inkAtFinger(live) && inkAtFinger(desk.canvasStrokes()) && abs(m.aspect - 30.0 / 13) < 1e-9, m.aspect)

            feed([SurfaceTouch(id: 4, at: .zero)])
            let colours = desk.canvasStrokes().map { $0.colour.hex }
            check("paperThenSlider", colours == ["#FF0000", "#00FF00"] && log.nothingHappened, colours)
            m.apply(.clear)
            feed([SurfaceTouch(id: 4, at: SIMD2(0.01, 0))])
            let stayedClear = desk.canvasStrokes().isEmpty
            m.apply(.undo)
            check("clearDuringContact", stayedClear && m.strokes.count == 2 && m.liveStrokes.isEmpty, desk.canvasStrokes().count)
        }

        out["pass"] = ok
        return out
    }
}

/// An image's pixels, RGBA, row 0 at the top; places are of the unit square (y up).
private struct Pixels {
    let width: Int, height: Int
    private var bytes: [UInt8]

    init?(_ png: Data?) {
        guard let png, let src = CGImageSourceCreateWithData(png as CFData, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        self.init(img)
    }

    init?(_ img: CGImage) {
        let width = img.width, height = img.height
        self.width = width; self.height = height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let ok = bytes.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        self.bytes = bytes
        if !ok { return nil }
    }

    /// Row 0 of the buffer is the top of the image (a bitmap context's memory starts with its top row).
    func rgb(_ x: Int, _ y: Int) -> (Double, Double, Double) {
        let i = (min(max(y, 0), height - 1) * width + min(max(x, 0), width - 1)) * 4
        return (Double(bytes[i]), Double(bytes[i + 1]), Double(bytes[i + 2]))
    }
    func at(_ p: SIMD2<Double>) -> (Int, Int) { (Int(p.x * Double(width)), Int((1 - p.y) * Double(height))) }
    func redness(_ x: Int, _ y: Int) -> Double { let (r, g, b) = rgb(x, y); return r - max(g, b) }
    func isRed(at p: SIMD2<Double>) -> Bool { let (x, y) = at(p); let (r, g, b) = rgb(x, y); return r > 200 && g < 70 && b < 70 }
    func isPaper(at p: SIMD2<Double>) -> Bool {
        let (x, y) = at(p); let (r, g, b) = rgb(x, y), q = CanvasModel.paper
        return abs(r - q.red * 255) < 4 && abs(g - q.green * 255) < 4 && abs(b - q.blue * 255) < 4
    }
    /// Dark ink within two pixels.
    func isDark(at p: SIMD2<Double>) -> Bool {
        let (x, y) = at(p)
        for dy in -2...2 { for dx in -2...2 { let (r, g, b) = rgb(x + dx, y + dy); if r + g + b < 150 { return true } } }
        return false
    }
    /// How much of the pixel black ink covers, 0...1, from its lightness against the paper.
    func coverage(_ x: Int, _ y: Int) -> Double {
        let (r, g, b) = rgb(x, y), q = CanvasModel.paper
        return min(max(1 - (r + g + b) / ((q.red + q.green + q.blue) * 255), 0), 1)
    }
}
