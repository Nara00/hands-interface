import AppKit
import SwiftUI
import UniformTypeIdentifiers
import simd

/// Reader: a document (a PDF) that the hands scroll, zoom, mark and annotate by voice. Pure logic; drawn by
/// `ReaderSurfaceView`, which it hands its state to at the end of every `step` (the page images are rendered once,
/// off the main thread, and only repositioned per frame).
///
/// Gestures (canvas points; the page is one sheet the hand holds):
/// - **Scroll** (the default tool): a pinch holds the page and the page goes up and down with the hand's height
///   above the phone (`LiftScroll`; sliding the hand over the desk scrolls nothing: 2026-12-09, the first live
///   session), from the pinch's commit on and once the hand has risen or sunk past `liftSlop`. Zoomed wider than
///   the window it also follows `dragPos` sideways. The mouse stand-in drags it as before. Opened while moving,
///   it glides and settles: the velocity is the engine's `releaseVelocity` (its rate of rise for up and down,
///   sideways mapped onto the canvas as Board maps a throw), then decays 0.96 per 1/60 s and stops
///   below 0.3 pt per 1/60 s (research digest). Past either end the page gives with a rubber band and springs back
///   (critically damped: it never crosses the limit on its way back). An end that is `cancelled` lets go with no glide;
///   one taken back as a fist before it committed puts the page back where it was.
///   Two pinches: zoom about the point between them (0.6x to 3x the fitted width), the page also following the midpoint.
/// - **Pen**, **Highlighter**: a pinch draws with `pinchPos` on the page under it; the ink is stored in page
///   coordinates. Provisional until the pinch commits: taken back as a fist (or lost before committing) it vanishes.
/// - **Note**: a committed pinch puts a note on the page at `pressPos` and starts dictation; the note takes what is
///   heard, and ends after 1.5 s without new words, on "Done", or on another pinch. An empty note is removed.
/// - Undo removes the last stroke or note; Previous / Next page are an eased jump.
@MainActor @Observable final class ReaderDemo: DemoActions {
    enum Tool: String, CaseIterable { case scroll, pen, highlighter, note }
    struct Stroke: Identifiable { let id: Int; var page: Int; var tool: Tool; var points: [CGPoint] }
    struct Note: Identifiable { let id: Int; var page: Int; var at: CGPoint; var text: String; var listening: Bool }
    private enum Mark { case stroke(Int), note(Int) }

    // MARK: Constants
    /// Momentum (research digest, "Driving macOS" 3): per 1/60 s tick, and the stop speed per tick.
    static let decayPerTick: CGFloat = 0.96
    static let stopPerTick: CGFloat = 0.3
    /// A hand holding the page takes it along once it has risen or sunk by more than this since the pinch
    /// committed (the logarithm of the ratio of heights: 3 %, 0.75 cm at 25 cm). Smaller than the desktop's
    /// 10 %: here a pinch that holds the page is nothing else.
    static let liftSlop = 0.03
    /// A release slower than this rests where it is (pt/s; a guess).
    static let minGlide: CGFloat = 40
    static let maxGlide: CGFloat = 6000
    /// The spring back from an end: critically damped, rad/s (a guess: settles in about 0.4 s).
    static let springOmega: CGFloat = 13
    /// Rubber band: how much the page gives past an end (UIScrollView's constant).
    static let band: CGFloat = 0.55
    static let zoomRange: ClosedRange<CGFloat> = 0.6...3
    static let pageGap: CGFloat = 18
    static let topMargin: CGFloat = 18, bottomMargin: CGFloat = 28
    /// The page area starts under the header.
    static let viewportTop: CGFloat = AirControls.header + 4
    static let maxColumn: CGFloat = 880
    static let turnSeconds = 0.45
    static let silenceSeconds = 1.5
    /// How long a note waits for the first word (a guess).
    static let firstWordSeconds = 8.0
    static let minSpacing: CGFloat = 1.5
    static let maxPointsPerStroke = 3000

    // MARK: Observed by the view (changes rarely)
    private(set) var tool: Tool = .scroll
    private(set) var pageLabel = ""
    private(set) var status: String?
    private(set) var title = ""
    private(set) var loading = false
    private(set) var dictating = false

    // MARK: Per-frame state (not observed: the surface reads it every frame)
    @ObservationIgnored let tools: AirControls
    @ObservationIgnored let turns: AirControls
    @ObservationIgnored weak var surface: ReaderSurfaceView?
    /// The recogniser a note listens through: created on the first note, never before (no prompt at launch).
    @ObservationIgnored var makeRecognizer: @MainActor () -> SpeechRecognizing = { Dictation.shared }
    @ObservationIgnored private(set) var document: ReaderDocument?
    /// Pages in document coordinates (page points, stacked with a gap, centred on the widest).
    @ObservationIgnored private(set) var pageRects: [CGRect] = []
    @ObservationIgnored private(set) var docSize = CGSize.zero
    @ObservationIgnored private(set) var size = CGSize.zero
    @ObservationIgnored private(set) var viewport = CGRect.zero
    /// Screen position (canvas points) of document point (0, 0), and canvas points per page point.
    @ObservationIgnored private(set) var origin = CGPoint.zero
    @ObservationIgnored private(set) var scale: CGFloat = 1
    @ObservationIgnored private(set) var fitScale: CGFloat = 1
    @ObservationIgnored private(set) var strokes: [Stroke] = []
    @ObservationIgnored private(set) var notes: [Note] = []
    /// Bumped when strokes or notes are added, removed or changed (other than the points of a stroke being drawn).
    @ObservationIgnored private(set) var inkVersion = 0
    @ObservationIgnored private(set) var noteVersion = 0
    @ObservationIgnored private(set) var time = 0.0

    @ObservationIgnored private var nextID = 0
    @ObservationIgnored private var marks: [Mark] = []
    @ObservationIgnored private var statusUntil = 0.0

