// The creative canvas on screen: a sheet of paper on the dark desk, the strokes on it, a cursor where a finger
// hovers, and a slim strip that says what the brush is and pulses when a thing on the desk changes it.
//
// Drawing cost: finished strokes live in one bitmap (`CanvasInk`, at the display's pixels), to which a finished
// stroke is added once; a frame draws that image and, over it, only the strokes in progress. An undo, a clear or
// a new size draws the bitmap again from the start, once.
//
// The mouse stands in for the sensor: drag on the paper to draw, move over it for the cursor; click a chip in
// the strip to step through its choices (right-click for the list). It makes the same calls the engine makes.
import AppKit
import SwiftUI
import UniformTypeIdentifiers
import simd

struct CanvasBoardView: View {
    let model: CanvasModel

    var body: some View {
        ZStack {
            Theme.backdrop.ignoresSafeArea()
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Canvas").font(.system(size: 26, weight: .bold, design: .rounded))
                    Text("Draw with a finger on the canvas region or drag here. Touch a mapped paper or move a hue slider to choose the next colour.")
                        .font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
                }
                CanvasPaper(model: model)
                    .aspectRatio(model.aspect, contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                CanvasStrip(model: model)
            }
            .padding(20)
        }
    }
}

/// The paper, its strokes and the cursor; the mouse stand-in.
struct CanvasPaper: View {
    let model: CanvasModel
    @State private var ink = InkHolder()
    @State private var dragging = false
    @Environment(\.displayScale) private var displayScale
    /// The mouse's stroke number: far from any finger's.
    static let mouseStroke = -7_000

    /// The cache, kept out of SwiftUI's state comparisons.
    final class InkHolder { var ink: CanvasInk? }

