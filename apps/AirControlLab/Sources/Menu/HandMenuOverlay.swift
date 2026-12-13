import AppKit
import SwiftUI

/// The pointer is suspended while the ring is open. Keep the return action visible over the
/// app the hand is using without taking focus or intercepting the user's mouse.
@MainActor final class DesktopHandMenu {
    private var panel: NSPanel?

    func update(_ menu: HandMenu, display: CGRect?) {
        guard let display, menu.isVisible else {
            if panel?.isVisible == true { panel?.orderOut(nil) }
            return
        }
        if panel == nil {
            let p = NSPanel(contentRect: display, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.ignoresMouseEvents = true
            p.hidesOnDeactivate = false
            p.animationBehavior = .none
            p.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.assistiveTechHighWindow)))
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            let host = NSHostingView(rootView: HandMenuOverlay(menu: menu))
            host.sizingOptions = []
            p.contentView = host
            panel = p
        }
        guard let panel else { return }
        if panel.frame != display { panel.setFrame(display, display: false) }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }
}

/// Drawn above the visible demo, across the whole canvas. Mounted always; while the menu is hidden it is an empty
/// view (no timeline). While visible, a display-rate timeline redraws it from `menu.visual`, which `HandMenu.update`
/// advances once per frame; there are no implicit animations. The overlay can draw the state of the previous update
/// (the timeline and the frame tick are not ordered); its latency is not measured.
struct HandMenuOverlay: View {
    let menu: HandMenu

    var body: some View {
        if menu.isVisible {
            TimelineView(.animation) { _ in
                MenuFrame(v: menu.visual)
            }
            .transaction { $0.animation = nil }
        }
    }
}

private struct MenuFrame: View {
    let v: MenuVisual

    var open: Double { min(max(v.open, 0), 1.2) }

    var body: some View {
        ZStack(alignment: .topLeading) {
            // focus pool: a soft darkening around the ring pulls the eye in and lifts the glass off busy content
            RadialGradient(colors: [Color.black.opacity(0.42), Color.black.opacity(0.18), .clear], center: .center,
                           startRadius: 0, endRadius: v.ringRadius * 2.3)
                .frame(width: v.ringRadius * 4.6, height: v.ringRadius * 4.6)
                .position(v.centre)
                .opacity(min(open, 1))
            Canvas { ctx, _ in drawGuides(ctx) }
            closeDisc
            ForEach(Array(v.items.enumerated()), id: \.offset) { i, item in
                MenuBubble(item: item, confirm: i == v.confirmIndex ? v.confirm : 0, size: v.itemSize)
                    .position(item.pos)
            }
            ForEach(Array(v.items.enumerated()), id: \.offset) { _, item in
                label(item)
            }
            // the pointer that is on the menu: this overlay covers the canvas's own pointers
            Canvas { ctx, _ in drawHand(ctx) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .environment(\.colorScheme, .dark)
        .allowsHitTesting(false)
    }

    /// Track ring, the focused choice's sector, and the ripple from the choice made.
    private func drawGuides(_ ctx: GraphicsContext) {
        let c = v.centre
        let o = min(open, 1)
        let r = v.ringRadius * CGFloat(0.55 + 0.45 * o)
        // track
        ctx.stroke(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)),
                   with: .color(.white.opacity(0.09 * o)), lineWidth: 1)
        // focus sector: a glowing arc on the track, centred on the focused choice
        if v.sectorStrength > 0.01 {
            let s = v.sectorStrength
            let half = v.sectorWidth * 0.42
            var arc = Path()
            arc.addArc(center: c, radius: r, startAngle: .radians(v.sectorAngle - half), endAngle: .radians(v.sectorAngle + half), clockwise: false)
            var glow = ctx
            glow.addFilter(.blur(radius: 7))
            glow.stroke(arc, with: .color(Color(red: 0.62, green: 0.8, blue: 1).opacity(0.55 * s)), style: StrokeStyle(lineWidth: 7, lineCap: .round))
            let grad = Gradient(stops: [.init(color: .white.opacity(0), location: 0), .init(color: .white.opacity(0.85 * s), location: 0.5),
                                        .init(color: .white.opacity(0), location: 1)])
            let a0 = CGPoint(x: c.x + r * cos(v.sectorAngle - half), y: c.y + r * sin(v.sectorAngle - half))
            let a1 = CGPoint(x: c.x + r * cos(v.sectorAngle + half), y: c.y + r * sin(v.sectorAngle + half))
            ctx.stroke(arc, with: .linearGradient(grad, startPoint: a0, endPoint: a1), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
        }
        // ripple from the choice made
        if let ci = v.confirmIndex, ci < v.items.count, v.confirm > 0.01 {
            let p = v.items[ci].pos
            let k = min(max(v.confirm, 0), 1)
            let rr = v.itemSize / 2 * CGFloat(1 + 0.9 * k)
            ctx.stroke(Path(ellipseIn: CGRect(x: p.x - rr, y: p.y - rr, width: 2 * rr, height: 2 * rr)),
                       with: .color(.white.opacity(0.75 * (1 - k))), lineWidth: CGFloat(2.5 * (1 - k) + 0.5))
        }
    }

    /// The pointer that is on the menu: a bright dot with a halo.
    private func drawHand(_ ctx: GraphicsContext) {
        let k = v.handStrength, h = v.hand
        guard k > 0.01 else { return }
        var halo = ctx
        halo.addFilter(.blur(radius: 6))
        halo.fill(Path(ellipseIn: CGRect(x: h.x - 11, y: h.y - 11, width: 22, height: 22)), with: .color(Color(red: 0.7, green: 0.85, blue: 1).opacity(0.55 * k)))
        ctx.fill(Path(ellipseIn: CGRect(x: h.x - 4.5, y: h.y - 4.5, width: 9, height: 9)), with: .color(.white.opacity(0.95 * k)))
    }

    /// The middle of the ring: Close, a target like the choices (a pinch on it closes the menu).
    private var closeDisc: some View {
        let o = min(open, 1), f = min(max(v.closeFocus, 0), 1)
        return ZStack {
            Circle().fill(.ultraThinMaterial)
            Circle().fill(Color.white.opacity(0.06 + 0.2 * f))
            Circle().strokeBorder(Color.white.opacity(0.2 + 0.6 * f), lineWidth: 1 + 1.5 * f)
            VStack(spacing: 2) {
                Image(systemName: "xmark").font(.system(size: v.closeSize * 0.26, weight: .bold))
                Text("Close").font(.system(size: 10.5, weight: .semibold, design: .rounded))
            }
            .foregroundStyle(.white.opacity(0.7 + 0.3 * f))
        }
        .frame(width: v.closeSize, height: v.closeSize)
        .scaleEffect((0.4 + 0.6 * o) * (1 + 0.12 * f))
        .opacity(o * (1 - 0.6 * v.confirm))
        .position(v.centre)
    }

    /// The focused choice's name, larger, under it: one label per item at a fixed place, cross-faded by the
    /// focus, so nothing re-lays out while the pointer moves.
    @ViewBuilder private func label(_ item: ItemVisual) -> some View {
        let f = min(max(item.focus, 0), 1)
        if f > 0.01 {
            let dy = v.itemSize / 2 * CGFloat(item.scale) + 20
            Text(item.item.title)
                .font(.system(size: 14, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(0.95))
                .padding(.horizontal, 11).padding(.vertical, 5)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(0.16), lineWidth: 0.6))
                .fixedSize()
                .scaleEffect(0.92 + 0.08 * f)
                .opacity(f * item.alpha)
                .position(x: item.pos.x, y: item.pos.y + dy - CGFloat(4 * (1 - f)))
        }
    }
}

