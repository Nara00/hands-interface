import SwiftUI

/// Buttons a hand can press from the air, inside a demo's canvas: a bar of large round buttons along one edge.
///
/// Why they are not ordinary buttons: pointing in the air is about two thirds as precise as a mouse and the act
/// of pinching moves the hand (research digest, "the pointer is the weakest product", "Heisenberg effect"). So:
/// * they are big (78 pt across, never less than 56) and few;
/// * the focus is **sticky**: a pointer takes a button a little outside its edge and gives it up much farther
///   out, so a hand that sways stays on it (a tick when the focus changes);
/// * a pinch that begins while a button is in focus presses that button, and belongs to the bar from its first
///   frame to its last: the demo behind never sees it, however far the hand moves before it opens;
/// * the press is carried out when the pinch **commits** (a closing fist presses nothing), and which button it
///   was is decided where the pointer stood before the fingers began to close (`pressPos`).
///
/// A demo keeps one bar (or several), calls `update` first in its `step` and goes on with the frame it returns;
/// its view puts `AirBar(controls:)` in the chrome. The mouse stand-in presses them as a hand does, and a real
/// click works too.
@MainActor @Observable final class AirControls {
    struct Item: Identifiable, Equatable {
        let id: String
        var title: String
        /// SF Symbol name.
        var symbol: String
        /// A colour swatch instead of the symbol (a pencil colour).
        var tint: Color? = nil
        /// The tool that is selected, a switch that is on.
        var isOn = false
        /// Off: drawn dim, and a press does nothing (a switch that cannot be used right now).
        var isEnabled = true
    }
    /// Where the buttons are: a bar along one edge, or rows of larger ones in the middle of the canvas (a launcher).
    enum Edge: Equatable { case bottom, top, left, right, grid(columns: Int) }

    var items: [Item]
    let edge: Edge
    /// An item was pressed (by a hand, the stand-in or a click).
    @ObservationIgnored var onPress: (String) -> Void = { _ in }

    static let diameter: CGFloat = 78, minDiameter: CGFloat = 56, gap: CGFloat = 18, margin: CGFloat = 26
    static let gridDiameter: CGFloat = 132, gridGap: CGFloat = 36
    /// The focus is taken within the button's radius plus `take` and given up beyond its radius plus `give`.
    static let take: CGFloat = 10, give: CGFloat = 38
    /// Room left for what the shell draws: the header at the top, the sensor inset at the bottom right.
    static let header: CGFloat = 84, inset = CGSize(width: 264, height: 182)

    /// Which item each pointer has in focus (for drawing).
    private(set) var focus: [Int: String] = [:]
    /// The pinches that belong to the bar: pinch key -> the item they pressed (nil once carried out).
    @ObservationIgnored private var held: [Int: String?] = [:]
    /// When each item was last pressed (the frame clock's time), for the flash.
    private(set) var pressedAt: [String: Double] = [:]
    private(set) var time = 0.0
    @ObservationIgnored private var size = CGSize.zero

    init(edge: Edge, items: [Item]) { self.edge = edge; self.items = items }

    /// The button the mouse is over (set by `AirBar`), and the one pointed at: a hand's focus first, else the mouse's.
    var hovered: String?
    var pointedAt: String? { focus.min { $0.key < $1.key }?.value ?? hovered }

    var isHeld: Bool { !held.isEmpty }
    func isFocused(_ id: String) -> Bool { focus.values.contains(id) }

    /// One item on, the others off (a choice of tool).
    func choose(_ id: String) { for i in items.indices { items[i].isOn = items[i].id == id } }

    private var gap: CGFloat { if case .grid = edge { Self.gridGap } else { Self.gap } }
    /// Buttons per row and rows, for a grid.
    private func grid(_ columns: Int) -> (columns: Int, rows: Int) {
        let c = max(1, min(columns, items.count))
        return (c, (max(items.count, 1) + c - 1) / c)
    }

    func diameter(in size: CGSize) -> CGFloat {
        let n = CGFloat(max(items.count, 1))
        if case .grid(let columns) = edge {
            let g = grid(columns)
            let across = (size.width - 2 * Self.margin - CGFloat(g.columns - 1) * Self.gridGap) / CGFloat(g.columns)
            let down = (size.height - Self.header - Self.margin - CGFloat(g.rows - 1) * Self.gridGap) / CGFloat(g.rows)
            return min(Self.gridDiameter, max(Self.minDiameter, min(across, down)))
        }
        let along: CGFloat = switch edge {
        case .bottom: size.width - 2 * Self.margin - Self.inset.width
        case .top, .grid: size.width - 2 * Self.margin
        case .left, .right: size.height - Self.header - Self.margin - (edge == .right ? Self.inset.height : 0)
        }
        return min(Self.diameter, max(Self.minDiameter, (along - (n - 1) * Self.gap) / n))
    }

