import CoreGraphics
import Foundation
import SwiftUI
import simd

/// Cards on a board: pinch to grab (bring to front), move to drag, release to drop with inertia; two pinches
/// on the same card scale and rotate it. Pure logic plus card styles; drawn by `BoardView`.
final class BoardDemo {
    enum Style { case note(String), gradient, rings, waves, landscape, grid, bars }

    struct Card: Identifiable {
        var id: Int
        var center: CGPoint
        var size: CGSize
        var rotation: Double        // radians
        var scale: Double = 1
        var velocity = CGPoint.zero
        var spin = 0.0              // rad/s
        var hue: Double
        var style: Style
        var z: Int
        var hover = 0.0             // 0...1, animated
        var lift = 0.0              // 0...1 while held, animated
        /// Hand height above where it grabbed: lifts the held card towards the viewer (-0.4...1, smoothed).
        var elevation = 0.0
        var held = false
    }

    /// One pinch holding a card, kept under the pinch's serial (`Pointer.pinchKey`).
    struct Grab {
        var card: Int
        var offset: CGPoint         // card centre - pointer, in card-local (unrotated, unscaled) units
        var lastPos: CGPoint
        /// Path length of the palm cursor on the canvas (pixels) and of the palm over the desk in the canvas plane
        /// (metres, x and z) while held: their ratio maps the reader's release velocity onto the board.
        var pathPx = 0.0, pathMetres = 0.0
        var lastCursor: CGPoint
        var lastSpace: SIMD3<Double>
        /// Hand height (metres, `Pointer.space.y`) when the card was taken.
        var height0 = 0.0
        var height = 0.0
        /// The card as this pinch found it, motion included: what a fist taking this pinch back restores.
        var before: Snapshot
        /// Grabs numbered in the order they were taken (decides whose raise of the stacking order survives a rollback).
        var order: Int
        /// The pinch got past being taken back as a fist (its `committed` frame was seen).
        var committed = false
        var startCenter: CGPoint { before.center }
    }

    /// Everything a grab changes on a card, to put it back.
    struct Snapshot {
        var center: CGPoint, rotation: Double, scale: Double, z: Int, velocity: CGPoint, spin: Double
    }

    /// A pinch that began on a card it could not take yet (two pinches hold it, or one does and no two-hand pair could
    /// form). It waits for THAT card, never another. Whenever a place opens on the card (it is free, or one pinch holds
    /// it and a pair can form), the hand must be on the card to take the place; if it is not, the pinch gives up (it
    /// holds nothing until it ends). A commit seen while waiting is kept.
    struct Wait { var card: Int; var committed: Bool }

    /// Metres of hand rise for a full lift. A tuning knob: the estimate behind it is provisional.
    static var liftPerMetre = 1 / 0.12

    struct TwoGrab {
        var card: Int
        var a: Int, b: Int          // pinch keys
        var startDistance: Double
        var startAngle: Double
        var startScale: Double
        var startRotation: Double
        var localMid: CGPoint       // midpoint relative to card centre in card-local units
    }

    private(set) var cards: [Card] = []
    private(set) var grabs: [Int: Grab] = [:]       // pinch key -> grab
    private(set) var two: TwoGrab?
    /// Pinches waiting for a card (`Wait`), tried again every frame at their place in the order while held.
    private(set) var waiting: [Int: Wait] = [:]
    private var grabOrder = 0
    private var laidOutFor: CGSize = .zero
    private var nextZ = 0
    private(set) var hovered: Int?

    // counters for the self-test
    private(set) var grabCount = 0
    private(set) var dropCount = 0
    private(set) var throwCount = 0
    private(set) var twoHandCount = 0
    private(set) var maxDragDistance = 0.0

    func reset() { cards = []; grabs = [:]; two = nil; waiting = [:]; laidOutFor = .zero }

    /// Let go of every card and forget the hands. A grab still provisional (its pinch had not committed) is undone
    /// exactly as a fist would undo it (latest grab first); a committed grab leaves its card where it is, at rest.
    func cancelInteraction() {
        for (key, _) in grabs.filter({ !$0.value.committed }).sorted(by: { $0.value.order > $1.value.order }) {
            rollback(key, nil, CGSize(width: 1, height: 1))
        }
        for i in cards.indices where grabs.values.contains(where: { $0.card == cards[i].id }) {
            cards[i].velocity = .zero; cards[i].spin = 0
        }
        grabs = [:]; two = nil; waiting = [:]
        for i in cards.indices { cards[i].held = false }
    }

