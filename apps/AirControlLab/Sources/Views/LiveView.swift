import ACInteraction
import ACWire
import SwiftUI

/// The picture with the skeleton over it, per-hand pinch gauges and the statistics HUD.
struct LiveView: View {
    @Environment(AppModel.self) private var model
    @State private var flashes = FlashBook()

    var body: some View {
        HStack(spacing: 0) {
            ZStack {
                Theme.bg
                picture
                TimelineView(.animation) { tl in
                    Canvas { ctx, size in
                        _ = tl.date  // redraw every frame: the canvas reads per-frame model state
                        drawOverlay(ctx, size: size)
                    }
                }
                .allowsHitTesting(false)
                VStack {
                    HStack { StatsHUD(); Spacer() }
                    Spacer()
                }
                .padding(16)
            }
            .clipped()
            HandPanel(flashes: flashes)
                .frame(width: 300)
        }
    }

    private var imageAspect: CGFloat {
        if let p = model.snapshot?.packet, p.imageHeight > 0 { return CGFloat(p.imageWidth) / CGFloat(p.imageHeight) }
        return 16.0 / 9.0
    }

    @ViewBuilder private var picture: some View {
        switch model.sourceKind {
        case .replay:
            if model.replay.hasVideo { PlayerView(player: model.replay.player) } else { EmptyPicture(text: "No video in this take: skeleton only") }
        case .camera:
            CameraPreviewView(session: model.camera.session)
        case .network:
            if let img = model.network.preview {
                Image(decorative: img, scale: 1).resizable().aspectRatio(contentMode: .fit)
            } else {
                EmptyPicture(text: model.network.receiving ? "Receiving hands (no preview pictures)" : "Waiting for iPhone…")
            }
        }
    }

    private func drawOverlay(_ ctx: GraphicsContext, size: CGSize) {
        let rect = HandDrawing.fit(aspect: imageAspect, in: size)
        let snap = model.snapshot
        let fresh = hostNow() - (snap?.lastPacketHostTime ?? 0) < 0.5
        let hands = fresh ? (snap?.frame?.hands ?? []) : []
        func map(_ p: SIMD2<Double>) -> CGPoint { CGPoint(x: rect.minX + p.x * rect.width, y: rect.minY + p.y * rect.height) }
        // frame of the image
        ctx.stroke(Path(rect), with: .color(.white.opacity(0.08)), lineWidth: 1)
        // active area of the mapping, in image space (only meaningful when the picture is unflipped)
        for h in hands {
            let color = Theme.hand(right: h.isRight)
            flashes.note(h)
            HandDrawing.skeleton(ctx, hand: h.hand, color: color, pinching: h.isPinching, map: map)
            // filtered cursor (palm) and pinch point
            let c = map(h.cursor)
            ctx.stroke(Path(ellipseIn: CGRect(x: c.x - 16, y: c.y - 16, width: 32, height: 32)), with: .color(.white), lineWidth: 2)
            var cross = Path()
            cross.move(to: CGPoint(x: c.x - 24, y: c.y)); cross.addLine(to: CGPoint(x: c.x - 8, y: c.y))
            cross.move(to: CGPoint(x: c.x + 8, y: c.y)); cross.addLine(to: CGPoint(x: c.x + 24, y: c.y))
            cross.move(to: CGPoint(x: c.x, y: c.y - 24)); cross.addLine(to: CGPoint(x: c.x, y: c.y - 8))
            cross.move(to: CGPoint(x: c.x, y: c.y + 8)); cross.addLine(to: CGPoint(x: c.x, y: c.y + 24))
            ctx.stroke(cross, with: .color(.white.opacity(0.8)), lineWidth: 1.5)
            let pp = map(h.pinchPoint)
            let f = flashes.intensity(h.id)
            if f > 0 {
                let r = 20 + 50 * (1 - f)
                ctx.stroke(Path(ellipseIn: CGRect(x: pp.x - r, y: pp.y - r, width: 2 * r, height: 2 * r)),
                           with: .color(Theme.pinch.opacity(f)), lineWidth: 4)
            }
            ctx.fill(Path(ellipseIn: CGRect(x: pp.x - 5, y: pp.y - 5, width: 10, height: 10)),
                     with: .color(h.isPinching ? Theme.pinch : .white.opacity(0.6)))
            // label at the wrist
            let w = map(SIMD2(Double(h.hand.landmarks[0]), Double(h.hand.landmarks[1])))
            let text = "\(h.isRight ? "RIGHT" : "LEFT") #\(h.id)" + (h.isPinching ? " · PINCH" : "") + (h.isFist ? " · FIST" : "")
            let resolved = ctx.resolve(Text(text).font(.system(size: 12, weight: .heavy, design: .rounded)).foregroundColor(.black))
            let ts = resolved.measure(in: CGSize(width: 400, height: 40))
            let bg = CGRect(x: w.x - ts.width / 2 - 8, y: w.y + 18, width: ts.width + 16, height: ts.height + 6)
            ctx.fill(Path(roundedRect: bg, cornerRadius: bg.height / 2), with: .color(h.isPinching ? Theme.pinch : color))
            ctx.draw(resolved, at: CGPoint(x: bg.midX, y: bg.midY))
        }
        if let two = snap?.frame?.twoHand, fresh {
            let pins = hands.filter(\.isPinching)
            if pins.count == 2 {
                var l = Path(); l.move(to: map(pins[0].pinchPoint)); l.addLine(to: map(pins[1].pinchPoint))
                ctx.stroke(l, with: .color(Theme.pinch), style: StrokeStyle(lineWidth: 2, dash: [6, 5]))
                let m = map(two.midpoint)
                ctx.draw(Text(String(format: "%.2f  %.0f°", two.distance, two.angle * 180 / .pi))
                    .font(.system(size: 13, weight: .bold, design: .monospaced)).foregroundColor(Theme.pinch), at: CGPoint(x: m.x, y: m.y - 18))
            }
        }
    }
}