    /// Centre of item `index`, in the canvas's points (origin top left).
    func centre(of index: Int, in size: CGSize) -> CGPoint {
        let d = diameter(in: size), n = CGFloat(items.count)
        let run = n * d + (n - 1) * Self.gap, at = CGFloat(index) * (d + Self.gap) + d / 2
        switch edge {
        case .grid(let columns):
            // rows centred in the canvas below the header; a last row that is not full is centred too
            let g = grid(columns), row = index / g.columns, col = index % g.columns
            let inRow = CGFloat(min(g.columns, items.count - row * g.columns))
            let width = inRow * d + (inRow - 1) * Self.gridGap, height = CGFloat(g.rows) * d + CGFloat(g.rows - 1) * Self.gridGap
            return CGPoint(x: (size.width - width) / 2 + CGFloat(col) * (d + Self.gridGap) + d / 2,
                           y: Self.header + (size.height - Self.header - Self.margin - height) / 2 + CGFloat(row) * (d + Self.gridGap) + d / 2)
        case .bottom:
            // centred in the width the sensor inset leaves free
            return CGPoint(x: (size.width - Self.inset.width - run) / 2 + at, y: size.height - Self.margin - d / 2)
        case .top:
            return CGPoint(x: (size.width - run) / 2 + at, y: Self.header + d / 2)
        case .left:
            return CGPoint(x: Self.margin + d / 2, y: Self.header + (size.height - Self.header - Self.margin - run) / 2 + at)
        case .right:
            let free = size.height - Self.header - Self.inset.height
            return CGPoint(x: size.width - Self.margin - d / 2, y: Self.header + (free - run) / 2 + at)
        }
    }

    /// The item a point takes into focus. `current`, the one that pointer already has, keeps it until the point
    /// is well away from it or inside another button's own disc.
    private func item(at p: CGPoint, current: String?, in size: CGSize) -> String? {
        let r = diameter(in: size) / 2
        var nearest: (id: String, d: CGFloat)?, currentDistance: CGFloat?
        for (i, it) in items.enumerated() {
            let c = centre(of: i, in: size), d = hypot(p.x - c.x, p.y - c.y)
            if nearest == nil || d < nearest!.d { nearest = (it.id, d) }
            if it.id == current { currentDistance = d }
        }
        guard let n = nearest else { return nil }
        if let current, let cd = currentDistance, cd <= r + Self.give, n.id == current || n.d > r { return current }
        return n.d <= r + Self.take ? n.id : nil
    }

    /// One frame. Returns the frame for the demo: the same hands, without the pinches that are the bar's.
    func update(_ input: InputFrame, size: CGSize) -> InputFrame {
        self.size = size
        time = input.time
        var out = input
        var seen = Set<Int>(), next: [Int: String] = [:]
        for (k, p) in input.pointers.enumerated() {
            let key = p.pinchKey
            if p.began, held[key] == nil, let id = item(at: p.pressPx(size), current: focus[p.id], in: size) {
                held[key] = .some(id)
            }
            if let h = held[key] {
                seen.insert(key)
                if let id = h {
                    next[p.id] = id                                   // the focus stays on what is being pressed
                    // (a pinch taken back as a fist never commits: it presses nothing)
                    if p.committed { press(id); held[key] = .some(nil) }
                }
                if p.ended || !(p.isPinching || p.began) { held[key] = nil }
                out.pointers[k].removePinch()
                continue
            }
            // a hand that is pinching for the demo (it drags, it draws) takes no button into focus on its way past
            if !p.isPinching, let id = item(at: p.px(size), current: focus[p.id], in: size) { next[p.id] = id }
        }
        for key in held.keys where !seen.contains(key) { held[key] = nil }      // its pinch is gone, its end unseen
        if !held.isEmpty { out.engineTwoHand = nil }
        if next.contains(where: { focus[$0.key] != $0.value }) { SoundEngine.shared.play(.tick, gain: 0.7) }
        if next != focus { focus = next }
        return out
    }

    /// Carries a press out (also what a click does).
    func press(_ id: String) {
        guard items.contains(where: { $0.id == id && $0.isEnabled }) else { return }
        pressedAt[id] = time
        SoundEngine.shared.play(.select)
        onPress(id)
    }

