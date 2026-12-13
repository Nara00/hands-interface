// The desk from above: the hero of the editor. The part the sensor sees in true proportion (y away from the
// person grows up the screen), the regions where they are now, fingertips, things, and the editing itself:
// choose a tool once to place one area, then drag the area or its handles to edit it. Double-click its
// name to rename it.
import ACSurface
import ACSurfaceVision
import Vision
import AppKit
import SwiftUI
import simd

/// What the desk remembers between frames for drawing only: when each fingertip landed, and which regions an
/// event of the log just named. Not observed: written while drawing.
final class EditorDeskMemory {
    var canvasInk: CanvasInk?
    var wasDown = Set<Int>()
    var landed: [Int: Double] = [:]
    var flashes: [String: Double] = [:]
    var lastLogID = 0
    var primed = false

}

/// One set of measured label boxes per paint, in view points. Keep annotations near their outlines.
struct EditorDeskLabels {
    let bounds: CGRect
    var occupied: [CGRect] = []

    /// Restrict a name to the visible part of its shape, even for a turned or concave control.
    mutating func inside(_ path: Path, size: CGSize, preferTop: Bool = false) -> CGRect? {
        let area = bounds.intersection(path.boundingRect.insetBy(dx: 2, dy: 2))
        guard !area.isNull, area.width >= size.width, area.height >= size.height else { return nil }
        let dx = area.width - size.width, dy = area.height - size.height
        for y in preferTop ? [0.0, 0.5, 1.0] : [0.5, 0.0, 1.0] {
            for x in [0.5, 0.0, 1.0] {
                let box = CGRect(x: area.minX + x * dx, y: area.minY + y * dy, width: size.width, height: size.height)
                guard !occupied.contains(where: { $0.intersects(box) }),
                      Path(box).subtracting(path).cgPath.isEmpty else { continue }
                occupied.append(box.insetBy(dx: -2, dy: -2))
                return box
            }
        }
        return nil
    }

    mutating func place(_ size: CGSize, near p: CGPoint, unknown: Bool = false) -> CGRect? {
        guard size.width <= bounds.width, size.height <= bounds.height else { return nil }
        let x = min(max(p.x - size.width / 2, bounds.minX), bounds.maxX - size.width)
        let y = min(max(p.y - size.height / 2, bounds.minY), bounds.maxY - size.height)
        // A repeated "unknown" isn't worth displacing another label or pointing at the wrong object.
        for row in unknown ? [0] : [0, -1, 1, -2, 2] {
            let box = CGRect(origin: CGPoint(x: x, y: y + CGFloat(row) * (size.height + 4)), size: size)
            guard bounds.contains(box), !occupied.contains(where: { $0.intersects(box) }) else { continue }
            occupied.append(box.insetBy(dx: -2, dy: -2))
            return box
        }
        return nil
    }
}

private enum EditorDeskDrag {
    case deselecting(start: EditorPoint)
    case cropping(start: DeskArea, side: SIMD2<Int>, now: DeskArea)
    /// Drawing a new region; `onto`: a known thing the drag began on (the region will belong to it).
    case drawing(start: EditorPoint, now: EditorPoint, onto: String?)
    case editing(id: String, handle: EditorHandle, start: ACSurface.Shape, from: EditorPoint, pose: EditorThingPose?, moved: Bool)
    case idle
}

struct EditorDesk: View {
    @Bindable var model: SurfaceModel
    @Binding var selection: EditorSelection?
    @Binding var tool: Region.Kind?
    let circle: Bool
    let quick: QuickArea?
    @Binding var sketch: ACSurface.Shape?
    @Binding var adjusting: Bool
    @Environment(\.undoManager) private var undoManager
    @State private var dragStart: Workspace?
    @AppStorage("surface.unrecognised.shown") private var showUnrecognised = false

    @State private var drag: EditorDeskDrag?
    @State private var hover: CGPoint?
    @State private var dropTargeted = false
    @State private var live = true
    @State private var flashing = false
    @State private var memory = EditorDeskMemory()
    @Environment(\.displayScale) private var displayScale
    @State private var renaming: String?
    @State private var renameText = ""
    @FocusState private var renameFocused: Bool
    @FocusState private var deskFocused: Bool

    private var locked: Bool { model.workspace.isLocked }

    /// Named controls get first pick of space when painting and selecting objects. A thing without a name is
    /// drawn (and can be clicked) when it could be a control; the clutter around it only when asked for.
    static func visibleObjects(_ objects: [SurfaceObject], things: [Thing], showUnrecognised: Bool) -> [SurfaceObject] {
        var named: [SurfaceObject] = [], unknown: [SurfaceObject] = []
        for o in objects where o.outline.count >= 2 {
            if let id = o.identity, things.contains(where: { $0.id == id }) { named.append(o) }
            else if o.isSettled && !o.isCovered && (showUnrecognised || ObjectSight.isCandidate(o)) { unknown.append(o) }
        }
        return named + unknown
    }

    private var visibleObjects: [SurfaceObject] {
        Self.visibleObjects(model.mapObjects, things: model.workspace.things, showUnrecognised: showUnrecognised)
    }

    private var editingArea: Bool { adjusting && !locked && model.deskPhoto.coverage != nil }

    private var proposed: DeskArea {
        if case .cropping(_, _, let area) = drag { return area }
        return model.deskArea
    }

