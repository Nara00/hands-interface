import CoreGraphics
import Foundation
import SwiftUI

/// Draw with the pinch point while pinching. Four tools, chosen by hand on a bar of big buttons at the left edge
/// (also in the palm-up menu): **Brush** (the default: width follows speed, glow, sparks), **Pencil** (thin, even,
/// crisp), **Marker** (wide, even, slightly translucent) and **Eraser**; Size steps small / medium / large for the
/// current tool; Undo and Clear. Colours along the bottom: Rainbow (the default: a hue per hand with a slow drift
/// along the stroke) or one of six inks, for both hands. A fist held for half a second still clears the canvas.
///
/// What a pinch leaves:
/// - A stroke starts when its pinch begins and is drawn at once, but it is provisional until the pinch commits.
/// - A pinch that ends cancelled before committing (taken back as a fist, the hand lost, the pinch vanished with
///   its end unseen) leaves nothing: the whole stroke goes, however long. So does `cancelInteraction()` for a
///   stroke not yet committed.
/// - After the commit, an end that is cancelled but not a fist (the hand left, the stream restarted) keeps what was
///   drawn: the person saw it drawn, and the hand merely left. A fist cannot end a pinch after its commit.
/// - A quick pinch whose begin, commit and end arrive in one frame leaves a dot at its press point when the same
///   events across frames would have left a stroke: committed and not a fist (ended by opening or lost after the
///   commit). Batched or not, the same rule. With the eraser it rubs out a dot's worth.
/// - Taking a stroke back removes all of it wherever it is: on the canvas and in the fading copy of a clear made
///   while it was provisional, and the sparks it threw. Committed art the bounds pushed out while a stroke or an
///   erasure was provisional, from the canvas or from the fading copy of a clear, is put back when it is taken back
///   (as much as fits under the caps again, which is all of it unless other committed art grew meanwhile); a fading
///   piece goes back into the same fade, keeping its lifetime, and not at all if that fade is over.
/// - The eraser rubs out, within its radius of the pinch point (drawn while it hovers), the parts of strokes it
///   passes over: a stroke crossed in the middle becomes two. It follows the same rules as a stroke: provisional
///   until its pinch commits, and taken back whole (what it rubbed out comes back where it was) by a fist or a loss
///   before the commit. It leaves alone what a hand is still drawing and what another provisional erasure cut.
///   A clear made while an eraser is pinching makes what it has rubbed out so far final.
/// - Undo takes back the last finished stroke or erasure (up to `historyLength`); a clear empties the history (it
///   cannot bring the cleared canvas back). Art the bounds pushed out for good leaves the history with it.
/// - A pinch that begins on a button is the button's (`AirControls`): it presses it on its commit and draws nothing.
final class PaintDemo {
    enum Tool: String, CaseIterable { case pencil, marker, brush, eraser }
    /// A fixed colour; a stroke without one is Rainbow.
    struct Ink: Equatable { var hue, saturation, brightness: Double }
    static let inks: [(id: String, title: String, ink: Ink)] = [
        ("white", "White", Ink(hue: 0, saturation: 0, brightness: 1)),
        ("yellow", "Yellow", Ink(hue: 0.14, saturation: 0.85, brightness: 1)),
        ("red", "Red", Ink(hue: 0.995, saturation: 0.78, brightness: 1)),
        ("green", "Green", Ink(hue: 0.37, saturation: 0.75, brightness: 0.92)),
        ("blue", "Blue", Ink(hue: 0.6, saturation: 0.8, brightness: 1)),
        ("violet", "Violet", Ink(hue: 0.79, saturation: 0.6, brightness: 1)),
    ]
    /// Per size (small, medium, large): pencil and marker widths, the brush's scale on its speed width, eraser radius.
    static let pencilWidth = [2.0, 3.5, 6.0], markerWidth = [10.0, 18.0, 30.0], brushScale = [0.6, 1.0, 1.7], eraserRadius = [12.0, 24.0, 44.0]
    static let historyLength = 20

