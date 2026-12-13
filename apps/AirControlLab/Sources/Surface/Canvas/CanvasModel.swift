// The creative canvas of Surface Mode: what a finger on the desk draws, kept as vectors, drawn by
// one renderer (`CanvasRenderer`) into the screen, a PNG and an SVG alike.
//
// Places are in the unit square of the canvas region (x right, y away from the person, as `CanvasControlling`
// says); the paper on screen is `aspect` wide for 1 high, so y = 1 is its top edge. Every length (a brush's width,
// a snapping distance, a speed) is a fraction of the paper's WIDTH, so a stroke looks the same at any size.
//
// Choices, and why:
// - Eraser: COMPOSITING, not vector splitting. An eraser stroke is a stroke like any other, drawn with the
//   "clear" blend mode into the transparent ink layer, which is then laid on the paper. It removes exactly what
//   it passes over, to the pixel and to its edge (a graze along a thick marker takes a sliver, as a real rubber
//   does), it treats pens, markers and shapes alike, and undo is the same as for any stroke: take it off the list.
//   Splitting vectors can only cut at samples (round caps leave crumbs, a rectangle has four samples to cut) and
//   rewrites other strokes, which undo must then put back. The cost: rubbed-out ink stays in the list and is
//   still drawn (and then cleared) when the picture is redrawn whole. The SVG keeps it honestly: everything
//   before an eraser stroke is a group masked by that stroke (`<mask>`), so the file shows what the screen shows.
// - Smoothing: a One Euro filter (Casiez, Roussel and Vogel, CHI 2012) on the position, in paper units: a
//   low-pass whose cutoff rises with the filtered speed, fc = 1 Hz + 30 x speed (paper widths per second).
//   Open the filter along a fast stroke while still damping small sideways movements. Use capture times
//   from the desk and the display clock for the mouse. Quadratics join neighbouring midpoints so the
//   curve stays smooth where the pen changes width or one picture was missing.
// - Speed-dependent width (pen only, subtle): up to 18 % thinner when fast, eased so it never steps.
import ACSurface
import AppKit
import CoreGraphics
import Foundation
import ImageIO
import Observation
import QuartzCore
import UniformTypeIdentifiers
import simd

/// A colour in sRGB, each 0...1.
struct CanvasColour: Equatable, Hashable, Sendable {
    var red, green, blue: Double

    var cgColor: CGColor { CGColor(srgbRed: red, green: green, blue: blue, alpha: 1) }
    var hex: String {
        func b(_ v: Double) -> String { String(format: "%02X", Int((min(max(v, 0), 1) * 255).rounded())) }
        return "#" + b(red) + b(green) + b(blue)
    }

    /// Hue, saturation, brightness (HSV), each 0...1.
    var hsb: (h: Double, s: Double, b: Double) {
        let mx = max(red, green, blue), mn = min(red, green, blue), d = mx - mn
        var h = 0.0
        if d > 1e-12 {
            if mx == red { h = ((green - blue) / d).truncatingRemainder(dividingBy: 6) }
            else if mx == green { h = (blue - red) / d + 2 }
            else { h = (red - green) / d + 4 }
            h /= 6
            if h < 0 { h += 1 }
        }
        return (h, mx > 0 ? d / mx : 0, mx)
    }

    init(red: Double, green: Double, blue: Double) {
        self.red = min(max(red, 0), 1); self.green = min(max(green, 0), 1); self.blue = min(max(blue, 0), 1)
    }

    init(hue: Double, saturation s: Double, brightness v: Double) {
        let h = (hue - floor(hue)) * 6
        let i = Int(h) % 6, f = h - floor(h)
        let p = v * (1 - s), q = v * (1 - s * f), t = v * (1 - s * (1 - f))
        switch i {
        case 0: self.init(red: v, green: t, blue: p)
        case 1: self.init(red: q, green: v, blue: p)
        case 2: self.init(red: p, green: v, blue: t)
        case 3: self.init(red: p, green: q, blue: v)
        case 4: self.init(red: t, green: p, blue: v)
        default: self.init(red: v, green: p, blue: q)
        }
    }
}