    var body: some View {
        // read here, so a change redraws the canvas
        let committed = model.strokes, epoch = model.epoch, live = model.liveStrokes
        let hover = model.hoverPoint, guide = model.guide
        let tool = model.tool, colour = model.colour, width = model.currentWidth, opacity = model.opacity
        GeometryReader { geo in
            let size = geo.size
            Canvas { ctx, size in
                let rect = CGRect(origin: .zero, size: size)
                ctx.fill(Path(rect), with: .color(Color(cgColor: CanvasModel.paper.cgColor)))
                if let g = guide {
                    // the ruler on the desk, faintly
                    var p = Path()
                    p.move(to: CanvasRenderer.point(g.a, size)); p.addLine(to: CanvasRenderer.point(g.b, size))
                    ctx.stroke(p, with: .color(Theme.accent.opacity(0.35)), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
                }
                let image = cachedInk(committed, epoch: epoch, size: size)
                ctx.drawLayer { layer in
                    if let image { layer.draw(Image(decorative: image, scale: displayScale), in: rect) }
                    layer.withCGContext { cg in for s in live { CanvasRenderer.draw(s, in: cg, size: size) } }
                }
                if let h = hover { cursor(ctx, at: CanvasRenderer.point(h, size), size: size, tool: tool, colour: colour, width: width, opacity: opacity) }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .shadow(color: .black.opacity(0.45), radius: 18, y: 8)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .onChanged { v in
                    let p = unit(v.location, size)
                    if dragging { model.strokeMoved(Self.mouseStroke, to: p) } else { dragging = true; model.strokeBegan(Self.mouseStroke, at: p) }
                    model.hover(at: p)
                }
                .onEnded { v in dragging = false; model.strokeEnded(Self.mouseStroke, at: unit(v.location, size)) })
            .onContinuousHover { phase in
                switch phase {
                case .active(let at): model.hover(at: unit(at, size))
                case .ended: model.hover(at: nil)
                }
            }
        }
    }

    private func unit(_ p: CGPoint, _ size: CGSize) -> SIMD2<Double> {
        SIMD2(Double(p.x / max(size.width, 1)), 1 - Double(p.y / max(size.height, 1)))
    }

    private func cachedInk(_ strokes: [CanvasStroke], epoch: Int, size: CGSize) -> CGImage? {
        let w = Int((size.width * displayScale).rounded()), h = Int((size.height * displayScale).rounded())
        guard w > 0, h > 0 else { return nil }
        if ink.ink?.width != w || ink.ink?.height != h { ink.ink = CanvasInk(width: w, height: h) }
        return ink.ink?.sync(strokes, epoch: epoch)
    }

    /// The brush where the finger hovers: its size and colour (the eraser: a ring), a cross for a shape tool.
    private func cursor(_ ctx: GraphicsContext, at c: CGPoint, size: CGSize, tool: CanvasTool, colour: CanvasColour, width: Double, opacity: Double) {
        let d = max(width * size.width, 4)
        let circle = Path(ellipseIn: CGRect(x: c.x - d / 2, y: c.y - d / 2, width: d, height: d))
        let ink = Color(cgColor: colour.cgColor)
        if tool == .eraser {
            ctx.fill(circle, with: .color(.white.opacity(0.55)))
            ctx.stroke(circle, with: .color(.black.opacity(0.45)), style: StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
            return
        }
        ctx.fill(circle, with: .color(ink.opacity(0.35 * max(opacity, 0.2))))
        ctx.stroke(circle, with: .color(ink.opacity(0.9)), lineWidth: 1.5)
        if tool.isShape {
            var p = Path()
            p.move(to: CGPoint(x: c.x - 9, y: c.y)); p.addLine(to: CGPoint(x: c.x + 9, y: c.y))
            p.move(to: CGPoint(x: c.x, y: c.y - 9)); p.addLine(to: CGPoint(x: c.x, y: c.y + 9))
            ctx.stroke(p, with: .color(.black.opacity(0.5)), lineWidth: 1)
        }
    }
}

/// The heads-up strip: colour, size, opacity, tool; undo, redo, clear, export.
struct CanvasStrip: View {
    let model: CanvasModel

    static let swatches: [(String, CanvasColour)] = [
        ("Ultramarine", CanvasModel.startInk), ("Graphite", CanvasColour(red: 0.16, green: 0.16, blue: 0.18)),
        ("Vermilion", CanvasColour(red: 0.9, green: 0.22, blue: 0.13)), ("Saffron", CanvasColour(red: 0.97, green: 0.68, blue: 0.1)),
        ("Leaf", CanvasColour(red: 0.18, green: 0.62, blue: 0.3)), ("Plum", CanvasColour(red: 0.52, green: 0.22, blue: 0.62)),
    ]
    static let sizes = [0.05, 0.2, 0.4, 0.65, 1.0]
    static let opacities = [1.0, 0.7, 0.4]

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) { settings; Spacer(minLength: 0); actions }
            VStack(spacing: 10) { settings; actions }
        }
        .font(.system(size: 15, weight: .semibold, design: .rounded))
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    private var settings: some View {
        HStack(spacing: 10) {
            chip(pulse: model.colourPulse, action: nextColour) {
                Circle().fill(Color(cgColor: model.colour.cgColor)).frame(width: 22, height: 22)
                    .overlay(Circle().stroke(.white.opacity(0.5), lineWidth: 1))
                Text(model.colour.hex).monospacedDigit()
            }
            .contextMenu { ForEach(Self.swatches, id: \.0) { s in Button(s.0) { model.setColour(red: s.1.red, green: s.1.green, blue: s.1.blue) } } }
            chip(pulse: model.sizePulse, action: { model.brushSize = next(Self.sizes, after: model.brushSize) }) {
                let d = 4 + 18 * model.brushSize
                ZStack { Circle().fill(.white).frame(width: d, height: d) }.frame(width: 22, height: 22)
                Text("Size \(Int((model.brushSize * 100).rounded()))%").monospacedDigit()
            }
            .contextMenu { ForEach(Self.sizes, id: \.self) { v in Button("\(Int(v * 100))%") { model.brushSize = v } } }
            chip(pulse: model.opacityPulse, action: { model.opacity = next(Self.opacities, after: model.opacity) }) {
                Image(systemName: "circle.lefthalf.filled").font(.system(size: 18)).opacity(0.35 + 0.65 * model.opacity)
                Text("Opacity \(Int((model.opacity * 100).rounded()))%").monospacedDigit()
            }
            .contextMenu { ForEach(Self.opacities, id: \.self) { v in Button("\(Int(v * 100))%") { model.opacity = v } } }
            chip(pulse: model.toolPulse, action: nextTool) {
                Image(systemName: model.tool.symbol).font(.system(size: 18))
                Text(model.tool.title)
            }
            .contextMenu { ForEach(CanvasTool.allCases, id: \.self) { t in Button(t.title) { model.setTool(t) } } }
        }
    }

