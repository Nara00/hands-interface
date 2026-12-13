// The workspace editor's arithmetic, kept apart from any view so `EditorChecks` can run it without a window:
// metres on the desk to points on the screen and back, the handles of a region and what dragging them does,
// snapping, the triggers each kind of target offers, and the one rule about authorisation.
import ACSurface
import CoreGraphics
import Foundation
import simd

typealias EditorPoint = SIMD2<Double>

// MARK: - metres <-> points

/// The desk's extent drawn in a view: true proportion, centred, x to the right and y AWAY from the person, so
/// y grows UP the screen.
struct EditorDeskMapper: Equatable {
    var lo: EditorPoint
    var hi: EditorPoint
    /// Where the desk lies in the view, points.
    var rect: CGRect

    init(lo: EditorPoint, hi: EditorPoint, size: CGSize, inset: CGFloat = 0) {
        self.lo = lo; self.hi = hi
        let w = max(hi.x - lo.x, 1e-6), h = max(hi.y - lo.y, 1e-6)
        let avail = CGSize(width: max(size.width - 2 * inset, 1), height: max(size.height - 2 * inset, 1))
        let aspect = CGFloat(w / h)
        var r: CGRect
        if avail.width / avail.height > aspect {
            let rw = avail.height * aspect
            r = CGRect(x: (avail.width - rw) / 2, y: 0, width: rw, height: avail.height)
        } else {
            let rh = avail.width / aspect
            r = CGRect(x: 0, y: (avail.height - rh) / 2, width: avail.width, height: rh)
        }
        rect = r.offsetBy(dx: inset, dy: inset)
    }

    /// Points per metre (the same both ways: the aspect is kept).
    var scale: Double { Double(rect.width) / max(hi.x - lo.x, 1e-6) }

    func view(_ p: EditorPoint) -> CGPoint {
        CGPoint(x: Double(rect.minX) + (p.x - lo.x) * scale, y: Double(rect.minY) + (hi.y - p.y) * scale)
    }

    func desk(_ q: CGPoint) -> EditorPoint {
        EditorPoint(lo.x + (Double(q.x) - Double(rect.minX)) / scale, hi.y - (Double(q.y) - Double(rect.minY)) / scale)
    }

    func points(_ metres: Double) -> CGFloat { CGFloat(metres * scale) }

    func viewRect(_ area: DeskArea) -> CGRect {
        CGRect(origin: view(EditorPoint(area.lo.x, area.hi.y)),
               size: CGSize(width: points(area.size.x), height: points(area.size.y)))
    }

    /// The whole edge can be grabbed. Reserve its middle for single-axis resizing
    /// even when the two corner targets almost meet.
    func areaSide(at q: CGPoint, area: DeskArea, radius: CGFloat) -> SIMD2<Int>? {
        let box = viewRect(area)
        guard box.insetBy(dx: -radius, dy: -radius).contains(q) else { return nil }
        func side(_ p: CGFloat, _ low: CGFloat, _ high: CGFloat) -> Int {
            let reach = min(radius, (high - low) / 3)
            return p <= low + reach ? -1 : (p >= high - reach ? 1 : 0)
        }
        // Zero is the interior handle: move the whole frame without resizing.
        return SIMD2(side(q.x, box.minX, box.maxX), -side(q.y, box.minY, box.maxY))
    }
}

// MARK: - a thing's pose

/// How a known thing has moved since its regions were drawn (they are stored in its home pose): the same
/// transform as `Shape.moved(by:turnedBy:about:)`, and its inverse for writing an edit back.
struct EditorThingPose: Equatable {
    var d: EditorPoint
    var a: Double
    var pivot: EditorPoint

    init(home: EditorPoint, homeAngle: Double, centre: EditorPoint, angle: Double?) {
        d = centre - home; a = (angle ?? homeAngle) - homeAngle; pivot = home
    }

    func apply(_ s: ACSurface.Shape) -> ACSurface.Shape { s.moved(by: d, turnedBy: a, about: pivot) }
    func invert(_ s: ACSurface.Shape) -> ACSurface.Shape { s.moved(by: -d, turnedBy: 0, about: .zero).moved(by: .zero, turnedBy: -a, about: pivot) }
}

// MARK: - handles