    struct Sample { var p: CGPoint; var width: Double; var hue: Double }
    /// A drawn piece of a stroke. A long stroke is stored as consecutive pieces of at most `maxPointsPerStroke`
    /// samples; each piece after the first repeats the last two samples of the one before, so the curve through the
    /// joint is drawn as it would have been in one piece.
    struct Stroke { var samples: [Sample] = []; var right: Bool; var id = 0; var tool = Tool.brush; var ink: Ink? = nil }

    /// Bounds. Samples closer than `minSpacing` pixels to the previous one are not kept. A piece holds at most
    /// `maxPointsPerStroke` samples. At the end of every step the canvas and the fading copy of a clear hold together
    /// at most `maxPoints` samples and `maxStrokes` pieces: past either, the fading copy goes first, then the oldest
    /// pieces (never one a hand is drawing), and if the pieces being drawn alone are over (five or more pinches at
    /// once), the oldest samples of the longest of them. Drawing cost (`DemoViews`): the brush strokes every segment
    /// twice (a blurred glow layer and the core), pencil and marker one path per piece (per 12 segments in Rainbow).
    static let minSpacing = 1.5
    static let maxPointsPerStroke = 1000
    static let maxPoints = 4000
    static let maxStrokes = 300

    // The tools chosen.
    private(set) var tool = Tool.brush
    private(set) var ink: Ink?
    private(set) var sizeIndex: [Tool: Int] = [.pencil: 1, .marker: 1, .brush: 1, .eraser: 1]
    var eraserRadius: Double { Self.eraserRadius[sizeIndex[.eraser] ?? 1] }
    /// The buttons: tools at the left edge, colours along the bottom.
    let tools: AirControls
    let colours: AirControls

    private(set) var strokes: [Stroke] = []
    private(set) var fading: [Stroke] = []
    private(set) var fadeStart = 0.0
    /// A stroke being drawn, kept under its pinch's serial (`Pointer.pinchKey`).
    private struct Active {
        var piece: Int                 // id of the piece being added to
        var pieces: [Int]              // every piece of this stroke: all go if the pinch is taken back
        var committed: Bool            // its pinch got past being taken back as a fist
        var right: Bool
        var width: Double?
        var drawn = 0                  // samples in the whole stroke (the hue drifts along it)
        var key = 0                    // its pinch (`Pointer.pinchKey`): its sparks carry it too
        var tool = Tool.brush
        var ink: Ink?
        var size = 1
    }
    private var active: [Int: Active] = [:]
    /// An eraser pinch: what it cut, to put it back.
    private struct Erasure {
        var committed: Bool
        var radius: Double
        var last: CGPoint?
        /// Pieces as they were before this erasure first cut them, and where they stood then.
        var originals: [(stroke: Stroke, index: Int)] = []
        /// Pieces this erasure made by cutting: id -> id of the original they came from.
        var made: [Int: Int] = [:]
    }
    private var erasing: [Int: Erasure] = [:]
    private enum Done { case stroke([Int]), erasure(Erasure) }
    /// Finished strokes and erasures, oldest first (Undo takes the last).
    private var history: [Done] = []
    /// Committed pieces the bounds removed while some stroke or erasure was provisional (oldest first): put back if
    /// it is taken back; forgotten once nothing is provisional.
    private var evictedWhileProvisional: [SetAside] = []
    /// A piece the bounds removed while something was provisional: from the canvas, or from the fading copy of clear
    /// number `fadingOf` (it goes back there only while that same fade is still running, keeping its lifetime).
    private struct SetAside { var stroke: Stroke; var fadingOf: Int? }
    private var nextStrokeID = 0
    /// Per hand, not per pinch: a fist is not a pinch.
    private(set) var fistHold: [Int: Double] = [:] // pointer id -> seconds held
    private(set) var time = 0.0
    private(set) var clears = 0
    private(set) var strokeCount = 0
    /// Short-lived sparks; `key` is the pinch whose stroke threw them (they go if that stroke is taken back).
    private(set) var sparks: [(p: CGPoint, v: CGPoint, t0: Double, hue: Double, key: Int)] = []
    private var rng = SplitMix(seed: 3)

    static let fistClearSeconds = 0.5