/// A glass button with its symbol and name: material disc, specular rim, a soft glow and brighter fill when focused.
private struct MenuBubble: View {
    let item: ItemVisual
    let confirm: Double
    let size: CGFloat

    var body: some View {
        let f = min(max(item.focus, 0), 1)
        let flash = confirm > 0 ? max(0, 1 - confirm) * min(confirm * 6, 1) : 0
        let mac = item.item == AppModel.controlMacItem || item.item == AppModel.returnToAppItem
        ZStack {
            // glow behind
            Circle()
                .fill(Color(red: 0.6, green: 0.78, blue: 1))
                .frame(width: size * 1.25, height: size * 1.25)
                .blur(radius: 16)
                .opacity(0.5 * f + 0.4 * flash)
            Circle().fill(.ultraThinMaterial)
            Circle().fill(mac ? Color.teal.opacity(0.56 + 0.24 * f) : Color.white.opacity(0.05 + 0.17 * f + 0.45 * flash))
            Circle().strokeBorder(LinearGradient(colors: [.white.opacity(0.5 + 0.4 * f), .white.opacity(0.06 + 0.2 * f)],
                                                 startPoint: .top, endPoint: .bottom), lineWidth: 0.9 + 1.2 * f)
            VStack(spacing: 2) {
                Image(systemName: item.item.symbol)
                    .font(.system(size: size * 0.3, weight: .medium))
                    .symbolRenderingMode(.hierarchical)
                Text(item.item.title)
                    .font(.system(size: 10, weight: .semibold, design: .rounded)).lineLimit(1).minimumScaleFactor(0.7)
            }
            .foregroundStyle(.white.opacity(0.75 + 0.25 * f))
            .padding(.horizontal, 6)
        }
        .frame(width: size, height: size)
        .compositingGroup()
        .shadow(color: .black.opacity(0.35), radius: 10, y: 5)
        .scaleEffect(item.scale)
        .opacity(item.alpha)
    }
}