enum CanvasTool: String, CaseIterable, Sendable {
    case pen, marker, eraser, line, rectangle, ellipse

    /// A name from a mapping: the six names, and a few a person might write ("pencil", "highlighter", "circle").
    init?(name: String) {
        let n = name.lowercased().trimmingCharacters(in: .whitespaces)
        if let t = CanvasTool(rawValue: n) { self = t; return }
        switch n {
        case "pencil", "brush", "draw": self = .pen
        case "highlighter": self = .marker
        case "rubber", "erase": self = .eraser
        case "rect", "box", "square": self = .rectangle
        case "circle", "oval": self = .ellipse
        default: return nil
        }
    }

    /// The stroke's first and current place define it.
    var isShape: Bool { self == .line || self == .rectangle || self == .ellipse }
    var title: String { rawValue.capitalized }
    var symbol: String {
        switch self {
        case .pen: "pencil.tip"
        case .marker: "highlighter"
        case .eraser: "eraser"
        case .line: "line.diagonal"
        case .rectangle: "rectangle"
        case .ellipse: "circle"
        }
    }
}

/// One sample of a stroke: where (unit square), when (seconds, the canvas's clock) and how wide (of the paper's width).
struct CanvasPoint: Equatable, Sendable {
    var p: SIMD2<Double>
    var t: Double
    var width: Double
}

/// A stroke as drawn: its samples (a shape keeps two, its first and last place) and the brush it was begun with.
struct CanvasStroke: Identifiable, Equatable, Sendable {
    let id: Int
    var tool: CanvasTool
    var points: [CanvasPoint]
    var colour: CanvasColour
    /// As drawn: the marker's own translucency included. The eraser ignores it (it always removes all).
    var opacity: Double
    /// The brush's width when it began, a fraction of the paper's width (samples may be thinner when fast).
    var width: Double
    /// It began on the straight-edge guide and runs along it.
    var guided = false
    /// Only finished strokes can be baked into the desk map's bitmap.
    var finished = false
}

/// The One Euro filter on a place (see the comment at the top of the file).
struct OneEuroFilter: Sendable {
    var minCutoff = 1.0, beta = 30.0, dCutoff = 1.0
    private(set) var value: SIMD2<Double>?
    private var speed = SIMD2<Double>.zero
    private var time = 0.0

    static func alpha(_ cutoff: Double, _ dt: Double) -> Double { 1 / (1 + 1 / (2 * .pi * cutoff * dt)) }

    mutating func callAsFunction(_ x: SIMD2<Double>, at t: Double) -> SIMD2<Double> {
        guard let prev = value else { value = x; time = t; return x }
        // samples delivered in a burst carry nearly the same time: never less than a 480 Hz step
        let dt = max(t - time, 1.0 / 480)
        time = t
        speed += Self.alpha(dCutoff, dt) * ((x - prev) / dt - speed)
        let cutoff = minCutoff + beta * simd_length(speed)
        let gain = Self.alpha(cutoff, dt)
        var out = prev + gain * (x - prev)
        if cutoff > 6, simd_length_squared(speed) > 0 {
            // At 60 Hz a fast stroke opens the filter wide, especially after a missing
            // picture. Keep the sideways cutoff at 6 Hz for jitter, but let a real turn
            // through by limiting this correction to 0.6 mm on a 30 cm sheet.
            let along = simd_normalize(speed)
            let across = (x - prev) - along * simd_dot(x - prev, along)
            let correction = across * (gain - Self.alpha(6, dt))
            out -= correction * (0.002 / max(0.002, simd_length(correction)))
        }
        value = out
        return out
    }
}

@MainActor @Observable final class CanvasModel: CanvasControlling {
    // MARK: the brush