/// A part of a selected region the mouse can take hold of.
enum EditorHandle: Hashable {
    /// A corner (both non-zero) or the middle of an edge (one zero) of a rectangle, in its own frame: x across,
    /// y along (+1 the far side).
    case side(Int, Int)
    /// Above the far edge: turns the rectangle.
    case rotate
    /// On a circle's rim.
    case radius
    case body
}

enum EditorGeometry {
    /// The smallest a region may be across (2 cm), and the grid things snap to (1 cm).
    static let minSize = 0.02
    static let grid = 0.01
    /// Turning snaps to 15 degrees.
    static let angleStep = Double.pi / 12
    /// How far above the far edge the turning handle sits, points.
    static let rotateOffset: CGFloat = 26

    static func rotate(_ v: EditorPoint, _ a: Double) -> EditorPoint {
        let c = cos(a), s = sin(a)
        return EditorPoint(v.x * c - v.y * s, v.x * s + v.y * c)
    }

    static func snap(_ v: Double, _ step: Double = grid) -> Double { (v / step).rounded() * step }
    static func snap(_ p: EditorPoint, _ on: Bool) -> EditorPoint { on ? EditorPoint(snap(p.x), snap(p.y)) : p }

    /// Turning angle into (-pi, pi].
    static func normalised(_ a: Double) -> Double {
        var x = a.truncatingRemainder(dividingBy: 2 * .pi)
        if x > .pi { x -= 2 * .pi }
        if x <= -.pi { x += 2 * .pi }
        return x
    }

    /// Where each handle of a shape is drawn. A polygon has none (it can be moved, not reshaped here).
    static func handles(_ shape: ACSurface.Shape, _ m: EditorDeskMapper) -> [(EditorHandle, CGPoint)] {
        switch shape {
        case .rect(let c, let size, let angle):
            var out: [(EditorHandle, CGPoint)] = []
            for sy in [-1, 0, 1] {
                for sx in [-1, 0, 1] where sx != 0 || sy != 0 {
                    let local = EditorPoint(Double(sx) * size.x / 2, Double(sy) * size.y / 2)
                    out.append((.side(sx, sy), m.view(c + rotate(local, angle))))
                }
            }
            out.append((.rotate, rotateHandle(c, size, angle, m)))
            return out
        case .circle(let c, let r):
            return [(.radius, m.view(c + EditorPoint(r, 0)))]
        case .polygon:
            return []
        }
    }

    static func rotateHandle(_ c: EditorPoint, _ size: EditorPoint, _ angle: Double, _ m: EditorDeskMapper) -> CGPoint {
        let top = m.view(c + rotate(EditorPoint(0, size.y / 2), angle))
        let mid = m.view(c)
        let dx = top.x - mid.x, dy = top.y - mid.y
        let len = max(hypot(dx, dy), 1e-6)
        return CGPoint(x: top.x + dx / len * rotateOffset, y: top.y + dy / len * rotateOffset)
    }

    /// The handle under `q` (view points), the body when inside, nil otherwise. The turning handle first, then
    /// corners, then edges: where they crowd on a small region the corner wins.
    static func hit(_ shape: ACSurface.Shape, _ m: EditorDeskMapper, at q: CGPoint, tolerance: CGFloat = 9) -> EditorHandle? {
        let hs = handles(shape, m)
        func near(_ p: CGPoint) -> Bool { hypot(p.x - q.x, p.y - q.y) <= tolerance }
        if let r = hs.first(where: { $0.0 == .rotate && near($0.1) }) { return r.0 }
        if let r = hs.first(where: { if case .side(let x, let y) = $0.0 { return x != 0 && y != 0 && near($0.1) }; return false }) { return r.0 }
        if let r = hs.first(where: { $0.0 != .rotate && near($0.1) }) { return r.0 }
        return shape.contains(m.desk(q)) ? .body : nil
    }

