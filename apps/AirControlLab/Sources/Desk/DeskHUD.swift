import AppKit
import QuartzCore
import SwiftUI

/// The small mark beside the Mac's pointer that says which gesture the Mac has understood (`DeskActivity`).
/// A ring that closes as the fingers close, a second arc while a pinch waits to become a drag, two arrows while
/// scrolling, a solid dot while the button is held, and a compass of the four desktop moves while a fist holds.
///
/// It is drawn in one transparent borderless panel the size of the display the pointer is on, and the mark is
/// a layer moved inside it: moving a layer costs about a tenth of moving a small window with the pointer, and
/// never stalls on the window server (measured: see the commit that added this file). The panel never takes the
/// keyboard, never activates the app, lets every click through, and shows on every Space, over full-screen apps
/// and over menus. Nothing runs between calls: layers change only when `show` is given something new, without
/// animation. `.none` hides the mark and leaves the empty panel where it is, because taking a window off screen
/// and back costs milliseconds now and then, and a hand comes and goes many times a minute.
@MainActor final class DeskHUD {
    private var panel: NSPanel?
    private let mark = Mark()
    private var shown = DeskActivity.none
    private var shownAt = CGPoint(x: CGFloat.nan, y: .nan)
    private var shownScreen = CGRect.null          // the display the panel covers, in CGEvent coordinates

    init() {}

    /// Called once per display frame (up to 120 Hz) by the driver with what the hand is doing and where the
    /// Mac's pointer is: global display coordinates as CGEvent gives them (origin at the top-left corner of
    /// the main display, y down). `.none` hides everything.
    func show(_ activity: DeskActivity, at pointer: CGPoint) {
        if activity == shown, pointer == shownAt || activity == .none { return }
        defer { shown = activity; shownAt = pointer }
        CATransaction.begin()
        CATransaction.setDisableActions(true)     // follow the pointer with no animation of our own
        defer { CATransaction.commit() }
        let displays = NSScreen.screens
        guard activity != .none, let primary = displays.first else { mark.layer.isHidden = true; return }
        let h = primary.frame.height
        let frames = displays.map { Self.cgRect(appKit: $0.frame, primaryHeight: h) }
        let screen = Self.screen(containing: pointer, among: frames) ?? frames[0]
        let parts = Self.layout(activity, at: pointer, on: screen)
        let box = parts.reduce(CGRect.null) { $0.union($1) }
        let p = panel ?? makePanel()
        var redraw = activity != shown
        if screen != shownScreen {                // the pointer went to another display (or this is the first call)
            p.setFrame(Self.appKitRect(cg: screen, primaryHeight: h), display: false)
            mark.scale = displays[frames.firstIndex(of: screen) ?? 0].backingScaleFactor
            shownScreen = screen
            redraw = true
        }
        if redraw { mark.draw(activity, parts: parts.map { $0.offsetBy(dx: -box.minX, dy: -box.minY) }) }
        // the panel's content is y up from the display's bottom-left corner
        mark.layer.frame = CGRect(x: box.minX - screen.minX, y: screen.maxY - box.maxY, width: box.width, height: box.height)
        mark.layer.isHidden = false
        if !p.isVisible { p.orderFrontRegardless() }
    }

    /// The hand is no longer on the Mac: the empty panel leaves the screen too (it comes back with `show`).
    func close() {
        guard let panel, panel.isVisible else { return }
        show(.none, at: shownAt)
        panel.orderOut(nil)
    }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        // above menus and full-screen apps: the level Apple gives assistive overlays
        p.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.assistiveTechHighWindow)))
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false                       // a shadow of a display-sized transparent window is waste
        p.ignoresMouseEvents = true
        p.hidesOnDeactivate = false               // panels hide when their app is not active, and ours never is
        p.becomesKeyOnlyIfNeeded = true
        p.animationBehavior = .none
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let host = NSView()
        host.wantsLayer = true
        host.layer?.addSublayer(mark.layer)
        p.contentView = host
        panel = p
        return p
    }
}

// MARK: - Geometry (pure, checked by `selfCheck`)