    var body: some View {
        VStack(spacing: 0) {
            map
            if model.setup == nil && (model.deskPhoto.live != nil || model.deskPhoto.coverage != nil) {
                HStack(spacing: 8) {
                    if editingArea {
                        let size = proposed.size * 100
                        Text(String(format: "%.0f × %.0f cm", size.x, size.y))
                            .font(EditorStyle.body(13, .semibold)).monospacedDigit()
                        control("Fit to camera", "viewfinder") { model.editorSetArea(nil, undoManager: undoManager) }
                    } else {
                        if model.deskPhoto.live != nil {
                            HStack(spacing: 2) {
                                control("Clean", "sparkles", selected: !live) { live = false }
                                    .help("Hide hands from the background photo.")
                                control("Live", "video", selected: live) { live = true }
                                    .help("Show the current desk photo, including hands.")
                            }
                            .padding(2)
                            .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
                        }
                        if model.deskPhoto.live != nil {
                            // The picture is the phone's, flattened as if everything lay on the desk.
                            Text("Backdrop only · tall things look stretched")
                                .font(EditorStyle.body(12)).foregroundStyle(.secondary).lineLimit(1)
                                .help("The phone's picture redrawn as seen from above, as if everything were flat: a cup or a keyboard smears into a streak. Touches are measured separately and do not depend on it.")
                        }
                        control(model.deskPhoto.live == nil ? "Adjust work area" : "Crop desk", "crop") {
                            if renaming != nil { commitRename() }
                            tool = nil
                            sketch = nil
                            selection = nil
                            adjusting = true
                        }
                        .disabled(locked || model.deskPhoto.coverage == nil)
                        .help(locked ? "Unlock the layout to crop the desk." : "Drag an edge or corner to change how much desk you see.")
                    }
                }
                .frame(height: 34)
                .padding(.vertical, 6)
            }
        }
        .onChange(of: model.log.last?.id) { _, id in
            guard model.log.last?.kind != .note else { flashing = false; return }
            flashing = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.75) {
                if model.log.last?.id == id { flashing = false }
            }
        }
        .onChange(of: live, initial: true) { model.cleanRequested = !live }
        .onChange(of: model.deskPhoto.coverage == nil) {
            if model.deskPhoto.coverage == nil { adjusting = false; drag = nil; dragStart = nil }
        }
        .onDisappear { model.cleanRequested = false }
        .onChange(of: model.workspace.deskArea) { _, _ in model.deskPhoto.crop(model.deskArea) }
        .onChange(of: locked) { adjusting = false; drag = nil; dragStart = nil; tool = nil; renaming = nil }
        .onChange(of: model.layoutGeneration) { adjusting = false; drag = nil; dragStart = nil; renaming = nil }
        .onChange(of: tool) {
            drag = nil
            hover = nil
            if tool != nil {
                adjusting = false
                deskFocused = true
            }
        }
    }

    private func control(_ title: String, _ symbol: String, selected: Bool = false,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(EditorStyle.body(13, .semibold))
                .padding(.horizontal, 11)
                .frame(height: 30)
                .foregroundStyle(Color.white.opacity(selected ? 1 : 0.72))
                .background(.white.opacity(selected ? 0.13 : 0.035), in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var map: some View {
        GeometryReader { geo in
            let area = editingArea ? DeskArea(lo: model.extent.lo, hi: model.extent.hi) : model.deskArea
            let m = EditorDeskMapper(lo: area.lo, hi: area.hi, size: geo.size, inset: 30)
            ZStack(alignment: .topLeading) {
                // Keep the live fingertip path at 60 Hz. When idle, a new
                // picture, edit or gesture wakes the canvas through observation.
                let touches = model.mapTouches
                TimelineView(.animation(minimumInterval: 1.0 / 60, paused: touches.isEmpty && !flashing)) { _ in
                    Canvas { ctx, _ in paint(ctx, m, touches: touches, now: Date.timeIntervalSinceReferenceDate) }
                }
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    guard tool != nil, !locked else { return }
                    if case .active(let q) = phase, m.rect.contains(q) { hover = q }
                    else { hover = nil }
                }
                .gesture(dragGesture(m))
                .dropDestination(for: String.self) { items, q in
                    guard !locked, !editingArea, let kind = Self.droppedKind(items, at: q, in: m) else { return false }
                    if renaming != nil { commitRename() }
                    let point = m.desk(q)
                    let dropped = QuickArea.allCases.first { $0.payload == items.first }
                    return place(kind, from: point, to: point, in: m, onto: knownThing(at: q, m), shortcut: dropped)
                } isTargeted: { dropTargeted = $0 }
                .simultaneousGesture(SpatialTapGesture(count: 2).onEnded { v in
                    if !editingArea && !locked && tool == nil && m.rect.contains(v.location) { beginRename(at: v.location, m) }
                })
                .help(editingArea ? "Drag inside the frame to move it, or drag an edge to resize." :
                      locked ? "Select a control to see what it does. Unlock the workspace to draw or move controls."
                             : tool == nil ? "Click or draw on empty space to add an area. Drag a handle to resize. Double-click to rename."
                             : "Click to place an area or drag to size it. Hold Shift for a circle or Option to skip snapping.")
                .allowsHitTesting(model.setup == nil)
                if let setup = model.setup {
                    DeskSetupTiles(setup: setup, model: model, map: m)
                }
                renameField(m)
            }
            .focusable()
            .focusEffectDisabled()
            .focused($deskFocused)
            .onKeyPress(phases: .down) { press in key(press) }
        }
    }

    // MARK: - drawing

    private func adjustment(_ ctx: GraphicsContext, _ m: EditorDeskMapper, _ coverage: DeskCoverage) {
        let box = m.viewRect(proposed)
        var outline = Path()
        outline.addLines(coverage.vertices.map(m.view))
        outline.closeSubpath()
        if let layer = model.deskPhoto.adjustmentPicture() {
            var c = ctx
            c.clip(to: outline)
            c.draw(Image(decorative: layer.image, scale: 1), in: m.viewRect(layer.area))
            c.fill(outline.subtracting(Path(box)), with: .color(.black.opacity(0.65)))
        } else {
            var c = ctx
            c.clip(to: outline)
            c.fill(outline, with: .color(.white.opacity(0.04)))
            c.fill(Path(box), with: .color(Theme.accent.opacity(0.12)))
            grid(c, m)
        }
        // Show the person which areas would be cut off before they commit.
        let crop = proposed
        let footprint = DeskFootprint(lo: crop.lo, hi: crop.hi)
        var controls = ctx
        controls.clip(to: outline)
        for region in model.workspace.regions {
            let shape = model.editorShape(region).shape
            let path = shapePath(shape, m)
            let color = footprint.contains(shape) ? region.kind.editorTint : EditorStyle.warning
            controls.fill(path, with: .color(color.opacity(0.18)))
            controls.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 2, dash: [5, 3]))
        }
        for tip in model.mapTouches { touch(ctx, tip, m, now: Date.timeIntervalSinceReferenceDate) }
        ctx.stroke(outline, with: .color(.white.opacity(0.4)), lineWidth: 1)
        ctx.stroke(Path(box), with: .color(.black.opacity(0.8)), lineWidth: 6)
        ctx.stroke(Path(box), with: .color(Theme.accent), lineWidth: 3)
        let radius = AirControls.minDiameter / 2
        for x in [-1, 0, 1] {
            for y in [-1, 0, 1] where x != 0 || y != 0 {
                let centre = CGPoint(x: box.midX + CGFloat(x) * box.width / 2, y: box.midY - CGFloat(y) * box.height / 2)
                let disc = Path(ellipseIn: CGRect(x: centre.x - radius, y: centre.y - radius, width: 2 * radius, height: 2 * radius))
                ctx.fill(disc, with: .color(.black.opacity(0.82)))
                ctx.stroke(disc, with: .color(Theme.accent), lineWidth: 2)
                var arrow = ctx
                arrow.translateBy(x: centre.x, y: centre.y)
                arrow.rotate(by: .radians(atan2(-Double(y), Double(x))))
                arrow.draw(Text(Image(systemName: "arrow.left.and.right")).font(.system(size: 22, weight: .bold))
                    .foregroundColor(.white), at: .zero)
            }
        }
    }

    private func paint(_ ctx: GraphicsContext, _ m: EditorDeskMapper, touches: [SurfaceTouch], now: Double) {
        if editingArea, let coverage = model.deskPhoto.coverage {
            adjustment(ctx, m, coverage)
            return
        }
        remember(now, touches: touches)
        let ws = model.workspace
        let desk = Path(roundedRect: m.rect, cornerRadius: 18, style: .continuous)

        // the desk
        ctx.fill(desk, with: .linearGradient(Gradient(colors: [
            Color(red: 0.105, green: 0.127, blue: 0.17), Color(red: 0.071, green: 0.082, blue: 0.106)
        ]), startPoint: CGPoint(x: m.rect.midX, y: m.rect.minY), endPoint: CGPoint(x: m.rect.midX, y: m.rect.maxY)))
        if let picture = model.deskPhoto.live {
            var c = ctx
            c.clip(to: desk)
            c.opacity = live ? 1 : 0.28
            c.draw(Image(decorative: picture.image, scale: 1), in: m.viewRect(picture.area))
            c.opacity = 1
            if !live, let clean = model.deskPhoto.clean {
                c.draw(Image(decorative: clean.image, scale: 1), in: m.viewRect(clean.area))
            }
            c.fill(desk, with: .color(.black.opacity(0.18)))
        } else {
            var surface = ctx
            surface.clip(to: desk)
            grid(surface, m)
        }
        if !locked, tool != nil || sketch != nil || dropTargeted {
            ctx.stroke(desk, with: .color((tool?.editorTint ?? Theme.accent).opacity(0.75)),
                       style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
        } else {
            ctx.stroke(desk, with: .color(.white.opacity(0.15)), lineWidth: 1)
        }

        // things on the desk, under the regions
        var dc = ctx
        dc.clip(to: desk)
        let objects = visibleObjects.filter { object in
            var path = Path()
            path.addLines(object.outline.map(m.view))
            return path.boundingRect.intersects(m.rect)
        }
        for o in objects.reversed() { object(dc, o, m, now: now) }

        var labels = EditorDeskLabels(bounds: m.rect.insetBy(dx: 6, dy: 6))
        if let id = renaming, let r = ws.regions.first(where: { $0.id == id }) {
            let p = m.view(model.editorShape(r).shape.centre)
            labels.occupied.append(CGRect(x: p.x - 102, y: p.y - 20, width: 204, height: 40))
        }

        // regions: lowest priority first, so the one that takes a touch is on top
        let order = ws.regions.sorted { ($0.priority, -EditorGeometry.area($0.shape)) < ($1.priority, -EditorGeometry.area($1.shape)) }
        let footprint = model.editorFootprint()
        var names: [(region: Region, path: Path, away: Bool)] = []
        for r in order {
            let editing: Bool = { if case .editing(let id, _, _, _, _, _) = drag { return id == r.id }; return false }()
            let (shape, away) = model.editorShape(r, editing: editing)
            let clipped = !footprint.contains(shape)
            let path = shapePath(shape, m)
            region(dc, r, shape, path, m, away: away, clipped: clipped, now: now)
            if renaming != r.id { names.append((r, path, away)) }
        }
        // An area out of view is named, with the way to bring it back, in the row above the map (OutOfViewRow).
        // Give the control that takes a touch first choice of label space. Ink and other fills stay below.
        for (r, path, away) in names.reversed() {
            regionName(dc, r, in: path, away: away, labels: &labels)
        }
        if case .editing(let id, _, _, _, _, _) = drag, let r = order.first(where: { $0.id == id }) {
            let s = model.editorShape(r, editing: true).shape
            let below = CGPoint(x: m.view(s.centre).x, y: shapePath(s, m).boundingRect.maxY + 16)
            label(dc, EditorGeometry.sizeText(r.shape), at: below, color: .white.opacity(0.8), size: 12, labels: &labels)
        }

        if let sketch, !locked {
            let path = shapePath(sketch, m)
            dc.fill(path, with: .color(Theme.accent.opacity(0.24)))
            dc.stroke(path, with: .color(.white), style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
            var previewLabels = EditorDeskLabels(bounds: labels.bounds)
            label(dc, EditorGeometry.sizeText(sketch), at: m.view(sketch.centre), color: .white,
                  size: 13, labels: &previewLabels)
        }

        // Preview the same size and position that a click or a drag would commit.
        if let tool, !locked, model.fingerPlacement == nil {
            let preview: ACSurface.Shape?
            if case .drawing(let a, let b, _) = drag {
                preview = placement(tool, from: a, to: b, in: m)
            } else if let q = hover, m.rect.contains(q) {
                preview = placement(tool, from: m.desk(q), to: m.desk(q), in: m)
            } else { preview = nil }
            if let preview {
                let path = shapePath(preview, m)
                dc.fill(path, with: .color(tool.editorTint.opacity(0.22)))
                dc.stroke(path, with: .color(tool.editorTint), style: StrokeStyle(lineWidth: 2, dash: [5, 4]))
                var previewLabels = EditorDeskLabels(bounds: labels.bounds)
                label(dc, EditorGeometry.sizeText(preview), at: m.view(preview.centre), color: .white, size: 13, labels: &previewLabels)
            }
        }

        for o in objects { objectLabel(dc, o, m, labels: &labels) }

        scaleBar(ctx, m)

        if let setup = model.setup, let corner = setup.corner {
            let hover = touches.first { $0.finger == .index }?.at
            if let preview = setup.shape ?? hover.flatMap({ EditorGeometry.drawn(from: corner, to: $0, circle: false, snapping: false) }) {
                let path = shapePath(preview, m)
                dc.fill(path, with: .color(EditorStyle.thing.opacity(0.32)))
                dc.stroke(path, with: .color(.white), style: StrokeStyle(lineWidth: 3, dash: [6, 4]))
            }
        }
        if let first = model.fingerPlacement?.anchor ?? model.setup?.corner {
            let at = m.view(first)
            let dot = Path(ellipseIn: CGRect(x: at.x - 8, y: at.y - 8, width: 16, height: 16))
            dc.fill(dot, with: .color(Theme.accent))
            dc.stroke(dot, with: .color(.white), lineWidth: 2)
        }
        if let pending = model.fingerPlacement, let shape = pending.preview(touches) {
            let path = shapePath(shape, m)
            dc.fill(path, with: .color(pending.kind.editorTint.opacity(0.38)))
            dc.stroke(path, with: .color(.white), style: StrokeStyle(lineWidth: 3, dash: [6, 4]))
        }

        // fingertips, on top of everything
        for t in touches { touch(dc, t, m, now: now) }

        // the selection's handles
        if model.fingerPlacement == nil, tool == nil, case .region(let id)? = selection, let r = ws.regions.first(where: { $0.id == id }) {
            handles(ctx, r, m)
        }
    }

    private func grid(_ ctx: GraphicsContext, _ m: EditorDeskMapper) {
        // Dots are aligned to the desk in metres. Keep a similar density as the crop changes.
        let step = [0.01, 0.02, 0.05, 0.10, 0.20].first { m.points($0) >= 14 } ?? 0.5
        var dots = Path()
        var x = (m.lo.x / step).rounded(.up) * step
        while x < m.hi.x {
            var y = (m.lo.y / step).rounded(.up) * step
            while y < m.hi.y {
                let p = m.view(EditorPoint(x, y))
                dots.addEllipse(in: CGRect(x: p.x - 0.9, y: p.y - 0.9, width: 1.8, height: 1.8))
                y += step
            }
            x += step
        }
        ctx.fill(dots, with: .color(.white.opacity(0.16)))
    }

    private func scaleBar(_ ctx: GraphicsContext, _ m: EditorDeskMapper) {
        let y = m.rect.maxY + 17, x = m.rect.minX
        let ink = Color.white.opacity(0.58)
        if m.rect.width >= 310 {
            let cm = [10, 5, 2, 1].first { m.points(Double($0) / 100) <= m.rect.width * 0.23 } ?? 1
            let length = m.points(Double(cm) / 100)
            var ruler = Path()
            ruler.addLines([CGPoint(x: x, y: y - 3), CGPoint(x: x, y: y + 2),
                            CGPoint(x: x + length, y: y + 2), CGPoint(x: x + length, y: y - 3)])
            ctx.stroke(ruler, with: .color(ink), lineWidth: 1)
            ctx.draw(Text("\(cm) cm").font(EditorStyle.body(11, .medium)).foregroundColor(ink),
                     at: CGPoint(x: x + length + 6, y: y), anchor: .leading)
            let size = (m.hi - m.lo) * 100
            let dimensions = String(format: "%.0f × %.0f cm", size.x, size.y)
            ctx.draw(Text(dimensions).font(EditorStyle.body(11, .medium)).foregroundColor(ink),
                     at: CGPoint(x: m.rect.maxX, y: y), anchor: .trailing)
        }
        ctx.draw(Text("Your side").font(EditorStyle.body(12, .semibold)).foregroundColor(ink),
                 at: CGPoint(x: m.rect.midX, y: y))
    }

    private func shapePath(_ s: ACSurface.Shape, _ m: EditorDeskMapper) -> Path {
        switch s {
        case .rect(let c, let size, let a):
            let w = m.points(size.x), h = m.points(size.y)
            let v = m.view(c)
            return Path(roundedRect: CGRect(x: -w / 2, y: -h / 2, width: w, height: h), cornerRadius: min(8, min(w, h) / 4), style: .continuous)
                .applying(CGAffineTransform(translationX: v.x, y: v.y).rotated(by: -a))
        case .circle(let c, let r):
            let v = m.view(c), rr = m.points(r)
            return Path(ellipseIn: CGRect(x: v.x - rr, y: v.y - rr, width: 2 * rr, height: 2 * rr))
        case .polygon(let pts):
            var p = Path()
            p.addLines(pts.map(m.view)); p.closeSubpath()
            return p
        }
    }

    private func region(_ ctx: GraphicsContext, _ r: Region, _ s: ACSurface.Shape, _ p: Path, _ m: EditorDeskMapper,
                        away: Bool, clipped: Bool, now: Double) {
        let selected = selection == .region(r.id)
        let tint = r.kind.editorTint
        let dimmed = !r.isEnabled || away
        let flash = memory.flashes[r.id].map { max(0, 1 - (now - $0) / 0.7) } ?? 0

        let box = p.boundingRect
        let fill = dimmed ? 0.10 : (selected ? 0.38 : 0.24) + 0.32 * flash
        ctx.fill(p, with: .linearGradient(Gradient(colors: [tint.opacity(fill + 0.07), tint.opacity(fill * 0.65)]),
                                          startPoint: CGPoint(x: box.midX, y: box.minY),
                                          endPoint: CGPoint(x: box.midX, y: box.maxY)))
        if flash > 0 {
            var g = ctx
            g.addFilter(.blur(radius: 10))
            g.stroke(p, with: .color(tint.opacity(0.9 * flash)), lineWidth: 6 + 10 * flash)
        }
        if r.kind == .canvas {
            let strokes = model.canvasStrokes()
            if !strokes.isEmpty {
                var paper = ctx
                if dimmed { paper.opacity = 0.45 }
                Self.drawing(strokes, in: paper, on: s, clip: p, m, memory: memory, scale: displayScale)
            }
        }
        let width: CGFloat = selected ? 3 : 1.75
        ctx.stroke(p, with: .color(.black.opacity(0.55)), style: StrokeStyle(lineWidth: width + 2, lineJoin: .round))
        ctx.stroke(p, with: .color(dimmed ? tint.opacity(0.6) : tint), style: StrokeStyle(lineWidth: width, lineJoin: .round))
        if selected {
            ctx.stroke(p, with: .color(.white.opacity(0.75)), lineWidth: 1)
        }
        if let focus = model.indexFocus, focus.target == r.id && !dimmed {
            let color = focus.touching ? Theme.pinch : Color.cyan
            ctx.fill(p, with: .color(color.opacity(focus.touching ? 0.22 : 0.08)))
            ctx.stroke(p, with: .color(color), lineWidth: focus.touching ? 4 : 2.5)
        }
        if clipped {
            ctx.stroke(p, with: .color(.black), style: StrokeStyle(lineWidth: width, dash: [5, 7]))
        }
    }

    private func regionName(_ ctx: GraphicsContext, _ r: Region, in path: Path, away: Bool, labels: inout EditorDeskLabels) {
        let name = r.name.isEmpty ? r.kind.editorTitle : r.name
        let prefix = !r.isEnabled ? "Off · " : away ? "Away · " : r.attachedTo == nil ? "" : "⛓ "
        let short = name.split(separator: "/").first.map(String.init) ?? name
        let candidates = [prefix + name, prefix + String(short.prefix(4)), prefix + String(name.prefix(1))]
        for (index, title) in candidates.enumerated() {
            for size: CGFloat in index == 0 ? [15, 13, 11] : [12, 10] {
                let badge = index == 0 && size == 15
                let text = ctx.resolve(Text(verbatim: title).font(EditorStyle.body(size, .semibold)).foregroundColor(.white))
                let measured = text.measure(in: CGSize(width: 4096, height: 100))
                let pill = CGSize(width: ceil(measured.width) + (badge ? 37 : 6), height: ceil(measured.height) + (badge ? 9 : 3))
                guard let box = labels.inside(path, size: pill, preferTop: r.kind == .canvas) else { continue }
                ctx.fill(Path(roundedRect: box, cornerRadius: badge ? 8 : 5), with: .color(Theme.bg.opacity(0.78)))
                if badge {
                    ctx.draw(Text(Image(systemName: r.kind.editorSymbol)).font(.system(size: 13, weight: .semibold))
                        .foregroundColor(r.kind.editorTint), at: CGPoint(x: box.minX + 15, y: box.midY))
                }
                ctx.draw(text, at: CGPoint(x: box.midX + (badge ? 10 : 0), y: box.midY))
                return
            }
        }
    }

    /// The board renderer already maps unit coordinates to a y-down rectangle. Place that
    /// rectangle on the desk once, so a wide or turned sheet still draws under the fingertip.
    static func drawing(_ strokes: [CanvasStroke], in ctx: GraphicsContext, on shape: ACSurface.Shape, clip: Path,
                        _ m: EditorDeskMapper, memory: EditorDeskMemory, scale: CGFloat) {
        let size: CGSize, angle: Double
        switch shape {
        case .rect(_, let sides, let turn):
            size = CGSize(width: m.points(sides.x), height: m.points(sides.y))
            angle = turn
        case .circle(_, let radius):
            size = CGSize(width: m.points(2 * radius), height: m.points(2 * radius))
            angle = 0
        case .polygon: return
        }
        guard size.width > 0, size.height > 0 else { return }
        let centre = m.view(shape.centre)
        let rect = CGRect(origin: .zero, size: size)
        let finished = strokes.prefix(while: \.finished)
        let w = Int(min(4096, (size.width * scale).rounded())), h = Int(min(4096, (size.height * scale).rounded()))
        if memory.canvasInk?.width != w || memory.canvasInk?.height != h {
            memory.canvasInk = CanvasInk(width: w, height: h)
        }
        let image = memory.canvasInk?.sync(Array(finished))
        ctx.fill(clip, with: .color(Color(cgColor: CanvasModel.paper.cgColor)))
        ctx.drawLayer { layer in
            layer.clip(to: clip)
            layer.translateBy(x: centre.x, y: centre.y)
            layer.rotate(by: .radians(-angle))
            layer.translateBy(x: -size.width / 2, y: -size.height / 2)
            if let image { layer.draw(Image(decorative: image, scale: scale), in: rect) }
            layer.withCGContext { cg in
                for stroke in strokes.dropFirst(image == nil ? 0 : finished.count) {
                    CanvasRenderer.draw(stroke, in: cg, size: size)
                }
            }
        }
    }

    private func handles(_ ctx: GraphicsContext, _ r: Region, _ m: EditorDeskMapper) {
        guard !locked else { return }
        let (s, _) = model.editorShape(r, editing: true)
        let tint = r.kind.editorTint
        for (h, q) in EditorGeometry.handles(s, m) {
            if h == .rotate, case .rect(let c, let size, let a) = s {
                let top = m.view(c + EditorGeometry.rotate(EditorPoint(0, size.y / 2), a))
                var l = Path(); l.move(to: top); l.addLine(to: q)
                ctx.stroke(l, with: .color(tint.opacity(0.8)), lineWidth: 1.5)
                let rr = CGRect(x: q.x - 9, y: q.y - 9, width: 18, height: 18)
                ctx.fill(Path(ellipseIn: rr), with: .color(Theme.bg))
                ctx.stroke(Path(ellipseIn: rr), with: .color(tint), lineWidth: 1.5)
                ctx.draw(Text(Image(systemName: "arrow.clockwise")).font(.system(size: 11, weight: .bold))
                    .foregroundColor(.white), at: q)
            } else {
                let rr = CGRect(x: q.x - 5.5, y: q.y - 5.5, width: 11, height: 11)
                let hp = Path(roundedRect: rr, cornerRadius: 3)
                ctx.stroke(hp, with: .color(.black.opacity(0.72)), lineWidth: 3.5)
                ctx.fill(hp, with: .color(.white))
                ctx.stroke(hp, with: .color(tint), lineWidth: 1.5)
            }
        }
    }

    private func object(_ ctx: GraphicsContext, _ o: SurfaceObject, _ m: EditorDeskMapper, now: Double) {
        guard o.outline.count >= 2 else { return }
        var p = Path()
        p.addLines(o.outline.map(m.view)); p.closeSubpath()
        let known = o.identity.flatMap { id in model.workspace.things.first { $0.id == id } }
        let sel: EditorSelection = known.map { .thing($0.id) } ?? .object(o.id)
        let selected = selection == sel || model.setup?.selected == o.id
        let tint = known != nil ? EditorStyle.thing : EditorStyle.unknown
        let alpha = o.isCovered ? 0.4 : 1.0
        let flash = known.flatMap { memory.flashes[$0.id] }.map { max(0, 1 - (now - $0) / 0.7) } ?? 0

        if let c = o.colour { ctx.fill(p, with: .color(Color(red: c.x, green: c.y, blue: c.z).opacity(0.35 * alpha))) }
        ctx.fill(p, with: .color(tint.opacity((selected ? 0.16 : 0.06) * alpha + 0.35 * flash)))
        if selected || flash > 0 {
            var g = ctx
            g.addFilter(.blur(radius: 8))
            g.stroke(p, with: .color(tint.opacity(0.6 * max(flash, selected ? 0.6 : 0))), lineWidth: 8)
        }
        ctx.stroke(p, with: .color(tint.opacity(0.9 * alpha)),
                   style: StrokeStyle(lineWidth: selected ? 3 : 2, lineJoin: .round, dash: known == nil ? [5, 4] : []))
    }

    private func objectLabel(_ ctx: GraphicsContext, _ o: SurfaceObject, _ m: EditorDeskMapper, labels: inout EditorDeskLabels) {
        let known = o.identity.flatMap { id in model.workspace.things.first { $0.id == id } }
        let tint = known != nil ? EditorStyle.thing : EditorStyle.unknown
        let name = known?.name ?? (o.isAmbiguous ? "Look-alike" : o.hasAppearance ? "Object \(o.id)" : "Scanning…")
        var note: String? = o.text.map { EditorText.quoted($0, limit: 22) }
        if o.isCovered { note = (note.map { $0 + " · " } ?? "") + "covered" }
        let top = m.view(EditorPoint(o.centre.x, o.outline.map(\.y).max() ?? o.centre.y))
        label(ctx, name, at: CGPoint(x: top.x, y: top.y - 14), color: tint.opacity(o.isCovered ? 0.4 : 1), size: 14,
              note: note, unknown: known == nil, labels: &labels)
    }

    private func touch(_ ctx: GraphicsContext, _ t: SurfaceTouch, _ m: EditorDeskMapper, now: Double) {
        let c = m.view(t.at)
        let tip = Path(ellipseIn: CGRect(x: c.x - 11, y: c.y - 11, width: 22, height: 22))
        // A dark keyline keeps both states legible over pale paper and dark wood.
        ctx.stroke(tip, with: .color(.black.opacity(0.92)), lineWidth: 7)
        if t.isDown {
            ctx.fill(tip, with: .color(Theme.pinch))
            if let at = memory.landed[t.id], now - at < 0.55 {
                let k = (now - at) / 0.55
                let r = 14 + 32 * k
                ctx.stroke(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)),
                           with: .color(Theme.pinch.opacity(0.8 * (1 - k))), lineWidth: 3 * (1 - k) + 1)
            }
        }
        ctx.stroke(tip, with: .color(t.finger == .index ? .cyan : .white), lineWidth: 3)
        if t.finger == .index {
            let text = t.isDown ? "Touch" : "Index"
            let box = CGRect(x: min(max(c.x - 28, m.rect.minX + 4), m.rect.maxX - 60),
                             y: c.y < m.rect.minY + 44 ? c.y + 16 : c.y - 39, width: 56, height: 21)
            ctx.fill(Path(roundedRect: box, cornerRadius: 7), with: .color(.black.opacity(0.86)))
            ctx.draw(Text(text).font(.system(size: 12, weight: .bold)).foregroundColor(t.isDown ? Theme.pinch : .cyan),
                     at: CGPoint(x: box.midX, y: box.midY))
        }
    }

    /// A name on a dark pill, legible on any desk picture.
    private func label(_ ctx: GraphicsContext, _ text: String, at p: CGPoint, color: Color, size: CGFloat, note: String? = nil,
                       unknown: Bool = false, labels: inout EditorDeskLabels) {
        var t = Text(text).font(.system(size: size, weight: .bold, design: .rounded)).foregroundColor(color)
        if unknown { t = t.italic() }
        let main = ctx.resolve(t)
        let limit = CGSize(width: max(1, min(500, labels.bounds.width - 16)), height: 100)
        let ms = main.measure(in: limit)
        var noteText: GraphicsContext.ResolvedText?
        var ns = CGSize.zero
        if let note {
            let n = ctx.resolve(Text(note).font(.system(size: size - 3, weight: .medium, design: .rounded)).foregroundColor(.white.opacity(0.75)))
            ns = n.measure(in: limit); noteText = n
        }
        let w = max(ms.width, ns.width) + 16, h = ms.height + (noteText == nil ? 0 : ns.height + 1) + 8
        guard let box = labels.place(CGSize(width: w, height: h), near: p, unknown: unknown) else { return }
        ctx.fill(Path(roundedRect: box, cornerRadius: min(h / 2, 10), style: .continuous), with: .color(.black.opacity(0.55)))
        ctx.draw(main, in: CGRect(x: box.midX - ms.width / 2, y: box.minY + 4, width: ms.width, height: ms.height))
        if let noteText { ctx.draw(noteText, in: CGRect(x: box.midX - ns.width / 2, y: box.minY + ms.height + 5, width: ns.width, height: ns.height)) }
    }

    /// Touches that just landed and log lines that just named a region or a thing, for the ripples and flashes.
    private func remember(_ now: Double, touches: [SurfaceTouch]) {
        let down = Set(touches.filter(\.isDown).map(\.id))
        if down != memory.wasDown {
            for id in down.subtracting(memory.wasDown) { memory.landed[id] = now }
            memory.wasDown = down
            memory.landed = memory.landed.filter { down.contains($0.key) || now - $0.value < 1 }
        }
        let lines = model.log
        guard let last = lines.last?.id else { return }
        if !memory.primed { memory.primed = true; memory.lastLogID = last; return }
        guard last > memory.lastLogID else {
            if last < memory.lastLogID { memory.lastLogID = last }
            return
        }
        let ws = model.workspace
        let named: [(String, String)] = ws.regions.map { ($0.id, $0.name) } + ws.things.map { ($0.id, $0.name) }
        for line in lines where line.id > memory.lastLogID && line.kind != .note {
            // the longest name the line mentions ("Pad 2", not "Pad")
            if let hit = named.filter({ !$0.1.isEmpty && line.text.contains($0.1) }).max(by: { $0.1.count < $1.1.count }) {
                memory.flashes[hit.0] = now
            }
        }
        memory.lastLogID = last
    }

    // MARK: - the mouse

    private func dragGesture(_ m: EditorDeskMapper) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { v in
                if renaming != nil { commitRename() }
                deskFocused = true
                if drag == nil {
                    drag = begin(at: v.startLocation, m)
                    if case .editing = drag { dragStart = model.workspace }
                }
                let flags = NSEvent.modifierFlags
                let snapping = !flags.contains(.option)
                let p = m.desk(v.location)
                let travelled = hypot(v.translation.width, v.translation.height)
                if case .deselecting(let start) = drag, travelled >= 4 {
                    drag = .drawing(start: start, now: p, onto: nil)
                }
                switch drag {
                case .cropping(let start, let side, _):
                    guard editingArea, let coverage = model.deskPhoto.coverage else { return }
                    let delta = p - m.desk(v.startLocation)
                    let area = side == .zero ? coverage.translated(start, by: delta) : coverage.resized(start, side: side, by: delta)
                    drag = .cropping(start: start, side: side, now: area)
                case .drawing(let a, _, let onto):
                    drag = .drawing(start: a, now: p, onto: onto)
                    // Drawing first is a draft. A physical action only exists
                    // after the person chooses what this outline should do.
                    if tool == nil {
                        sketch = EditorGeometry.placement(.button, from: a, to: p, in: m,
                                                          circle: flags.contains(.shift), snapping: snapping)
                    }
                case .editing(let id, let h, let start, let from, let pose, let moved):
                    guard moved || travelled >= 3 else { return }
                    let shape: ACSurface.Shape
                    switch h {
                    case .body: shape = EditorGeometry.moved(start, by: p - from, snapping: snapping)
                    case .rotate: shape = EditorGeometry.turned(start, to: p, snapping: snapping)
                    default: shape = EditorGeometry.resized(start, h, to: p, snapping: snapping)
                    }
                    model.editorSetShape(region: id, display: shape, pose: pose)
                    drag = .editing(id: id, handle: h, start: start, from: from, pose: pose, moved: true)
                default:
                    break
                }
            }
            .onEnded { v in
                if case .cropping(let start, _, let now) = drag, editingArea, now != start {
                    model.editorSetArea(now, undoManager: undoManager)
                }
                if case .drawing(let a, _, let onto) = drag, let kind = tool {
                    _ = place(kind, from: a, to: m.desk(v.location), in: m, onto: onto, shortcut: quick)
                }
                if case .editing(_, _, _, _, _, true) = drag, let before = dragStart {
                    model.editorRemember(before, "Edit Area", undoManager)
                }
                dragStart = nil
                drag = nil
            }
    }

    static func droppedKind(_ items: [String], at q: CGPoint, in m: EditorDeskMapper) -> Region.Kind? {
        guard items.count == 1, m.rect.contains(q) else { return nil }
        if let quick = QuickArea.allCases.first(where: { $0.payload == items[0] }) { return quick.kind }
        return Region.Kind.allCases.first { items[0] == "aircontrol.area.\($0.rawValue)" }
    }

    private func knownThing(at q: CGPoint, _ m: EditorDeskMapper) -> String? {
        guard let id = objectAt(q, m)?.identity, model.workspace.things.contains(where: { $0.id == id }) else { return nil }
        return id
    }

    private func place(_ kind: Region.Kind, from start: EditorPoint, to end: EditorPoint,
                       in m: EditorDeskMapper, onto: String?, shortcut: QuickArea?) -> Bool {
        guard !locked, let shape = placement(kind, from: start, to: end, in: m),
              let id = model.editorPlace(kind, shape: shape, quick: shortcut, onto: onto, undoManager: undoManager) else { return false }
        tool = nil
        selection = .region(id)
        deskFocused = true
        return true
    }

    private func placement(_ tool: Region.Kind, from a: EditorPoint, to b: EditorPoint, in m: EditorDeskMapper) -> ACSurface.Shape? {
        let flags = NSEvent.modifierFlags
        return EditorGeometry.placement(tool, from: a, to: b, in: m,
                                        circle: circle || flags.contains(.shift), snapping: !flags.contains(.option))
    }

    private func begin(at q: CGPoint, _ m: EditorDeskMapper) -> EditorDeskDrag {
        if editingArea {
            let area = model.deskArea
            guard let side = m.areaSide(at: q, area: area, radius: AirControls.minDiameter / 2) else { return .idle }
            return .cropping(start: area, side: side, now: area)
        }
        let ws = model.workspace
        let p = m.desk(q)
        if tool != nil, !locked {
            guard m.rect.contains(q) else { return .idle }
            let thing = knownThing(at: q, m)
            selection = nil
            return .drawing(start: p, now: p, onto: thing)
        }
        if !locked, case .region(let id)? = selection, let r = ws.regions.first(where: { $0.id == id }) {
            let s = model.editorShape(r, editing: true).shape
            if let h = EditorGeometry.hit(s, m, at: q), h != .body {
                return .editing(id: id, handle: h, start: s, from: p, pose: r.attachedTo.flatMap { model.editorPose(thing: $0) }, moved: false)
            }
        }
        guard m.rect.contains(q) else { return .idle }
        if let r = regionAt(q, m) {
            selection = .region(r.id)
            if locked { return .idle }
            let s = model.editorShape(r, editing: true).shape
            return .editing(id: r.id, handle: .body, start: s, from: p, pose: r.attachedTo.flatMap { model.editorPose(thing: $0) }, moved: false)
        }
        if let o = objectAt(q, m) {
            let known = o.identity.flatMap { id in ws.things.first { $0.id == id }?.id }
            selection = known.map { .thing($0) } ?? .object(o.id)
        } else if !locked {
            // A click outside an existing selection still deselects it.
            // A drag from that same point can start the next area immediately.
            let deselecting = selection != nil
            selection = nil
            if deselecting { return .deselecting(start: p) }
            return .drawing(start: p, now: p, onto: nil)
        } else {
            selection = nil
        }
        return .idle
    }

    /// The region a click lands on: the selected one if it is under the mouse, else the one that would take a
    /// touch there (higher priority, then smaller).
    private func regionAt(_ q: CGPoint, _ m: EditorDeskMapper) -> Region? {
        let p = m.desk(q)
        let hits = model.workspace.regions.filter { model.editorShape($0).shape.contains(p) }
        if case .region(let id)? = selection, let r = hits.first(where: { $0.id == id }) { return r }
        return hits.max { a, b in
            a.priority != b.priority ? a.priority < b.priority : EditorGeometry.area(a.shape) > EditorGeometry.area(b.shape)
        }
    }

    private func objectAt(_ q: CGPoint, _ m: EditorDeskMapper) -> SurfaceObject? {
        let p = m.desk(q)
        return visibleObjects.first { o in
            ACSurface.Shape.polygon(o.outline).contains(p) || hypot(m.view(o.centre).x - q.x, m.view(o.centre).y - q.y) < 14
        }
    }

    // MARK: - the keyboard

    private func key(_ press: KeyPress) -> KeyPress.Result {
        guard renaming == nil, model.setup == nil else { return .ignored }
        if editingArea {
            if press.key == .escape { drag = nil; adjusting = false; return .handled }
            return .ignored
        }
        if press.key == .escape {
            if case .editing(let id, _, _, _, _, true) = drag, let before = dragStart, !locked,
               let old = before.regions.first(where: { $0.id == id }),
               let i = model.workspace.regions.firstIndex(where: { $0.id == id }) {
                model.workspace.regions[i].shape = old.shape
            }
            drag = nil; dragStart = nil; tool = nil; sketch = nil; selection = nil
            return .handled
        }
        guard case .region(let id)? = selection, !locked,
              let r = model.workspace.regions.first(where: { $0.id == id }) else { return .ignored }
        if press.key == .delete || press.key == .deleteForward {
            model.editorDeleteRegion(id, undoManager: undoManager); selection = nil; return .handled
        }
        let step = press.modifiers.contains(.option) ? 0.001 : EditorGeometry.grid
        var d = EditorPoint.zero
        switch press.key {
        case .leftArrow: d.x = -step
        case .rightArrow: d.x = step
        case .upArrow: d.y = step
        case .downArrow: d.y = -step
        case .return: beginRename(region: r); return .handled
        default: return .ignored
        }
        let pose = r.attachedTo.flatMap { model.editorPose(thing: $0) }
        let s = model.editorShape(r, editing: true).shape
        let before = model.workspace
        model.editorSetShape(region: id, display: s.moved(by: d, turnedBy: 0, about: .zero), pose: pose)
        model.editorRemember(before, "Move Area", undoManager)
        return .handled
    }

    // MARK: - renaming in place

    private func beginRename(at q: CGPoint, _ m: EditorDeskMapper) {
        guard let r = regionAt(q, m) else { return }
        selection = .region(r.id)
        drag = nil
        beginRename(region: r)
    }

    private func beginRename(region r: Region) {
        renaming = r.id
        renameText = r.name
        DispatchQueue.main.async { renameFocused = true }
    }

    private func commitRename() {
        guard let id = renaming else { return }
        let name = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !locked, !name.isEmpty, let i = model.workspace.regions.firstIndex(where: { $0.id == id }) { model.workspace.regions[i].name = name }
        renaming = nil
        renameFocused = false
        deskFocused = true
    }

    @ViewBuilder private func renameField(_ m: EditorDeskMapper) -> some View {
        if let id = renaming, let r = model.workspace.regions.first(where: { $0.id == id }) {
            let c = m.view(model.editorShape(r).shape.centre)
            TextField("Name", text: $renameText)
                .textFieldStyle(.plain)
                .font(.system(size: 17, weight: .bold, design: .rounded))
                .multilineTextAlignment(.center)
                .foregroundStyle(r.kind.editorTint)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .frame(width: 200)
                .background(Color.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(r.kind.editorTint, lineWidth: 2))
                .focused($renameFocused)
                .onSubmit { commitRename() }
                .onExitCommand { renaming = nil; deskFocused = true }
                .onChange(of: renameFocused) { _, f in if !f, renaming != nil { commitRename() } }
                .help("Press Return to keep the new name or Escape to cancel.")
                .position(c)
        }
    }
}