    var pointCount: Int { strokes.reduce(0) { $0 + $1.samples.count } }

    @MainActor init() {
        tools = AirControls(edge: .left, items: [
            .init(id: "pencil", title: "Pencil", symbol: "pencil"),
            .init(id: "marker", title: "Marker", symbol: "highlighter"),
            .init(id: "brush", title: "Brush", symbol: "paintbrush.pointed"),
            .init(id: "eraser", title: "Eraser", symbol: "eraser"),
            .init(id: "size", title: "Size", symbol: "m.circle"),
            .init(id: "undo", title: "Undo", symbol: "arrow.uturn.backward"),
            .init(id: "clear", title: "Clear", symbol: "trash"),
        ])
        // along the top, not the bottom: the hands come into the picture from below, and a pinch begun over a
        // swatch presses it (the recorded hands of demo3d-a chose a colour in passing when the bar was down there)
        colours = AirControls(edge: .top, items: [.init(id: "rainbow", title: "Rainbow", symbol: "rainbow")]
            + Self.inks.map { .init(id: $0.id, title: $0.title, symbol: "circle.fill",
                                    tint: Color(hue: $0.ink.hue, saturation: $0.ink.saturation, brightness: $0.ink.brightness)) })
        tools.choose("brush")
        colours.choose("rainbow")
        tools.onPress = { [weak self] in self?.press($0) }
        colours.onPress = { [weak self] in self?.press($0) }
    }

    /// A button (or a palm-up menu choice).
    @MainActor func press(_ id: String) {
        if let t = Tool(rawValue: id) {
            tool = t; tools.choose(id); showSize()
        } else if id == "size" {
            sizeIndex[tool] = ((sizeIndex[tool] ?? 1) + 1) % 3; showSize()
        } else if id == "undo" {
            undo()
        } else if id == "clear" {
            clear()
        } else if id == "rainbow" {
            ink = nil; colours.choose(id)
        } else if let k = Self.inks.first(where: { $0.id == id }) {
            ink = k.ink; colours.choose(id)
        }
    }

    @MainActor private func showSize() {
        guard let i = tools.items.firstIndex(where: { $0.id == "size" }) else { return }
        tools.items[i].symbol = ["s.circle", "m.circle", "l.circle"][sizeIndex[tool] ?? 1]
    }

    /// Finish the strokes and erasures in progress and forget the hands. One whose pinch had committed stays; one
    /// still provisional (it could yet have been taken back as a fist) is taken back.
    @MainActor func cancelInteraction() {
        tools.cancel(); colours.cancel()
        for a in active.values where !a.committed { takeBack(a) }
        for (k, e) in erasing { if e.committed { remember(.erasure(e)) } else { rollBack(e) }; erasing[k] = nil }
        active = [:]; fistHold = [:]
    }

    func clear() {
        fading = strokes; fadeStart = time
        strokes = []
        // a hand drawing goes on drawing, in a fresh piece; its earlier pieces stay its own in the fading copy
        for (k, a) in active {
            let id = newPiece(a)
            active[k]?.piece = id; active[k]?.pieces = a.pieces + [id]
        }
        // erasers in progress: what they rubbed out is final; they go on rubbing on the new canvas
        for k in erasing.keys { erasing[k]?.originals = []; erasing[k]?.made = [:] }
        history = []
        clears += 1
        // committed canvas art set aside for a provisional stroke was on the canvas this clear fades: it now belongs
        // to this fade (it reappears in it if that stroke is taken back while it runs). Pieces set aside from the
        // previous fade go with that fade.
        evictedWhileProvisional = evictedWhileProvisional.filter { $0.fadingOf == nil }.map { SetAside(stroke: $0.stroke, fadingOf: clears) }
    }

    /// Takes back the last finished stroke or erasure (one that still changes something).
    func undo() {
        while let last = history.popLast() {
            switch last {
            case .stroke(let ids):
                let set = Set(ids)
                guard strokes.contains(where: { set.contains($0.id) }) else { continue }
                strokes.removeAll { set.contains($0.id) }
                strokeCount -= 1
            case .erasure(let e):
                rollBack(e)
            }
            return
        }
    }