extension DeskHUD {
    /// Around the pointer's hot spot, in pointer-relative points (y down): the spot itself with a margin for
    /// what is pointed at, and the standard arrow cursor that hangs down and to the right of it.
    nonisolated static let keepOut = CGRect(x: -10, y: -10, width: 30, height: 36)
    nonisolated static let ringSize: CGFloat = 32
    nonisolated static var titleFont: NSFont { .systemFont(ofSize: 11, weight: .semibold) }
    /// The compass tiles all have one size, wide enough for the longest title line.
    nonisolated static let tileSize: CGSize = {
        let widest = DeskActivity.Direction.allCases.flatMap { twoLines($0.title).split(separator: "\n") }
            .map { NSAttributedString(string: String($0), attributes: [.font: titleFont]).size().width }.max() ?? 60
        return CGSize(width: max(64, ceil(widest) + 16), height: 62)
    }()

    /// Titles are two words; the compass shows them on two lines so the tiles stay narrow.
    nonisolated static func twoLines(_ title: String) -> String {
        guard let space = title.firstIndex(of: " ") else { return title }
        return title.replacingCharacters(in: space...space, with: "\n")
    }

    /// Where every drawn part goes, in global CGEvent coordinates (y down), for a pointer on `screen` (also in
    /// those coordinates). The ring states sit to the right of the arrow cursor, or to its left near the
    /// screen's right edge, and above its tip near the bottom edge. The compass is centred on the pointer with
    /// its middle left clear; near an edge part of it may fall off the screen rather than cover the pointer.
    nonisolated static func layout(_ activity: DeskActivity, at p: CGPoint, on screen: CGRect) -> [CGRect] {
        switch activity {
        case .none:
            return []
        case .grab:
            let t = tileSize, gap = keepOut.maxX + 2
            return DeskActivity.Direction.allCases.map { d -> CGRect in
                let c: CGPoint
                switch d {
                case .left: c = CGPoint(x: -gap - t.width / 2, y: 0)
                case .right: c = CGPoint(x: gap + t.width / 2, y: 0)
                case .up: c = CGPoint(x: 0, y: -(t.height + 6))       // clear of the left and right tiles
                case .down: c = CGPoint(x: 0, y: t.height + 6)
                }
                return CGRect(x: p.x + c.x - t.width / 2, y: p.y + c.y - t.height / 2, width: t.width, height: t.height)
            }
        default:
            let s = ringSize
            let right = p.x + keepOut.maxX + 2 + s <= screen.maxX
            let below = p.y + 6 + s <= screen.maxY
            let x = right ? p.x + keepOut.maxX + 2 : p.x + keepOut.minX - 2 - s
            let y = below ? p.y + 6 : p.y - 6 - s
            return [CGRect(x: x, y: y, width: s, height: s)]
        }
    }

    /// AppKit screen frame (origin bottom-left of the primary display, y up) to global CGEvent coordinates
    /// (origin top-left of the primary display, y down). The primary display is the one AppKit puts at (0, 0).
    nonisolated static func cgRect(appKit r: CGRect, primaryHeight h: CGFloat) -> CGRect {
        CGRect(x: r.minX, y: h - r.maxY, width: r.width, height: r.height)
    }

    /// The inverse: a rectangle in global CGEvent coordinates to an AppKit window frame.
    nonisolated static func appKitRect(cg r: CGRect, primaryHeight h: CGFloat) -> CGRect {
        CGRect(x: r.minX, y: h - r.maxY, width: r.width, height: r.height)
    }

    /// The display a pointer is on. Pixels run from min (included) to max (excluded) in CGEvent coordinates, so
    /// a pointer on a shared edge belongs to the display below or to the right, as it does on the real desk.
    nonisolated static func screen(containing p: CGPoint, among screens: [CGRect]) -> CGRect? {
        screens.first { p.x >= $0.minX && p.x < $0.maxX && p.y >= $0.minY && p.y < $0.maxY }
            ?? screens.min { distance(p, $0) < distance(p, $1) }        // just off every edge: the nearest one
    }

