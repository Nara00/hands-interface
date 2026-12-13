import SceneKit
import SwiftUI

// MARK: - Drag board

struct BoardView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        DemoContainer {
            ZStack {
                Theme.backdrop
                TimelineView(.animation) { tl in
                    Canvas { ctx, size in
                        _ = tl.date  // redraw every frame: the canvas reads per-frame model state
                        drawDots(ctx, size)
                        for c in model.board.cards.sorted(by: { $0.z < $1.z }) { drawCard(ctx, c) }
                    }
                }
            }
        } chrome: {
            DemoHeader(screen: .board, subtitle: "Pinch to grab, raise your hand to lift, throw; two hands scale & rotate") {
                DemoToolbar(actions: model.board, reset: model.resetCurrentDemo)
            }
        }
    }

    private func drawDots(_ ctx: GraphicsContext, _ size: CGSize) {
        var p = Path()
        let step: CGFloat = 34
        var y: CGFloat = step / 2
        while y < size.height {
            var x: CGFloat = step / 2
            while x < size.width { p.addEllipse(in: CGRect(x: x - 1, y: y - 1, width: 2, height: 2)); x += step }
            y += step
        }
        ctx.fill(p, with: .color(.white.opacity(0.07)))
    }

    private func drawCard(_ ctx: GraphicsContext, _ c: BoardDemo.Card) {
        var g = ctx
        let lift = c.lift, hover = c.hover, up = c.elevation
        let s = c.scale * (1 + 0.05 * lift + 0.025 * hover + 0.22 * up)
        g.translateBy(x: c.center.x, y: c.center.y)
        g.rotate(by: .radians(c.rotation))
        g.scaleBy(x: s, y: s)
        let w = c.size.width, h = c.size.height
        let rect = CGRect(x: -w / 2, y: -h / 2, width: w, height: h)
        let corner: CGFloat = 18
        // shadow, deeper when lifted
        var sh = g
        // higher card: the shadow falls farther, softer and lighter
        let rise = max(lift + 1.6 * up, 0)
        sh.addFilter(.blur(radius: 10 + 18 * rise))
        sh.fill(Path(roundedRect: rect.offsetBy(dx: 6 + 14 * rise, dy: 10 + 22 * rise), cornerRadius: corner),
                with: .color(.black.opacity(max(0.2, 0.45 + 0.2 * lift - 0.12 * max(up, 0)))))
        // glow when hovered or held
        if hover + lift > 0.02 {
            var gl = g
            gl.addFilter(.blur(radius: 14))
            gl.stroke(Path(roundedRect: rect.insetBy(dx: -4, dy: -4), cornerRadius: corner + 4),
                      with: .color(Color(hue: c.hue, saturation: 0.6, brightness: 1).opacity(0.9 * max(hover, lift))), lineWidth: 8)
        }
        let path = Path(roundedRect: rect, cornerRadius: corner)
        var inner = g
        inner.clip(to: path)
        let c1 = Color(hue: c.hue, saturation: 0.7, brightness: 0.95), c2 = Color(hue: (c.hue + 0.12).truncatingRemainder(dividingBy: 1), saturation: 0.8, brightness: 0.6)
        switch c.style {
        case .note(let text):
            inner.fill(path, with: .color(Color(hue: c.hue, saturation: 0.45, brightness: 1)))
            inner.fill(Path(CGRect(x: -w / 2, y: -h / 2, width: w, height: 26)), with: .color(.black.opacity(0.08)))
            inner.draw(Text(text).font(.system(size: 21, weight: .bold, design: .rounded)).foregroundColor(.black.opacity(0.78)),
                       in: rect.insetBy(dx: 16, dy: 34))
        case .gradient:
            inner.fill(path, with: .linearGradient(Gradient(colors: [c1, c2]), startPoint: rect.origin, endPoint: CGPoint(x: rect.maxX, y: rect.maxY)))
            for i in 0..<5 {
                let r = CGFloat(20 + i * 22)
                inner.stroke(Path(ellipseIn: CGRect(x: rect.maxX - 40 - r, y: rect.minY + 30 - r, width: 2 * r, height: 2 * r)),
                             with: .color(.white.opacity(0.18)), lineWidth: 2)
            }
        case .rings:
            inner.fill(path, with: .color(Color(hue: c.hue, saturation: 0.5, brightness: 0.25)))
            for i in 0..<9 {
                let r = CGFloat(8 + i * 11)
                inner.stroke(Path(ellipseIn: CGRect(x: -r, y: -r, width: 2 * r, height: 2 * r)),
                             with: .color(Color(hue: (c.hue + Double(i) * 0.04).truncatingRemainder(dividingBy: 1), saturation: 0.8, brightness: 1).opacity(0.85)), lineWidth: 4)
            }
        case .waves:
            inner.fill(path, with: .linearGradient(Gradient(colors: [c2, .black]), startPoint: CGPoint(x: 0, y: rect.minY), endPoint: CGPoint(x: 0, y: rect.maxY)))
            for k in 0..<7 {
                var p = Path()
                for i in 0...40 {
                    let x = rect.minX + CGFloat(i) / 40 * w
                    let y = rect.minY + CGFloat(k + 1) * h / 8 + 9 * sin(CGFloat(i) * 0.4 + CGFloat(k))
                    i == 0 ? p.move(to: CGPoint(x: x, y: y)) : p.addLine(to: CGPoint(x: x, y: y))
                }
                inner.stroke(p, with: .color(c1.opacity(0.4 + 0.08 * Double(k))), lineWidth: 2.5)
            }
        case .landscape:
            inner.fill(path, with: .linearGradient(Gradient(colors: [Color(hue: c.hue, saturation: 0.6, brightness: 0.9), Color(hue: (c.hue + 0.08).truncatingRemainder(dividingBy: 1), saturation: 0.5, brightness: 1)]),
                                                   startPoint: CGPoint(x: 0, y: rect.minY), endPoint: CGPoint(x: 0, y: rect.maxY)))
            inner.fill(Path(ellipseIn: CGRect(x: rect.midX - 10, y: rect.minY + 24, width: 48, height: 48)), with: .color(.white.opacity(0.85)))
            for (k, dark) in [(0, 0.35), (1, 0.2)] {
                var m = Path()
                m.move(to: CGPoint(x: rect.minX, y: rect.maxY))
                for i in 0...10 {
                    let x = rect.minX + CGFloat(i) / 10 * w
                    let y = rect.maxY - h * (0.3 + 0.25 * CGFloat(k)) + CGFloat((i * 37 + k * 13) % 23) - (i % 2 == 0 ? 18 : 0)
                    m.addLine(to: CGPoint(x: x, y: y))
                }
                m.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY)); m.closeSubpath()
                inner.fill(m, with: .color(Color(hue: c.hue, saturation: 0.6, brightness: dark)))
            }
        case .grid:
            inner.fill(path, with: .color(Color(white: 0.1)))
            let n = 6
            for i in 0..<n { for j in 0..<4 {
                let cw = w / CGFloat(n), chh = h / 4
                let r = CGRect(x: rect.minX + CGFloat(i) * cw + 3, y: rect.minY + CGFloat(j) * chh + 3, width: cw - 6, height: chh - 6)
                inner.fill(Path(roundedRect: r, cornerRadius: 5), with: .color(Color(hue: (c.hue + Double(i + j) * 0.05).truncatingRemainder(dividingBy: 1), saturation: 0.7, brightness: 0.4 + 0.1 * Double((i * j) % 5))))
            } }
        case .bars:
            inner.fill(path, with: .color(Color(white: 0.96)))
            let vals: [CGFloat] = [0.3, 0.55, 0.42, 0.8, 0.65, 0.9, 0.5]
            for (i, v) in vals.enumerated() {
                let bw = (w - 40) / CGFloat(vals.count)
                let r = CGRect(x: rect.minX + 20 + CGFloat(i) * bw + 3, y: rect.maxY - 18 - (h - 50) * v, width: bw - 6, height: (h - 50) * v)
                inner.fill(Path(roundedRect: r, cornerRadius: 4), with: .color(Color(hue: c.hue, saturation: 0.7, brightness: 0.85)))
            }
        }
        g.stroke(path, with: .color(.white.opacity(0.25 + 0.5 * lift)), lineWidth: 1.5)
    }
}