    /// A pinch taken back as a fist undoes what that pinch itself contributed, and nothing another pinch did
    /// (review 08, finding 15):
    /// - Held alone, and no other pinch touched the card while it held it: the card returns to the state the pinch
    ///   found it in, motion included (centre, rotation, scale, velocity, spin, stacking): a sliding card slides on
    ///   from where it was taken.
    /// - Another pinch joined it and has since ended (not as a fist: it finished, committed by its own end): what
    ///   that pinch left stays. The cancelled pinch's rollback point became the card as the other left it (at rest,
    ///   with the stacking it had then), so only its own drag after that is undone. Its own drag before the other
    ///   joined is mixed into what the other finished with; it cannot be separated, and the finished hand's result
    ///   is preferred to the cancelled hand's snapshot.
    /// - Both still holding (a two-hand transform): the pair's rotation and scale go back to where they were when
    ///   the pair formed, and the card goes where the other hand alone would have dragged it (its own grip, applied
    ///   where its hand is now): the other hand's movement stays, the cancelled hand's share of the transform goes.
    ///   Stacking: if the cancelled pinch raised the card last (it joined second), the card goes back to the other
    ///   hand's raise; if the other raised it after, that stays. If the cancelled pinch took the card first, its own
    ///   drag before the other joined stays too (the other grabbed the card there); if the other is later taken back
    ///   as well, the card returns to its state before either hand.
    private func rollback(_ key: Int, _ input: InputFrame?, _ size: CGSize) {
        guard let g = grabs.removeValue(forKey: key), let i = cardIndex(g.card) else { return }
        let pair: TwoGrab? = (two?.a == key || two?.b == key) ? two : nil
        if pair != nil { two = nil }
        let others = grabs.filter { $0.value.card == g.card }
        if let t = pair, let (ok, og0) = others.first {
            var og = og0
            let op = input?.pointers.first { $0.pinchKey == ok && $0.isPinching }
            let at = op?.dragPx(size) ?? og.lastPos
            cards[i].rotation = t.startRotation; cards[i].scale = t.startScale
            cards[i].center = at + og.offset.rotated(CGFloat(t.startRotation)) * CGFloat(t.startScale)
            if og.order < g.order { cards[i].z = g.before.z } else { og.before = g.before }
            og.lastPos = at
            grabs[ok] = og
            cards[i].velocity = .zero; cards[i].spin = 0
        } else {
            let b = g.before
            cards[i].center = b.center; cards[i].rotation = b.rotation; cards[i].scale = b.scale
            cards[i].z = b.z; cards[i].velocity = b.velocity; cards[i].spin = b.spin
        }
        grabCount -= 1
        cards[i].held = !others.isEmpty
    }

    /// The reader's velocity (metres per second, user axes) on the board, in pixels per second. The canvas shows the
    /// desk from above as the camera sees it: canvas x follows the hand's x, canvas y its z (towards the user), with
    /// one scale for both. The scale is measured on this grab (palm cursor path in pixels over palm path in metres,
    /// once the hand has moved 2 cm); before that it is the nominal one: the default mapping shows 70% of the image
    /// width across the canvas, and the image is `height / focalPerWidth` metres wide at the hand's height.
    static func boardVelocity(_ v: SIMD3<Double>, grab g: Grab, space: SIMD3<Double>, size: CGSize) -> CGPoint {
        guard v.x.isFinite, v.z.isFinite, v.x != 0 || v.z != 0 else { return .zero }
        let nominal = Double(size.width) / (0.7 * max(space.y, 0.08) / SpatialEstimator.focalPerWidth)
        let pxPerMetre = g.pathMetres >= 0.02 ? g.pathPx / g.pathMetres : nominal
        return CGPoint(x: v.x * pxPerMetre, y: v.z * pxPerMetre)
    }

