import SwiftUI

struct InstrumentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        DemoContainer {
            ZStack {
                Color(red: 0.012, green: 0.014, blue: 0.03)
                TimelineView(.animation) { tl in
                    Canvas { ctx, size in
                        _ = tl.date  // redraw every frame: the canvas reads per-frame model state
                        let demo = model.instrument
                        MainActor.assumeIsolated { InstrumentDrawing.draw(ctx, size: size, demo: demo) }  // Canvas draws on the main thread
                    }
                }
            }
        } chrome: {
            DemoHeader(screen: .instrument, subtitle: "Height is pitch · close thumb and index to play · palm up for mode, scale and sound") {
                Button { model.instrument.perform(InstrumentDemo.modeItem) } label: { Label("Mode", systemImage: "pianokeys") }
                Button { model.instrument.perform(InstrumentDemo.scaleItem) } label: { Label("Scale", systemImage: "music.note.list") }
                Button { model.instrument.perform(InstrumentDemo.soundItem) } label: { Label("Sound", systemImage: "waveform") }
            }
        }
        .onAppear { model.instrument.attachAudio() }
        .onDisappear { model.instrument.detachAudio() }
    }
}

@MainActor
enum InstrumentDrawing {
    static let pitchColor = Color(red: 0.42, green: 0.86, blue: 1.0)
    static let secondColor = Color(red: 1.0, green: 0.62, blue: 0.38)

    static func laneY(_ position: Double, count n: Int, size: CGSize) -> CGFloat {
        let top = size.height * 0.2, bottom = size.height * 0.86
        return bottom - CGFloat(position / Double(max(n - 1, 1))) * (bottom - top)
    }

    static func draw(_ ctx: GraphicsContext, size: CGSize, demo: InstrumentDemo) {
        let notes = demo.lanes
        let n = notes.count
        let left: CGFloat = 70, right = size.width - 40
        // soft vertical glow behind the lanes
        ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .radialGradient(
            Gradient(colors: [Color(red: 0.08, green: 0.1, blue: 0.24).opacity(0.55), .clear]),
            center: CGPoint(x: size.width * 0.5, y: size.height * 0.55), startRadius: 10, endRadius: size.width * 0.7))

