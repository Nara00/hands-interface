import AppKit
import IOSurface
import QuartzCore
import SwiftUI

/// The Reader screen: the page surface, the hand buttons (tools on the left, page turns on the right) and a status
/// line. The surface is driven by the demo's `step`, not by SwiftUI.
struct ReaderScreenView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let reader = model.reader
        DemoContainer {
            ZStack {
                Theme.backdrop
                ReaderSurface(demo: reader)
            }
        } chrome: {
            ZStack {
                DemoHeader(screen: .reader) {
                    Button { reader.openPanel() } label: { Label("Open…", systemImage: "folder") }
                        .help("Open a PDF of your own")
                    DemoToolbar(actions: reader, reset: model.resetCurrentDemo)
                }
                AirBar(controls: reader.tools)
                AirBar(controls: reader.turns)
                ReaderStatusLine(reader: reader)
                // arrow keys turn the pages (buttons with no size: shortcuts only)
                ZStack {
                    Button("") { reader.turnPage(-1) }.keyboardShortcut(.upArrow, modifiers: [])
                    Button("") { reader.turnPage(1) }.keyboardShortcut(.downArrow, modifiers: [])
                }
                .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
            }
        }
        .onAppear { reader.loadDefaultIfNeeded() }
    }
}

/// Page number, and what dictation has to say, bottom centre.
private struct ReaderStatusLine: View {
    let reader: ReaderDemo
    var body: some View {
        VStack {
            Spacer()
            HStack(spacing: 12) {
                if reader.dictating {
                    Label("Listening: speak, then pause, or pinch to finish", systemImage: "mic.fill").foregroundStyle(.orange)
                } else if let s = reader.status {
                    Label(s, systemImage: "exclamationmark.bubble").foregroundStyle(.orange).lineLimit(2)
                }
                if !reader.pageLabel.isEmpty { Text(reader.pageLabel).monospacedDigit().foregroundStyle(.secondary) }
            }
            .font(.system(size: 13, weight: .semibold, design: .rounded))
            .padding(.horizontal, 16).padding(.vertical, 8)
            .background(Color(red: 0.07, green: 0.08, blue: 0.11).opacity(0.92), in: Capsule())   // no blur: the page moves under it every frame
            .frame(maxWidth: 640)
            .padding(.bottom, 14)
        }
        .allowsHitTesting(false)
    }
}

struct ReaderSurface: NSViewRepresentable {
    let demo: ReaderDemo
    func makeNSView(context: Context) -> ReaderSurfaceView {
        let v = ReaderSurfaceView(frame: .zero)
        demo.surface = v
        return v
    }
    func updateNSView(_ v: ReaderSurfaceView, context: Context) { if demo.surface !== v { demo.surface = v } }
}

/// The pages as Core Animation layers. Each page is rendered once into an image at the display's pixel density for
/// the fitted width (off the main thread, visible pages first, two ahead), and per frame only moved: a position and a
/// scale per visible page. Ink is shape layers inside the page (page coordinates, so it moves and zooms with it). When
/// a zoom settles above the fitted width, the visible part of the page is rendered again at the new density
/// ("detail") over the page image.
final class ReaderSurfaceView: NSView {
    private final class PageNode {
        let layer = CALayer(), detail = CALayer(), highlights = CALayer(), pens = CALayer()
        var scale: CGFloat = -1
        var shown: IOSurface?
        var detailScale: CGFloat = 0
        var detailRegion = CGRect.null
    }

    private final class NoteNode {
        let root = CALayer(), pin = CALayer(), bubble = CALayer(), text = CATextLayer()
        var shown: String?
        var listening = false
        var flipped = false
        var size = CGSize.zero