    private func remember(_ d: Done) {
        if case .erasure(let e) = d, e.originals.isEmpty { return }
        history.append(d)
        if history.count > Self.historyLength { history.removeFirst(history.count - Self.historyLength) }
    }

    /// Pieces gone for good: what in the history needs them can no longer be undone exactly, and leaves it.
    private func forget(_ ids: Set<Int>) {
        guard !ids.isEmpty else { return }
        history.removeAll {
            switch $0 {
            case .stroke(let s): return s.contains(where: ids.contains)
            case .erasure(let e): return e.made.keys.contains(where: ids.contains)
            }
        }
    }

    private func newPiece(_ a: Active, from previous: [Sample] = []) -> Int {
        nextStrokeID += 1
        strokes.append(Stroke(samples: previous, right: a.right, id: nextStrokeID, tool: a.tool, ink: a.ink))
        return nextStrokeID
    }

    private func pieceIndex(_ id: Int) -> Int? { strokes.lastIndex { $0.id == id } }

    private func takeBack(_ a: Active) {
        let ids = Set(a.pieces)
        strokes.removeAll { ids.contains($0.id) }
        fading.removeAll { ids.contains($0.id) }
        sparks.removeAll { $0.key == a.key }
        strokeCount -= 1
        restoreSetAside()
    }

    /// Committed art pushed out for something taken back comes back, newest first, while it fits: canvas pieces to
    /// the canvas, fading pieces to the fading copy if their fade is still the running one (they keep its lifetime).
    private func restoreSetAside() {
        let fadeRunning = time - fadeStart <= 0.8
        var total = heldPoints, count = heldPieces
        var backCanvas: [Stroke] = [], backFading: [Stroke] = []
        while let e = evictedWhileProvisional.last {
            if let f = e.fadingOf, f != clears || !fadeRunning { evictedWhileProvisional.removeLast(); continue }
            guard total + e.stroke.samples.count <= Self.maxPoints, count + 1 <= Self.maxStrokes else { break }
            evictedWhileProvisional.removeLast()
            if e.fadingOf != nil { backFading.insert(e.stroke, at: 0) } else { backCanvas.insert(e.stroke, at: 0) }
            total += e.stroke.samples.count; count += 1
        }
        strokes.insert(contentsOf: backCanvas, at: 0)
        fading.insert(contentsOf: backFading, at: 0)
    }

    private func finish(_ key: Int, _ p: Pointer?) {
        guard let a = active.removeValue(forKey: key) else { return }
        // taken back as a fist: as if never drawn. Lost before it committed: it never will, and goes too.
        let cancelled = p?.cancelled ?? true
        if p?.cancelledAsFist == true || (cancelled && !a.committed) { takeBack(a) } else { remember(.stroke(a.pieces)) }
    }

    private func finishErasure(_ key: Int, _ p: Pointer?) {
        guard let e = erasing.removeValue(forKey: key) else { return }
        let cancelled = p?.cancelled ?? true
        if p?.cancelledAsFist == true || (cancelled && !e.committed) { rollBack(e) } else { remember(.erasure(e)) }
    }