// MARK: - the desk photograph

/// Keep the desk coordinates with each picture. A clean picture may have been taken
/// before an edge was dragged, and must never stretch to fill a different crop.
struct EditorDeskLayer {
    let image: CGImage
    let area: DeskArea

    /// Use the phone picture before warping it. A lap at the edge of the desk may
    /// have no tracked hand, and is hard to recognise after the perspective change.
    static func people(in image: CGImage) -> CVPixelBuffer? {
        let request = VNGeneratePersonSegmentationRequest()
        request.qualityLevel = .fast
        request.outputPixelFormat = kCVPixelFormatType_OneComponent8
        try? VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        return request.results?.first?.pixelBuffer
    }

    /// Transparent means this point has never been clear. Keep its last clear colour
    /// under a hand, its forearm or a person, and update the rest of the desk.
    static func cleaned(_ desk: DeskImage, hands: [[EditorPoint]], people: CVPixelBuffer?,
                        fromDesk: simd_double3x3, previous: EditorDeskLayer?) -> EditorDeskLayer? {
        let w = desk.width, h = desk.height, res = desk.metresPerPixel
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let bytes = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        ctx.clear(CGRect(x: 0, y: 0, width: w, height: h))
        if let old = previous {
            // Quartz draws from the bottom left. The pixel buffer starts at the far edge.
            let p = (old.area.lo - desk.lo) / res, size = old.area.size / res
            ctx.draw(old.image, in: CGRect(x: p.x, y: p.y, width: size.x, height: size.y))
        }

        // Each forearm section is short. Its bounds plus 3 cm cover the gap between
        // a tracked landmark and the edge of a sleeve, even with a late preview.
        var covered = [Bool](repeating: false, count: w * h)
        for polygon in hands where !polygon.isEmpty {
            let lo = polygon.reduce(polygon[0], simd_min) - 0.03
            let hi = polygon.reduce(polygon[0], simd_max) + 0.03
            let a = simd_clamp(desk.pixel(of: EditorPoint(lo.x, hi.y)), .zero, EditorPoint(Double(w), Double(h)))
            let b = simd_clamp(desk.pixel(of: EditorPoint(hi.x, lo.y)), .zero, EditorPoint(Double(w), Double(h)))
            for j in Int(a.y)..<Int(ceil(b.y)) {
                for i in Int(a.x)..<Int(ceil(b.x)) { covered[j * w + i] = true }
            }
        }

        if let people, CVPixelBufferLockBaseAddress(people, .readOnly) != kCVReturnSuccess { return nil }
        defer { if let people { CVPixelBufferUnlockBaseAddress(people, .readOnly) } }
        let mask = people.flatMap { CVPixelBufferGetBaseAddress($0)?.assumingMemoryBound(to: UInt8.self) }
        let mw = people.map(CVPixelBufferGetWidth) ?? 0, mh = people.map(CVPixelBufferGetHeight) ?? 0
        let stride = people.map(CVPixelBufferGetBytesPerRow) ?? 0
        for j in 0..<h {
            for i in 0..<w {
                let k = j * w + i
                if covered[k] { continue }
                if let mask {
                    let p = fromDesk * SIMD3(desk.centre(ofPixel: i, j), 1)
                    let x = Int(p.x / p.z * Double(mw)), y = Int(p.y / p.z * Double(mh))
                    guard x >= 0, y >= 0, x < mw, y < mh, mask[y * stride + x] < 32 else { continue }
                }
                bytes[4 * k] = UInt8(clamping: Int(desk.red[k] * 255 + 0.5))
                bytes[4 * k + 1] = UInt8(clamping: Int(desk.green[k] * 255 + 0.5))
                bytes[4 * k + 2] = UInt8(clamping: Int(desk.blue[k] * 255 + 0.5))
                bytes[4 * k + 3] = 255
            }
        }
        guard let image = ctx.makeImage() else { return nil }
        return EditorDeskLayer(image: image, area: DeskArea(lo: desk.lo, hi: desk.hi))
    }
}