    /// Pen width at brush size `s` (0...1), a fraction of the paper's width: 0.002 at 0 (0.6 mm on a 30 cm desk,
    /// 2 px on a 1000 px picture) to 0.030 at 1 (9 mm, 30 px), linear between.
    nonisolated static func penWidth(size s: Double) -> Double { 0.002 + 0.028 * min(max(s, 0), 1) }
    /// The marker is three times as wide and half as opaque; the eraser four times as wide.
    nonisolated static let markerScale = 3.0, markerAlpha = 0.5, eraserScale = 4.0
    /// A pen or marker stroke that begins this close to the guide (of the paper's width: 6 mm on 30 cm) runs along it.
    nonisolated static let snapDistance = 0.02
    /// Samples closer than this to the last one kept are not kept (of the width: 0.15 mm on 30 cm).
    nonisolated static let minSpacing = 0.0005
    /// The paper, and the ink a canvas starts with (a deep ultramarine: saturated, so the hue dial shows at once).
    nonisolated static let paper = CanvasColour(red: 0.965, green: 0.952, blue: 0.925)
    nonisolated static let startInk = CanvasColour(red: 0.13, green: 0.27, blue: 0.82)

    /// The width a stroke of `tool` begins with at brush size `s`.
    nonisolated static func width(_ tool: CanvasTool, size s: Double) -> Double {
        switch tool {
        case .marker: penWidth(size: s) * markerScale
        case .eraser: penWidth(size: s) * eraserScale
        default: penWidth(size: s)
        }
    }

    private var size_ = 0.3
    private var opacity_ = 1.0
    private var hue_ = CanvasModel.startInk.hsb.h
    private var saturation_ = CanvasModel.startInk.hsb.s
    private var brightness_ = CanvasModel.startInk.hsb.b
    private(set) var colour = CanvasModel.startInk
    private(set) var tool = CanvasTool.pen

    var brushSize: Double {
        get { size_ }
        set { size_ = min(max(newValue, 0), 1); sizePulse += 1 }
    }
    var opacity: Double {
        get { opacity_ }
        set { opacity_ = min(max(newValue, 0), 1); opacityPulse += 1 }
    }
    /// Keep a picked colour's saturation and brightness. On nearly grey or black paper the
    /// hue slider would be invisible, so give it the starting ink's colour strength.
    var hue: Double {
        get { hue_ }
        set {
            hue_ = newValue - floor(newValue)
            if saturation_ < 0.05 || brightness_ < 0.05 {
                saturation_ = Self.startInk.hsb.s
                brightness_ = Self.startInk.hsb.b
            }
            // The swatch follows a slider continuously. A pulse per sample would never settle.
            colour = CanvasColour(hue: hue_, saturation: saturation_, brightness: brightness_)
        }
    }

    /// Counted up each time the setting changes, by anything: the heads-up strip pulses on it.
    private(set) var colourPulse = 0
    private(set) var sizePulse = 0
    private(set) var opacityPulse = 0
    private(set) var toolPulse = 0

    /// The width the next stroke begins with.
    var currentWidth: Double { Self.width(tool, size: size_) }

    // MARK: the paper and what is on it

    /// Width over height of the paper. Places stay in the unit square; distances are measured on the paper.
    var aspect: Double {
        get { aspect_ }
        set { let a = min(max(newValue, 0.2), 5); if a != aspect_ { aspect_ = a; epoch += 1 } }
    }
    private var aspect_ = 4.0 / 3.0

    /// A ruler lying on the desk (unit square), set by the caller. While set, a pen or marker stroke that begins
    /// within `snapDistance` of it runs along it (its places are projected onto the segment).
    var guide: (a: SIMD2<Double>, b: SIMD2<Double>)?

    /// Finished strokes, oldest first, erasers among them: the picture is these drawn in order.
    private(set) var strokes: [CanvasStroke] = []
    /// Counted up whenever `strokes` changes other than by a stroke added at the end (an undo, a clear, the
    /// aspect): a cache of the picture is then drawn again from the start.
    private(set) var epoch = 0
    /// Where a finger or a pen hovers, unit square.
    private(set) var hoverPoint: SIMD2<Double>?