    private func layout(_ size: CGSize) {
        let notes = ["Pinch to grab", "Throw me!", "Two hands:\nscale & rotate", "Air Control", "Hover glows", "Drop with\ninertia"]
        let styles: [Style] = [.note(notes[0]), .landscape, .rings, .note(notes[1]), .gradient, .waves, .note(notes[2]),
                               .grid, .bars, .note(notes[3]), .landscape, .note(notes[4]), .rings, .note(notes[5])]
        var rng = SplitMix(seed: 7)
        cards = styles.enumerated().map { i, st in
            let cols = 5.0
            let col = Double(i % 5), row = Double(i / 5)
            let w: Double, h: Double
            switch st { case .note: w = 170; h = 160; default: w = 200 + rng.next() * 60; h = 140 + rng.next() * 40 }
            let cx = size.width * (0.12 + col / (cols - 1) * 0.76) + (rng.next() - 0.5) * 50
            let cy = size.height * (0.26 + row * 0.28) + (rng.next() - 0.5) * 40
            return Card(id: i, center: CGPoint(x: cx, y: cy), size: CGSize(width: w, height: h),
                        rotation: (rng.next() - 0.5) * 0.35, hue: rng.next(), style: st, z: i)
        }
        nextZ = cards.count
        laidOutFor = size
    }

    func cardIndex(_ id: Int) -> Int? { cards.firstIndex { $0.id == id } }

    /// Topmost card containing `p`.
    func hit(_ p: CGPoint) -> Int? {
        cards.filter { c in
            let local = (p - c.center).rotated(-c.rotation)
            return abs(local.x) <= c.size.width * c.scale / 2 + 8 && abs(local.y) <= c.size.height * c.scale / 2 + 8
        }.max { $0.z < $1.z }?.id
    }

    /// How a grab ends (one-hand grabs; a hand leaving a two-hand transform hands the card to the other hand, and if
    /// it was taken back as a fist the transform it made is undone first):
    /// - `cancelledAsFist`: the card goes back where it was taken from (centre, rotation, scale, stacking), at rest,
    ///   as if never grabbed; it does not count as a grab or a drop.
    /// - any other end, cancelled or not: the card leaves with exactly the reader's `releaseVelocity ?? .zero`, mapped
    ///   onto the board (`boardVelocity`). The reader decides it: zero for a made-up end (stream restarted, screen
    ///   changed, fingertips unseen too long), the last seen velocity for a hand that flew out of view while pinching.
    ///   Never a velocity taken from the card's displayed positions. An end by the fingers opening first takes the
    ///   final pose; a cancelled one leaves the card where it was last dragged (that end's pose is not trusted).
    ///   A pinch that vanished with no end delivered leaves the card where it is, at rest.
    private func release(_ key: Int, _ p: Pointer?, _ input: InputFrame, _ size: CGSize) {
        waiting[key] = nil
        if p?.cancelledAsFist == true { rollback(key, input, size); return }
        guard let g = grabs.removeValue(forKey: key), let i = cardIndex(g.card) else { return }
        let opened = p.map { $0.ended && !$0.cancelled } ?? false
        if let t = two, t.a == key || t.b == key {
            two = nil
            // (the pair's pose on this frame was applied before any end was carried out: see `step`)
            // the other hand keeps holding the card as a one-hand drag; what this pinch finished with is now the
            // other's rollback point (a fist taking the other back keeps this pinch's result)
            let other = t.a == key ? t.b : t.a
            if var og = grabs[other] {
                let op = input.pointers.first { $0.pinchKey == other }
                og.offset = (cards[i].center - (op?.dragPx(size) ?? og.lastPos)).rotated(-cards[i].rotation) * (1 / CGFloat(cards[i].scale))
                og.before = Snapshot(center: cards[i].center, rotation: cards[i].rotation, scale: cards[i].scale, z: cards[i].z,
                                     velocity: .zero, spin: 0)
                grabs[other] = og
            }
        } else if let p {
            if opened { cards[i].center = p.dragPx(size) + g.offset.rotated(CGFloat(cards[i].rotation)) * CGFloat(cards[i].scale) }
            cards[i].velocity = Self.boardVelocity(p.releaseVelocity ?? .zero, grab: g, space: p.space, size: size)
            cards[i].spin = 0
            if cards[i].velocity.length > 500 { throwCount += 1 }
        } else {
            cards[i].velocity = .zero
            cards[i].spin = 0
        }
        dropCount += 1
        maxDragDistance = max(maxDragDistance, Double((cards[i].center - g.startCenter).length))
        cards[i].held = grabs.values.contains { $0.card == g.card }
    }