    @MainActor func step(_ raw: InputFrame, dt: Double, size: CGSize) {
        // the buttons first: a pinch that presses one never reaches the canvas
        let input = colours.update(tools.update(raw, size: size), size: size)
        time += dt
        sparks.removeAll { time - $0.t0 > 0.7 }
        if !fading.isEmpty, time - fadeStart > 0.8 { fading = [] }
        // Pointers in order (that is the order their events happened in).
        for p in input.pointers {
            // fist to clear
            if p.isFist && !p.isPinching {
                fistHold[p.id, default: 0] += dt
                if fistHold[p.id]! >= Self.fistClearSeconds, fistHold[p.id]! - dt < Self.fistClearSeconds, !strokes.isEmpty { clear() }
            } else {
                fistHold[p.id] = nil
            }
            let key = p.pinchKey
            // the tool is the one chosen when the pinch began, for the whole pinch
            let quick = p.began && p.ended && !p.isPinching && !p.cancelledAsFist && (p.committed || !p.cancelled)
            if tool == .eraser, p.began, active[key] == nil, erasing[key] == nil {
                if p.isPinching {
                    erasing[key] = Erasure(committed: p.committed, radius: eraserRadius)
                } else if quick {
                    var e = Erasure(committed: true, radius: eraserRadius)
                    erase(&e, at: p.pressPx(size))
                    remember(.erasure(e))
                }
            } else if p.began, p.isPinching, active[key] == nil, erasing[key] == nil {
                // a stroke starts with its pinch (a pinch held across a screen change or a clear-by-menu does not
                // start one), goes on while it is held, and ends with it
                var a = Active(piece: 0, pieces: [], committed: p.committed, right: p.isRight, key: key, tool: tool, ink: ink,
                               size: sizeIndex[tool] ?? 1)
                a.piece = newPiece(a); a.pieces = [a.piece]
                active[key] = a
                strokeCount += 1
            } else if p.began, quick, active[key] == nil, erasing[key] == nil {
                // a quick pinch over within the frame that would have kept a stroke: a dot at the press point
                let a = Active(piece: 0, pieces: [], committed: true, right: p.isRight, key: key, tool: tool, ink: ink, size: sizeIndex[tool] ?? 1)
                let id = newPiece(a)
                if let i = pieceIndex(id) { strokes[i].samples.append(Sample(p: p.pressPx(size), width: dotWidth(a), hue: p.isRight ? 0.52 : 0.08)) }
                strokeCount += 1
                remember(.stroke([id]))
            }
            if p.committed { active[key]?.committed = true; erasing[key]?.committed = true }
            if p.isPinching, var a = active[key] {
                if pieceIndex(a.piece) == nil {
                    // its piece went (the oldest-first bound): go on in a new one
                    a.piece = newPiece(a); a.pieces.append(a.piece)
                }
                addSample(&a, p, size: size, dt: dt)
                active[key] = a
            }
            if p.isPinching, var e = erasing[key] {
                erase(&e, at: p.pinchPx(size))
                erasing[key] = e
            }
            if p.ended || !p.isPinching { finish(key, p); finishErasure(key, p) }
        }
        // a stroke or an erasure whose pinch is no longer held, its end unseen: ended as a lost hand's would be
        let live = Set(input.pointers.filter(\.isPinching).map(\.pinchKey))
        for k in active.keys where !live.contains(k) { finish(k, nil) }
        for k in erasing.keys where !live.contains(k) { finishErasure(k, nil) }
        let hands = Set(input.pointers.map(\.id))
        for k in fistHold.keys where !hands.contains(k) { fistHold[k] = nil }
        enforceBounds()
        if !active.values.contains(where: { !$0.committed }), !erasing.values.contains(where: { !$0.committed }) {
            forget(Set(evictedWhileProvisional.map(\.stroke.id)))
            evictedWhileProvisional = []
        }
    }

    private func dotWidth(_ a: Active) -> Double {
        switch a.tool {
        case .pencil: Self.pencilWidth[a.size]
        case .marker: Self.markerWidth[a.size]
        default: 12 * Self.brushScale[a.size]
        }
    }

    private func addSample(_ a: inout Active, _ p: Pointer, size: CGSize, dt: Double) {
        guard var si = pieceIndex(a.piece) else { return }
        let pos = p.pinchPx(size)
        let last = strokes[si].samples.last
        let dist = last.map { Double(($0.p - pos).length) } ?? 99
        guard dist >= Self.minSpacing else { return }
        if strokes[si].samples.count >= Self.maxPointsPerStroke {
            a.piece = newPiece(a, from: Array(strokes[si].samples.suffix(2)))
            a.pieces.append(a.piece)
            si = strokes.count - 1
        }
        let speed = dist / max(dt, 1e-3)
        let w: Double
        switch a.tool {
        case .pencil: w = Self.pencilWidth[a.size]
        case .marker: w = Self.markerWidth[a.size]
        default:
            let target = min(max(18 - speed * 0.009, 3.5), 18) * Self.brushScale[a.size]
            w = (a.width ?? target) * 0.75 + target * 0.25
        }
        a.width = w
        let baseHue = p.isRight ? 0.52 : 0.08
        let hue = a.ink?.hue ?? baseHue + 0.12 * sin(Double(a.drawn) * 0.02)
        a.drawn += 1
        strokes[si].samples.append(Sample(p: pos, width: w, hue: hue))
        if a.tool == .brush, speed > 400, rng.next() < 0.5 {
            let ang = rng.next() * 2 * .pi
            sparks.append((pos, CGPoint(x: cos(ang), y: sin(ang)) * CGFloat(40 + rng.next() * 120), time, hue, a.key))
        }
    }