@MainActor @Observable final class EditorDeskPhoto {
    private(set) var coverage: DeskCoverage?
    private(set) var visible: DeskCoverage?
    private var fitted: DeskArea?
    @ObservationIgnored private var previousEdge: Double?
    @ObservationIgnored private var frontEdge: Double?
    private(set) var live: EditorDeskLayer?
    private(set) var clean: EditorDeskLayer?
    @ObservationIgnored private var rectifier: DeskRectifier?
    @ObservationIgnored private var overview: DeskImage?
    @ObservationIgnored private var context: EditorDeskLayer?
    @ObservationIgnored private var busy = false
    @ObservationIgnored private var longestSide = 960.0

    /// With previews off, the camera pose still tells us when a saved crop faces
    /// the wrong side of the phone. Keep the saved layout intact for the next seat.
    func checkCrop(in bounds: DeskArea, projection: simd_double3x3, pixels: EditorPoint) {
        guard live == nil else { return }
        visible = DeskCoverage(bounds: bounds, pictureFromDesk: projection, pixels: pixels)
        coverage = visible
        // A rotated camera's bounding box includes unreachable corners. Use
        // its largest visible rectangle even if no JPEGs are being sent.
        guard let visible, let fit = coverage?.fitted(), fit.usable else { fitted = nil; return }
        if let fitted, visible.contains(fitted), simd_distance(fitted.lo, fit.lo) < 0.01,
           simd_distance(fitted.hi, fit.hi) < 0.01 { return }
        fitted = fit
    }