    private nonisolated static func distance(_ p: CGPoint, _ r: CGRect) -> CGFloat {
        hypot(max(r.minX - p.x, 0, p.x - r.maxX), max(r.minY - p.y, 0, p.y - r.maxY))
    }
}

// MARK: - Drawing

/// The layers of the mark, in their own box (plain layer coordinates, y up: an off-screen `render(in:)` ignores
/// a flipped geometry, so the sheet would not show what the window shows). `draw` sets one state; nothing animates.
@MainActor private final class Mark {
    let layer = CALayer()
    var scale: CGFloat = 2 { didSet { tiles.forEach { $0.title.contentsScale = scale } } }
    private let disc = CAShapeLayer(), track = CAShapeLayer(), arc = CAShapeLayer(), inner = CAShapeLayer()
    private let dot = CAShapeLayer(), arrows = CAShapeLayer()
    private let accent = NSColor(Theme.accent).cgColor, pinch = NSColor(Theme.pinch).cgColor
    private struct Tile { let box = CALayer(), icon = CALayer(), title = CATextLayer() }
    private let tiles = DeskActivity.Direction.allCases.map { _ in Tile() }

    init() {
        let s = DeskHUD.ringSize, c = CGPoint(x: s / 2, y: s / 2)
        func circle(_ r: CGFloat) -> CGPath {     // starts at the top and runs clockwise on screen (y up)
            let p = CGMutablePath()
            p.addArc(center: c, radius: r, startAngle: .pi / 2, endAngle: -1.5 * .pi, clockwise: true)
            return p
        }
        disc.path = circle(s / 2 - 0.5)
        for (l, r, w) in [(track, 11.5, 1.0), (arc, 11.5, 2.0), (inner, 7.0, 2.0)] as [(CAShapeLayer, CGFloat, CGFloat)] {
            l.path = circle(r); l.fillColor = nil; l.lineWidth = w; l.lineCap = .round
        }
        track.strokeColor = NSColor.white.cgColor
        arc.strokeColor = accent
        inner.strokeColor = pinch
        dot.path = CGPath(ellipseIn: CGRect(x: c.x - 6, y: c.y - 6, width: 12, height: 12), transform: nil)
        dot.fillColor = pinch
        dot.strokeColor = NSColor.white.withAlphaComponent(0.9).cgColor
        dot.lineWidth = 1
        arrows.fillColor = nil
        arrows.strokeColor = NSColor.white.cgColor
        arrows.lineWidth = 1.75
        arrows.lineCap = .round
        arrows.lineJoin = .round
        for l in [disc, track, arc, inner, dot, arrows] { l.frame = CGRect(x: 0, y: 0, width: s, height: s); layer.addSublayer(l) }
        for (t, d) in zip(tiles, DeskActivity.Direction.allCases) {
            t.box.cornerRadius = 12
            t.box.borderWidth = 1
            t.icon.contents = Self.symbol(d.symbol)
            t.icon.contentsGravity = .resizeAspect
            t.title.string = DeskHUD.twoLines(d.title)
            t.title.font = DeskHUD.titleFont
            t.title.fontSize = DeskHUD.titleFont.pointSize
            t.title.alignmentMode = .center
            t.title.foregroundColor = NSColor.white.cgColor
            t.title.contentsScale = scale
            let w = DeskHUD.tileSize.width, h = DeskHUD.tileSize.height
            t.icon.frame = CGRect(x: (w - 22) / 2, y: h - 26, width: 22, height: 18)     // symbol on top, title below
            t.title.frame = CGRect(x: 2, y: h - 57, width: w - 4, height: 28)
            t.box.addSublayer(t.icon)
            t.box.addSublayer(t.title)
            layer.addSublayer(t.box)
        }
    }