    // MARK: - Eraser

    /// Rubs out what lies within the erasure's radius of its path from where it was last to `at`.
    private func erase(_ e: inout Erasure, at: CGPoint) {
        let from = e.last ?? at
        e.last = at
        let r = e.radius
        let drawing = Set(active.values.map(\.piece))
        let othersCut = Set(erasing.values.filter { !$0.committed }.flatMap(\.made.keys)).subtracting(e.made.keys)
        var i = strokes.count - 1
        while i >= 0 {
            let s = strokes[i]
            defer { i -= 1 }
            guard !drawing.contains(s.id), !othersCut.contains(s.id) else { continue }
            var runs: [[Sample]] = [], cur: [Sample] = []
            for (k, smp) in s.samples.enumerated() {
                if Self.distance(smp.p, from, at) < r {
                    if !cur.isEmpty { runs.append(cur); cur = [] }
                    continue
                }
                if k > 0, !cur.isEmpty, Self.segmentDistance(s.samples[k - 1].p, smp.p, from, at) < r { runs.append(cur); cur = [] }
                cur.append(smp)
            }
            if !cur.isEmpty { runs.append(cur) }
            if runs.count == 1, runs[0].count == s.samples.count { continue }
            // a lone sample left at a cut would draw as a stray dot
            if s.samples.count > 1 { runs.removeAll { $0.count < 2 } }
            let origin = e.made.removeValue(forKey: s.id) ?? s.id
            if origin == s.id { e.originals.append((s, i)) }
            let pieces: [Stroke] = runs.map { run in
                nextStrokeID += 1
                e.made[nextStrokeID] = origin
                return Stroke(samples: run, right: s.right, id: nextStrokeID, tool: s.tool, ink: s.ink)
            }
            strokes.replaceSubrange(i...i, with: pieces)
        }
    }

    /// Puts back what an erasure rubbed out: each original where its first remaining piece is (where it stood if
    /// nothing of it remains), the pieces it was cut into removed.
    private func rollBack(_ e: Erasure) {
        for (orig, index) in e.originals {
            let mine = strokes.indices.filter { e.made[strokes[$0].id] == orig.id }
            let at = mine.first ?? min(index, strokes.count)
            for j in mine.reversed() { strokes.remove(at: j) }
            strokes.insert(orig, at: min(at, strokes.count))
        }
        restoreSetAside()
    }

    private static func distance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> Double {
        let ab = b - a, ap = p - a
        let l2 = Double(ab.x * ab.x + ab.y * ab.y)
        let t = l2 > 0 ? min(max(Double(ap.x * ab.x + ap.y * ab.y) / l2, 0), 1) : 0
        return Double((p - (a + ab * CGFloat(t))).length)
    }

    /// Distance between segments p0-p1 and q0-q1.
    private static func segmentDistance(_ p0: CGPoint, _ p1: CGPoint, _ q0: CGPoint, _ q1: CGPoint) -> Double {
        func cross(_ u: CGPoint, _ v: CGPoint) -> CGFloat { u.x * v.y - u.y * v.x }
        let d1 = cross(p1 - p0, q0 - p0), d2 = cross(p1 - p0, q1 - p0), d3 = cross(q1 - q0, p0 - q0), d4 = cross(q1 - q0, p1 - q0)
        if d1 * d2 < 0, d3 * d4 < 0 { return 0 }
        return min(distance(p0, q0, q1), distance(p1, q0, q1), distance(q0, p0, p1), distance(q1, p0, p1))
    }