    /// The shape with one handle dragged to `p` (desk metres): the opposite side stays where it was, the region
    /// keeps its turn, and no side goes below `minSize`. Snapping rounds the sizes to the grid.
    static func resized(_ shape: ACSurface.Shape, _ handle: EditorHandle, to p: EditorPoint, snapping: Bool) -> ACSurface.Shape {
        switch (shape, handle) {
        case (.rect(let c, let size, let angle), .side(let sx, let sy)):
            let q = rotate(p - c, -angle)
            var newSize = size, newLocal = EditorPoint.zero
            if sx != 0 {
                let anchor = -Double(sx) * size.x / 2
                var w = max(minSize, Double(sx) * (q.x - anchor))
                if snapping { w = max(minSize, snap(w)) }
                newSize.x = w; newLocal.x = anchor + Double(sx) * w / 2
            }
            if sy != 0 {
                let anchor = -Double(sy) * size.y / 2
                var h = max(minSize, Double(sy) * (q.y - anchor))
                if snapping { h = max(minSize, snap(h)) }
                newSize.y = h; newLocal.y = anchor + Double(sy) * h / 2
            }
            return .rect(centre: c + rotate(newLocal, angle), size: newSize, angle: angle)
        case (.circle(let c, _), .radius):
            var r = max(minSize / 2, simd_length(p - c))
            if snapping { r = max(minSize / 2, snap(r)) }
            return .circle(centre: c, radius: r)
        default:
            return shape
        }
    }

    /// A rectangle turned so its far side faces `p`. Snapping: to 15 degrees.
    static func turned(_ shape: ACSurface.Shape, to p: EditorPoint, snapping: Bool) -> ACSurface.Shape {
        guard case .rect(let c, let size, _) = shape else { return shape }
        let v = p - c
        guard simd_length(v) > 1e-9 else { return shape }
        var a = atan2(v.y, v.x) - .pi / 2
        if snapping { a = snap(a, angleStep) }
        return .rect(centre: c, size: size, angle: normalised(a))
    }

    /// Moved by `delta`; snapping puts the centre on the grid.
    static func moved(_ shape: ACSurface.Shape, by delta: EditorPoint, snapping: Bool) -> ACSurface.Shape {
        let target = snap(shape.centre + delta, snapping)
        return shape.moved(by: target - shape.centre, turnedBy: 0, about: .zero)
    }

    /// A new region's shape from a drag between two desk points. Nil for a click (under 1 cm either way);
    /// otherwise at least `minSize` across. A circle is centred where the drag began.
    static func drawn(from a: EditorPoint, to b: EditorPoint, circle: Bool, snapping: Bool) -> ACSurface.Shape? {
        let a = snap(a, snapping), b = snap(b, snapping)
        if circle {
            var r = simd_length(b - a)
            guard r >= 0.01 else { return nil }
            if snapping { r = snap(r) }
            return .circle(centre: a, radius: max(minSize / 2, r))
        }
        let d = simd_abs(b - a)
        guard max(d.x, d.y) >= 0.01 else { return nil }
        let size = EditorPoint(max(minSize, d.x), max(minSize, d.y))
        // grow a too-thin side away from where the drag began, so the grabbed corner stays put
        let sx: Double = b.x >= a.x ? 1 : -1, sy: Double = b.y >= a.y ? 1 : -1
        let centre = a + EditorPoint(sx * size.x / 2, sy * size.y / 2)
        return .rect(centre: centre, size: size, angle: 0)
    }

    /// Placement and hover share this calculation so a click lands exactly where the preview was.
    /// A few points of mouse jitter still count as a click, even near a grid boundary.
    static func placement(_ kind: Region.Kind?, from start: EditorPoint, to end: EditorPoint,
                          in map: EditorDeskMapper, circle: Bool, snapping: Bool) -> ACSurface.Shape? {
        guard let kind else { return nil }
        let available = map.hi - map.lo
        guard simd_reduce_min(available) >= minSize else { return nil }
        let centre: EditorPoint
        var size: EditorPoint
        if map.points(simd_distance(start, end)) >= 4,
           let drawn = drawn(from: start, to: simd_clamp(end, map.lo, map.hi), circle: circle, snapping: snapping) {
            centre = drawn.centre
            switch drawn {
            case .rect(_, let sides, _): size = sides
            case .circle(_, let radius): size = EditorPoint(repeating: 2 * radius)
            case .polygon: return nil
            }
        } else {
            centre = snap(start, snapping)
            // Metres. Leave room for more than one control even on a small desk.
            switch kind {
            case .trackpad: size = EditorPoint(0.22, 0.16)
            case .button: size = EditorPoint(0.10, 0.07)
            case .slider: size = EditorPoint(0.20, 0.05)
            case .pad: size = EditorPoint(0.14, 0.14)
            case .canvas: size = EditorPoint(0.24, 0.18)
            }
            if circle { size = EditorPoint(repeating: size.x) }
        }
        // Keep the entire control reachable when the pointer is close to a crop edge.
        size = simd_min(size, available)
        if circle { size = EditorPoint(repeating: simd_reduce_min(size)) }
        let position = simd_clamp(centre, map.lo + size / 2, map.hi - size / 2)
        return circle ? .circle(centre: position, radius: size.x / 2)
                      : .rect(centre: position, size: size, angle: 0)
    }