    // grabs (scroll tool), keyed by `Pointer.pinchKey`
    private struct Grab {
        var anchor: CGPoint              // dragPos when (re)anchored
        var originAtAnchor: CGPoint      // raw origin then
        var drag: CGPoint
        /// How far the page has gone up or down with this grab since it was (re)anchored, canvas points: from the
        /// hand's height (`follow`, once it is past the slop from `lift0`, its height at the commit), or, for the
        /// mouse stand-in, from the drag.
        var travelY: CGFloat = 0
        var lift0: Double?
        var follow: LiftScroll?
        var before: CGPoint              // the page's position when grabbed (a fist puts it back)
        var scaleBefore: CGFloat
        var committed: Bool
        var pathPx = 0.0, pathMetres = 0.0
        var lastSpace: SIMD3<Double>
        var history: [(t: Double, p: CGPoint)] = []
        var order: Int
    }
    @ObservationIgnored private var grabs: [Int: Grab] = [:]
    @ObservationIgnored private var grabOrder = 0
    /// The origin before the rubber band (where the hand alone would put the page).
    @ObservationIgnored private var raw = CGPoint.zero
    private struct Zoom { var a: Int; var b: Int; var doc: CGPoint; var d0: CGFloat; var s0: CGFloat }
    @ObservationIgnored private var zoom: Zoom?

    private struct Motion {
        enum Mode { case rest, glide, spring(CGFloat), ease(CGFloat, CGFloat, Double, Double) }
        var v: CGFloat = 0
        var mode = Mode.rest
        var isRest: Bool { if case .rest = mode { return true }; return false }
    }
    @ObservationIgnored private var mx = Motion()
    @ObservationIgnored private var my = Motion()

    /// Strokes being drawn, keyed by pinch.
    private struct Drawing { var id: Int; var committed: Bool }
    @ObservationIgnored private var drawing: [Int: Drawing] = [:]

    // dictation
    @ObservationIgnored private var recognizer: SpeechRecognizing?
    private struct Listening { var id: Int; var lastHeard: Double; var since: Double? }
    @ObservationIgnored private var listening: Listening?

    var isZooming: Bool { zoom != nil }
    var isAtRest: Bool { grabs.isEmpty && mx.isRest && my.isRest }
    var zoomFactor: CGFloat { scale / max(fitScale, 1e-6) }

    init() {
        tools = AirControls(edge: .left, items: [
            .init(id: Tool.scroll.rawValue, title: "Scroll", symbol: "hand.draw", isOn: true),
            .init(id: Tool.pen.rawValue, title: "Pen", symbol: "pencil.tip"),
            .init(id: Tool.highlighter.rawValue, title: "Highlight", symbol: "highlighter"),
            .init(id: Tool.note.rawValue, title: "Note", symbol: "mic"),
            .init(id: "undo", title: "Undo", symbol: "arrow.uturn.backward"),
        ])
        turns = AirControls(edge: .right, items: Self.turnItems(dictating: false))
        tools.onPress = { [weak self] id in
            guard let self else { return }
            if id == "undo" { self.undo() } else if let t = Tool(rawValue: id) { self.select(t) }
        }
        turns.onPress = { [weak self] id in
            guard let self else { return }
            switch id {
            case "prev": self.turnPage(-1)
            case "next": self.turnPage(1)
            case "done": self.finishNote()
            default: break
            }
        }
    }

    private static func turnItems(dictating: Bool) -> [AirControls.Item] {
        var items: [AirControls.Item] = [.init(id: "prev", title: "Previous", symbol: "chevron.up"),
                                         .init(id: "next", title: "Next", symbol: "chevron.down")]
        // always there (Previous and Next never move), usable only while a note is being dictated
        items.append(.init(id: "done", title: "Done", symbol: "checkmark", isOn: dictating, isEnabled: dictating))
        return items
    }

    // MARK: - DemoActions

    var menuItems: [MenuItem] {
        [MenuItem(id: "prev", title: "Previous page", symbol: "chevron.up"),
         MenuItem(id: "next", title: "Next page", symbol: "chevron.down"),
         MenuItem(id: "scroll", title: "Scroll", symbol: "hand.draw"),
         MenuItem(id: "pen", title: "Pen", symbol: "pencil.tip"),
         MenuItem(id: "highlighter", title: "Highlight", symbol: "highlighter"),
         MenuItem(id: "note", title: "Note", symbol: "mic")]
    }

    func perform(_ item: MenuItem) {
        switch item.id {
        case "prev": turnPage(-1)
        case "next": turnPage(1)
        default: if let t = Tool(rawValue: item.id) { select(t) }
        }
    }

    func reset() {
        cancelInteraction()
        strokes = []; notes = []; marks = []
        inkVersion += 1; noteVersion += 1
        select(.scroll)
        mx = Motion(); my = Motion()
        if !pageRects.isEmpty, size != .zero {
            scale = fitScale
            let b = bounds(scale: scale)
            origin = CGPoint(x: b.x.hi, y: b.y.hi); raw = origin
        }
        status = nil
    }

    func cancelInteraction() {
        // grabs end where they are, no glide (and a page out past an end springs back)
        grabs = [:]; zoom = nil
        for d in drawing.values where !d.committed { removeStroke(d.id) }
        drawing = [:]
        if listening != nil { finishNote() }
        tools.cancel(); turns.cancel()
    }

    func select(_ t: Tool) {
        guard t != tool else { tools.choose(t.rawValue); return }
        // a tool change ends what the hands were doing with the old one
        grabs = [:]; zoom = nil
        for d in drawing.values where !d.committed { removeStroke(d.id) }
        drawing = [:]
        tool = t
        tools.choose(t.rawValue)
    }

    // MARK: - Document

    /// Shows a document from its top; the marks of the previous one go.
    func open(_ doc: ReaderDocument) {
        cancelInteraction()
        document = doc
        title = doc.title
        strokes = []; notes = []; marks = []
        inkVersion += 1; noteVersion += 1
        var y: CGFloat = 0
        let w = doc.pageSizes.map(\.width).max() ?? 1
        pageRects = doc.pageSizes.map { s in
            defer { y += s.height + Self.pageGap }
            return CGRect(x: (w - s.width) / 2, y: y, width: s.width, height: s.height)
        }
        docSize = CGSize(width: w, height: max(y - Self.pageGap, 1))
        size = .zero            // lays out afresh on the next step
        mx = Motion(); my = Motion()
    }