    // MARK: - Bounds

    /// Samples and pieces held: the canvas and the fading copy together (what the bounds are about).
    var heldPoints: Int { pointCount + fading.reduce(0) { $0 + $1.samples.count } }
    var heldPieces: Int { strokes.count + fading.count }

    /// The fading copy first, then the oldest pieces, never one a hand is adding to; then, if still over, the oldest
    /// samples of the longest piece being drawn.
    private func enforceBounds() {
        var total = heldPoints
        var count = heldPieces
        guard total > Self.maxPoints || count > Self.maxStrokes else { return }
        // committed art pushed out while a stroke or an erasure is provisional is kept aside, to be put back if it is
        // taken back; what is provisional itself is never kept aside
        let provisional = Set(active.values.filter { !$0.committed }.flatMap(\.pieces))
            .union(erasing.values.filter { !$0.committed }.flatMap(\.made.keys))
        let anyProvisional = active.values.contains { !$0.committed } || erasing.values.contains { !$0.committed }
        while !fading.isEmpty, total > Self.maxPoints || count > Self.maxStrokes {
            let s = fading.removeFirst()
            total -= s.samples.count; count -= 1
            if anyProvisional, !provisional.contains(s.id) { evictedWhileProvisional.append(SetAside(stroke: s, fadingOf: clears)) }
        }
        let drawing = Set(active.values.map(\.piece))
        var drop = Set<Int>()
        for s in strokes where !drawing.contains(s.id) {
            guard total > Self.maxPoints || count > Self.maxStrokes else { break }
            drop.insert(s.id); total -= s.samples.count; count -= 1
        }
        if !drop.isEmpty {
            if anyProvisional {
                evictedWhileProvisional += strokes.filter { drop.contains($0.id) && !provisional.contains($0.id) }.map { SetAside(stroke: $0, fadingOf: nil) }
            } else {
                forget(drop)
            }
            strokes.removeAll { drop.contains($0.id) }
            for k in active.keys { active[k]?.pieces.removeAll { drop.contains($0) } }
        }
        var kept = evictedWhileProvisional.reduce(0) { $0 + $1.stroke.samples.count }
        while kept > Self.maxPoints || evictedWhileProvisional.count > Self.maxStrokes {
            let s = evictedWhileProvisional.removeFirst().stroke
            kept -= s.samples.count
            forget([s.id])
        }
        while total > Self.maxPoints, let i = strokes.indices.max(by: { strokes[$0].samples.count < strokes[$1].samples.count }),
              strokes[i].samples.count > 2 {
            let n = min(strokes[i].samples.count - 2, total - Self.maxPoints)
            strokes[i].samples.removeFirst(n); total -= n
        }
    }

    var summary: [String: Any] {
        ["strokes": strokeCount, "points": pointCount, "clears": clears]
    }

    // MARK: - Palm-up menu

    var menuItems: [MenuItem] {
        [MenuItem(id: "pencil", title: "Pencil", symbol: "pencil"), MenuItem(id: "marker", title: "Marker", symbol: "highlighter"),
         MenuItem(id: "brush", title: "Brush", symbol: "paintbrush.pointed"), MenuItem(id: "eraser", title: "Eraser", symbol: "eraser"),
         MenuItem(id: "undo", title: "Undo", symbol: "arrow.uturn.backward")]
    }
    @MainActor func perform(_ item: MenuItem) { press(item.id) }
}

// ParticlesDemo: see Sources/Particles/ParticlesDemo.swift