/// Title, subtitle and actions at the top of a demo.
struct DemoHeader<Actions: View>: View {
    let screen: Screen
    /// Replaces the screen's stock subtitle when the demo's gestures changed.
    var subtitle: String? = nil
    @ViewBuilder var actions: Actions
    var body: some View {
        VStack {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(screen.title).font(.system(size: 26, weight: .bold, design: .rounded))
                    Text(subtitle ?? screen.subtitle).font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
                }
                Spacer()
                HStack { actions }.buttonStyle(.bordered).controlSize(.large)
            }
            Spacer()
        }
        .padding(20)
    }
}

// MARK: - 3D

struct ObjectView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        DemoContainer(showPointers: false) {
            ZStack {
                // window plane through ObjectDemo's look-at target
                SceneKitView(scene: model.object.scene, camera: model.object.camera,
                             windowPlane: .through(SIMD3(0, -0.15, 0))) { c in model.object.view = c; model.object.imageMapping = model.mapping }
                    .onChange(of: model.mapping) { _, m in model.object.imageMapping = m }
            }
        } chrome: {
            ZStack {
                DemoHeader(screen: .object, subtitle: "Pinch to grab and move in 3D, turn your hand to turn it, two hands to scale · ← → to switch") {
                    DemoToolbar(actions: model.object, reset: model.resetCurrentDemo)
                }
                // arrow keys switch objects (buttons with no size: shortcuts only)
                ZStack {
                    Button("") { model.object.show(model.object.index - 1) }.keyboardShortcut(.leftArrow, modifiers: [])
                    Button("") { model.object.show(model.object.index + 1) }.keyboardShortcut(.rightArrow, modifiers: [])
                }
                .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
                GalleryCaption(object: model.object)
            }
        }
    }
}