    /// The two-hand transform for the pair's two pointers as they are now.
    private func applyPair(_ t: TwoGrab, _ pa: Pointer, _ pb: Pointer, _ i: Int, _ size: CGSize) {
        guard let g = TwoPointerGesture(pa, pb, size: size) else { return }
        let scale = min(max(t.startScale * g.distance / max(t.startDistance, 1), 0.35), 3.5)
        let rot = t.startRotation + angleDelta(g.angle, t.startAngle)
        cards[i].scale = scale
        cards[i].rotation = rot
        cards[i].center = g.midpoint + t.localMid.rotated(CGFloat(rot)) * CGFloat(scale)
    }

    /// Whether `p` lies on the card (the same margin as `hit`), whatever is stacked above it.
    private func contains(_ i: Int, _ p: CGPoint) -> Bool {
        let c = cards[i]
        let local = (p - c.center).rotated(-c.rotation)
        return abs(local.x) <= c.size.width * c.scale / 2 + 8 && abs(local.y) <= c.size.height * c.scale / 2 + 8
    }

    /// Tries to take card `id` for the pinch `key` at the hand position `pos`; leaves it waiting for that card if the
    /// card is taken.
    private func take(_ key: Int, card id: Int, _ p: Pointer, at pos: CGPoint, committed: Bool, _ input: InputFrame, _ size: CGSize) {
        guard let i = cardIndex(id) else { waiting[key] = nil; return }
        let holders = grabs.filter { $0.value.card == id }
        // a card is held by one pinch, or by two as a two-hand transform
        var pair: (key: Int, gesture: TwoPointerGesture)?
        if let (otherKey, _) = holders.first, holders.count == 1, two == nil,
           let op = input.pointers.first(where: { $0.pinchKey == otherKey && $0.isPinching }), let g = TwoPointerGesture(op, p, size: size) {
            pair = (otherKey, g)
        }
        guard holders.isEmpty || pair != nil else { waiting[key] = Wait(card: id, committed: committed); return }
        waiting[key] = nil
        grabCount += 1
        grabOrder += 1
        let before = Snapshot(center: cards[i].center, rotation: cards[i].rotation, scale: cards[i].scale, z: cards[i].z,
                              velocity: cards[i].velocity, spin: cards[i].spin)
        nextZ += 1
        cards[i].z = nextZ
        cards[i].velocity = .zero
        cards[i].spin = 0
        cards[i].held = true
        grabs[key] = Grab(card: id, offset: (cards[i].center - pos).rotated(-cards[i].rotation) * (1 / CGFloat(cards[i].scale)), lastPos: pos,
                          lastCursor: p.px(size), lastSpace: p.space, height0: p.space.y, height: p.space.y, before: before,
                          order: grabOrder, committed: committed)
        if let (otherKey, g) = pair {
            // `TwoPointerGesture` orders its two by hand id
            let (ka, kb) = g.a == p.id ? (key, otherKey) : (otherKey, key)
            two = TwoGrab(card: id, a: ka, b: kb, startDistance: g.distance, startAngle: g.angle, startScale: cards[i].scale,
                          startRotation: cards[i].rotation,
                          localMid: (cards[i].center - g.midpoint).rotated(-cards[i].rotation) * (1 / CGFloat(cards[i].scale)))
            twoHandCount += 1
        }
    }