    /// Forgets the hands (the demo stopped receiving input). Nothing is pressed.
    func cancel() { held = [:]; if !focus.isEmpty { focus = [:] } }
}

/// The bar's picture: put it in the demo's chrome, over the whole canvas.
struct AirBar: View {
    let controls: AirControls

    var body: some View {
        GeometryReader { geo in
            let d = controls.diameter(in: geo.size)
            ForEach(Array(controls.items.enumerated()), id: \.element.id) { i, item in
                AirButtonFace(item: item, focused: controls.isFocused(item.id),
                              flash: controls.pressedAt[item.id].map { controls.time - $0 < 0.18 } ?? false, diameter: d)
                    .position(controls.centre(of: i, in: geo.size))
                    .onTapGesture { controls.press(item.id) }
                    .onHover { over in if over { controls.hovered = item.id } else if controls.hovered == item.id { controls.hovered = nil } }
            }
        }
    }
}

private struct AirButtonFace: View {
    let item: AirControls.Item
    let focused: Bool
    let flash: Bool
    let diameter: CGFloat

    var body: some View {
        ZStack {
            Circle().fill(.ultraThinMaterial)
            Circle().fill(Color.white.opacity(flash ? 0.45 : (focused ? 0.16 : 0.04)))
            if item.isOn, item.tint == nil { Circle().fill(Theme.accent.opacity(0.34)) }
            if let tint = item.tint {
                Circle().fill(tint).padding(diameter * 0.2)
            } else {
                VStack(spacing: 3) {
                    Image(systemName: item.symbol).font(.system(size: diameter * 0.3, weight: .semibold))
                    Text(item.title).font(.system(size: max(diameter * 0.13, 9.5), weight: .semibold, design: .rounded)).lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                .foregroundStyle(.white.opacity(item.isOn || focused ? 1 : 0.78))
                .padding(.horizontal, 6)
            }
            Circle().strokeBorder(item.isOn ? Theme.accent : Color.white.opacity(focused ? 0.75 : 0.14), lineWidth: item.isOn ? 3.5 : (focused ? 2.5 : 1))
        }
        .frame(width: diameter, height: diameter)
        .opacity(item.isEnabled ? 1 : 0.35)
        .scaleEffect(focused ? 1.12 : 1)
        .shadow(color: .black.opacity(0.35), radius: focused ? 14 : 6, y: 3)
        .animation(.easeOut(duration: 0.12), value: focused)
        .animation(.easeOut(duration: 0.15), value: flash)
        .contentShape(Circle())
        .accessibilityLabel(item.title)
    }
}

extension AirControls {
    /// What the bar promises a demo, on scripted pointers: the focus is sticky; a pinch begun on a button presses
    /// it once, on its commit, and never reaches the demo; a pinch begun elsewhere stays the demo's while it
    /// passes over the bar; a pinch taken back as a fist presses nothing.
    static func selfCheck() -> [String: Any] {
        var out: [String: Any] = [:]
        func check(_ name: String, _ pass: Bool, _ seen: Any) { out[name] = ["pass": pass, "seen": "\(seen)"] }
        let size = CGSize(width: 1280, height: 800)
        func bar() -> (AirControls, () -> [String]) {
            let c = AirControls(edge: .bottom, items: ["a", "b", "c"].map { Item(id: $0, title: $0, symbol: "circle") })
            var pressed: [String] = []
            c.onPress = { pressed.append($0) }
            return (c, { pressed })
        }
        func pointer(_ at: CGPoint, pinching: Bool = false, began: Bool = false, committed: Bool = false, ended: Bool = false,
                     fist: Bool = false, serial: Int = 0, press: CGPoint? = nil) -> Pointer {
            var p = Pointer(id: 1, pos: CGPoint(x: at.x / size.width, y: at.y / size.height), pinchPos: .zero, isPinching: pinching,
                            began: began, ended: ended, isRight: true, isFist: false, aperture: pinching ? 0.1 : 1, size: 0.25,
                            isMouse: false, hand: nil)
            p.committed = committed; p.pinchSerial = serial
            p.cancelled = fist; p.cancelledAsFist = fist
            if let press { p.pressPos = CGPoint(x: press.x / size.width, y: press.y / size.height) }
            return p
        }
        var t = 0.0
        func frame(_ p: Pointer) -> InputFrame { t += 1.0 / 120; return InputFrame(time: t, pointers: [p], imageSize: CGSize(width: 1920, height: 1080), engineTwoHand: nil) }
        let wasMuted = SoundEngine.shared.isMuted
        SoundEngine.shared.isMuted = true
        defer { SoundEngine.shared.isMuted = wasMuted }

        do {    // sticky focus
            let (c, _) = bar()
            let a = c.centre(of: 0, in: size), b = c.centre(of: 1, in: size), r = c.diameter(in: size) / 2
            _ = c.update(frame(pointer(CGPoint(x: a.x, y: a.y - r - take - 4))), size: size)
            let outside = c.focus[1]
            _ = c.update(frame(pointer(a)), size: size)
            _ = c.update(frame(pointer(CGPoint(x: a.x, y: a.y - r - give + 4))), size: size)
            let kept = c.focus[1]
            _ = c.update(frame(pointer(CGPoint(x: a.x, y: a.y - r - give - 4))), size: size)
            let gone = c.focus[1]
            _ = c.update(frame(pointer(a)), size: size)
            _ = c.update(frame(pointer(CGPoint(x: b.x - r + 4, y: b.y))), size: size)
            check("theFocusIsSticky", outside == nil && kept == "a" && gone == nil && c.focus[1] == "b",
                  "outside \(outside ?? "-") kept \(kept ?? "-") beyond \(gone ?? "-") neighbour \(c.focus[1] ?? "-")")
        }
        do {    // a pinch on a button: pressed once, on the commit, and the demo sees none of it
            let (c, pressed) = bar()
            let b = c.centre(of: 1, in: size), far = CGPoint(x: 200, y: 200)
            _ = c.update(frame(pointer(b)), size: size)
            let f1 = c.update(frame(pointer(b, pinching: true, began: true, serial: 7, press: b)), size: size)
            let before = pressed()
            let f2 = c.update(frame(pointer(far, pinching: true, committed: true, serial: 7, press: b)), size: size)
            let f3 = c.update(frame(pointer(far, ended: true, serial: 7, press: b)), size: size)
            let f4 = c.update(frame(pointer(far)), size: size)
            let quiet = [f1, f2, f3].allSatisfy { !$0.pointers[0].isPinching && !$0.pointers[0].began && !$0.pointers[0].ended && !$0.pointers[0].committed }
            check("aPinchOnAButtonPressesItOnceAndIsNotTheDemos", before.isEmpty && pressed() == ["b"] && quiet && !c.isHeld && f4.pointers.count == 1,
                  "before the commit \(before) pressed \(pressed()) the demo saw a pinch \(!quiet) still held \(c.isHeld)")
        }
        do {    // a quick click, all in one frame
            let (c, pressed) = bar()
            let a = c.centre(of: 0, in: size)
            _ = c.update(frame(pointer(a)), size: size)
            let f = c.update(frame(pointer(a, began: true, committed: true, ended: true, serial: 9, press: a)), size: size)
            check("aQuickClickPresses", pressed() == ["a"] && !f.pointers[0].began && !f.pointers[0].ended && !c.isHeld, "pressed \(pressed()) held \(c.isHeld)")
        }
        do {    // a pinch begun elsewhere is the demo's, over the bar too
            let (c, pressed) = bar()
            let a = c.centre(of: 0, in: size), far = CGPoint(x: 200, y: 200)
            let f1 = c.update(frame(pointer(far, pinching: true, began: true, serial: 11, press: far)), size: size)
            let f2 = c.update(frame(pointer(a, pinching: true, committed: true, serial: 11, press: far)), size: size)
            let during = c.focus        // (once it has let go over a button, that button is in focus: it hovers there)
            let f3 = c.update(frame(pointer(a, ended: true, serial: 11, press: far)), size: size)
            check("aPinchBegunElsewhereStaysTheDemos", pressed().isEmpty && f1.pointers[0].began && f2.pointers[0].isPinching && f2.pointers[0].committed
                    && f3.pointers[0].ended && during.isEmpty, "pressed \(pressed()) focus while pinching \(during)")
        }
        do {    // taken back as a fist: nothing
            let (c, pressed) = bar()
            let a = c.centre(of: 0, in: size)
            _ = c.update(frame(pointer(a)), size: size)
            _ = c.update(frame(pointer(a, pinching: true, began: true, serial: 13, press: a)), size: size)
            let f = c.update(frame(pointer(a, ended: true, fist: true, serial: 13, press: a)), size: size)
            check("aFistPressesNothing", pressed().isEmpty && !c.isHeld && !f.pointers[0].ended, "pressed \(pressed()) held \(c.isHeld)")
        }
        out["pass"] = !out.values.contains { ($0 as? [String: Any])?["pass"] as? Bool == false }
        return out
    }
}