/// Name and position of the current gallery object, bottom centre; fades between names.
struct GalleryCaption: View {
    let object: ObjectDemo
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.1)) { _ in
            VStack {
                Spacer()
                HStack(spacing: 14) {
                    Button { object.show(object.index - 1) } label: { Image(systemName: "chevron.left") }
                    VStack(spacing: 2) {
                        Text(object.currentName).font(.system(size: 17, weight: .semibold, design: .rounded))
                            .id(object.index).transition(.opacity.combined(with: .scale(scale: 0.92)))
                        HStack(spacing: 5) {
                            ForEach(object.items.indices, id: \.self) { i in
                                Circle().fill(.white.opacity(i == object.index ? 0.9 : 0.25)).frame(width: 5, height: 5)
                            }
                        }
                    }
                    .frame(minWidth: 150)
                    Button { object.show(object.index + 1) } label: { Image(systemName: "chevron.right") }
                }
                .buttonStyle(.plain)
                .font(.system(size: 15, weight: .semibold))
                .padding(.horizontal, 18).padding(.vertical, 10)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(Theme.stroke))
                .animation(.easeOut(duration: 0.25), value: object.index)
                .padding(.bottom, 22)
            }
        }
    }
}

struct PhysicsView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        DemoContainer(showPointers: false) {
            ZStack {
                // window plane at the room's open front face: the room is a box behind the glass
                SceneKitView(scene: model.physics.scene, camera: model.physics.camera,
                             windowPlane: .worldZ(PhysicsDemo.roomFront)) { c in model.physics.view = c; model.physics.imageMapping = model.mapping }
                    .onChange(of: model.mapping) { _, m in model.physics.imageMapping = m }
            }
        } chrome: {
            ZStack {
                DemoHeader(screen: .physics, subtitle: "Pinch near a ball (or anywhere: it comes to you), throw it at the pins") {
                    DemoToolbar(actions: model.physics, reset: model.resetCurrentDemo)
                }
                TimelineView(.periodic(from: .now, by: 0.2)) { _ in
                    let p = model.physics
                    VStack {
                        Spacer()
                        HStack(spacing: 18) {
                            stat("THROWS", "\(p.throwsCount)")
                            stat("PINS DOWN", "\(p.pinsDown)/\(p.pinCount)")
                            stat("BLOCKS MOVED", "\(p.blocksDown)/\(p.blockCount)")
                            if !p.gravityOn { Label("Zero g", systemImage: "moon.stars").font(.caption.bold()).foregroundStyle(Theme.accent) }
                            if p.slowMotion { Label("Slow motion", systemImage: "tortoise").font(.caption.bold()).foregroundStyle(Theme.pinch) }
                        }
                        .padding(.horizontal, 18).padding(.vertical, 9)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.bottom, 22)
                    }
                    .allowsHitTesting(false)
                }
            }
        }
    }

    private func stat(_ k: String, _ v: String) -> some View {
        VStack(spacing: 1) {
            Text(k).font(.system(size: 9, weight: .bold)).tracking(1.2).foregroundStyle(.secondary)
            Text(v).font(.system(size: 16, weight: .semibold, design: .rounded)).monospacedDigit()
        }
    }
}