    /// One state, with `parts` (from `DeskHUD.layout`) relative to the box.
    func draw(_ a: DeskActivity, parts: [CGRect]) {
        var ring: CGFloat = 0, discAlpha: CGFloat = 0.5, trackAlpha: CGFloat = 0, sweep: CGFloat = 0, held: CGFloat = 0
        var showDot = false, arrowPath: CGPath?
        var chosen: DeskActivity.Direction??     // nil: no compass; .some(nil): all offered
        switch a {
        case .none: break
        case .ready(let closing):
            let k = CGFloat(min(max(closing, 0), 1))
            ring = 1; discAlpha = 0.15 + 0.35 * k; trackAlpha = 0.3 + 0.2 * k; sweep = k
        case .holding(let progress):
            ring = 1; sweep = 1; held = CGFloat(min(max(progress, 0), 1))
        case .scroll(let vertical):
            ring = 1; trackAlpha = 0.45
            arrowPath = Self.arrows(vertical: vertical)
        case .drag:
            ring = 1; trackAlpha = 0.45; showDot = true
        case .grab(let c):
            chosen = .some(c)
        }
        // parts come y down, as the pointer moves; the layers are y up, so each is mirrored inside the box
        let height = parts.reduce(0) { max($0, $1.maxY) }
        let up = parts.map { CGRect(x: $0.minX, y: height - $0.maxY, width: $0.width, height: $0.height) }
        let ringFrame = up.first ?? .zero
        for l in [disc, track, arc, inner, dot, arrows] { l.isHidden = ring == 0 || chosen != nil; l.frame.origin = ringFrame.origin }
        disc.fillColor = NSColor.black.withAlphaComponent(discAlpha).cgColor
        track.isHidden = track.isHidden || trackAlpha == 0
        track.opacity = Float(trackAlpha)
        arc.isHidden = arc.isHidden || sweep == 0
        arc.strokeEnd = sweep
        inner.isHidden = inner.isHidden || held == 0
        inner.strokeEnd = held
        dot.isHidden = dot.isHidden || !showDot
        arrows.isHidden = arrows.isHidden || arrowPath == nil
        arrows.path = arrowPath
        for (i, (t, d)) in zip(tiles, DeskActivity.Direction.allCases).enumerated() {
            guard let chosen, parts.indices.contains(i) else { t.box.isHidden = true; continue }
            let on = chosen == d
            t.box.isHidden = false
            t.box.frame = up[i]
            t.box.backgroundColor = on ? accent.copy(alpha: 0.9) : NSColor.black.withAlphaComponent(0.6).cgColor
            t.box.borderColor = NSColor.white.withAlphaComponent(on ? 0.7 : 0.25).cgColor
            t.box.opacity = chosen == nil || on ? 1 : 0.5
        }
    }

    /// Two small chevrons pointing apart, up and down or left and right, inside the ring.
    private static func arrows(vertical: Bool) -> CGPath {
        let p = CGMutablePath(), c = DeskHUD.ringSize / 2
        for s: CGFloat in [-1, 1] {
            let tip = c + s * 8.5, base = c + s * 3.5
            let pts = [CGPoint(x: c - 4.5, y: base), CGPoint(x: c, y: tip), CGPoint(x: c + 4.5, y: base)]
            p.addLines(between: vertical ? pts : pts.map { CGPoint(x: $0.y, y: $0.x) })
        }
        return p
    }

    /// A white SF Symbol, drawn once at three times its size so it stays sharp on any display.
    private static func symbol(_ name: String) -> CGImage? {
        let config = NSImage.SymbolConfiguration(pointSize: 16, weight: .medium).applying(.init(paletteColors: [.white]))
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config) else { return nil }
        let size = image.size, k: CGFloat = 3
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(ceil(size.width * k)), pixelsHigh: Int(ceil(size.height * k)),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: CGRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        return rep.cgImage
    }
}

// MARK: - Checks