    /// Width and depth (or diameter) in centimetres, for a label.
    static func sizeText(_ shape: ACSurface.Shape) -> String {
        func cm(_ v: Double) -> String { String(format: v * 100 >= 10 ? "%.0f" : "%.1f", v * 100) }
        switch shape {
        case .rect(_, let s, let a):
            let deg = Int((a * 180 / .pi).rounded())
            return "\(cm(s.x)) × \(cm(s.y)) cm" + (deg == 0 ? "" : " · \(deg)°")
        case .circle(_, let r): return "⌀ \(cm(2 * r)) cm"
        case .polygon(let p): return "\(p.count) corners"
        }
    }

    static func area(_ shape: ACSurface.Shape) -> Double {
        switch shape {
        case .rect(_, let s, _): return s.x * s.y
        case .circle(_, let r): return .pi * r * r
        case .polygon(let p):
            guard p.count >= 3 else { return 0 }
            var a = 0.0
            for i in p.indices { let j = (i + 1) % p.count; a += p[i].x * p[j].y - p[j].x * p[i].y }
            return abs(a) / 2
        }
    }
}

// MARK: - what may be mapped, and authorisation

/// What a mapping is attached to, as far as which triggers make sense.
enum EditorTarget: Equatable {
    case region(Region.Kind)
    case thing
}

enum EditorRules {
    /// The triggers offered for a target, in the order shown.
    static func triggers(for target: EditorTarget) -> [Trigger] {
        let dirs: [Direction] = [.left, .right, .up, .down]
        switch target {
        case .region(.button):
            var t: [Trigger] = []
            for fingers in 1...4 { for count in 1...3 { t.append(.tap(count: count, fingers: fingers)) } }
            t += (1...3).map { .knock(count: $0) }
            t.append(.hold(fingers: 1))
            t += dirs.map { .swipe($0, fingers: 1) }
            t += [.touchDown, .touchUp]
            return t
        case .region(.slider), .region(.pad):
            return [.slide]
        case .region(.trackpad):
            var t: [Trigger] = []
            for fingers in [3, 4] { t += dirs.map { .swipe($0, fingers: fingers) } }
            for fingers in [3, 4] { for count in 1...2 { t.append(.tap(count: count, fingers: fingers)) } }
            return t
        case .region(.canvas):
            return (1...3).map { .knock(count: $0) }
        case .thing:
            return [.placed, .removed, .turn, .move, .tap(count: 1, fingers: 1), .tap(count: 2, fingers: 1)] + (1...3).map { .knock(count: $0) }
        }
    }

    /// Triggers with a value that lasts (a drive, not a one-off action).
    static func isContinuous(_ t: Trigger) -> Bool {
        switch t {
        case .pinch, .rotate, .slide, .turn, .move: return true
        default: return false
        }
    }

    /// The drives offered for a continuous trigger.
    static func drives(for t: Trigger) -> [EditorDriveKind] {
        switch t {
        case .turn: return [.volume, .brightness, .objectSteps, .keys, .scroll, .zoom, .canvasBrushSize, .canvasOpacity, .canvasHue]
        case .slide: return [.volume, .brightness, .keys, .scroll, .canvasBrushSize, .canvasOpacity, .canvasHue]
        case .move: return [.pointer, .scroll, .objectSteps, .keys, .volume, .brightness]
        case .pinch: return [.zoom, .keys]
        case .rotate: return [.rotation, .volume, .keys]
        default: return []
        }
    }

    /// The mapping with a new action. Any change of the action takes its authorisation away: what the person
    /// said yes to is no longer what would run.
    static func setting(_ action: Action, on m: Mapping) -> Mapping {
        var m = m
        if m.action != action { m.action = action; m.isAuthorized = false }
        return m
    }