    /// Smooth what comes in (off: the samples are kept as they come).
    @ObservationIgnored var smoothing = true
    /// The time of a sample that comes without one: the display's clock. The checks give their own times.
    @ObservationIgnored var clock: () -> Double = { CACurrentMediaTime() }

    private struct Live {
        var stroke: CanvasStroke
        var filter = OneEuroFilter()
        var guide: (a: SIMD2<Double>, b: SIMD2<Double>)?
        var last: (p: SIMD2<Double>, t: Double)?
        var order: Int
    }
    private var live: [Int: Live] = [:]
    private var nextID = 0

    private enum Edit { case add(CanvasStroke), clear([CanvasStroke]) }
    private var undoStack: [Edit] = []
    private var redoStack: [Edit] = []

    var canUndo: Bool { !undoStack.isEmpty || !live.isEmpty }
    var canClear: Bool { !strokes.isEmpty || !live.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    /// The strokes being drawn, in the order they began.
    var liveStrokes: [CanvasStroke] { live.values.sorted { $0.order < $1.order }.map(\.stroke) }
    var pointCount: Int { strokes.reduce(0) { $0 + $1.points.count } }

    init() {}

    // MARK: CanvasControlling

    func strokeBegan(_ stroke: Int, at p: SIMD2<Double>) { strokeBegan(stroke, at: p, time: clock()) }
    func strokeMoved(_ stroke: Int, to p: SIMD2<Double>) { strokeMoved(stroke, to: p, time: clock()) }
    func strokeEnded(_ stroke: Int) { strokeEnded(stroke, at: nil) }

    func strokeEnded(_ stroke: Int, at contact: SIMD2<Double>?) {
        guard live[stroke] != nil, var l = live.removeValue(forKey: stroke) else { return }
        // The desk's last down point is already steadied by the contact estimator. Finish
        // there without the extra lag of the brush filter or a tail towards the lifted tip.
        if let contact, !l.stroke.guided, l.stroke.points.count > 1 {
            l.stroke.points[l.stroke.points.count - 1].p = contact
        }
        commit(l.stroke)
    }
    func hover(at p: SIMD2<Double>?) { hoverPoint = p }

    func apply(_ action: Action.CanvasAction) {
        switch action {
        case .undo: undo()
        case .redo: redo()
        case .clear: clear()
        case .tool(let name): if let t = CanvasTool(name: name) { setTool(t) }
        case .colour(let r, let g, let b): setColour(red: r, green: g, blue: b)
        // the engine looks the colour up and follows with `setColour`: nothing to do here yet
        case .pickColour: break
        }
    }

    func setColour(red: Double, green: Double, blue: Double) {
        let c = CanvasColour(red: red, green: green, blue: blue)
        let (h, s, b) = c.hsb
        colour = c
        // a grey has no hue of its own: keep the dial where it was
        if s > 1e-6 { hue_ = h }
        saturation_ = s; brightness_ = b
        colourPulse += 1
    }

    func setTool(_ t: CanvasTool) { tool = t; toolPulse += 1 }

    // MARK: strokes with their times

    func strokeBegan(_ key: Int, at p: SIMD2<Double>, time: Double) {
        if live[key] != nil { strokeEnded(key) }
        nextID += 1
        let w = currentWidth
        let op = tool == .marker ? opacity_ * Self.markerAlpha : (tool == .eraser ? 1 : opacity_)
        var l = Live(stroke: CanvasStroke(id: nextID, tool: tool, points: [], colour: colour, opacity: op, width: w), order: nextID)
        if let g = guide, tool == .pen || tool == .marker, distanceToSegment(paper(p), paper(g.a), paper(g.b)) <= Self.snapDistance {
            l.guide = g
            l.stroke.guided = true
        }
        add(&l, p, time)
        live[key] = l
    }

    func strokeMoved(_ key: Int, to p: SIMD2<Double>, time: Double) {
        // Undo or clear can finish a stroke while the finger is still down. Only a new
        // landing can start it again. Append in place to avoid copying a long stroke.
        guard live[key] != nil else { return }
        add(&live[key]!, p, time)
    }

    private func add(_ l: inout Live, _ raw: SIMD2<Double>, _ t: Double) {
        var q = paper(raw)
        if smoothing { q = l.filter(q, at: t) }
        if let g = l.guide { q = projectOnSegment(q, paper(g.a), paper(g.b)) }
        let p = unit(q)
        let s = l.stroke
        if s.tool.isShape {
            let pt = CanvasPoint(p: p, t: t, width: s.width)
            if s.points.isEmpty { l.stroke.points = [pt] } else { l.stroke.points = [s.points[0], pt] }
            return
        }
        var w = s.width
        if let last = l.last, s.tool == .pen {
            // thinner when fast, gently: the width eases a third of the way to its target each sample
            let v = simd_length(q - paper(last.p)) / max(t - last.t, 1.0 / 480)
            let target = s.width * (1 - 0.18 * min(max((v - 0.15) / 1.2, 0), 1))
            w = (s.points.last?.width ?? s.width) + (target - (s.points.last?.width ?? s.width)) / 3
        }
        if let lastKept = s.points.last, simd_length(q - paper(lastKept.p)) < Self.minSpacing {
            l.last = (p, t)
            return
        }
        l.stroke.points.append(CanvasPoint(p: p, t: t, width: w))
        l.last = (p, t)
    }

    private func commit(_ s: CanvasStroke) {
        guard !s.points.isEmpty else { return }
        // an eraser stroke that crosses no ink changes nothing: it is not an undo step
        if s.tool == .eraser {
            let r = CanvasRenderer.bounds(s, aspect: aspect_)
            guard strokes.contains(where: { $0.tool != .eraser && CanvasRenderer.bounds($0, aspect: aspect_).intersects(r) }) else { return }
        }
        var s = s
        s.finished = true
        strokes.append(s)
        undoStack.append(.add(s))
        redoStack.removeAll()
    }

    // MARK: undo, redo, clear

    func undo() {
        if let key = live.max(by: { $0.value.order < $1.value.order })?.key {
            let count = strokes.count
            strokeEnded(key)
            if strokes.count == count { return } // An eraser over blank paper added no edit.
        }
        guard let e = undoStack.popLast() else { return }
        switch e {
        case .add(let s): strokes.removeAll { $0.id == s.id }
        case .clear(let before): strokes = before
        }
        epoch += 1
        redoStack.append(e)
    }

    func redo() {
        guard let e = redoStack.popLast() else { return }
        switch e {
        case .add(let s): strokes.append(s)          // at the end: no need to draw the picture again
        case .clear: strokes = []; epoch += 1
        }
        undoStack.append(e)
    }

    /// Include the visible part of a stroke in the picture Undo brings back.
    func clear() {
        for key in live.keys.sorted(by: { live[$0]!.order < live[$1]!.order }) { strokeEnded(key) }
        guard !strokes.isEmpty else { return }
        undoStack.append(.clear(strokes))
        redoStack.removeAll()
        strokes = []
        epoch += 1
    }

    // MARK: geometry on the paper (x 0...1, y 0...1/aspect)

    private func paper(_ p: SIMD2<Double>) -> SIMD2<Double> { SIMD2(p.x, p.y / aspect_) }
    private func unit(_ q: SIMD2<Double>) -> SIMD2<Double> { SIMD2(q.x, q.y * aspect_) }

    private func projectOnSegment(_ p: SIMD2<Double>, _ a: SIMD2<Double>, _ b: SIMD2<Double>) -> SIMD2<Double> {
        let ab = b - a, l2 = simd_length_squared(ab)
        guard l2 > 0 else { return a }
        return a + ab * min(max(simd_dot(p - a, ab) / l2, 0), 1)
    }
    private func distanceToSegment(_ p: SIMD2<Double>, _ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double {
        simd_length(p - projectOnSegment(p, a, b))
    }

    // MARK: export

    /// The finished picture on its paper, `width` pixels wide (height from `aspect`), as PNG. Strokes still being
    /// drawn are not in it.
    func png(width: Int) -> Data? {
        guard let img = Self.picture(strokes, width: width, aspect: aspect_) else { return nil }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, img, nil)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }

    /// The picture with its paper, as an image.
    nonisolated static func picture(_ strokes: [CanvasStroke], width: Int, aspect: Double) -> CGImage? {
        let w = max(width, 1), h = max(Int((Double(w) / aspect).rounded()), 1)
        guard let ink = CanvasInk(width: w, height: h) else { return nil }
        ink.draw(strokes)
        guard let inkImage = ink.image(), let ctx = CanvasInk.bitmap(w, h) else { return nil }
        ctx.setFillColor(paper.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.draw(inkImage, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    /// The finished picture as SVG, 1000 units wide: one `<path>` per stroke, the same curves, colours, widths
    /// and opacities as the PNG. Each eraser stroke is a `<mask>` over everything drawn before it (its path is
    /// inside the mask), exactly as the screen composites it. One thing is flattened: a pen stroke whose width
    /// varied with speed is written at its mean width (it varies by at most 18 %).
    func svg() -> String {
        let W = 1000.0, H = W / aspect_
        func n(_ v: Double) -> String { String(format: "%.2f", v) }
        var body = "", defs = "", masks = 0
        for s in strokes {
            let d = CanvasRenderer.svgPath(s, width: W, height: H)
            let mean = s.points.isEmpty ? s.width : s.points.reduce(0) { $0 + $1.width } / Double(s.points.count)
            let sw = n(mean * W)
            let join = s.tool == .rectangle ? "miter" : "round"
            let cap = s.tool == .rectangle || s.tool == .ellipse ? "butt" : "round"
            if s.tool == .eraser {
                masks += 1
                defs += "<mask id=\"erase\(masks)\" maskUnits=\"userSpaceOnUse\" x=\"0\" y=\"0\" width=\"\(n(W))\" height=\"\(n(H))\">"
                    + "<rect x=\"0\" y=\"0\" width=\"\(n(W))\" height=\"\(n(H))\" fill=\"#FFFFFF\"/>"
                    + "<path d=\"\(d)\" fill=\"none\" stroke=\"#000000\" stroke-width=\"\(sw)\" stroke-linecap=\"round\" stroke-linejoin=\"round\"/></mask>\n"
                body = "<g mask=\"url(#erase\(masks))\">\n\(body)</g>\n"
            } else {
                body += "<path d=\"\(d)\" fill=\"none\" stroke=\"\(s.colour.hex)\" stroke-opacity=\"\(n(s.opacity))\" stroke-width=\"\(sw)\""
                    + " stroke-linecap=\"\(cap)\" stroke-linejoin=\"\(join)\"/>\n"
            }
        }
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <svg xmlns="http://www.w3.org/2000/svg" width="\(n(W))" height="\(n(H))" viewBox="0 0 \(n(W)) \(n(H))">
        <defs>
        \(defs)</defs>
        <rect x="0" y="0" width="\(n(W))" height="\(n(H))" fill="\(Self.paper.hex)"/>
        <g id="ink">
        \(body)</g>
        </svg>

        """
    }
}

// MARK: - Drawing

/// Draws strokes with Core Graphics, into whatever context: the screen (a SwiftUI `Canvas`'s), the cached ink
/// layer, an export. The context's user space must be y-down with the paper `size` from (0, 0): a place (x, y)
/// of the unit square goes to (x * width, (1 - y) * height).
enum CanvasRenderer {
    static func point(_ p: SIMD2<Double>, _ size: CGSize) -> CGPoint { CGPoint(x: p.x * size.width, y: (1 - p.y) * size.height) }

    /// Where a stroke can leave ink, in paper units (x 0...1, y 0...1/aspect), half its width included.
    static func bounds(_ s: CanvasStroke, aspect: Double) -> CGRect {
        let xs = s.points.map(\.p.x), ys = s.points.map { $0.p.y / aspect }
        guard let x0 = xs.min(), let x1 = xs.max(), let y0 = ys.min(), let y1 = ys.max() else { return .null }
        let r = s.width / 2 + 0.001
        return CGRect(x: x0 - r, y: y0 - r, width: x1 - x0 + 2 * r, height: y1 - y0 + 2 * r)
    }

    /// One stroke.
    static func draw(_ s: CanvasStroke, in ctx: CGContext, size: CGSize) {
        guard let first = s.points.first else { return }
        let W = Double(size.width)
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        if s.tool == .eraser {
            ctx.setBlendMode(.clear)
            ctx.setStrokeColor(gray: 0, alpha: 1)
            ctx.setFillColor(gray: 0, alpha: 1)
        } else {
            ctx.setStrokeColor(s.colour.cgColor)
            ctx.setFillColor(s.colour.cgColor)
        }
        if s.tool.isShape {
            let a = point(first.p, size), b = point((s.points.last ?? first).p, size)
            ctx.setAlpha(s.opacity)
            ctx.setLineWidth(s.width * W)
            let rect = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
            switch s.tool {
            case .line:
                ctx.move(to: a); ctx.addLine(to: b)
            case .rectangle:
                ctx.setLineJoin(.miter); ctx.setLineCap(.butt)
                ctx.addRect(rect)
            default:
                ctx.addEllipse(in: rect)
            }
            ctx.strokePath()
            return
        }
        let pts = s.points.map { point($0.p, size) }
        if pts.count == 1 {
            let r = first.width * W / 2
            ctx.setAlpha(s.opacity)
            ctx.fillEllipse(in: CGRect(x: pts[0].x - r, y: pts[0].y - r, width: 2 * r, height: 2 * r))
            return
        }
        let runs = widthRuns(s, W)
        // several runs overlap at their joints: drawn opaque in a layer that is then laid down at the stroke's
        // opacity, so a translucent stroke is even (no darker beads where its pieces meet)
        let layered = s.opacity < 1 && runs.count > 1 && s.tool != .eraser
        if layered {
            ctx.setAlpha(s.opacity)
            var box = CGRect.null
            for p in pts { box = box.union(CGRect(x: p.x, y: p.y, width: 0, height: 0)) }
            ctx.beginTransparencyLayer(in: box.insetBy(dx: -s.width * W, dy: -s.width * W), auxiliaryInfo: nil)
        } else {
            ctx.setAlpha(s.tool == .eraser ? 1 : s.opacity)
        }
        for run in runs {
            ctx.setLineWidth(run.width)
            ctx.addPath(curve(pts, segments: run.segments))
            ctx.strokePath()
        }
        if layered { ctx.endTransparencyLayer() }
    }

    /// Consecutive segments whose widths round to the same 3 % step: each run is one path, one stroke call.
    /// Segment i joins sample i-1 to sample i (1...count-1).
    static func widthRuns(_ s: CanvasStroke, _ W: Double) -> [(width: CGFloat, segments: ClosedRange<Int>)] {
        let pts = s.points
        var runs: [(width: CGFloat, segments: ClosedRange<Int>)] = []
        var start = 1, key = Int.min, width = 0.0
        for i in 1..<pts.count {
            let w = max((pts[i - 1].width + pts[i].width) / 2 * W, 0.25)
            let k = Int((log(w) / log(1.03)).rounded())
            if k != key {
                if key != .min { runs.append((CGFloat(width), start...(i - 1))) }
                key = k; start = i; width = w
            }
        }
        runs.append((CGFloat(width), start...(pts.count - 1)))
        return runs
    }

    /// The curve through the samples for segments `segments`: quadratics from midpoint to midpoint with each
    /// sample as control, straight from the first sample and to the last.
    static func curve(_ pts: [CGPoint], segments: ClosedRange<Int>) -> CGPath {
        let path = CGMutablePath()
        func mid(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
        for i in segments {
            let a = pts[i - 1], b = pts[i]
            let from = i == 1 ? a : mid(pts[i - 2], a)
            if i == segments.lowerBound { path.move(to: from) }
            if i == 1 { path.addLine(to: mid(a, b)) } else { path.addQuadCurve(to: mid(a, b), control: a) }
            if i == pts.count - 1 { path.addLine(to: b) }
        }
        return path
    }

    /// The same geometry as `draw`, as SVG path data in a `width` x `height` user space.
    static func svgPath(_ s: CanvasStroke, width W: Double, height H: Double) -> String {
        let size = CGSize(width: W, height: H)
        func f(_ p: CGPoint) -> String { String(format: "%.2f %.2f", p.x, p.y) }
        guard let first = s.points.first else { return "" }
        if s.tool.isShape {
            let a = point(first.p, size), b = point((s.points.last ?? first).p, size)
            let x0 = min(a.x, b.x), x1 = max(a.x, b.x), y0 = min(a.y, b.y), y1 = max(a.y, b.y)
            switch s.tool {
            case .line: return "M\(f(a)) L\(f(b))"
            case .rectangle:
                return "M\(f(CGPoint(x: x0, y: y0))) L\(f(CGPoint(x: x1, y: y0))) L\(f(CGPoint(x: x1, y: y1))) L\(f(CGPoint(x: x0, y: y1))) Z"
            default:
                let rx = (x1 - x0) / 2, ry = (y1 - y0) / 2, cy = (y0 + y1) / 2
                let r = String(format: "%.2f %.2f", rx, ry)
                return "M\(f(CGPoint(x: x0, y: cy))) A\(r) 0 1 0 \(f(CGPoint(x: x1, y: cy))) A\(r) 0 1 0 \(f(CGPoint(x: x0, y: cy))) Z"
            }
        }
        let pts = s.points.map { point($0.p, size) }
        // a single sample: a zero-length segment, which a round cap draws as a dot
        if pts.count == 1 { return "M\(f(pts[0])) L\(f(pts[0]))" }
        func mid(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
        var d = "M\(f(pts[0])) L\(f(mid(pts[0], pts[1])))"
        for i in 2..<max(pts.count, 2) { d += " Q\(f(pts[i - 1])) \(f(mid(pts[i - 1], pts[i])))" }
        d += " L\(f(pts[pts.count - 1]))"
        return d
    }
}

/// The ink of a picture in a bitmap (transparent where there is none), drawn a stroke at a time: what the screen
/// keeps of the finished strokes, so a frame draws only the strokes in progress over one image.
final class CanvasInk {
    let width: Int, height: Int
    private let ctx: CGContext
    private var cached: CGImage?
    /// How many of the picture's strokes are in it, and of which `epoch`.
    var drawnCount = 0
    var epoch = -1
    private var lastID: Int?

    init?(width: Int, height: Int) {
        guard let c = Self.bitmap(width, height) else { return nil }
        self.width = width; self.height = height; ctx = c
        // y-down, as `CanvasRenderer` wants it: row 0 of the image is the top of the paper
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)
    }

    static func bitmap(_ w: Int, _ h: Int) -> CGContext? {
        CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    func reset() {
        ctx.saveGState()
        ctx.setBlendMode(.copy)
        ctx.clear(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.restoreGState()
        drawnCount = 0
        cached = nil
    }

    func draw(_ strokes: some Sequence<CanvasStroke>) {
        let size = CGSize(width: width, height: height)
        for s in strokes { CanvasRenderer.draw(s, in: ctx, size: size); drawnCount += 1; lastID = s.id }
        cached = nil
    }

    func image() -> CGImage? {
        if cached == nil { cached = ctx.makeImage() }
        return cached
    }

    /// Brought up to date with `strokes` of `epoch`: only the new ones are drawn, unless the epoch changed.
    func sync(_ strokes: [CanvasStroke], epoch e: Int = 0) -> CGImage? {
        // The desk map sees only the strokes. An undo followed by a new stroke between
        // paints can leave the count unchanged, but the last finished stroke has a new ID.
        if e != epoch || strokes.count < drawnCount || (drawnCount > 0 && strokes[drawnCount - 1].id != lastID) {
            reset()
            epoch = e
        }
        if strokes.count > drawnCount { draw(strokes[drawnCount...]) }
        return image()
    }
}