    func area(for requested: DeskArea?) -> DeskArea? {
        if let requested, requested.usable, visible?.contains(requested) != false { return requested }
        return fitted
    }

    /// The wider, dimmed context is needed only while dragging the crop. Reuse the
    /// finder's existing 2 mm picture without making another full-size warp.
    func adjustmentPicture() -> EditorDeskLayer? {
        if let context { return context }
        guard let overview, let image = overview.cgImage() else { return nil }
        context = EditorDeskLayer(image: image, area: DeskArea(lo: overview.lo, hi: overview.hi))
        return context
    }

    @discardableResult func crop(_ area: DeskArea) -> DeskImage? {
        let resolution = max(0.001, simd_reduce_max(area.size) / longestSide)
        guard let desk = rectifier?.crop(lo: area.lo, hi: area.hi, metresPerPixel: resolution),
              let image = desk.cgImage() else { return nil }
        live = EditorDeskLayer(image: image, area: DeskArea(lo: desk.lo, hi: desk.hi))
        return desk
    }

    func update(_ image: CGImage, rectifier: DeskRectifier, overview: DeskImage,
                hands: [[EditorPoint]], requested: DeskArea?, cleanRequested: Bool) {
        let pixels = EditorPoint(Double(image.width), Double(image.height))
        let bounds = DeskArea(lo: overview.lo, hi: overview.hi)
        let projection = rectifier.inverse
        guard let visible = DeskCoverage(bounds: bounds, pictureFromDesk: projection, pixels: pixels),
              let inner = DeskCoverage(bounds: bounds, pictureFromDesk: projection, pixels: pixels, inset: 5) else { return }
        // Keep the map still through small refinements of the plane. Reserve four
        // more camera pixels for drift before a fitted corner leaves the picture.
        var fit = inner.fitted()
        guard fit.usable else { return }
        // Keep a confirmed edge through occlusion by a hand. A change in the
        // desk frame creates a new photo, and a manual crop always takes priority.
        if frontEdge == nil {
            let edge = overview.frontEdge(in: fit)
            if let edge, let previousEdge, abs(edge - previousEdge) < 0.01 {
                frontEdge = max(edge, previousEdge)
            }
            previousEdge = edge
        }
        if let frontEdge, frontEdge > fit.lo.y, frontEdge < fit.lo.y + fit.size.y * 0.36 {
            fit = DeskArea(lo: EditorPoint(fit.lo.x, frontEdge + 0.005), hi: fit.hi)
        }
        let stable = fitted.map { visible.contains($0) && simd_distance($0.lo, fit.lo) < 0.01
                                  && simd_distance($0.hi, fit.hi) < 0.01 } ?? false
        if !stable { fitted = fit }
        self.visible = visible
        coverage = inner
        self.rectifier = rectifier
        self.overview = overview
        context = nil
        guard let area = area(for: requested) else { return }
        longestSide = simd_reduce_max(pixels)
        guard let desk = crop(area), cleanRequested, !busy else { return }

        // At most one person mask in flight. Live pictures and touches never wait for Vision.
        busy = true
        let previous = clean
        let normalised = simd_double3x3(diagonal: SIMD3(1 / pixels.x, 1 / pixels.y, 1)) * projection
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let layer = EditorDeskLayer.cleaned(desk, hands: hands, people: EditorDeskLayer.people(in: image),
                                                fromDesk: normalised, previous: previous)
            DispatchQueue.main.async {
                if let layer { self?.clean = layer }
                self?.busy = false
            }
        }
    }
}