    /// The person's answer to "Allow this to run", applied only if the mapping still holds exactly what they
    /// were shown (`asked`); nothing else ever sets `isAuthorized` to true.
    static func authorising(_ m: Mapping, asked: Mapping, answer: Bool) -> Mapping {
        guard m.id == asked.id, m.action == asked.action, m.action.needsAuthorization else { return m }
        var m = m
        m.isAuthorized = answer
        return m
    }

    /// The mapping with a new trigger: a continuous one drives something (and has no action), a discrete one
    /// does an action (and drives nothing).
    static func setting(_ t: Trigger, on m: Mapping) -> Mapping {
        var m = m
        let old = m.trigger
        let wasContinuous = isContinuous(m.trigger)
        m.trigger = t
        if isContinuous(t) {
            m = setting(.none, on: m)
            let offered = drives(for: t)
            if m.drives.map({ !offered.contains(EditorDriveKind($0)) }) ?? true { m.drives = offered.first?.make(for: t) }
            if case .objectSteps(let steps) = m.drives, t != old {
                m.drives = .objectSteps(ObjectSteps(steps.output, trigger: t, reversed: steps.reversed))
            }
            if !wasContinuous { m.curve = defaultCurve(for: t) }
        } else {
            m.drives = nil
        }
        return m
    }

    static func defaultCurve(for t: Trigger) -> Drive.Curve {
        switch t {
        case .turn, .rotate: return Drive.Curve(gain: 0.16, deadZone: 0, step: 0)     // a full turn is the whole range
        default: return Drive.Curve()
        }
    }

    static func newMapping(target: String, kind: EditorTarget) -> Mapping {
        let first = triggers(for: kind).first ?? .tap(count: 1, fingers: 1)
        var m = Mapping(target: target, trigger: .tap(count: 1, fingers: 1))
        m = setting(first, on: m)
        if !isContinuous(first) { m.action = .media(.playPause) }
        return m
    }

    /// The code of an action that runs code, nil for the rest.
    static func code(_ a: Action) -> String? {
        switch a {
        case .shortcut(let s), .appleScript(let s), .shell(let s): return s
        default: return nil
        }
    }

    /// The same kind of action with other code.
    static func withCode(_ a: Action, _ text: String) -> Action {
        switch a {
        case .shortcut: return .shortcut(text)
        case .appleScript: return .appleScript(text)
        case .shell: return .shell(text)
        default: return a
        }
    }
}

/// The kinds of `Drive`, for a picker; `make` gives one with sensible numbers.
enum EditorDriveKind: String, CaseIterable, Identifiable {
    case volume, brightness, pointer, scroll, zoom, rotation, keys, objectSteps, canvasBrushSize, canvasOpacity, canvasHue
    var id: String { rawValue }

    init(_ d: Drive) {
        switch d {
        case .volume: self = .volume
        case .brightness: self = .brightness
        case .pointer: self = .pointer
        case .scroll: self = .scroll
        case .zoom: self = .zoom
        case .rotation: self = .rotation
        case .objectSteps: self = .objectSteps
        case .keys: self = .keys
        case .canvasBrushSize: self = .canvasBrushSize
        case .canvasOpacity: self = .canvasOpacity
        case .canvasHue: self = .canvasHue
        }
    }

    func make(for t: Trigger) -> Drive {
        switch self {
        case .volume: return .volume
        case .brightness: return .brightness
        case .pointer: return .pointer
        case .scroll: return .scroll
        case .zoom: return .zoom
        case .rotation: return .rotation
        case .objectSteps: return .objectSteps(ObjectSteps(.windows, trigger: t))
        case .keys:
            // right and left arrows, one press per 20 degrees of turn or 2 cm of travel
            return .keys(forward: KeyStroke(key: 124), back: KeyStroke(key: 123), per: t == .turn || t == .rotate ? 0.35 : (t == .pinch ? 0.1 : 0.02))
        case .canvasBrushSize: return .canvasBrushSize
        case .canvasOpacity: return .canvasOpacity
        case .canvasHue: return .canvasHue
        }
    }
}