        // which lanes are lit, and how much
        var lit = [Double](repeating: 0, count: n)
        var litColor = [Color](repeating: pitchColor, count: n)
        for h in demo.shown where h.role != .brightness {
            if let l = h.lane, l < n { lit[l] = max(lit[l], 0.35 + 0.65 * h.gain); litColor[l] = h.role == .second ? secondColor : pitchColor }
        }
        // lanes
        for i in 0..<n {
            let y = laneY(Double(i), count: n, size: size)
            let root = notes[i] % 12 == notes[0] % 12
            var line = Path(); line.move(to: CGPoint(x: left, y: y)); line.addLine(to: CGPoint(x: right, y: y))
            ctx.stroke(line, with: .color(.white.opacity(root ? 0.13 : 0.07)), lineWidth: root ? 1.2 : 0.8)
            if lit[i] > 0 {
                var glow = ctx
                glow.addFilter(.blur(radius: 9))
                glow.stroke(line, with: .color(litColor[i].opacity(0.55 * lit[i])), lineWidth: 7)
                ctx.stroke(line, with: .linearGradient(Gradient(colors: [litColor[i].opacity(0.0), litColor[i].opacity(0.9 * lit[i]), litColor[i].opacity(0.0)]),
                                                        startPoint: CGPoint(x: left, y: y), endPoint: CGPoint(x: right, y: y)), lineWidth: 1.6)
            }
            ctx.draw(Text(InstrumentDemo.noteName(notes[i])).font(.system(size: 11, weight: root ? .semibold : .medium, design: .rounded))
                        .foregroundColor(.white.opacity(lit[i] > 0 ? 0.9 : (root ? 0.42 : 0.28))),
                     at: CGPoint(x: left - 26, y: y))
        }
        // ripples: an ellipse opening along the lane
        for r in demo.ripples {
            let k = (demo.time - r.t0) / 0.9
            let y = laneY(r.lane, count: n, size: size)
            let x = min(max(r.x * size.width, left), right)
            let rx = CGFloat(14 + 150 * k), ry = CGFloat(6 + 26 * k)
            ctx.stroke(Path(ellipseIn: CGRect(x: x - rx, y: y - ry, width: 2 * rx, height: 2 * ry)),
                       with: .color(pitchColor.opacity((1 - k) * (1 - k) * 0.8 * (0.4 + 0.6 * r.k))), lineWidth: CGFloat(2 * (1 - k) + 0.5))
        }
        // hands
        for h in demo.shown {
            let x = min(max(h.x * size.width, left), right)
            switch h.role {
            case .brightness:
                // the bar on the right: second hand's height is brightness
                let top = laneY(Double(n - 1), count: n, size: size), bottom = laneY(0, count: n, size: size)
                let bx = size.width - 18
                var rail = Path(); rail.move(to: CGPoint(x: bx, y: top)); rail.addLine(to: CGPoint(x: bx, y: bottom))
                ctx.stroke(rail, with: .color(.white.opacity(0.12)), style: StrokeStyle(lineWidth: 4, lineCap: .round))
                let fy = bottom - CGFloat(demo.brightness) * (bottom - top)
                var fill = Path(); fill.move(to: CGPoint(x: bx, y: bottom)); fill.addLine(to: CGPoint(x: bx, y: fy))
                ctx.stroke(fill, with: .color(secondColor.opacity(0.9)), style: StrokeStyle(lineWidth: 4, lineCap: .round))
                ctx.draw(Text("brightness").font(.system(size: 10, weight: .medium, design: .rounded)).foregroundColor(secondColor.opacity(0.8)),
                         at: CGPoint(x: bx - 34, y: top - 14))
                // the hand itself, small
                let y = laneY(h.position, count: n, size: size)
                ctx.fill(Path(ellipseIn: CGRect(x: x - 5, y: y - 5, width: 10, height: 10)), with: .color(secondColor.opacity(0.8)))
            case .pitch, .second:
                let color = h.role == .second ? secondColor : pitchColor
                // the marker's spring is exact and settles without overshoot; the clamp only keeps a bad value on screen
                let y = laneY(h.shownLane.isFinite ? min(max(h.shownLane, -0.5), Double(n) - 0.5) : h.position, count: n, size: size)
                // where the hand really is between the lanes: a tick on the left rail
                let ry = laneY(h.position, count: n, size: size)
                var tick = Path(); tick.move(to: CGPoint(x: left - 8, y: ry)); tick.addLine(to: CGPoint(x: left + 6, y: ry))
                ctx.stroke(tick, with: .color(color.opacity(0.75)), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                let r = CGFloat(7 + 15 * h.gain)
                var glow = ctx
                glow.addFilter(.blur(radius: 12))
                glow.fill(Path(ellipseIn: CGRect(x: x - r * 2, y: y - r * 2, width: r * 4, height: r * 4)), with: .color(color.opacity(0.25 + 0.5 * h.gain)))
                ctx.fill(Path(ellipseIn: CGRect(x: x - r * 0.5, y: y - r * 0.5, width: r, height: r)), with: .color(.white.opacity(0.95)))
                ctx.stroke(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)), with: .color(color.opacity(0.9)), lineWidth: 1.5)
            }
        }
        // read-outs (small, bottom left) and the current settings (bottom, after them)
        var lines: [String] = []
        for h in demo.shown where h.role != .brightness {
            let name = InstrumentDemo.noteName(demo.nearestMidi(h.freq))
            if demo.mode == .theremin {
                lines.append(String(format: "%@  %4.0f Hz  vol %3.0f%%", name, h.freq, h.gain / Double(InstrumentDemo.thereminLevel) * 100))
            } else {
                lines.append(String(format: "%@  %4.0f Hz%@", name, h.freq, h.pinching ? "  ·  pinched" : ""))
            }
        }
        let settings = "\(demo.mode == .theremin ? "Theremin" : "Pluck") · \(demo.scale.title) · \(demo.timbre.title)"
        ctx.draw(Text(settings).font(.system(size: 11, weight: .semibold, design: .rounded)).foregroundColor(.white.opacity(0.45)),
                 at: CGPoint(x: left - 26, y: size.height - 26), anchor: .leading)
        for (i, l) in lines.enumerated() {
            ctx.draw(Text(l).font(.system(size: 12, weight: .medium, design: .monospaced)).foregroundColor(.white.opacity(0.75)),
                     at: CGPoint(x: left - 26, y: size.height - 46 - CGFloat(i) * 18), anchor: .leading)
        }
        if demo.shown.isEmpty {
            let hint = demo.mode == .theremin
                ? "Raise or lower your hand to choose the note · close thumb and index to play"
                : "Pinch to pluck the note at your hand's height · move pinched across the lanes to strum"
            ctx.draw(Text(hint).font(.system(size: 15, weight: .medium, design: .rounded)).foregroundColor(.white.opacity(0.4)),
                     at: CGPoint(x: size.width / 2, y: size.height * 0.53))
        }
    }
}