    func step(_ input: InputFrame, dt: Double, size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        if cards.isEmpty || laidOutFor.width <= 0 || laidOutFor.height <= 0 { layout(size) }
        let k = CGFloat(dt)
        // Pointers in order (that is the order their events happened in): for each, the end of a pinch it already
        // held, then a new grab, then (a pinch that began and ended within the frame) its end; a pinch left
        // waiting on a taken card tries again here, at its place in the order, while it is held.
        // The frame as a whole first: if a hand of the pair lets go by opening on this frame, the pair's pose with
        // both hands as they are on this frame is what it finished with; it is applied before either end is carried
        // out (so two hands opening on the same frame both count, whichever is read first). Not when the other hand's
        // end on this frame is cancelled: that pose is not trusted, and the pair's last pose stands.
        if let t = two, let i = cardIndex(t.card),
           let pa = input.pointers.first(where: { $0.pinchKey == t.a }), let pb = input.pointers.first(where: { $0.pinchKey == t.b }) {
            func opens(_ p: Pointer) -> Bool { p.ended && !p.cancelled }
            func trusted(_ p: Pointer) -> Bool { p.isPinching || opens(p) }
            if (opens(pa) || opens(pb)) && trusted(pa) && trusted(pb) { applyPair(t, pa, pb, i, size) }
        }
        for p in input.pointers {
            let key = p.pinchKey
            let knownBefore = grabs[key] != nil || waiting[key] != nil
            if p.committed { grabs[key]?.committed = true; waiting[key]?.committed = true }
            if p.ended, knownBefore { release(key, p, input, size); continue }
            if p.began, !knownBefore {
                let pos = p.pressPx(size)
                if let id = hit(pos) { take(key, card: id, p, at: pos, committed: p.committed, input, size) }
                if p.ended { release(key, p, input, size) }
            } else if let w = waiting[key], p.isPinching {
                // whenever a place opens on its card (free, or one holder and no pair), the hand must still be on
                // the card to take it; if it is not, it gives up. While no place opens it waits.
                let pos = p.dragPx(size)
                let holders = grabs.values.filter { $0.card == w.card }.count
                let placeOpen = holders == 0 || (holders == 1 && two == nil)
                guard let i = cardIndex(w.card) else { waiting[key] = nil; continue }
                if placeOpen && !contains(i, pos) {
                    waiting[key] = nil
                } else {
                    take(key, card: w.card, p, at: pos, committed: w.committed, input, size)
                }
            }
        }
        // a grab or a wait whose pinch is no longer held, its end unseen: cancelled (the card stays, at rest)
        let live = Set(input.pointers.filter(\.isPinching).map(\.pinchKey))
        waiting = waiting.filter { live.contains($0.key) }
        for key in grabs.keys where !live.contains(key) { release(key, nil, input, size) }
        // two-hand transform
        if let t = two, let i = cardIndex(t.card),
           let pa = input.pointers.first(where: { $0.pinchKey == t.a }), let pb = input.pointers.first(where: { $0.pinchKey == t.b }) {
            applyPair(t, pa, pb, i, size)
        }
        // one-hand drags
        for (key, var g) in grabs {
            guard let p = input.pointers.first(where: { $0.pinchKey == key }), let i = cardIndex(g.card) else { continue }
            let pos = p.dragPx(size)
            g.lastPos = pos
            let cursor = p.px(size)
            g.pathPx += Double((cursor - g.lastCursor).length)
            g.pathMetres += simd_length(SIMD2(p.space.x - g.lastSpace.x, p.space.z - g.lastSpace.z))
            g.lastCursor = cursor; g.lastSpace = p.space
            // height: low-passed (about 1.5 Hz) and rate-limited, the provisional estimate is noisy and can jump
            let dy = p.space.y - g.height
            g.height += min(max(dy * min(1, 10 * dt), -0.8 * dt), 0.8 * dt)
            grabs[key] = g
            if two?.card == g.card { continue }
            cards[i].center = pos + g.offset.rotated(CGFloat(cards[i].rotation)) * CGFloat(cards[i].scale)
        }
        // hover: topmost card under a non-pinching pointer
        hovered = input.pointers.first(where: { !$0.isPinching }).flatMap { hit($0.px(size)) }
        // free cards: inertia, friction, walls; animations
        let held = Set(grabs.values.map(\.card))
        let friction = CGFloat(exp(-2.6 * dt))
        for i in cards.indices {
            let isHeld = held.contains(cards[i].id)
            cards[i].held = isHeld
            cards[i].lift += ((isHeld ? 1 : 0) - cards[i].lift) * min(1, 12 * dt)
            let g = grabs.values.first { $0.card == cards[i].id }
            let want = g.map { min(max(($0.height - $0.height0) * Self.liftPerMetre, -0.4), 1) } ?? 0
            cards[i].elevation += (want - cards[i].elevation) * min(1, 8 * dt)
            cards[i].hover += ((hovered == cards[i].id ? 1 : 0) - cards[i].hover) * min(1, 10 * dt)
            guard !isHeld else { continue }
            cards[i].center = cards[i].center + cards[i].velocity * k
            cards[i].velocity = cards[i].velocity * friction
            cards[i].rotation += cards[i].spin * dt
            cards[i].spin *= exp(-3 * dt)
            let hw = cards[i].size.width * cards[i].scale / 2 * 0.6, hh = cards[i].size.height * cards[i].scale / 2 * 0.6
            if cards[i].center.x < hw { cards[i].center.x = hw; cards[i].velocity.x = abs(cards[i].velocity.x) * 0.6; cards[i].spin += 1.5 }
            if cards[i].center.x > size.width - hw { cards[i].center.x = size.width - hw; cards[i].velocity.x = -abs(cards[i].velocity.x) * 0.6; cards[i].spin -= 1.5 }
            if cards[i].center.y < hh { cards[i].center.y = hh; cards[i].velocity.y = abs(cards[i].velocity.y) * 0.6 }
            if cards[i].center.y > size.height - hh { cards[i].center.y = size.height - hh; cards[i].velocity.y = -abs(cards[i].velocity.y) * 0.6 }
        }
        if size != laidOutFor, laidOutFor.width > 0, laidOutFor.height > 0 {
            // window resized: keep cards proportionally placed
            let sx = size.width / laidOutFor.width, sy = size.height / laidOutFor.height
            for i in cards.indices { cards[i].center = CGPoint(x: cards[i].center.x * sx, y: cards[i].center.y * sy) }
            laidOutFor = size
        }
    }