        init(scale: CGFloat) {
            for l in [root, pin, bubble, text] { l.delegate = NoActions.shared }
            root.anchorPoint = .zero
            pin.frame = CGRect(x: -13, y: -13, width: 26, height: 26)
            pin.cornerRadius = 13
            pin.backgroundColor = CGColor(srgbRed: 1, green: 0.6, blue: 0.15, alpha: 1)
            pin.borderColor = CGColor(gray: 1, alpha: 1); pin.borderWidth = 3
            pin.shadowOpacity = 0.35; pin.shadowRadius = 4; pin.shadowOffset = CGSize(width: 0, height: 2)
            pin.shadowPath = CGPath(ellipseIn: pin.bounds, transform: nil)
            bubble.anchorPoint = .zero
            bubble.cornerRadius = 11
            bubble.backgroundColor = CGColor(srgbRed: 0.08, green: 0.09, blue: 0.12, alpha: 0.94)
            bubble.borderWidth = 1.5
            text.anchorPoint = .zero
            text.isWrapped = true
            text.contentsScale = scale
            bubble.addSublayer(text)
            root.addSublayer(bubble)
            root.addSublayer(pin)
        }

        func set(_ s: String, listening: Bool) {
            guard s != shown || listening != self.listening else { return }
            shown = s; self.listening = listening
            let font = NSFont.systemFont(ofSize: 15, weight: .medium)
            let body = s.isEmpty ? "Listening… say your note" : s
            let color = s.isEmpty ? NSColor(white: 1, alpha: 0.55) : NSColor(white: 1, alpha: 0.95)
            let str = NSAttributedString(string: body, attributes: [
                .font: font, .foregroundColor: color,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): color.cgColor,
            ])
            let r = str.boundingRect(with: CGSize(width: 260, height: 2000), options: [.usesLineFragmentOrigin, .usesFontLeading])
            let w = ceil(r.width) + 2, h = ceil(r.height)
            text.string = str
            text.frame = CGRect(x: 12, y: 8, width: w, height: h)
            size = CGSize(width: w + 24, height: h + 16)
            bubble.borderColor = listening ? CGColor(srgbRed: 1, green: 0.6, blue: 0.15, alpha: 1) : CGColor(gray: 1, alpha: 0.18)
            place()
        }