extension PaintDemo {
    /// What a user would feel: a pinch draws one stroke; a pinch taken back as a fist removes its stroke; clear
    /// clears; the eraser cuts a stroke crossed in the middle in two, a fist brings back what it rubbed out; Undo
    /// takes back an erasure and a stroke; a pinch on a button draws nothing; the next stroke has the chosen tool
    /// and colour.
    @MainActor static func selfCheck() -> [String: Any] {
        typealias S = DemoScript
        let wasMuted = SoundEngine.shared.isMuted
        SoundEngine.shared.isMuted = true
        defer { SoundEngine.shared.isMuted = wasMuted }
        func step(_ pt: PaintDemo, _ p: [Pointer]) { pt.step(S.frame(p, 0), dt: 1.0 / 120, size: S.size) }
        /// One pinch along `path` (canvas fractions); `fist`: taken back as a fist before it commits.
        func pinch(_ pt: PaintDemo, _ path: [CGPoint], fist: Bool = false) {
            step(pt, [S.pointer(id: 1, at: path[0], pinching: true, began: true, committed: !fist)])
            for q in path.dropFirst() { step(pt, [S.pointer(id: 1, at: q, pinching: true)]) }
            step(pt, [S.pointer(id: 1, at: path.last!, pinching: false, ended: true, asFist: fist)])
        }
        let arc = (0...20).map { k in CGPoint(x: 0.5 + 0.2 * cos(Double(k) * 0.05), y: 0.5 + 0.2 * sin(Double(k) * 0.05)) }
        let line = (0...40).map { k in CGPoint(x: 0.3 + 0.01 * Double(k), y: 0.5) }
        let rub = [CGPoint(x: 0.5, y: 0.47), CGPoint(x: 0.5, y: 0.5), CGPoint(x: 0.5, y: 0.53)]
        func points(_ pt: PaintDemo) -> [[CGPoint]] { pt.strokes.map { $0.samples.map(\.p) } }
        var out: [String: Any] = [:]

        let pt = PaintDemo()
        pinch(pt, arc)
        let drawn = pt.strokes.map(\.samples.count)
        pinch(pt, arc.map { CGPoint(x: $0.x, y: $0.y - 0.1) }, fist: true)
        let afterFist = pt.strokes.map(\.samples.count)
        pt.clear()
        out["draw"] = ["drawn": drawn, "afterFistStroke": afterFist, "afterClear": pt.strokes.count,
                       "pass": drawn.count == 1 && drawn[0] > 10 && afterFist == drawn && pt.strokes.isEmpty]

        // eraser: a line rubbed out in the middle is two pieces; a fist brings it back; undo of an erasure, of a stroke
        let e = PaintDemo()
        pinch(e, line)
        let whole = points(e)
        e.press("eraser")
        pinch(e, rub, fist: true)
        let afterFistErase = points(e)
        pinch(e, rub)
        let cut = e.strokes.map(\.samples.count)
        e.undo()
        let undoneErase = points(e)
        e.undo()
        out["eraser"] = ["cutInto": cut, "fistRestores": afterFistErase == whole, "undoErasure": undoneErase == whole, "undoStroke": e.strokes.isEmpty,
                         "pass": cut.count == 2 && cut.allSatisfy { $0 > 5 } && cut.reduce(0, +) < whole[0].count
                            && afterFistErase == whole && undoneErase == whole && e.strokes.isEmpty]

        // a pinch begun on a button presses it and draws nothing; the next stroke has the chosen tool and colour
        let b = PaintDemo()
        let pencil = S.norm(b.tools.centre(of: 0, in: S.size)), blue = S.norm(b.colours.centre(of: 5, in: S.size))
        for at in [pencil, blue] {
            step(b, [S.pointer(id: 1, at: at, pinching: false)])
            step(b, [S.pointer(id: 1, at: at, pinching: true, began: true)])
            step(b, [S.pointer(id: 1, at: at, pinching: true, committed: true)])
            step(b, [S.pointer(id: 1, at: at, pinching: false, ended: true)])
        }
        let nothingDrawn = b.strokes.isEmpty
        pinch(b, arc)
        let s = b.strokes.first
        let widths = Set(s?.samples.map(\.width) ?? [])
        out["buttons"] = ["nothingDrawnByPresses": nothingDrawn, "tool": s?.tool.rawValue ?? "-", "isBlue": s?.ink == inks[4].ink,
                          "pass": nothingDrawn && b.tool == .pencil && s?.tool == .pencil && s?.ink == inks[4].ink && widths == [pencilWidth[1]]]
        out["pass"] = !out.values.contains { ($0 as? [String: Any])?["pass"] as? Bool == false }
        return out
    }
}