    /// Builds the default document off the main thread, the first time the screen is shown.
    func loadDefaultIfNeeded() {
        guard document == nil, !loading else { return }
        loading = true
        let repo = RepoLocator.root()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let t0 = CACurrentMediaTime()
            let doc = ReaderDocument.makeDefault(repo: repo)
            let ms = (CACurrentMediaTime() - t0) * 1000
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    dlog(String(format: "READER default document: %d pages laid out in %.0f ms", doc.pageSizes.count, ms))
                    self.loading = false
                    if self.document == nil { self.open(doc) }
                }
            }
        }
    }

    /// The "Open…" button: a PDF the person picks.
    func openPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let pdf = CGPDFDocument(url as CFURL), pdf.numberOfPages > 0 else { say("Could not read \(url.lastPathComponent) as a PDF."); return }
        if pdf.isEncrypted, !pdf.isUnlocked, !pdf.unlockWithPassword("") { say("\(url.lastPathComponent) is locked with a password."); return }
        open(ReaderDocument(title: url.deletingPathExtension().lastPathComponent, pdf: pdf))
    }

    private func say(_ s: String, for seconds: Double = 6) { status = s; statusUntil = time + seconds }

    // MARK: - Geometry

    struct Range2 { var lo: CGFloat; var hi: CGFloat }
    /// Where the origin may rest, per axis. A document narrower than the window is centred (lo == hi).
    func bounds(scale s: CGFloat) -> (x: Range2, y: Range2) {
        let cw = docSize.width * s, ch = docSize.height * s
        let x: Range2
        if cw <= viewport.width - 48 { let c = ((viewport.midX - cw / 2) * 2).rounded() / 2; x = Range2(lo: c, hi: c) }
        else { x = Range2(lo: viewport.maxX - 24 - cw, hi: viewport.minX + 24) }
        let hi = viewport.minY + Self.topMargin
        return (x, Range2(lo: min(hi, viewport.maxY - Self.bottomMargin - ch), hi: hi))
    }

    /// A document point on the canvas.
    func screen(_ doc: CGPoint) -> CGPoint { CGPoint(x: origin.x + doc.x * scale, y: origin.y + doc.y * scale) }
    /// A point of page `page` on the canvas.
    func screen(page: Int, _ p: CGPoint) -> CGPoint {
        let r = pageRects[page]
        return screen(CGPoint(x: r.minX + p.x, y: r.minY + p.y))
    }
    /// The page under a canvas point (within `slack` canvas points of its edge) and the point on it, clamped onto it.
    func page(at q: CGPoint, slack: CGFloat = 0) -> (page: Int, at: CGPoint)? {
        let d = CGPoint(x: (q.x - origin.x) / scale, y: (q.y - origin.y) / scale)
        let s = slack / scale
        guard let i = pageRects.firstIndex(where: { $0.insetBy(dx: -s, dy: -s).contains(d) }) else { return nil }
        let r = pageRects[i]
        return (i, CGPoint(x: min(max(d.x - r.minX, 0), r.width), y: min(max(d.y - r.minY, 0), r.height)))
    }

    private func layout(_ size: CGSize) {
        guard size != self.size, !pageRects.isEmpty else { return }
        let vp = CGRect(x: 0, y: Self.viewportTop, width: size.width, height: max(size.height - Self.viewportTop, 120))
        let column = max(min(size.width - 2 * (AirControls.margin + AirControls.diameter + 22), Self.maxColumn), 200)
        let fit = column / docSize.width
        let first = self.size == .zero
        // what was at the top of the window stays there, at the same zoom
        let keep = first ? nil : CGPoint(x: (viewport.midX - origin.x) / scale, y: (viewport.minY - origin.y) / scale)
        let zoomWas = first ? 1 : zoomFactor
        viewport = vp; fitScale = fit; self.size = size
        scale = fit * zoomWas
        grabs = [:]; zoom = nil
        let b = bounds(scale: scale)
        if let keep { origin = CGPoint(x: vp.midX - keep.x * scale, y: vp.minY - keep.y * scale) } else { origin = CGPoint(x: b.x.hi, y: b.y.hi) }
        raw = origin
    }

    // MARK: - Step

    func step(_ input: InputFrame, dt: Double, size: CGSize) {
        time += dt
        guard size.width > 0, size.height > 0 else { return }
        var f = tools.update(input, size: size)
        f = turns.update(f, size: size)
        layout(size)
        if !pageRects.isEmpty {
            switch tool {
            case .scroll: scrollHands(f, size: size)
            case .pen, .highlighter: inkHands(f, size: size)
            case .note: noteHands(f, size: size)
            }
            if tool != .scroll, listening != nil, f.pointers.contains(where: { $0.committed && !$0.cancelledAsFist }), tool != .note {
                finishNote()
            }
            if grabs.isEmpty {
                let b = bounds(scale: scale)
                advance(&origin.x, &mx, b.x, dt: dt)
                advance(&origin.y, &my, b.y, dt: dt)
                raw = origin
            }
        }
        tickDictation()
        if status != nil, statusUntil > 0, time > statusUntil { status = nil; statusUntil = 0 }
        updatePageLabel()
        surface?.apply(self)
    }

    // MARK: Scroll and zoom

    private func scrollHands(_ f: InputFrame, size: CGSize) {
        var live = Set<Int>()
        for p in f.pointers {
            let key = p.pinchKey
            if p.isPinching { live.insert(key) }
            if p.began, p.isPinching, grabs[key] == nil, grabs.count < 2 { beginGrab(p, size: size) }
            guard var g = grabs[key] else { continue }
            if p.committed { g.committed = true }
            if p.isPinching || p.ended {
                let d = p.dragPx(size)
                g.pathPx += Double(hypot(d.x - g.drag.x, d.y - g.drag.y))
                g.pathMetres += simd_length(SIMD2(p.space.x - g.lastSpace.x, p.space.z - g.lastSpace.z))
                g.lastSpace = p.space
                g.drag = d
                if p.isMouse {
                    g.travelY = d.y - g.anchor.y
                } else if var f = g.follow {
                    g.travelY += CGFloat(f.step(height: p.space.y)); g.follow = f
                } else if g.committed {
                    // from the commit on (the height reads differently while the fingers close), and once the hand
                    // has risen or sunk past the slop: the page goes along from there, without a jump
                    let lift = LiftScroll.lift(p.space.y)
                    if let l0 = g.lift0 { if abs(lift - l0) > Self.liftSlop { g.follow = LiftScroll(height: p.space.y) } } else { g.lift0 = lift }
                }
                g.history.append((time, CGPoint(x: d.x, y: g.anchor.y + g.travelY)))
                if g.history.count > 12 { g.history.removeFirst(g.history.count - 12) }
            }
            grabs[key] = g
            if p.ended || !p.isPinching { endGrab(key, p) }
        }
        for k in grabs.keys where !live.contains(k) { endGrab(k, nil) }      // gone, its end unseen: as if lost
        applyGrabs()
    }

    private func beginGrab(_ p: Pointer, size: CGSize) {
        if grabs.isEmpty {
            // the page stops where it is: under the hand from now on
            raw = CGPoint(x: unrubber(origin.x, bounds(scale: scale).x, viewport.width),
                          y: unrubber(origin.y, bounds(scale: scale).y, viewport.height))
            mx = Motion(); my = Motion()
            SoundEngine.shared.play(.grab, gain: 0.35)
        }
        let d = p.dragPx(size)
        grabOrder += 1
        grabs[p.pinchKey] = Grab(anchor: d, originAtAnchor: raw, drag: d, before: origin, scaleBefore: scale,
                                 committed: p.committed, lastSpace: p.space, history: [(time, d)], order: grabOrder)
        if grabs.count == 2 { startZoom() }
    }

    private func startZoom() {
        let keys = grabs.sorted { $0.value.order < $1.value.order }.map(\.key)
        guard keys.count == 2, let a = grabs[keys[0]], let b = grabs[keys[1]] else { return }
        let mid = CGPoint(x: (a.drag.x + b.drag.x) / 2, y: (a.drag.y + b.drag.y) / 2)
        zoom = Zoom(a: keys[0], b: keys[1], doc: CGPoint(x: (mid.x - raw.x) / scale, y: (mid.y - raw.y) / scale),
                    d0: max(hypot(a.drag.x - b.drag.x, a.drag.y - b.drag.y), 20), s0: scale)
    }

    /// Re-anchors the remaining grab where it is now (after the other hand let go).
    private func reanchor() {
        for k in Array(grabs.keys) {
            guard var g = grabs[k] else { continue }
            g.anchor = g.drag; g.originAtAnchor = raw; g.travelY = 0
            grabs[k] = g
        }
    }

    private func endGrab(_ key: Int, _ p: Pointer?) {
        guard let g = grabs.removeValue(forKey: key) else { return }
        let wasZoom = zoom != nil
        zoom = nil
        if !grabs.isEmpty { reanchor(); return }
        mx = Motion(); my = Motion()
        let b = bounds(scale: scale)
        let fist = p?.cancelledAsFist == true && !g.committed
        if fist, !wasZoom, abs(g.scaleBefore - scale) < 1e-6 {
            // taken back as a fist: as if never grabbed
            mx.mode = .ease(origin.x, g.before.x, time, 0.2)
            my.mode = .ease(origin.y, g.before.y, time, 0.2)
            return
        }
        SoundEngine.shared.play(.release, gain: 0.3)
        let cancelled = p?.cancelled ?? true
        guard !cancelled, !wasZoom else { return }          // (rest: an end out of bounds springs back on the next step)
        var v = releaseVelocity(g, p)
        if b.x.lo == b.x.hi { v.x = 0 }
        for (axis, range, vel) in [(0, b.x, v.x), (1, b.y, v.y)] {
            let pos = axis == 0 ? origin.x : origin.y
            var m = Motion()
            if pos < range.lo - 0.01 || pos > range.hi + 0.01 { m.mode = .spring(pos < range.lo ? range.lo : range.hi) }
            else if abs(vel) >= Self.minGlide { m.v = min(max(vel, -Self.maxGlide), Self.maxGlide); m.mode = .glide }
            if axis == 0 { mx = m } else { my = m }
        }
    }

    /// The page's velocity at the release (pt/s), from the engine's `releaseVelocity` (taken before the fingers
    /// began to open): up and down its rate of rise as the scroll reads it, sideways mapped as Board maps a
    /// throw; the page's own last 80 ms where there is none (the mouse stand-in).
    private func releaseVelocity(_ g: Grab, _ p: Pointer?) -> CGPoint {
        if let p, let v = p.releaseVelocity, !p.isMouse {
            guard v.x.isFinite, v.y.isFinite else { return .zero }
            let nominal = Double(size.width) / (0.7 * max(p.space.y, 0.08) / SpatialEstimator.focalPerWidth)
            let k = g.pathMetres >= 0.02 ? g.pathPx / g.pathMetres : nominal
            return CGPoint(x: v.x * k, y: g.follow == nil ? 0 : -v.y / max(p.space.y, 0.08) * LiftScroll.gain)
        }
        guard let last = g.history.last, let first = g.history.first(where: { last.t - $0.t <= 0.08 }), last.t - first.t > 0.01 else { return .zero }
        let dt = CGFloat(last.t - first.t)
        return CGPoint(x: (last.p.x - first.p.x) / dt, y: (last.p.y - first.p.y) / dt)
    }

    private func applyGrabs() {
        guard !grabs.isEmpty else { return }
        if let z = zoom, let a = grabs[z.a], let b = grabs[z.b] {
            let d = max(hypot(a.drag.x - b.drag.x, a.drag.y - b.drag.y), 1)
            let s = min(max(z.s0 * d / z.d0, fitScale * Self.zoomRange.lowerBound), fitScale * Self.zoomRange.upperBound)
            let mid = CGPoint(x: (a.drag.x + b.drag.x) / 2, y: (a.drag.y + b.drag.y) / 2)
            scale = s
            raw = CGPoint(x: mid.x - z.doc.x * s, y: mid.y - z.doc.y * s)
        } else if let g = grabs.values.first {
            let b = bounds(scale: scale)
            raw = CGPoint(x: b.x.lo == b.x.hi ? g.originAtAnchor.x : g.originAtAnchor.x + g.drag.x - g.anchor.x,
                          y: g.originAtAnchor.y + g.travelY)
        }
        let b = bounds(scale: scale)
        origin = CGPoint(x: rubber(raw.x, b.x, viewport.width), y: rubber(raw.y, b.y, viewport.height))
    }

    private func rubber(_ x: CGFloat, _ r: Range2, _ dim: CGFloat) -> CGFloat {
        func give(_ o: CGFloat) -> CGFloat { (1 - 1 / (o * Self.band / dim + 1)) * dim }
        if x > r.hi { return r.hi + give(x - r.hi) }
        if x < r.lo { return r.lo - give(r.lo - x) }
        return x
    }
    /// The raw position the rubber band shows at `y` (its inverse).
    private func unrubber(_ y: CGFloat, _ r: Range2, _ dim: CGFloat) -> CGFloat {
        func take(_ g: CGFloat) -> CGFloat { let k = min(g / dim, 0.95); return (1 / (1 - k) - 1) * dim / Self.band }
        if y > r.hi { return r.hi + take(y - r.hi) }
        if y < r.lo { return r.lo - take(r.lo - y) }
        return y
    }

    private func advance(_ p: inout CGFloat, _ m: inout Motion, _ r: Range2, dt: Double) {
        let dt = CGFloat(dt)
        switch m.mode {
        case .rest:
            if p < r.lo - 0.01 || p > r.hi + 0.01 { m.v = 0; m.mode = .spring(p < r.lo ? r.lo : r.hi) }
        case .glide:
            p += m.v * dt
            m.v *= pow(Self.decayPerTick, dt * 60)
            if p > r.hi || p < r.lo { m.mode = .spring(p > r.hi ? r.hi : r.lo) }
            else if abs(m.v) / 60 < Self.stopPerTick { m.v = 0; m.mode = .rest }
        case .spring(let target):
            // exact step of a critically damped spring: it comes back without crossing the limit
            let w = Self.springOmega, x = p - target, e = exp(-w * dt), c = m.v + w * x
            p = target + (x + c * dt) * e
            m.v = (m.v - w * c * dt) * e
            if abs(p - target) < 0.2, abs(m.v) < 4 { p = target; m.v = 0; m.mode = .rest }
        case .ease(let from, let to, let t0, let duration):
            let k = min(max((time - t0) / duration, 0), 1)
            let e = k < 0.5 ? 4 * k * k * k : 1 - pow(-2 * k + 2, 3) / 2
            p = from + (to - from) * CGFloat(e)
            if k >= 1 { m.mode = .rest }
        }
    }

    // MARK: Pages

    func turnPage(_ by: Int) {
        guard !pageRects.isEmpty, viewport.height > 0 else { return }
        grabs = [:]; zoom = nil
        let line = viewport.minY + Self.topMargin
        let tops = pageRects.map { origin.y + $0.minY * scale }
        let target: Int?
        if by > 0 { target = tops.firstIndex { $0 > line + 2 } }
        else { target = tops.lastIndex { $0 < line - 2 } }
        guard let i = target else { return }
        let b = bounds(scale: scale)
        let y = min(max(line - pageRects[i].minY * scale, b.y.lo), b.y.hi)
        mx = Motion(); my = Motion()
        my.mode = .ease(origin.y, y, time, Self.turnSeconds)
        if origin.x < b.x.lo || origin.x > b.x.hi { mx.mode = .spring(origin.x < b.x.lo ? b.x.lo : b.x.hi) }
    }

    /// The page at the middle of the window.
    var currentPage: Int {
        let y = (viewport.midY - origin.y) / scale
        return pageRects.firstIndex { $0.maxY + Self.pageGap >= y } ?? max(pageRects.count - 1, 0)
    }

    private func updatePageLabel() {
        let s = pageRects.isEmpty ? (loading ? "Preparing the document…" : "") : "Page \(currentPage + 1) of \(pageRects.count)"
        if s != pageLabel { pageLabel = s }
    }

    // MARK: Ink

    private func inkHands(_ f: InputFrame, size: CGSize) {
        var live = Set<Int>()
        for p in f.pointers {
            let key = p.pinchKey
            if p.isPinching { live.insert(key) }
            if p.began, p.isPinching, drawing[key] == nil, let hit = page(at: p.pinchPx(size), slack: 30) {
                nextID += 1
                strokes.append(Stroke(id: nextID, page: hit.page, tool: tool, points: [hit.at]))
                drawing[key] = Drawing(id: nextID, committed: p.committed)
                inkVersion += 1
                // drawing holds the page still
                if case .glide = my.mode { my = Motion() }
                if case .glide = mx.mode { mx = Motion() }
            }
            guard let d = drawing[key] else { continue }
            if p.committed { drawing[key]?.committed = true }
            if p.isPinching, let i = strokes.lastIndex(where: { $0.id == d.id }), strokes[i].points.count < Self.maxPointsPerStroke {
                let r = pageRects[strokes[i].page]
                let q = p.pinchPx(size)
                let pt = CGPoint(x: (q.x - origin.x) / scale - r.minX, y: (q.y - origin.y) / scale - r.minY)
                if let last = strokes[i].points.last, hypot(pt.x - last.x, pt.y - last.y) * scale >= Self.minSpacing {
                    strokes[i].points.append(pt)
                }
            }
            if p.ended || !p.isPinching { finishStroke(key, p) }
        }
        for k in drawing.keys where !live.contains(k) { finishStroke(k, nil) }
    }

    private func finishStroke(_ key: Int, _ p: Pointer?) {
        guard let d = drawing.removeValue(forKey: key) else { return }
        let committed = d.committed || p?.committed == true
        // taken back as a fist: as if never drawn. Lost before it committed: it never will, and goes too.
        if p?.cancelledAsFist == true || (!committed && (p?.cancelled ?? true)) { removeStroke(d.id); return }
        marks.append(.stroke(d.id))
    }

    private func removeStroke(_ id: Int) {
        strokes.removeAll { $0.id == id }
        inkVersion += 1
    }

    func undo() {
        while let m = marks.popLast() {
            switch m {
            case .stroke(let id):
                guard strokes.contains(where: { $0.id == id }) else { continue }
                removeStroke(id)
            case .note(let id):
                guard notes.contains(where: { $0.id == id }) else { continue }
                notes.removeAll { $0.id == id }; noteVersion += 1
            }
            return
        }
    }

    // MARK: Notes and dictation

    private func noteHands(_ f: InputFrame, size: CGSize) {
        for p in f.pointers where p.committed && !p.cancelledAsFist {
            if listening != nil { finishNote(); continue }          // another pinch ends the note
            guard let hit = page(at: p.pressPx(size)) else { continue }
            startNote(page: hit.page, at: hit.at)
        }
    }

    private func startNote(page: Int, at: CGPoint) {
        nextID += 1
        let id = nextID
        notes.append(Note(id: id, page: page, at: at, text: "", listening: true))
        noteVersion += 1
        listening = Listening(id: id, lastHeard: time, since: nil)
        setDictating(true)
        status = nil
        SoundEngine.shared.play(.open, gain: 0.6)
        let r = recognizer ?? makeRecognizer()
        recognizer = r
        r.start { [weak self] text, final in self?.heard(text, final: final, note: id) }
    }

    private func heard(_ text: String, final: Bool, note id: Int) {
        guard listening?.id == id, let i = notes.firstIndex(where: { $0.id == id }) else { return }
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t != notes[i].text { notes[i].text = t; noteVersion += 1; listening?.lastHeard = time }
        if final { finishNote() }
    }

    private func tickDictation() {
        guard let l = listening, let r = recognizer else { return }
        switch r.state {
        case .unavailable(let reason):
            say(reason, for: 8)
            finishNote(); return
        case .askingPermission:
            listening?.lastHeard = time          // the person is answering a prompt: not silence
            return
        case .idle:
            finishNote(); return                 // the recogniser stopped by itself
        case .listening:
            if l.since == nil { listening?.since = time; listening?.lastHeard = time; return }
        }
        let text = notes.first { $0.id == l.id }?.text ?? ""
        let quiet = time - l.lastHeard
        if text.isEmpty ? quiet >= Self.firstWordSeconds : quiet >= Self.silenceSeconds { finishNote() }
    }

    /// Ends the note being dictated: kept if it has text, removed if not.
    func finishNote() {
        guard let l = listening else { return }
        listening = nil
        let reason: String? = if case .unavailable(let r) = recognizer?.state { r } else { nil }
        recognizer?.stop()
        if let reason { say(reason, for: 8) }
        if let i = notes.firstIndex(where: { $0.id == l.id }) {
            if notes[i].text.isEmpty { notes.remove(at: i) } else { notes[i].listening = false; marks.append(.note(l.id)) }
            noteVersion += 1
        }
        setDictating(false)
        SoundEngine.shared.play(.close, gain: 0.6)
    }

    private func setDictating(_ on: Bool) {
        guard dictating != on else { return }
        dictating = on
        turns.items = Self.turnItems(dictating: on)
    }
}