/// Keys as macOS numbers them, and their names (US layout, as printed on the keys).
enum EditorKeys {
    static let names: [UInt16: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V", 11: "B", 12: "Q", 13: "W", 14: "E", 15: "R",
        16: "Y", 17: "T", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9", 26: "7", 27: "-", 28: "8", 29: "0",
        30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P", 36: "↩", 37: "L", 38: "J", 39: "'", 40: "K", 41: ";", 42: "\\", 43: ",",
        44: "/", 45: "N", 46: "M", 47: ".", 48: "⇥", 49: "Space", 50: "`", 51: "⌫", 53: "⎋",
        65: "Keypad .", 67: "Keypad *", 69: "Keypad +", 71: "Clear", 75: "Keypad /", 76: "⌤", 78: "Keypad -", 81: "Keypad =",
        82: "Keypad 0", 83: "Keypad 1", 84: "Keypad 2", 85: "Keypad 3", 86: "Keypad 4", 87: "Keypad 5", 88: "Keypad 6", 89: "Keypad 7",
        91: "Keypad 8", 92: "Keypad 9",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11",
        111: "F12", 105: "F13", 107: "F14", 113: "F15", 106: "F16", 64: "F17", 79: "F18", 80: "F19", 90: "F20",
        114: "Help", 115: "↖", 116: "⇞", 117: "⌦", 119: "↘", 121: "⇟", 123: "←", 124: "→", 125: "↓", 126: "↑",
    ]

    static func name(_ key: UInt16) -> String { names[key] ?? "Key \(key)" }

    /// "Move focus to next window" as THIS Mac has it: symbolic hot key 27 of `settings` (the
    /// `AppleSymbolicHotKeys` dictionary; its parameters are a character, a key code and the modifier flags).
    /// The key sits in a different place on every layout (Command-` on a US keyboard, another key on a
    /// Spanish one), so a rule that typed it in by hand worked on one Mac only. Without the setting, the US
    /// one. `back`: the window before, which the system gives to the same key with Shift.
    static func nextWindow(back: Bool = false, settings: [String: Any]? = DeskEvents.hotKeys()) -> KeyStroke {
        var stroke = KeyStroke(key: 50, modifiers: [.command])
        if let entry = settings?["27"] as? [String: Any],
           let p = (entry["value"] as? [String: Any])?["parameters"] as? [Int], p.count >= 3, p[1] != 65535 {
            let flags = CGEventFlags(rawValue: UInt64(p[2]))
            stroke = Self.stroke(key: UInt16(p[1]), command: flags.contains(.maskCommand), option: flags.contains(.maskAlternate),
                                 control: flags.contains(.maskControl), shift: flags.contains(.maskShift), function: false)
        }
        if back { stroke.modifiers.insert(.shift) }
        return stroke
    }

    /// Keys macOS reports with the function flag set on their own (arrows, F-keys, the navigation block): the
    /// flag is not something the person held.
    static func carriesFunctionFlag(_ key: UInt16) -> Bool {
        (114...126).contains(key) || [96, 97, 98, 99, 100, 101, 103, 105, 106, 107, 109, 111, 113, 64, 79, 80, 90].contains(key)
    }

    /// A recorded key: `command`, `option`, `control`, `shift`, `function` as the event's flags say.
    static func stroke(key: UInt16, command: Bool, option: Bool, control: Bool, shift: Bool, function: Bool) -> KeyStroke {
        var m = Set<KeyStroke.Modifier>()
        if command { m.insert(.command) }
        if option { m.insert(.option) }
        if control { m.insert(.control) }
        if shift { m.insert(.shift) }
        if function, !carriesFunctionFlag(key) { m.insert(.function) }
        return KeyStroke(key: key, modifiers: m)
    }
}

/// Text that came from paper on the desk, a file, or a command: shown, never trusted.
enum EditorText {
    /// One line, at most `limit` characters, control characters gone.
    static func oneLine(_ s: String, limit: Int = 40) -> String {
        let flat = s.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) ? " " : String($0) }.joined()
        let squeezed = flat.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        return squeezed.count > limit ? String(squeezed.prefix(max(limit - 1, 1))) + "…" : squeezed
    }

    static func quoted(_ s: String, limit: Int = 28) -> String { "“" + oneLine(s, limit: limit) + "”" }

    /// A name for a new thing from what is written on it: a suggestion only.
    static func suggestedName(_ text: String?) -> String? {
        guard let t = text else { return nil }
        let s = oneLine(t, limit: 24)
        return s.isEmpty ? nil : s
    }
}