    private var actions: some View {
        HStack(spacing: AirControls.gap) {
            button("arrow.uturn.backward", "Undo", enabled: model.canUndo) { model.undo() }.keyboardShortcut("z", modifiers: .command)
            button("arrow.uturn.forward", "Redo", enabled: model.canRedo) { model.redo() }.keyboardShortcut("z", modifiers: [.command, .shift])
            button("trash", "Clear", enabled: model.canClear) { model.clear() }.keyboardShortcut(.delete, modifiers: .command)
            button("photo", "PNG", enabled: !model.strokes.isEmpty) { export(png: true) }
            button("square.on.circle", "SVG", enabled: !model.strokes.isEmpty) { export(png: false) }
        }
    }

    /// A setting: a generous target that grows and glows briefly when the setting changes.
    private func chip<C: View>(pulse: Int, action: @escaping () -> Void, @ViewBuilder content: () -> C) -> some View {
        Button(action: action) {
            HStack(spacing: 8) { content() }
                .padding(.horizontal, 12).frame(height: AirControls.minDiameter)
                .background(RoundedRectangle(cornerRadius: 11).fill(.white.opacity(0.08)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .phaseAnimator([false, true, false], trigger: pulse) { v, on in
            v.scaleEffect(on ? 1.14 : 1)
                .overlay(RoundedRectangle(cornerRadius: 11).stroke(Theme.pinch.opacity(on ? 0.9 : 0), lineWidth: 2))
        } animation: { on in on ? .spring(duration: 0.14, bounce: 0.4) : .easeOut(duration: 0.3) }
    }

    private func button(_ symbol: String, _ title: String, enabled: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: symbol).font(.system(size: 23, weight: .semibold))
                Text(title).font(.system(size: 12, weight: .semibold))
            }
            .frame(width: AirControls.diameter, height: AirControls.diameter)
            .background(Circle().fill(.white.opacity(0.08)))
            .overlay(Circle().strokeBorder(.white.opacity(0.18)))
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
        .help(title)
    }

    private func next(_ list: [Double], after v: Double) -> Double {
        list.first { $0 > v + 1e-6 } ?? list[0]
    }
    private func nextColour() {
        let i = Self.swatches.firstIndex { $0.1 == model.colour }.map { ($0 + 1) % Self.swatches.count } ?? 0
        let c = Self.swatches[i].1
        model.setColour(red: c.red, green: c.green, blue: c.blue)
    }
    private func nextTool() {
        let all = CanvasTool.allCases
        model.setTool(all[((all.firstIndex(of: model.tool) ?? 0) + 1) % all.count])
    }

    /// Only from a button: a save panel, then the file where the person chose.
    private func export(png: Bool) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [png ? .png : .svg]
        panel.nameFieldStringValue = "Canvas." + (png ? "png" : "svg")
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let data = png ? model.png(width: 2400) : model.svg().data(using: .utf8)
        try? data?.write(to: url, options: .atomic)
    }
}