/// The demo's own choices (the same ones the palm-up menu offers) and Reset (also the R key).
struct DemoToolbar: View {
    let actions: DemoActions
    let reset: () -> Void
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { _ in
            HStack(spacing: 8) {
                ForEach(actions.menuItems) { item in
                    Button { actions.perform(item) } label: { Label(item.title, systemImage: item.symbol) }
                        .help(item.title)
                }
                Button { reset() } label: { Label("Reset", systemImage: "arrow.counterclockwise") }
                    .keyboardShortcut("r", modifiers: [])
                    .help("Reset (R)")
            }
        }
    }
}

// MARK: - Targets

struct TargetsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        DemoContainer {
            ZStack {
                Theme.backdrop
                TimelineView(.animation) { tl in
                    Canvas { ctx, size in
                        _ = tl.date; draw(ctx, size) }
                }
            }
        } chrome: {
            ZStack {
                DemoHeader(screen: .targets) {
                    Button("Save log…") { model.targets.saveLog() }
                    DemoToolbar(actions: model.targets, reset: model.resetCurrentDemo)
                }
                TimelineView(.periodic(from: .now, by: 0.1)) { _ in
                    let t = model.targets
                    VStack {
                        Spacer()
                        HStack(spacing: 22) {
                            metric("HITS", "\(t.hits)/\(t.trialsPerBlock)", Theme.pinch)
                            metric("MISSES", "\(t.misses)", .red)
                            metric("LAST", t.lastTrialTime.map { String(format: "%.2f s", $0) } ?? "–", .white)
                            metric("MEAN", t.meanTime.map { String(format: "%.2f s", $0) } ?? "–", .white)
                            metric("THROUGHPUT", t.throughput.map { String(format: "%.2f bit/s", $0) } ?? "–", Theme.accent)
                        }
                        .padding(.horizontal, 22).padding(.vertical, 12)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.bottom, 24)
                    }
                    if t.finishedAt != nil { results(t) }
                }
            }
        }
    }

    private func metric(_ k: String, _ v: String, _ c: Color) -> some View {
        VStack(spacing: 2) {
            Text(k).font(.system(size: 9, weight: .bold)).tracking(1.2).foregroundStyle(.secondary)
            Text(v).font(.system(size: 18, weight: .semibold, design: .rounded)).foregroundStyle(c).monospacedDigit()
        }
    }

    private func results(_ t: TargetsDemo) -> some View {
        Panel(padding: 28) {
            VStack(spacing: 12) {
                Text("Block complete").font(.system(size: 30, weight: .bold, design: .rounded))
                Text(String(format: "%d hits · %d misses · %.2f s per target", t.hits, t.misses, t.meanTime ?? 0)).font(.title3)
                Text(String(format: "Throughput %.2f bits/s", t.throughput ?? 0)).font(.title2.bold()).foregroundStyle(Theme.accent)
                Text("Pinch to start a new block").foregroundStyle(.secondary)
                Button("Save log…") { t.saveLog() }.buttonStyle(.borderedProminent)
            }
        }
        .frame(maxWidth: 460)
    }

    private func draw(_ ctx: GraphicsContext, _ size: CGSize) {
        let t = model.targets
        if let tg = t.target {
            let age = t.time - tg.appeared
            let appear = min(1, age / 0.25)
            let r = tg.diameter / 2 * (0.4 + 0.6 * (1 - pow(1 - appear, 3)))
            let c = tg.center
            let hover = model.input.pointers.contains { ($0.px(size) - c).length <= tg.diameter / 2 }
            var g = ctx
            g.addFilter(.blur(radius: 18))
            g.fill(Path(ellipseIn: CGRect(x: c.x - r * 1.4, y: c.y - r * 1.4, width: r * 2.8, height: r * 2.8)),
                   with: .color((hover ? Theme.pinch : Theme.accent).opacity(0.5)))
            for k in 0..<3 {
                let rr = r * (1 - CGFloat(k) * 0.3)
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - rr, y: c.y - rr, width: 2 * rr, height: 2 * rr)),
                         with: .color(k % 2 == 0 ? (hover ? Theme.pinch : Color.white) : Color(red: 0.9, green: 0.25, blue: 0.35)))
            }
            let pulse = r + 8 + 10 * (age * 1.5).truncatingRemainder(dividingBy: 1)
            ctx.stroke(Path(ellipseIn: CGRect(x: c.x - pulse, y: c.y - pulse, width: 2 * pulse, height: 2 * pulse)),
                       with: .color(.white.opacity(0.4 * (1 - (age * 1.5).truncatingRemainder(dividingBy: 1)))), lineWidth: 2)
        }
        for c in t.pressing {
            ctx.stroke(Path(ellipseIn: CGRect(x: c.x - 16, y: c.y - 16, width: 32, height: 32)), with: .color(.white.opacity(0.8)), lineWidth: 2.5)
        }
        for b in t.bursts {
            let k = (t.time - b.t0) / 0.8
            let r = b.radius + 80 * k
            ctx.stroke(Path(ellipseIn: CGRect(x: b.at.x - r, y: b.at.y - r, width: 2 * r, height: 2 * r)),
                       with: .color((b.hit ? Theme.pinch : Color.red).opacity(1 - k)), lineWidth: 4 * (1 - k) + 1)
            if b.hit {
                for i in 0..<12 {
                    let a = Double(i) / 12 * 2 * .pi
                    let d = b.radius + 120 * k
                    let p = CGPoint(x: b.at.x + cos(a) * d, y: b.at.y + sin(a) * d)
                    ctx.fill(Path(ellipseIn: CGRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6)), with: .color(Theme.pinch.opacity(1 - k)))
                }
            } else {
                ctx.draw(Text("miss").font(.headline).foregroundColor(.red.opacity(1 - k)), at: CGPoint(x: b.at.x, y: b.at.y - 30 - 20 * k))
            }
        }
    }
}