extension DeskHUD {
    /// The coordinate arithmetic on a 1440x900 main display with a second 1920x1080 display placed to the right
    /// (lower), left (higher), above and below; and every state laid out beside a pointer anywhere on either
    /// display, near every edge and corner: nothing covers the hot spot or the arrow cursor, parts never overlap,
    /// ring states stay on the pointer's display, and the sizes are those asked for. Puts nothing on screen.
    nonisolated static func selfCheck() -> [String: Any] {
        var out: [String: Any] = [:]
        var ok = true
        func check(_ name: String, _ pass: Bool, _ seen: Any) { out[name] = ["pass": pass, "seen": "\(seen)"]; ok = ok && pass }
        let h: CGFloat = 900
        let main = CGRect(x: 0, y: 0, width: 1440, height: 900)
        // AppKit frames of the second display, and the CGEvent rectangles worked out by hand
        let seconds: [(String, CGRect, CGRect)] = [
            ("right", CGRect(x: 1440, y: -300, width: 1920, height: 1080), CGRect(x: 1440, y: 120, width: 1920, height: 1080)),
            ("left", CGRect(x: -1920, y: 0, width: 1920, height: 1080), CGRect(x: -1920, y: -180, width: 1920, height: 1080)),
            ("above", CGRect(x: -200, y: 900, width: 1920, height: 1080), CGRect(x: -200, y: -1080, width: 1920, height: 1080)),
            ("below", CGRect(x: 300, y: -1080, width: 1920, height: 1080), CGRect(x: 300, y: 900, width: 1920, height: 1080)),
        ]
        check("mainUnchanged", cgRect(appKit: main, primaryHeight: h) == main, cgRect(appKit: main, primaryHeight: h))
        for (name, appKit, cg) in seconds {
            let got = cgRect(appKit: appKit, primaryHeight: h)
            check("toCG_\(name)", got == cg, got)
            check("roundTrip_\(name)", appKitRect(cg: got, primaryHeight: h) == appKit, appKitRect(cg: got, primaryHeight: h))
        }
        // a 10x20 box 20 points below the top of the main display has its AppKit bottom 900 - 40 = 860 up
        let box = appKitRect(cg: CGRect(x: 5, y: 20, width: 10, height: 20), primaryHeight: h)
        check("boxToAppKit", box == CGRect(x: 5, y: 860, width: 10, height: 20), box)
        // which display a pointer is on, including exactly on a shared edge
        let screens = [main] + seconds.map(\.2)
        let picks: [(CGPoint, Int)] = [(CGPoint(x: 100, y: 899.5), 0), (CGPoint(x: 400, y: 900), 4), (CGPoint(x: 1439.9, y: 500), 0),
                                       (CGPoint(x: 1440, y: 500), 1), (CGPoint(x: -0.5, y: 10), 2), (CGPoint(x: 0, y: -0.5), 3),
                                       (CGPoint(x: 5000, y: 500), 1)]
        for (i, (p, want)) in picks.enumerated() {
            let got = screen(containing: p, among: screens)
            check("pick\(i)", got == screens[want], "\(p) -> \(got.map { "\($0)" } ?? "none")")
        }
        // every state beside pointers all over both displays
        let states: [DeskActivity] = [.ready(closing: 0), .ready(closing: 1), .holding(progress: 0.5), .scroll(vertical: true),
                                      .scroll(vertical: false), .drag, .grab(chosen: nil)] + DeskActivity.Direction.allCases.map { .grab(chosen: $0) }
        var placements = 0, worst = ""
        for s in screens {
            let xs = [s.minX, s.minX + 1, s.midX, s.maxX - 1, s.maxX - 0.01], ys = [s.minY, s.minY + 1, s.midY, s.maxY - 1, s.maxY - 0.01]
            for x in xs { for y in ys {
                let p = CGPoint(x: x, y: y)
                guard screen(containing: p, among: screens) == s else { continue }   // that spot belongs to another display
                for a in states {
                    let parts = layout(a, at: p, on: s)
                    placements += 1
                    let hot = keepOut.offsetBy(dx: p.x, dy: p.y)
                    var bad = parts.isEmpty ? "nothing drawn" : nil
                    if parts.contains(where: { $0.intersects(hot) }) { bad = "covers the pointer" }
                    for i in parts.indices { for j in parts.indices where i < j && parts[i].intersects(parts[j]) { bad = "parts overlap" } }
                    if case .grab = a {} else if !parts.allSatisfy({ s.contains($0) }) { bad = "off the display" }
                    if let bad, worst.isEmpty { worst = "\(a) at \(p) on \(s): \(bad)" }
                }
            } }
        }
        check("layouts", worst.isEmpty && placements > 300, worst.isEmpty ? "\(placements) placements clear" : worst)
        check("noneDrawsNothing", layout(.none, at: .zero, on: main).isEmpty, layout(.none, at: .zero, on: main).count)
        let compass = layout(.grab(chosen: nil), at: .zero, on: main).reduce(CGRect.null) { $0.union($1) }
        check("compassSize", (170...230).contains(compass.width) && (170...230).contains(compass.height), compass.size)
        check("ringSize", (28...36).contains(ringSize), ringSize)
        out["pass"] = ok
        return out
    }

