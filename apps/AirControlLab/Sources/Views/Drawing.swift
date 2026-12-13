import ACInteraction
import ACWire
import SwiftUI

enum Theme {
    static let bg = Color(red: 0.035, green: 0.04, blue: 0.06)
    static let panel = Color.white.opacity(0.06)
    static let stroke = Color.white.opacity(0.1)
    static let right = Color(red: 0.25, green: 0.85, blue: 1.0)
    static let left = Color(red: 1.0, green: 0.55, blue: 0.3)
    static let mouse = Color(red: 0.75, green: 0.6, blue: 1.0)
    static let pinch = Color(red: 0.4, green: 1.0, blue: 0.55)
    static let accent = Color(red: 0.45, green: 0.6, blue: 1.0)

    static func hand(right: Bool, mouse: Bool = false) -> Color { mouse ? Self.mouse : (right ? Self.right : Self.left) }

    static var backdrop: some View {
        ZStack {
            Theme.bg
            RadialGradient(colors: [Color(red: 0.12, green: 0.14, blue: 0.3).opacity(0.55), .clear], center: .init(x: 0.3, y: 0.2),
                           startRadius: 10, endRadius: 900)
            RadialGradient(colors: [Color(red: 0.35, green: 0.1, blue: 0.3).opacity(0.35), .clear], center: .init(x: 0.85, y: 0.9),
                           startRadius: 10, endRadius: 800)
        }
    }
}

enum HandDrawing {
    static let bones: [(Int, Int)] = [
        (0, 1), (1, 2), (2, 3), (3, 4), (0, 5), (5, 6), (6, 7), (7, 8), (5, 9), (9, 10), (10, 11), (11, 12),
        (9, 13), (13, 14), (14, 15), (15, 16), (13, 17), (0, 17), (17, 18), (18, 19), (19, 20),
    ]

    /// Draws the 21-point skeleton; `map` takes a normalised image point to view coordinates.
    static func skeleton(_ ctx: GraphicsContext, hand: WireHand, color: Color, scale: CGFloat = 1, pinching: Bool = false,
                         map: (SIMD2<Double>) -> CGPoint) {
        let pts = (0..<21).map { i in map(SIMD2(Double(hand.landmarks[3 * i]), Double(hand.landmarks[3 * i + 1]))) }
        var path = Path()
        for (a, b) in bones { path.move(to: pts[a]); path.addLine(to: pts[b]) }
        // palm fill
        var palm = Path()
        palm.addLines([pts[0], pts[5], pts[9], pts[13], pts[17]]); palm.closeSubpath()
        ctx.fill(palm, with: .color(color.opacity(0.10)))
        var glow = ctx
        glow.addFilter(.blur(radius: 6 * scale))
        glow.stroke(path, with: .color(color.opacity(0.6)), style: StrokeStyle(lineWidth: 6 * scale, lineCap: .round))
        ctx.stroke(path, with: .color(color.opacity(0.95)), style: StrokeStyle(lineWidth: 2.4 * scale, lineCap: .round, lineJoin: .round))
        for (i, p) in pts.enumerated() {
            let tip = i == 4 || i == 8
            let r: CGFloat = (tip ? 6.5 : (i % 4 == 0 ? 4 : 3.2)) * scale
            let rect = CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)
            ctx.fill(Path(ellipseIn: rect), with: .color(tip ? .white : color))
            if tip {
                ctx.stroke(Path(ellipseIn: rect.insetBy(dx: -2.5 * scale, dy: -2.5 * scale)),
                           with: .color((pinching ? Theme.pinch : color).opacity(0.9)), lineWidth: 2 * scale)
            }
        }
        // thumb-index line: the pinch the trigger measures
        var ti = Path(); ti.move(to: pts[4]); ti.addLine(to: pts[8])
        ctx.stroke(ti, with: .color((pinching ? Theme.pinch : Color.white).opacity(pinching ? 0.95 : 0.35)),
                   style: StrokeStyle(lineWidth: (pinching ? 3 : 1.5) * scale, dash: pinching ? [] : [4 * scale, 4 * scale]))
    }

    /// Cursor marker for one pointer in a demo: a ring that fills while pinching.
    static func pointer(_ ctx: GraphicsContext, _ p: Pointer, size: CGSize, time: Double) {
        let c = p.px(size)
        let color = Theme.hand(right: p.isRight, mouse: p.isMouse)
        let r: CGFloat = p.isPinching ? 13 : 19
        let rect = CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)
        var g = ctx
        g.addFilter(.blur(radius: 10))
        g.fill(Path(ellipseIn: rect.insetBy(dx: -6, dy: -6)), with: .color(color.opacity(p.isPinching ? 0.55 : 0.25)))
        if p.isPinching { ctx.fill(Path(ellipseIn: rect), with: .color(color.opacity(0.85))) }
        ctx.stroke(Path(ellipseIn: rect), with: .color(color), lineWidth: 2.5)
        // aperture arc: how close to a pinch
        let closeness = Double(min(max((1.0 - p.aperture) / 0.7, 0), 1))
        var arc = Path()
        arc.addArc(center: c, radius: r + 6, startAngle: .degrees(-90), endAngle: .degrees(-90 + 360 * closeness), clockwise: false)
        ctx.stroke(arc, with: .color(.white.opacity(0.7)), style: StrokeStyle(lineWidth: 2, lineCap: .round))
        ctx.fill(Path(ellipseIn: CGRect(x: c.x - 2.5, y: c.y - 2.5, width: 5, height: 5)), with: .color(.white))
        let label = p.isMouse ? "mouse" : (p.isRight ? "R" : "L") + (p.isFist ? " ✊" : "")
        ctx.draw(Text(label).font(.system(size: 11, weight: .bold, design: .rounded)).foregroundColor(color),
                 at: CGPoint(x: c.x, y: c.y + r + 16))
        if !p.isMouse, !p.isPinching {
            let q = p.pinchPx(size)
            ctx.fill(Path(ellipseIn: CGRect(x: q.x - 3, y: q.y - 3, width: 6, height: 6)), with: .color(color.opacity(0.6)))
        }
    }

    /// Largest rect of `aspect` centred in `size`.
    static func fit(aspect: CGFloat, in size: CGSize) -> CGRect {
        guard aspect > 0, size.width > 0, size.height > 0 else { return CGRect(origin: .zero, size: size) }
        if size.width / size.height > aspect {
            let w = size.height * aspect
            return CGRect(x: (size.width - w) / 2, y: 0, width: w, height: size.height)
        }
        let h = size.width / aspect
        return CGRect(x: 0, y: (size.height - h) / 2, width: size.width, height: h)
    }
}

/// A frosted rounded panel.
struct Panel<Content: View>: View {
    var padding: CGFloat = 14
    @ViewBuilder var content: Content
    var body: some View {
        content
            .padding(padding)
            .background(.ultraThinMaterial.opacity(0.85), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.stroke))
    }
}