// MARK: - Paint

struct PaintView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        DemoContainer {
            ZStack {
                Color(red: 0.02, green: 0.02, blue: 0.035)
                TimelineView(.animation) { tl in
                    Canvas { ctx, size in
                        _ = tl.date; draw(ctx, size) }
                }
            }
        } chrome: {
            ZStack {
                AirBar(controls: model.paint.tools)
                AirBar(controls: model.paint.colours)
                DemoHeader(screen: .paint) {
                    DemoToolbar(actions: model.paint, reset: model.resetCurrentDemo)
                }
            }
        }
    }

    private func colour(_ s: PaintDemo.Stroke, hue: Double, glow: Bool) -> Color {
        if let k = s.ink { return Color(hue: k.hue, saturation: k.saturation, brightness: k.brightness) }
        return Color(hue: hue.truncatingRemainder(dividingBy: 1), saturation: glow ? 0.9 : 0.55, brightness: 1)
    }

    private func dot(_ s: PaintDemo.Stroke, _ ctx: GraphicsContext, alpha: Double) {
        guard let p = s.samples.first else { return }
        ctx.fill(Path(ellipseIn: CGRect(x: p.p.x - p.width / 2, y: p.p.y - p.width / 2, width: p.width, height: p.width)),
                 with: .color((s.ink == nil ? Color(hue: p.hue, saturation: 0.8, brightness: 1) : colour(s, hue: p.hue, glow: false)).opacity(alpha)))
    }

    /// The brush: segments through midpoints (quadratic smoothing), each with its own width and hue.
    private func brushPath(_ s: PaintDemo.Stroke, _ ctx: GraphicsContext, alpha: Double, glow: Bool) {
        let pts = s.samples
        guard pts.count > 1 else { dot(s, ctx, alpha: alpha); return }
        for i in 1..<pts.count {
            let a = pts[i - 1], b = pts[i]
            let m0 = i == 1 ? a.p : CGPoint(x: (pts[i - 2].p.x + a.p.x) / 2, y: (pts[i - 2].p.y + a.p.y) / 2)
            let m1 = CGPoint(x: (a.p.x + b.p.x) / 2, y: (a.p.y + b.p.y) / 2)
            var p = Path()
            p.move(to: m0)
            p.addQuadCurve(to: m1, control: a.p)
            let w = (a.width + b.width) / 2
            ctx.stroke(p, with: .color(colour(s, hue: a.hue, glow: glow).opacity(alpha)),
                       style: StrokeStyle(lineWidth: glow ? w * 2.6 : w, lineCap: .round, lineJoin: .round))
        }
    }

    /// Pencil and marker: an even width, so one path per piece (per 12 segments in Rainbow, for its slow drift).
    private func evenPath(_ s: PaintDemo.Stroke, _ ctx: GraphicsContext, alpha: Double) {
        let pts = s.samples
        guard pts.count > 1 else { dot(s, ctx, alpha: alpha); return }
        let run = s.ink == nil ? 12 : pts.count
        var i = 1
        while i < pts.count {
            var p = Path()
            let first = i
            while i < pts.count, i - first < run {
                let a = pts[i - 1], b = pts[i]
                let m0 = i == 1 ? a.p : CGPoint(x: (pts[i - 2].p.x + a.p.x) / 2, y: (pts[i - 2].p.y + a.p.y) / 2)
                if i == first { p.move(to: m0) }
                p.addQuadCurve(to: CGPoint(x: (a.p.x + b.p.x) / 2, y: (a.p.y + b.p.y) / 2), control: a.p)
                i += 1
            }
            if i == pts.count { p.addLine(to: pts[i - 1].p) }
            ctx.stroke(p, with: .color(colour(s, hue: pts[first - 1].hue, glow: false).opacity(alpha)),
                       style: StrokeStyle(lineWidth: pts[0].width, lineCap: .round, lineJoin: .round))
        }
    }

    /// The pieces in order; brush glow under everything; consecutive marker pieces share one translucent layer (a
    /// marker does not darken where it crosses itself).
    private func strokes(_ list: [PaintDemo.Stroke], _ ctx: GraphicsContext, glow: GraphicsContext, alpha: Double) {
        guard alpha > 0 else { return }
        for s in list where s.tool == .brush { brushPath(s, glow, alpha: 0.55 * alpha, glow: true) }
        var i = 0
        while i < list.count {
            if list[i].tool == .marker {
                var j = i
                while j < list.count, list[j].tool == .marker { j += 1 }
                var layer = ctx
                layer.opacity = 0.78
                let group = list[i..<j]
                layer.drawLayer { l in for s in group { evenPath(s, l, alpha: alpha) } }
                i = j
            } else {
                if list[i].tool == .brush { brushPath(list[i], ctx, alpha: alpha, glow: false) } else { evenPath(list[i], ctx, alpha: alpha) }
                i += 1
            }
        }
    }

    private func draw(_ ctx: GraphicsContext, _ size: CGSize) {
        let paint = model.paint
        var glow = ctx
        glow.addFilter(.blur(radius: 12))
        glow.blendMode = .plusLighter
        let fade = paint.fading.isEmpty ? 0 : max(0, 1 - (paint.time - paint.fadeStart) / 0.8)
        strokes(paint.fading, ctx, glow: glow, alpha: fade)
        strokes(paint.strokes, ctx, glow: glow, alpha: 1)
        var sp = ctx
        sp.blendMode = .plusLighter
        for s in paint.sparks {
            let k = (paint.time - s.t0) / 0.7
            let p = s.p + s.v * CGFloat(paint.time - s.t0)
            sp.fill(Path(ellipseIn: CGRect(x: p.x - 2, y: p.y - 2, width: 4, height: 4)), with: .color(Color(hue: s.hue, saturation: 0.6, brightness: 1).opacity(1 - k)))
        }
        // the eraser's reach, around the pinch point, while it hovers and while it rubs
        if paint.tool == .eraser {
            let r = paint.eraserRadius
            for p in model.input.pointers {
                let c = p.pinchPx(size)
                ctx.stroke(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)),
                           with: .color(.white.opacity(p.isPinching ? 0.9 : 0.5)),
                           style: StrokeStyle(lineWidth: p.isPinching ? 2.5 : 1.5, dash: p.isPinching ? [] : [5, 4]))
            }
        }
        // fist-to-clear progress
        for p in model.input.pointers {
            guard let held = paint.fistHold[p.id], held > 0.05 else { continue }
            let c = p.px(size)
            let k = min(held / PaintDemo.fistClearSeconds, 1)
            var arc = Path()
            arc.addArc(center: c, radius: 46, startAngle: .degrees(-90), endAngle: .degrees(-90 + 360 * k), clockwise: false)
            ctx.stroke(arc, with: .color(.orange), style: StrokeStyle(lineWidth: 6, lineCap: .round))
            ctx.draw(Text("clear").font(.caption.bold()).foregroundColor(.orange), at: CGPoint(x: c.x, y: c.y - 62))
        }
        if paint.strokes.isEmpty && paint.fading.isEmpty {
            ctx.draw(Text("Pinch and move to paint").font(.system(size: 22, weight: .semibold, design: .rounded)).foregroundColor(.white.opacity(0.2)),
                     at: CGPoint(x: size.width / 2, y: size.height / 2))
        }
    }
}

// MARK: - Particles: `ParticlesView` lives in Sources/Particles/ParticlesView.swift