    /// `AIRCONTROL_HUD_SHEET=<path.png>`: every state beside an arrow cursor, on mid-grey and on white, at 1x
    /// (top) and at 2x (below), drawn off screen into one PNG. Returns false if the file could not be written.
    static func renderSheet(to path: String) -> Bool {
        let cells: [(String, DeskActivity)] = [
            ("ready 0", .ready(closing: 0)), ("ready 0.5", .ready(closing: 0.5)), ("ready 1", .ready(closing: 1)),
            ("holding 0.3", .holding(progress: 0.3)), ("holding 0.8", .holding(progress: 0.8)), ("scroll vertical", .scroll(vertical: true)),
            ("scroll sideways", .scroll(vertical: false)), ("drag", .drag), ("grab", .grab(chosen: nil)), ("grab left", .grab(chosen: .left)),
            ("grab up", .grab(chosen: .up)),
        ]
        let cell = CGSize(width: 250, height: 250), pointer = CGPoint(x: 125, y: 118)
        let rows: [(CGFloat, CGColor)] = [(1, CGColor(gray: 0.5, alpha: 1)), (1, .white), (2, CGColor(gray: 0.5, alpha: 1)), (2, .white)]
        let width = Int(cell.width) * cells.count * 2, height = Int(rows.reduce(0) { $0 + cell.height * $1.0 })
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        ctx.setFillColor(CGColor(gray: 0.2, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let mark = Mark()
        let arrow = [(0, 0), (0, 16.5), (4, 12.6), (6.8, 19), (9.4, 17.9), (6.7, 11.6), (12, 11.6)].map { CGPoint(x: $0.0, y: $0.1) }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        var top: CGFloat = 0
        for (k, background) in rows {
            for (i, (label, a)) in cells.enumerated() {
                ctx.saveGState()
                ctx.translateBy(x: CGFloat(i) * cell.width * k, y: CGFloat(height) - top - cell.height * k)
                ctx.scaleBy(x: k, y: k)
                ctx.setFillColor(background)
                ctx.fill(CGRect(origin: .zero, size: cell).insetBy(dx: 1, dy: 1))
                (label as NSString).draw(at: CGPoint(x: 8, y: 6), withAttributes: [.font: NSFont.systemFont(ofSize: 10), .foregroundColor: NSColor.darkGray])
                let parts = layout(a, at: pointer, on: CGRect(origin: .zero, size: cell))
                let box = parts.reduce(CGRect.null) { $0.union($1) }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                mark.scale = k
                mark.draw(a, parts: parts.map { $0.offsetBy(dx: -box.minX, dy: -box.minY) })
                mark.layer.frame = CGRect(origin: .zero, size: box.size)
                CATransaction.commit()
                ctx.saveGState()
                ctx.translateBy(x: box.minX, y: cell.height - box.maxY)
                mark.layer.render(in: ctx)
                ctx.restoreGState()
                // a stand-in for the system arrow on top, its tip on the pointer, as the real one is over every window
                // (NSCursor.arrow's image draws nothing in a process without windows)
                ctx.addLines(between: arrow.map { CGPoint(x: pointer.x + $0.x, y: cell.height - pointer.y - $0.y) })
                ctx.closePath()
                ctx.setFillColor(.black)
                ctx.setStrokeColor(.white)
                ctx.setLineWidth(1.2)
                ctx.drawPath(using: .fillStroke)
                ctx.restoreGState()
            }
            top += cell.height * k
        }
        NSGraphicsContext.current = nil
        guard let image = ctx.makeImage(),
              let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, "public.png" as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest)
    }
}