        func place() { bubble.frame = CGRect(origin: CGPoint(x: flipped ? -20 - size.width : 20, y: -18), size: size) }
    }

    private let clip = CALayer(), pagesLayer = CALayer(), notesLayer = CALayer()
    private var nodes: [PageNode] = []
    private var doc: ReaderDocument?
    /// Bumped when the document changes: late renders of the previous one are dropped.
    private var epoch = 0
    private var base: [Int: (image: IOSurface, scale: CGFloat)] = [:]
    private var thumbs: [Int: IOSurface] = [:]
    private var pending = Set<String>()
    private var baseScale: CGFloat = 0
    private let queue = DispatchQueue(label: "com.aircontrol.lab.reader.render", qos: .userInitiated)
    private var inkLayers: [Int: (layer: CAShapeLayer, count: Int)] = [:]
    private var inkVersion = -1
    private var noteNodes: [Int: NoteNode] = [:]
    private var noteVersion = -1
    private var lastScale: CGFloat = 0, lastScaleChange = 0.0
    private var backing: CGFloat { window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2 }

    static let thumbScale: CGFloat = 0.4
    static let maxPendingRenders = 6
    static let maxDetailPixels: CGFloat = 16_000_000

    override init(frame: NSRect) {
        super.init(frame: frame)
        let root = CALayer()
        root.isGeometryFlipped = true
        layer = root
        wantsLayer = true
        for l in [clip, pagesLayer, notesLayer] { l.anchorPoint = .zero; l.delegate = NoActions.shared }
        clip.masksToBounds = true
        root.addSublayer(clip)
        clip.addSublayer(pagesLayer)
        clip.addSublayer(notesLayer)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    /// The mouse goes to the canvas's own catcher.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        for n in noteNodes.values { n.text.contentsScale = backing }
        for e in inkLayers.values { e.layer.contentsScale = backing }
    }

    // MARK: - Per frame

    /// Called by the demo at the end of every step: moves the layers to the demo's state. Nothing is drawn here.
    func apply(_ demo: ReaderDemo) {
        // no explicit transaction: these changes go out in the same commit as the rest of the frame (an
        // explicit one inside the display link's callback is sent on its own); the layers have no implicit
        // animations (`NoActions`)
        guard let d = demo.document, demo.pageRects.count == d.pageSizes.count, !d.pageSizes.isEmpty else {
            pagesLayer.isHidden = true; notesLayer.isHidden = true
            return
        }
        pagesLayer.isHidden = false; notesLayer.isHidden = false
        if d !== doc { rebuild(d) }
        let vp = demo.viewport
        if clip.frame != vp {
            clip.frame = vp
            pagesLayer.frame = CGRect(origin: .zero, size: vp.size)
            notesLayer.frame = pagesLayer.frame
        }
        let k = backing, s = demo.scale
        let o = CGPoint(x: demo.origin.x - vp.minX, y: demo.origin.y - vp.minY)
        let view = CGRect(origin: .zero, size: vp.size)
        var visible: [Int] = []
        for (i, n) in nodes.enumerated() {
            let r = demo.pageRects[i]
            let sr = CGRect(x: o.x + r.minX * s, y: o.y + r.minY * s, width: r.width * s, height: r.height * s)
            let vis = sr.intersects(view)
            if n.layer.isHidden == vis { n.layer.isHidden = !vis }
            guard vis else { continue }
            visible.append(i)
            // on the pixel grid, so that an image rendered for this scale lands pixel for pixel
            let pos = CGPoint(x: (sr.minX * k).rounded() / k, y: (sr.minY * k).rounded() / k)
            if n.layer.position != pos { n.layer.position = pos }
            if n.scale != s { n.layer.transform = CATransform3DMakeScale(s, s, 1); n.scale = s }
            let image = base[i]?.image ?? thumbs[i]
            if n.shown !== image { n.layer.contents = image; n.shown = image }
        }
        syncInk(demo)
        syncNotes(demo, origin: o, view: view)
        schedule(demo, visible: visible)
    }

    private func rebuild(_ d: ReaderDocument) {
        epoch += 1
        doc = d
        base = [:]; thumbs = [:]; pending = []; baseScale = 0
        for n in nodes { n.layer.removeFromSuperlayer() }
        nodes = d.pageSizes.map { size in
            let n = PageNode()
            for l in [n.layer, n.detail, n.highlights, n.pens] { l.delegate = NoActions.shared }
            n.layer.anchorPoint = .zero
            n.layer.bounds = CGRect(origin: .zero, size: size)
            n.layer.backgroundColor = CGColor(gray: 1, alpha: 1)
            n.layer.masksToBounds = true
            n.layer.contentsGravity = .resize
            n.layer.isHidden = true
            for l in [n.detail, n.highlights, n.pens] {
                l.anchorPoint = .zero
                l.frame = n.layer.bounds
                n.layer.addSublayer(l)
            }
            n.detail.contentsGravity = .resize
            n.detail.isHidden = true
            pagesLayer.addSublayer(n.layer)
            return n
        }
        inkLayers = [:]; inkVersion = -1
        for n in noteNodes.values { n.root.removeFromSuperlayer() }
        noteNodes = [:]; noteVersion = -1
    }

    // MARK: Ink

    private func syncInk(_ demo: ReaderDemo) {
        if demo.inkVersion != inkVersion {
            inkVersion = demo.inkVersion
            let ids = Set(demo.strokes.map(\.id))
            for (id, e) in inkLayers where !ids.contains(id) { e.layer.removeFromSuperlayer(); inkLayers[id] = nil }
        }
        for s in demo.strokes {
            if let e = inkLayers[s.id] {
                if e.count != s.points.count { e.layer.path = Self.path(s.points); inkLayers[s.id]?.count = s.points.count }
                continue
            }
            guard nodes.indices.contains(s.page) else { continue }
            let l = CAShapeLayer()
            l.delegate = NoActions.shared
            l.contentsScale = backing
            l.fillColor = nil
            l.lineCap = .round; l.lineJoin = .round
            if s.tool == .highlighter {
                l.strokeColor = CGColor(srgbRed: 1, green: 0.84, blue: 0.05, alpha: 0.42)
                l.lineWidth = 13
                nodes[s.page].highlights.addSublayer(l)
            } else {
                l.strokeColor = CGColor(srgbRed: 0.1, green: 0.25, blue: 0.8, alpha: 1)
                l.lineWidth = 2.2
                nodes[s.page].pens.addSublayer(l)
            }
            l.path = Self.path(s.points)
            inkLayers[s.id] = (l, s.points.count)
        }
    }

    /// Through the midpoints of the samples (quadratic smoothing).
    private static func path(_ pts: [CGPoint]) -> CGPath {
        let p = CGMutablePath()
        guard let first = pts.first else { return p }
        p.move(to: first)
        guard pts.count > 1 else { p.addLine(to: first); return p }
        for i in 1..<pts.count {
            let mid = CGPoint(x: (pts[i - 1].x + pts[i].x) / 2, y: (pts[i - 1].y + pts[i].y) / 2)
            if i == 1 { p.addLine(to: mid) } else { p.addQuadCurve(to: mid, control: pts[i - 1]) }
        }
        p.addLine(to: pts[pts.count - 1])
        return p
    }

    // MARK: Notes

    private func syncNotes(_ demo: ReaderDemo, origin o: CGPoint, view: CGRect) {
        if demo.noteVersion != noteVersion {
            noteVersion = demo.noteVersion
            let ids = Set(demo.notes.map(\.id))
            for (id, n) in noteNodes where !ids.contains(id) { n.root.removeFromSuperlayer(); noteNodes[id] = nil }
            for note in demo.notes {
                let n = noteNodes[note.id] ?? {
                    let n = NoteNode(scale: backing)
                    notesLayer.addSublayer(n.root)
                    noteNodes[note.id] = n
                    return n
                }()
                n.set(note.text, listening: note.listening)
            }
        }
        let k = backing
        for note in demo.notes {
            guard let n = noteNodes[note.id], demo.pageRects.indices.contains(note.page) else { continue }
            let q = demo.screen(page: note.page, note.at)
            let p = CGPoint(x: ((q.x - demo.viewport.minX) * k).rounded() / k, y: ((q.y - demo.viewport.minY) * k).rounded() / k)
            let show = view.insetBy(dx: -300, dy: -200).contains(p)
            if n.root.isHidden == show { n.root.isHidden = !show }
            guard show else { continue }
            if n.root.position != p { n.root.position = p }
            let flip = p.x + 20 + n.size.width > view.width - 120
            if flip != n.flipped { n.flipped = flip; n.place() }
        }
    }

    // MARK: Rendering (off the main thread)

    private func schedule(_ demo: ReaderDemo, visible: [Int]) {
        guard let d = doc, let pdf = d.pdf, let first = visible.first, let last = visible.last else { return }
        let k = backing
        let widest = d.pageSizes.map(\.width).max() ?? 1
        let want = min(demo.fitScale * k, 4096 / widest)
        if abs(want - baseScale) > 0.005 * want { baseScale = want }
        let lo = max(first - 1, 0), hi = min(last + 2, nodes.count - 1)
        let order = visible + (lo...hi).filter { !visible.contains($0) }
        for i in order where base[i]?.scale != baseScale { request(pdf, d, page: i, scale: baseScale, region: nil, kind: "base") }
        for i in max(lo - 6, 0)...min(hi + 6, nodes.count - 1) where thumbs[i] == nil {
            request(pdf, d, page: i, scale: Self.thumbScale, region: nil, kind: "thumb")
        }
        for i in base.keys where i < lo - 2 || i > hi + 2 { base[i] = nil }

        // detail: once a zoom above the fitted width has settled and the page is still
        let now = CACurrentMediaTime()
        if demo.scale != lastScale { lastScale = demo.scale; lastScaleChange = now }
        for (i, n) in nodes.enumerated() where n.detailScale > 0 && (i < lo || i > hi) { dropDetail(n) }
        guard !demo.isZooming, demo.isAtRest, now - lastScaleChange > 0.15 else { return }
        if demo.zoomFactor <= 1.02 {
            for n in nodes where n.detailScale > 0 { dropDetail(n) }
            return
        }
        let s = demo.scale, px = s * k, vp = demo.viewport
        for i in visible {
            let r = demo.pageRects[i], n = nodes[i]
            let window = CGRect(x: (vp.minX - demo.origin.x) / s - r.minX, y: (vp.minY - demo.origin.y) / s - r.minY,
                                width: vp.width / s, height: vp.height / s)
            let page = CGRect(origin: .zero, size: r.size)
            let seen = window.intersection(page)
            guard !seen.isNull, seen.width > 1, seen.height > 1 else { continue }
            if n.detailScale == px, n.detailRegion.contains(seen) { continue }
            var region = seen.insetBy(dx: -seen.width * 0.25, dy: -window.height * 0.6).intersection(page)
            if region.width * region.height * px * px > Self.maxDetailPixels {
                let h = Self.maxDetailPixels / (region.width * px * px)
                region = CGRect(x: region.minX, y: max(seen.midY - h / 2, 0), width: region.width, height: h).intersection(page)
            }
            region = CGRect(x: floor(region.minX * px) / px, y: floor(region.minY * px) / px,
                            width: ceil(region.width * px) / px, height: ceil(region.height * px) / px)
            request(pdf, d, page: i, scale: px, region: region, kind: "detail")
        }
    }

    private func dropDetail(_ n: PageNode) {
        n.detail.contents = nil; n.detail.isHidden = true
        n.detailScale = 0; n.detailRegion = .null
    }

    private func request(_ pdf: CGPDFDocument, _ d: ReaderDocument, page i: Int, scale: CGFloat, region: CGRect?, kind: String) {
        let key = "\(kind) \(i) \(scale)"
        guard !pending.contains(key), pending.count < Self.maxPendingRenders else { return }
        pending.insert(key)
        let e = epoch, size = d.pageSizes[i]
        queue.async { [weak self] in
            let t0 = CACurrentMediaTime()
            let image = ReaderDocument.render(pdf, page: i, pageSize: size, scale: scale, region: region)
            let ms = (CACurrentMediaTime() - t0) * 1000
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.received(image, kind: kind, page: i, scale: scale, region: region, key: key, epoch: e, ms: ms) }
            }
        }
    }

    private func received(_ image: IOSurface?, kind: String, page i: Int, scale: CGFloat, region: CGRect?, key: String, epoch e: Int, ms: Double) {
        guard e == epoch else { return }
        pending.remove(key)
        guard let image, nodes.indices.contains(i) else { return }
        dlog(String(format: "READER render %@ page %d: %dx%d px in %.1f ms", kind, i + 1, Int(image.width), Int(image.height), ms))
        switch kind {
        case "base": base[i] = (image, scale)
        case "thumb": thumbs[i] = image
        default:
            guard let region else { return }
            let n = nodes[i]
            n.detail.frame = region
            n.detail.contents = image
            n.detail.isHidden = false
            n.detailScale = scale; n.detailRegion = region
        }
    }
}

/// A layer delegate that turns off every implicit animation: the Reader's layers move exactly where the step puts
/// them, in the frame's own commit.
final class NoActions: NSObject, CALayerDelegate {
    static let shared = NoActions()
    func action(for layer: CALayer, forKey event: String) -> CAAction? { NSNull() }
}