struct EmptyPicture: View {
    var text: String
    var body: some View {
        ZStack {
            Theme.backdrop
            VStack(spacing: 10) {
                Image(systemName: "hand.raised").font(.system(size: 42, weight: .thin)).foregroundStyle(.white.opacity(0.25))
                Text(text).font(.system(size: 15, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.45))
            }
        }
    }
}

/// Remembers when each hand's pinch began, for the flash animation.
@MainActor final class FlashBook {
    private var began: [Int: Double] = [:]
    private var pinching: [Int: Bool] = [:]
    func note(_ h: HandState) {
        if h.isPinching && !(pinching[h.id] ?? false) { began[h.id] = hostNow() }
        pinching[h.id] = h.isPinching
    }
    func intensity(_ id: Int) -> Double {
        guard let t = began[id] else { return 0 }
        return max(0, 1 - (hostNow() - t) / 0.45)
    }
}

/// Right-hand column: one card per hand with the aperture gauge.
struct HandPanel: View {
    @Environment(AppModel.self) private var model
    let flashes: FlashBook

    var body: some View {
        TimelineView(.animation) { _ in
            let snap = model.snapshot
            let fresh = hostNow() - (snap?.lastPacketHostTime ?? 0) < 0.5
            let hands = fresh ? (snap?.frame?.hands ?? []).filter { $0.pinch != .ended || $0.isPinching } : []
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("HANDS").font(.system(size: 11, weight: .bold, design: .rounded)).tracking(2).foregroundStyle(.secondary)
                    if hands.isEmpty {
                        Panel { Text("No hand in view").foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading) }
                    }
                    ForEach(hands) { h in HandCard(hand: h, flash: flashes.intensity(h.id)) }
                    if let two = snap?.frame?.twoHand, fresh {
                        Panel {
                            VStack(alignment: .leading, spacing: 6) {
                                Label("Two-hand gesture", systemImage: "hands.sparkles").font(.headline).foregroundStyle(Theme.pinch)
                                Text(String(format: "distance %.3f · angle %.0f°", two.distance, two.angle * 180 / .pi))
                                    .font(.system(.caption, design: .monospaced))
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    MappingInfo()
                }
                .padding(16)
            }
        }
        .background(Color.black.opacity(0.35))
    }
}

struct HandCard: View {
    let hand: HandState
    let flash: Double

    var body: some View {
        let color = Theme.hand(right: hand.isRight)
        Panel {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Circle().fill(color).frame(width: 10, height: 10)
                    Text(hand.isRight ? "Right hand" : "Left hand").font(.system(size: 15, weight: .semibold, design: .rounded))
                    Text("#\(hand.id)").foregroundStyle(.secondary).font(.caption.monospaced())
                    Spacer()
                    if hand.isFist {
                        Label("Fist", systemImage: "hand.raised.slash").font(.caption.bold()).foregroundStyle(.orange)
                    }
                    Text(hand.isPinching ? "PINCH" : "OPEN")
                        .font(.system(size: 11, weight: .heavy, design: .rounded))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(hand.isPinching ? Theme.pinch : Color.white.opacity(0.12), in: Capsule())
                        .foregroundStyle(hand.isPinching ? .black : .white)
                }
                ApertureGauge(aperture: Double(hand.aperture), pinching: hand.isPinching, flash: flash, color: color)
                    .frame(height: 34)
                HStack(spacing: 14) {
                    stat("aperture", String(format: "%.2f", hand.aperture))
                    stat("size", String(format: "%.2f", hand.size))
                    stat("fingers", "\(hand.extendedOuterFingers)/3")
                }
            }
        }
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Theme.pinch.opacity(flash), lineWidth: 3))
    }

    private func stat(_ k: String, _ v: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(k.uppercased()).font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
            Text(v).font(.system(size: 13, weight: .medium, design: .monospaced))
        }
    }
}