    var summary: [String: Any] {
        ["grabs": grabCount, "drops": dropCount, "throws": throwCount, "twoHandTransforms": twoHandCount,
         "maxDragDistancePx": Int(maxDragDistance)]
    }
}

/// Small deterministic RNG so layouts are the same on every launch.
struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func nextU() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func next() -> Double { Double(nextU() >> 11) / Double(1 << 53) }
}

extension BoardDemo {
    /// A pinch grabs the card under it and it follows the hand; a release throws it with the hand's velocity; a pinch
    /// taken back as a fist gives no throw; two hands scale and rotate one card.
    static func selfCheck() -> [String: Any] {
        typealias S = DemoScript
        let size = S.size
        func step(_ b: BoardDemo, _ p: [Pointer]) { b.step(S.frame(p, 0), dt: 1.0 / 120, size: size) }
        /// A card grabbed at its centre and dragged 10 x 1 % of the width to the right (the palm 1 cm per step), then
        /// let go by `end`. Returns how far it followed and its velocity after the end.
        func drag(_ end: (CGPoint, SIMD3<Double>) -> Pointer) -> (followed: Double, velocity: CGPoint) {
            let b = BoardDemo()
            step(b, [])
            let id = b.hit(b.cards[6].center)!
            let c0 = b.cards.first { $0.id == id }!.center
            var q = S.norm(c0), sp = SIMD3<Double>(0, 0.25, 0)
            step(b, [S.pointer(id: 1, at: q, pinching: true, began: true, space: sp)])
            for _ in 0..<10 { q.x += 0.01; sp.x += 0.01; step(b, [S.pointer(id: 1, at: q, pinching: true, space: sp)]) }
            let followed = Double(b.cards.first { $0.id == id }!.center.x - c0.x)
            step(b, [end(q, sp)])
            return (followed, b.cards.first { $0.id == id }!.velocity)
        }
        let thrown = drag { q, sp in S.pointer(id: 1, at: q, pinching: false, ended: true, release: SIMD3(0.4, 0, 0), space: sp) }
        let fist = drag { q, sp in S.pointer(id: 1, at: q, pinching: false, ended: true, asFist: true, space: sp) }
        // two hands on one card move apart and turn: it grows and rotates
        let b = BoardDemo()
        step(b, [])
        let id = b.hit(b.cards[6].center)!
        let c = S.norm(b.cards.first { $0.id == id }!.center)
        var l = CGPoint(x: c.x - 0.02, y: c.y), r = CGPoint(x: c.x + 0.02, y: c.y)
        let before = b.cards.first { $0.id == id }!
        step(b, [S.pointer(id: 1, at: l, pinching: true, began: true)])
        step(b, [S.pointer(id: 1, at: l, pinching: true), S.pointer(id: 2, at: r, pinching: true, began: true)])
        for _ in 0..<10 { l.x -= 0.003; r.x += 0.003; r.y += 0.004; step(b, [S.pointer(id: 1, at: l, pinching: true), S.pointer(id: 2, at: r, pinching: true)]) }
        let after = b.cards.first { $0.id == id }!
        let twoHand = after.scale > before.scale * 1.3 && abs(after.rotation - before.rotation) > 0.1
        let pass = abs(thrown.followed - 0.1 * size.width) < 1 && thrown.velocity.x > 100 && fist.velocity == .zero && twoHand
        return ["followedPx": thrown.followed, "throwPxPerS": Int(thrown.velocity.x), "fistSpeed": Double(fist.velocity.length),
                "twoHandScale": after.scale, "twoHandTurn": after.rotation - before.rotation, "pass": pass]
    }
}