// MARK: - Self-check

/// A recogniser that says what the script tells it to.
@MainActor final class ScriptedRecognizer: SpeechRecognizing {
    var state = DictationState.idle
    private var onText: ((String, Bool) -> Void)?
    private(set) var starts = 0, stops = 0
    func start(onText: @escaping (String, Bool) -> Void) { starts += 1; self.onText = onText; state = .listening }
    func stop() { stops += 1; onText = nil; state = .idle }
    func say(_ text: String, final: Bool = false) { onText?(text, final) }
}

extension ReaderDemo {
    /// What a reader would feel, on scripted pointers, headless (no window, no microphone, no rendering): the page
    /// rises and sinks with the hand, and stays when the hand slides over the desk; a moving release glides and rests where the momentum formula says, a still one
    /// does not move, a cancelled one does not glide; an end gives and springs back to the limit without crossing it;
    /// ink stays on its place of the page when the page scrolls; a stroke taken back as a fist leaves nothing; two
    /// hands zoom about the point between them; a page turn lands the next page at the top; a note takes the
    /// recogniser's words, ends on silence, and an empty one is removed; undo removes the last mark.
    static func selfCheck() -> [String: Any] {
        typealias S = DemoScript
        let size = S.size, dt = 1.0 / 120
        var out: [String: Any] = [:]
        func check(_ name: String, _ pass: Bool, _ seen: Any) { out[name] = ["pass": pass, "seen": "\(seen)"] }
        let wasMuted = SoundEngine.shared.isMuted
        SoundEngine.shared.isMuted = true
        defer { SoundEngine.shared.isMuted = wasMuted }
        var t = 0.0
        func step(_ r: ReaderDemo, _ p: [Pointer]) { t += dt; r.step(S.frame(p, t), dt: dt, size: size) }
        func idle(_ r: ReaderDemo, _ seconds: Double) { for _ in 0..<Int((seconds / dt).rounded()) { step(r, []) } }
        func reader() -> (ReaderDemo, ScriptedRecognizer) {
            let r = ReaderDemo()
            let voice = ScriptedRecognizer()
            r.makeRecognizer = { voice }
            r.open(ReaderDocument(title: "check", pageSizes: Array(repeating: ReaderDocument.defaultPageSize, count: 8)))
            step(r, [])
            return (r, voice)
        }
        func r1(_ x: CGFloat) -> Double { (Double(x) * 10).rounded() / 10 }
        /// A grab at the middle of the canvas whose hand then rises by `rise` a frame (the logarithm of its height:
        /// 0.02 is 2 % higher) for `steps` frames, sliding `dy` of the canvas a frame over the desk meanwhile;
        /// committed on the first of those frames, and let go by `end`.
        func lift(_ r: ReaderDemo, steps: Int, rise: Double, dy: CGFloat = 0, hold: Int = 0, end: (CGPoint, SIMD3<Double>) -> Pointer) {
            var q = CGPoint(x: 0.5, y: 0.5), sp = SIMD3<Double>(0, 0.25, 0)
            step(r, [S.pointer(id: 1, at: q, pinching: true, began: true, space: sp)])
            for k in 0..<steps {
                q.y += dy; sp.y *= exp(rise)
                step(r, [S.pointer(id: 1, at: q, pinching: true, committed: k == 0, space: sp)])
            }
            for _ in 0..<hold { step(r, [S.pointer(id: 1, at: q, pinching: true, space: sp)]) }
            step(r, [end(q, sp)])
        }
        /// How far the page goes for ten frames of 0.02: the height at the commit reads 0.02, the page is taken
        /// along from the first frame past the slop (0.06) and follows through the slack to 0.20.
        let travel = CGFloat((0.20 - 0.06 - LiftScroll.band) * LiftScroll.gain)

        do {    // one to one, then a glide that rests where the formula says
            let (r, _) = reader()
            let y0 = r.origin.y
            var atRelease: CGFloat = 0
            lift(r, steps: 10, rise: 0.02) { q, sp in
                atRelease = r.origin.y
                return S.pointer(id: 1, at: q, pinching: false, ended: true, release: SIMD3(0, 0.5, 0), space: sp)
            }
            let followed = atRelease - y0
            // the release frame already moved by one step; the rest follow the geometric series
            let v0 = CGFloat(-0.5 / (0.25 * exp(0.20)) * LiftScroll.gain)     // rising 0.5 m/s at that height
            let d = pow(decayPerTick, CGFloat(dt * 60))
            let predicted = atRelease + v0 * CGFloat(dt) / (1 - d)
            let tail = 60 * stopPerTick * CGFloat(dt) / (1 - d)        // what the stop speed cuts off, at most
            idle(r, 3)
            check("thePageRisesWithTheHand", abs(followed - (-travel)) < 0.5, "moved \(r1(followed)) pt for a hand that rose 20 %, expected \(r1(-travel))")
            check("aMovingReleaseGlidesToTheFormulasRest", abs(r.origin.y - predicted) <= tail + 0.5 && r.isAtRest,
                  "rest \(r1(r.origin.y - atRelease)) pt after the release, formula \(r1(predicted - atRelease)) (± \(r1(tail)))")
        }
        do {    // still release: no glide; cancelled release: no glide
            let (r, _) = reader()
            lift(r, steps: 10, rise: 0.02, hold: 20) { q, sp in S.pointer(id: 1, at: q, pinching: false, ended: true, release: .zero, space: sp) }
            let still = r.origin.y
            idle(r, 1)
            let (c, _) = reader()
            lift(c, steps: 10, rise: 0.02) { q, sp in
                var p = S.pointer(id: 1, at: q, pinching: false, ended: true, release: SIMD3(0, 0.8, 0), space: sp)
                p.cancelled = true            // the hand was lost: no glide
                return p
            }
            let lost = c.origin.y
            idle(c, 1)
            check("aStillOrCancelledReleaseDoesNotGlide", abs(r.origin.y - still) < 0.01 && abs(c.origin.y - lost) < 0.01,
                  "still release moved \(r1(r.origin.y - still)) pt, cancelled one \(r1(c.origin.y - lost)) pt")
            // a pinched hand that slides over the desk, up the canvas and fast, at one height: the page stays,
            // and does not glide when it is let go
            let (s, _) = reader()
            let before = s.origin.y
            lift(s, steps: 20, rise: 0, dy: -0.01) { q, sp in S.pointer(id: 1, at: q, pinching: false, ended: true, release: SIMD3(0, 0, -0.8), space: sp) }
            idle(s, 0.5)
            check("slidingOverTheDeskScrollsNothing", abs(s.origin.y - before) < 0.01, "the page moved \(r1(s.origin.y - before)) pt")
        }
        do {    // the top gives and springs back to the limit, never past it
            let (r, _) = reader()
            let limit = r.origin.y
            var pulled: CGFloat = 0
            lift(r, steps: 10, rise: -0.02) { q, sp in
                pulled = r.origin.y - limit
                return S.pointer(id: 1, at: q, pinching: false, ended: true, release: .zero, space: sp)
            }
            var lowest = r.origin.y
            for _ in 0..<180 { step(r, []); lowest = min(lowest, r.origin.y) }
            check("theEndGivesAndSpringsBack", pulled > 20 && pulled < 0.6 * travel && abs(r.origin.y - limit) < 0.25 && lowest >= limit - 0.25 && r.isAtRest,
                  "pulled \(r1(travel)) pt, the page gave \(r1(pulled)); 1.5 s later \(r1(r.origin.y - limit)) from the limit, lowest \(r1(lowest - limit))")
        }
        do {    // ink stays on its place of the page; a fist takes a stroke back; undo
            let (r, voice) = reader()
            r.select(.pen)
            var q = CGPoint(x: 0.45, y: 0.5)
            let startPx = CGPoint(x: q.x * size.width, y: q.y * size.height)
            step(r, [S.pointer(id: 1, at: q, pinching: true, began: true, committed: true)])
            for _ in 0..<10 { q.x += 0.01; q.y += 0.003; step(r, [S.pointer(id: 1, at: q, pinching: true)]) }
            step(r, [S.pointer(id: 1, at: q, pinching: false, ended: true)])
            let drawn = r.strokes.first
            let firstOnScreen = drawn.map { r.screen(page: $0.page, $0.points[0]) } ?? .zero
            r.select(.scroll)
            lift(r, steps: 10, rise: 0.02, hold: 5) { q, sp in S.pointer(id: 1, at: q, pinching: false, ended: true, release: .zero, space: sp) }
            idle(r, 0.5)
            let after = r.strokes.first.map { r.screen(page: $0.page, $0.points[0]) } ?? .zero
            check("inkStaysOnItsPlaceOfThePage", drawn != nil && drawn!.points.count > 8 && hypot(firstOnScreen.x - startPx.x, firstOnScreen.y - startPx.y) < 0.5
                    && abs(after.x - firstOnScreen.x) < 0.5 && abs((after.y - firstOnScreen.y) - (-travel)) < 0.5,
                  "\(drawn?.points.count ?? 0) points; first drawn at \(r1(firstOnScreen.x)),\(r1(firstOnScreen.y)) (pinch at \(r1(startPx.x)),\(r1(startPx.y))); after a scroll of \(r1(travel)) pt it is \(r1(after.y - firstOnScreen.y)) pt away")
            // a fist
            r.select(.highlighter)
            q = CGPoint(x: 0.4, y: 0.6)
            step(r, [S.pointer(id: 1, at: q, pinching: true, began: true)])
            for _ in 0..<10 { q.x += 0.01; step(r, [S.pointer(id: 1, at: q, pinching: true)]) }
            let during = r.strokes.count
            step(r, [S.pointer(id: 1, at: q, pinching: false, ended: true, asFist: true)])
            check("aStrokeTakenBackAsAFistLeavesNothing", during == 2 && r.strokes.count == 1, "strokes while drawing \(during), after the fist \(r.strokes.count)")

            // a note: takes the words, ends on 1.5 s of silence
            r.select(.note)
            let at = CGPoint(x: 0.5, y: 0.45)
            step(r, [S.pointer(id: 1, at: at, pinching: true, began: true, committed: true)])
            step(r, [S.pointer(id: 1, at: at, pinching: false, ended: true)])
            let started = voice.starts == 1 && r.dictating && r.notes.count == 1
            func done() -> (count: Int, enabled: Bool) { (r.turns.items.count, r.turns.items.first { $0.id == "done" }?.isEnabled ?? false) }
            let doneWhile = done()
            idle(r, 0.4); voice.say("Check the")
            idle(r, 0.5); voice.say("Check the figures on page 3")
            idle(r, 1.3)
            let stillListening = r.dictating
            idle(r, 0.3)
            let note = r.notes.first
            check("aNoteTakesTheWordsAndEndsOnSilence", started && stillListening && !r.dictating && note?.text == "Check the figures on page 3"
                    && note?.listening == false && voice.stops >= 1,
                  "started \(started), listening 1.3 s after the last word \(stillListening), then \(r.dictating ? "still listening" : "ended") with \"\(note?.text ?? "-")\"")
            let doneAfter = done()
            check("doneIsAlwaysThereAndUsableOnlyWhileDictating", doneWhile == (3, true) && doneAfter == (3, false),
                  "right bar while dictating \(doneWhile), after \(doneAfter) (items, Done enabled)")
            // an empty note goes
            step(r, [S.pointer(id: 1, at: CGPoint(x: 0.5, y: 0.6), pinching: true, began: true, committed: true)])
            step(r, [S.pointer(id: 1, at: CGPoint(x: 0.5, y: 0.6), pinching: false, ended: true)])
            let opened = r.notes.count
            idle(r, firstWordSeconds + 0.5)
            check("anEmptyNoteIsRemoved", opened == 2 && r.notes.count == 1 && !r.dictating && voice.starts == 2,
                  "notes while listening \(opened), after \(firstWordSeconds + 0.5) s of silence \(r.notes.count)")
            // undo: the note, then the stroke
            r.undo()
            let afterOne = (r.notes.count, r.strokes.count)
            r.undo()
            check("undoRemovesTheLastMark", afterOne == (0, 1) && r.strokes.isEmpty, "after one undo \(afterOne), after two \(r.notes.count), \(r.strokes.count)")
        }
        do {    // two hands zoom about the point between them
            let (r, _) = reader()
            var a = CGPoint(x: 0.45, y: 0.55), b = CGPoint(x: 0.55, y: 0.55)
            let mid = CGPoint(x: 0.5 * size.width, y: 0.55 * size.height)
            let docUnder = CGPoint(x: (mid.x - r.origin.x) / r.scale, y: (mid.y - r.origin.y) / r.scale)
            step(r, [S.pointer(id: 1, at: a, pinching: true, began: true, committed: true)])
            step(r, [S.pointer(id: 1, at: a, pinching: true), S.pointer(id: 2, at: b, pinching: true, began: true, committed: true)])
            for _ in 0..<10 { a.x -= 0.005; b.x += 0.005; step(r, [S.pointer(id: 1, at: a, pinching: true), S.pointer(id: 2, at: b, pinching: true)]) }
            let zoomed = r.zoomFactor
            let stays = r.screen(docUnder)
            check("twoHandsZoomAboutTheirMidpoint", abs(zoomed - 2) < 0.01 && hypot(stays.x - mid.x, stays.y - mid.y) < 0.5,
                  "zoom \(r1(zoomed * 100) / 100)x; the point that was between the hands is \(r1(hypot(stays.x - mid.x, stays.y - mid.y))) pt from it")
        }
        do {    // next page: an eased jump that lands the page at the top
            let (r, _) = reader()
            r.turnPage(1)
            step(r, [])
            let moving = !r.isAtRest
            idle(r, turnSeconds + 0.1)
            let top = r.origin.y + r.pageRects[1].minY * r.scale
            r.turnPage(-1)
            idle(r, turnSeconds + 0.1)
            check("pageTurnsLandAtTheTop", moving && abs(top - (r.viewport.minY + topMargin)) < 0.5 && abs(r.origin.y - (r.viewport.minY + topMargin)) < 0.5,
                  "page 2's top after Next: \(r1(top - r.viewport.minY)) pt below the window's top (margin \(topMargin)); back at \(r1(r.origin.y - r.viewport.minY))")
        }
        out["pass"] = !out.values.contains { ($0 as? [String: Any])?["pass"] as? Bool == false }
        return out
    }
}