/// Aperture from 0 to 1.2 hand sizes, with the 0.30 enter and 0.70 leave thresholds marked.
struct ApertureGauge: View {
    var aperture: Double
    var pinching: Bool
    var flash: Double
    var color: Color
    static let maxValue = 1.2

    var body: some View {
        Canvas { ctx, size in
            let h: CGFloat = 12
            let y = size.height - h - 2
            let bar = CGRect(x: 0, y: y, width: size.width, height: h)
            ctx.fill(Path(roundedRect: bar, cornerRadius: h / 2), with: .color(.white.opacity(0.08)))
            // hysteresis band
            let x30 = size.width * 0.30 / Self.maxValue, x70 = size.width * 0.70 / Self.maxValue
            ctx.fill(Path(CGRect(x: x30, y: y, width: x70 - x30, height: h)), with: .color(.white.opacity(0.06)))
            let v = min(max(aperture, 0), Self.maxValue) / Self.maxValue
            let fill = CGRect(x: 0, y: y, width: max(h, size.width * v), height: h)
            ctx.fill(Path(roundedRect: fill, cornerRadius: h / 2),
                     with: .linearGradient(Gradient(colors: [pinching ? Theme.pinch : color, (pinching ? Theme.pinch : color).opacity(0.5)]),
                                           startPoint: CGPoint(x: 0, y: 0), endPoint: CGPoint(x: size.width, y: 0)))
            if flash > 0 {
                var g = ctx
                g.addFilter(.blur(radius: 8))
                g.fill(Path(roundedRect: fill, cornerRadius: h / 2), with: .color(Theme.pinch.opacity(flash)))
            }
            for (x, label) in [(x30, "0.30 enter"), (x70, "0.70 leave")] {
                var p = Path(); p.move(to: CGPoint(x: x, y: y - 4)); p.addLine(to: CGPoint(x: x, y: y + h + 2))
                ctx.stroke(p, with: .color(.white.opacity(0.8)), lineWidth: 1.5)
                ctx.draw(Text(label).font(.system(size: 9, weight: .semibold)).foregroundColor(.white.opacity(0.6)),
                         at: CGPoint(x: x, y: y - 10))
            }
        }
    }
}

struct StatsHUD: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { _ in
            let s = model.stats
            Panel(padding: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Image(systemName: model.sourceKind.symbol)
                        Text(model.sourceKind.title.uppercased()).tracking(1.5)
                    }
                    .font(.system(size: 10, weight: .bold, design: .rounded)).foregroundStyle(.secondary)
                    Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 2) {
                        row("packets/s", String(format: "%.0f", s.packetsPerSecond))
                        row("hands", "\(s.hands)")
                        row("loss", String(format: "%d (%.2f%%)", s.lostPackets, s.lossPercent))
                        if let d = s.deliveryMs { row("delivery", String(format: "%.1f ms", d)) }
                        if let c = s.cropMs { row("crop", String(format: "%.2f ms", c)) }
                        if let i = s.inferenceMs { row("inference", String(format: "%.2f ms", i)) }
                        if let p = s.processMs { row("process", String(format: "%.2f ms", p)) }
                        if let d = s.detectorRate { row("detector", String(format: "%.0f%% of frames", d * 100)) }
                        if model.sourceKind == .network {
                            row("senders", "\(s.senders)")
                            row("clock offset", s.clockOffsetMs.map { String(format: "%.3f ms", $0) } ?? "–")
                            row("round trip", s.roundTripMs.map { String(format: "%.2f ms", $0) } ?? "–")
                            row("age P50/P99", s.ageP50Ms.map { String(format: "%.1f / %.1f ms", $0, s.ageP99Ms ?? 0) } ?? "–")
                            row("previews/s", String(format: "%.1f", s.previewsPerSecond))
                        } else if model.sourceKind == .camera, let a = s.ageP50Ms {
                            row("age P50/P99", String(format: "%.1f / %.1f ms", a, s.ageP99Ms ?? 0))
                        }
                    }
                    .font(.system(size: 12, design: .monospaced))
                }
            }
            .fixedSize()
        }
    }

    private func row(_ k: String, _ v: String) -> some View {
        GridRow {
            Text(k).foregroundStyle(.secondary)
            Text(v).foregroundStyle(.white)
        }
    }
}

struct MappingInfo: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        let m = model.mapping
        Panel {
            VStack(alignment: .leading, spacing: 4) {
                Text("IMAGE → SCREEN").font(.system(size: 10, weight: .bold, design: .rounded)).tracking(1.5).foregroundStyle(.secondary)
                Text("flip x \(m.flipX ? "on" : "off") · flip y \(m.flipY ? "on" : "off") · swap \(m.swapXY ? "on" : "off")")
                Text(String(format: "active area x %.2f–%.2f, y %.2f–%.2f", m.areaX0, m.areaX1, m.areaY0, m.areaY1))
                Text("Change in the toolbar (slider icon).").foregroundStyle(.secondary)
            }
            .font(.caption)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
