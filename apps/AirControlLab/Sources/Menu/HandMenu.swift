import ACInteraction
import ACWire
import AppKit
import SwiftUI

/// The palm-up menu: turn a hand palm up and a ring of choices opens where that hand is, and stays there. Turn
/// the hand back and choose as anywhere else: point at a choice (a tick when the focus changes) and pinch. The
/// middle of the ring is Close. Either hand can choose; a palm turned up again brings the ring to that hand.
///
/// Why it stays (2026-12-09, the first live session with it): it used to close when the palm turned back down,
/// a choice being made by resting on it and turning back, or by a pinch with the palm still up. That was hard:
/// the tracker misses most palm-up pinches, and the turn back needed a hand at rest on the choice.
///
/// The ring is a pie: between the middle and its outer edge the whole sector of a choice is that choice, so the
/// targets are much larger than the discs drawn. As with an `AirControls` bar, a pinch that begins on a target
/// belongs to the menu from its first frame to its last and is carried out when it commits (a closing fist
/// chooses nothing), on what the pointer was on before the fingers began to close (`pressPos`); a pinch begun
/// anywhere else is the demo's. All state advances in `update`, once per displayed frame; the overlay only
/// draws `visual`, so nothing animates on its own.
@MainActor @Observable final class HandMenu {
    // MARK: tunables (guessed; tune with real hands)

    /// Seconds the palm must stay up (on top of the estimator's own 0.12 s debounce) before the menu opens.
    static let openDwell = 0.08
    /// A hand that was pinching this recently, or whose fingers are this closed, cannot open the menu.
    static let pinchRecent = 0.30
    static let pinchAmountGuard = 0.6
    /// Ring radius (fraction of the canvas's shorter side, clamped in points) and the diameter of a choice.
    static let ringRadius: CGFloat = 0.17
    static let ringRadiusRange: ClosedRange<CGFloat> = 124...170
    static let itemSize: CGFloat = 72
    private static let capacity = 9  // six demo actions plus Mac control, Reset and Home
    /// The middle is Close: taken inside `closeRadius`, given up `closeGive` farther out.
    static let closeRadius: CGFloat = 40, closeGive: CGFloat = 12
    /// The ring is taken up to its outer edge plus `take` and given up `give` beyond it (as an `AirControls` button).
    static let take: CGFloat = 16, give: CGFloat = 38
    /// How far past the boundary between two choices (a fraction of one choice's sector) the hand must go before
    /// the focus moves.
    static let hysteresis = 0.2
    /// The choice made stays on screen this long after it is carried out.
    static let linger = 0.12
    /// A hand must have been seen continuously this long before it can open the menu (the tracker reports short-lived
    /// false hands).
    static let minHandAge = 0.4
    /// The per-pointer sample clock (dwell, hand age) credits at most this much time between two counted
    /// samples: time in which the hand was not observed is never credited.
    static let sampleGapCap = 0.05
    /// An absence longer than this (no new capture for the pointer) breaks continuity: the dwell starts again.
    static let continuityBreak = 0.15

    // MARK: observed state

    /// The ring is up and can be chosen from.
    private(set) var isOpen = false
    /// Something is on screen (open, or still animating out). The overlay runs its per-frame timeline only then.
    private(set) var isVisible = false

    // MARK: per-frame state (not observed: the overlay reads it on its own timeline)

    @ObservationIgnored private(set) var visual = MenuVisual()
    /// Where sounds go; replaced by the self-check.
    @ObservationIgnored var sound: (SoundEffect, Float, Float) -> Void = { SoundEngine.shared.play($0, gain: $1, pitch: $2) }
    /// Counters for logs and the self-check.
    @ObservationIgnored private(set) var stats = Stats()

    struct Stats {
        var opened = 0, chosen = 0, closed = 0, ticks = 0, focusSequence: [String] = [], performed: [String] = []
        /// Logs keep the latest 200 entries.
        static let logLimit = 200
        mutating func log(focus id: String) { focusSequence.append(id); if focusSequence.count > Self.logLimit { focusSequence.removeFirst() } }
        mutating func log(performed id: String) { performed.append(id); if performed.count > Self.logLimit { performed.removeFirst() } }
    }

    /// What a pointer can be on: the middle, or a choice.
    enum Target: Equatable { case close, item(Int) }

    private enum Phase: Equatable { case closed, open, closing }
    @ObservationIgnored private var phase: Phase = .closed
    @ObservationIgnored private var clock = 0.0
    @ObservationIgnored private var armSince: [Int: Double] = [:]
    @ObservationIgnored private var firstSeen: [Int: Double] = [:]
    /// Per pointer: its own observed time (s). A hand's sample is new when the frame's packet time
    /// (`InputFrame.sampleTime`, or `time` when there is none) has advanced since its previous counted sample: a
    /// perfectly still hand still counts, a redrawn old observation does not. The clock advances by that
    /// difference, capped at `sampleGapCap`. More than `continuityBreak` of frame time (`InputFrame.time`) without
    /// a new sample breaks continuity (see `broken`). The mouse counts every frame (dt). The dwell and the hand's
    /// age are measured on it.
    @ObservationIgnored private var sampleTime: [Int: Double] = [:]
    /// Per pointer: the packet time of its last counted sample, and the frame time when it was counted.
    @ObservationIgnored private var lastCounted: [Int: Double] = [:]
    @ObservationIgnored private var lastCountedAt: [Int: Double] = [:]
    /// Pointers whose continuity broke on this frame.
    @ObservationIgnored private var broken: Set<Int> = []
    @ObservationIgnored private var lastPinch: [Int: Double] = [:]
    /// The pinches that are the menu's, by pinch key: the hand, what it pressed (nil once carried out, or when it
    /// is to press nothing), and the menu clock when that hand was last seen carrying it. From its first frame to
    /// its `ended` frame inclusive every flag of such a pinch is stripped from what the demo sees, whatever
    /// happens to the menu in between (the choice closes the menu while the fingers are still together).
    @ObservationIgnored private var held: [Int: (id: Int, target: Target?, seen: Double)] = [:]
    /// Hands that opened the menu and have not turned back down since: they cannot bring it to themselves again.
    @ObservationIgnored private var needsRelease: Set<Int> = []
    @ObservationIgnored private var items: [MenuItem] = []
    @ObservationIgnored private var anchor = CGPoint.zero     // where the hand was when it opened the menu (canvas points)
    @ObservationIgnored private var centre = CGPoint.zero     // the anchor, kept far enough from the canvas's edges
    @ObservationIgnored private var ring: CGFloat = 136
    /// What each pointer is on, the pointer whose focus is drawn (the one pressing, else the one that had it),
    /// where it is, and what it is on.
    @ObservationIgnored private var focus: [Int: Target] = [:]
    @ObservationIgnored private var lead: Int?
    @ObservationIgnored private var leadAt: CGPoint?
    @ObservationIgnored private var shown: Target?
    @ObservationIgnored private var openedAt = 0.0
    @ObservationIgnored private var chosenIndex: Int?
    @ObservationIgnored private var chosenAt = 0.0

    // springs
    @ObservationIgnored private var openSpring = Spring()
    @ObservationIgnored private var bloom: [Spring] = []
    @ObservationIgnored private var focusSpring: [Spring] = []
    @ObservationIgnored private var bump: [Spring] = []
    @ObservationIgnored private var closeSpring = Spring()
    @ObservationIgnored private var sectorAngle = Spring()
    @ObservationIgnored private var sectorOn = Spring()
    @ObservationIgnored private var chosenSpring = Spring()

    @ObservationIgnored private let keys = MenuKeys()

    init(interactive: Bool = true) {
        guard interactive else { return }
        SoundEngine.shared.prepare()
        installMonitors()
    }

    // MARK: update

    /// Once per displayed frame, before the visible demo steps. `items` are the choices to offer (the shell has
    /// already added its own, such as Reset); `perform` is called when one is chosen. Returns the input the
    /// demo should see: the same hands, without the pinches that are the menu's.
    func update(_ input: InputFrame, dt: Double, size: CGSize, items offered: [MenuItem], perform: (MenuItem) -> Void) -> InputFrame {
        let dt = min(max(dt, 0), 0.1)
        clock += dt
        var input = input
        if Self.scripted { input.pointers.append(scriptedHand(size)) }
        let pointers = input.pointers
        keys.mouseActive = pointers.contains { $0.isMouse && $0.id == 1000 }
        keys.menuOpen = phase == .open
        countSamples(input, dt: dt)

        // A different app can come to the front with a pinch already held over an app-only choice.
        if phase == .open, keys.escape || !items.elementsEqual(offered.prefix(Self.capacity), by: { $0.id == $1.id }) { close() }
        keys.escape = false
        // a palm turned up opens the menu at that hand, or brings the open one to it
        if let p = pointers.first(where: { canOpen($0, offered: offered) }) { open(p, size: size, items: offered) }
        layout(size)

        var out = input
        var next: [Int: Target] = [:]
        var act: Target?
        var stripped = false, mouseTook = false
        for (k, p) in pointers.enumerated() {
            let key = p.pinchKey
            if phase == .open, p.began, held[key] == nil, !p.fenced, let t = target(at: p.pressPx(size), current: focus[p.id]) {
                held[key] = (p.id, t, clock)
                if p.isMouse { mouseTook = true }
            }
            guard p.isPinching || p.began || p.committed || p.ended, var h = held[key], h.id == p.id else {
                // a hand that is pinching for the demo (it drags, it draws) takes nothing into focus on its way past
                if phase == .open, !p.isPinching, !p.fenced, let t = target(at: p.px(size), current: focus[p.id]) { next[p.id] = t }
                continue
            }
            h.seen = clock
            // a hand fenced meanwhile (the pinches changed owner while it held one) presses nothing
            if p.fenced || phase != .open { h.target = nil }
            if let t = h.target {
                next[p.id] = t                                    // the focus stays on what is being pressed
                // (a pinch taken back as a fist never commits: it chooses nothing)
                if p.committed { h.target = nil; if act == nil { act = t } }
            }
            held[key] = p.ended ? nil : h
            out.pointers[k].removePinch()
            stripped = true
        }
        // the mouse stand-in's Option mirror presses with the same physical button: its half is the menu's too
        if mouseTook {
            for (k, p) in pointers.enumerated() where p.isMouse && p.began && held[p.pinchKey] == nil {
                if !p.ended { held[p.pinchKey] = (p.id, nil, clock) }
                out.pointers[k].removePinch()
            }
        }
        // numbers whose hand is visibly on another pinch (or none) are over; and a hand gone for 2 s takes its own
        for (key, h) in held {
            if let p = pointers.first(where: { $0.id == h.id }) {
                if p.pinchKey != key || !(p.isPinching || p.began || p.committed || p.ended) { held[key] = nil }
            } else if clock - h.seen > 2 { held[key] = nil }
        }
        // the engine's two-hand gesture is made of two pinches: if one of them is the menu's, it is not the demo's
        if stripped { out.engineTwoHand = nil }

        if phase == .open {
            let pressing = held.values.first { $0.target != nil }?.id
            lead = ([pressing, lead].compactMap { $0 } + next.keys.sorted()).first { next[$0] != nil }
            let now = lead.flatMap { next[$0] }
            if now != shown {
                shown = now
                stats.log(focus: name(now))
                if let t = now {
                    stats.ticks += 1
                    sound(.tick, 0.55, 1)
                    if case .item(let i) = t, bump.indices.contains(i) { bump[i].v += 9 }
                }
            }
            focus = next
            // Outside the app there is no demo cursor. Keep the hand visible between the targets too.
            leadAt = (lead.flatMap { id in pointers.first { $0.id == id } } ?? pointers.first)?.px(size)
        }
        if let t = act { carryOut(t, perform: perform) }
        animate(dt)
        return out
    }

    /// Advances every pointer's own sample clock (see `sampleTime`) and notes whose continuity broke.
    private func countSamples(_ input: InputFrame, dt: Double) {
        let pointers = input.pointers
        for p in pointers where p.isPinching || p.began { lastPinch[p.id] = clock }
        let live = Set(pointers.map(\.id))
        broken.removeAll()
        for p in pointers {
            // the time THIS hand was last observed (a hand held but unseen keeps its old value while the frame's
            // time goes on with the other hand's packets); scripted pointers: the frame's
            let packetTime = p.sampleTime ?? input.sampleTime ?? input.time
            if sampleTime[p.id] == nil {
                sampleTime[p.id] = 0; lastCounted[p.id] = packetTime; lastCountedAt[p.id] = input.time
            } else if p.isMouse {
                sampleTime[p.id]! += dt
            } else if packetTime > lastCounted[p.id] ?? packetTime {
                let jump = packetTime - lastCounted[p.id]!
                sampleTime[p.id]! += min(jump, Self.sampleGapCap)
                // continuity on both clocks: the host time between reads, and the hand's own time between observations
                // (a 300 ms capture gap can arrive on the very next read)
                if input.time - (lastCountedAt[p.id] ?? input.time) > Self.continuityBreak || jump > Self.continuityBreak { broken.insert(p.id) }
                lastCounted[p.id] = packetTime; lastCountedAt[p.id] = input.time
            } else if packetTime < lastCounted[p.id] ?? packetTime {
                lastCounted[p.id] = packetTime; lastCountedAt[p.id] = input.time   // the clock went back (a seek)
                broken.insert(p.id)
            }
        }
        sampleTime = sampleTime.filter { live.contains($0.key) }
        lastCounted = lastCounted.filter { live.contains($0.key) }
        lastCountedAt = lastCountedAt.filter { live.contains($0.key) }
        armSince = armSince.filter { live.contains($0.key) }
        for id in live where firstSeen[id] == nil { firstSeen[id] = sampleTime[id] ?? 0 }
        firstSeen = firstSeen.filter { live.contains($0.key) }
        needsRelease = needsRelease.filter { live.contains($0) }
        lastPinch = lastPinch.filter { live.contains($0.key) || clock - $0.value < 1 }
    }

    /// Time on the pointer's own sample clock (see `sampleTime`).
    private func st(_ id: Int) -> Double { sampleTime[id] ?? 0 }

    /// The menu-relevant "palm up" for a pointer: the hand's debounced estimate, or the mouse with M / right button.
    private func palmUp(_ p: Pointer) -> Bool {
        if p.isMouse { return p.id == 1000 && (keys.mHeld || keys.rightHeld) }
        return p.isPalmUp
    }

    private func canOpen(_ p: Pointer, offered: [MenuItem]) -> Bool {
        if needsRelease.contains(p.id) {
            if !palmUp(p) { needsRelease.remove(p.id) }
            armSince[p.id] = nil
            return false
        }
        // a fenced hand (not yet seen neutral since the pinches changed owner) opens nothing, nor does one whose
        // pinch is the menu's
        guard !offered.isEmpty, !p.fenced, !held.values.contains(where: { $0.id == p.id }) else { armSince[p.id] = nil; return false }
        let pinchy = p.isPinching || p.began || (!p.isMouse && p.pinchAmount > Self.pinchAmountGuard)
        let recent = lastPinch[p.id].map { clock - $0 < Self.pinchRecent } ?? false
        // the mouse: the click itself is not a pinch history (holding M then clicking is the normal flow)
        // short-lived false hands from the tracker: a hand must have been seen for a while before it can open the menu
        let now = st(p.id)
        if broken.contains(p.id) { armSince[p.id] = nil }
        let young = !p.isMouse && now - (firstSeen[p.id] ?? now) < Self.minHandAge
        guard palmUp(p), !pinchy, p.isMouse || !recent, !young else { armSince[p.id] = nil; return false }
        let since = armSince[p.id] ?? now
        armSince[p.id] = since
        return p.isMouse || now - since >= Self.openDwell - 1e-9
    }

    private func open(_ p: Pointer, size: CGSize, items offered: [MenuItem]) {
        items = Array(offered.prefix(Self.capacity))
        anchor = p.px(size)
        needsRelease.insert(p.id)        // it must turn back down before it can bring the menu to itself again
        armSince.removeAll()
        for k in held.keys { held[k]!.target = nil }      // a pinch begun on the ring as it was presses nothing now
        // the hand that opened it is in the middle: Close is in focus, without a tick
        focus = [p.id: .close]; lead = p.id; shown = .close; leadAt = anchor
        chosenIndex = nil
        openedAt = clock
        phase = .open
        isOpen = true
        isVisible = true
        // fresh springs: items bloom from the centre with a small stagger
        let n = items.count
        bloom = Array(repeating: Spring(), count: n)
        focusSpring = Array(repeating: Spring(), count: n)
        bump = Array(repeating: Spring(), count: n)
        openSpring = Spring()
        chosenSpring = Spring()
        closeSpring = Spring()
        sectorOn = Spring()
        stats.opened += 1
        sound(.open, 0.8, 1)
    }

    /// Ring size for this canvas, and its centre: the anchor, kept far enough from the edges for the whole ring.
    private func layout(_ size: CGSize) {
        let short = min(size.width, size.height)
        ring = min(max(Self.ringRadius * short, Self.ringRadiusRange.lowerBound), Self.ringRadiusRange.upperBound)
        let margin = ring + Self.itemSize / 2 + 34
        centre = CGPoint(x: min(max(anchor.x, margin), max(margin, size.width - margin)),
                         y: min(max(anchor.y, margin), max(margin, size.height - margin)))
    }

    /// What a point is on. `current`, what that pointer is on already, is kept a little beyond its own edges.
    private func target(at p: CGPoint, current: Target?) -> Target? {
        let n = items.count
        guard n > 0 else { return nil }
        let d = p - centre, r = d.length
        if r <= Self.closeRadius || (current == .close && r <= Self.closeRadius + Self.closeGive) { return .close }
        var onItem: Int?
        if case .item(let f)? = current { onItem = f }
        guard r <= ring + Self.itemSize / 2 + (onItem != nil ? Self.give : Self.take) else { return nil }
        let theta = atan2(Double(d.y), Double(d.x)), sector = 2 * Double.pi / Double(n)
        // On Home and over the desktop a single choice would take the entire circle. The Mac
        // switch must be aimed at explicitly, even if there is no neighbouring choice.
        if n <= 3, items[0] == AppModel.controlMacItem || items[0] == AppModel.returnToAppItem {
            let delta = abs(angleDelta(theta, itemAngle(0)))
            if delta <= sector / 2 { return delta <= .pi / 4 ? .item(0) : nil }
        }
        if let f = onItem, f < n, abs(angleDelta(theta, itemAngle(f))) <= sector / 2 + Self.hysteresis * sector { return .item(f) }
        var best = 0, bestD = Double.infinity
        for i in 0..<n { let a = abs(angleDelta(theta, itemAngle(i))); if a < bestD { bestD = a; best = i } }
        return .item(best)
    }

    /// Screen angle of item i (y down, so increasing angles go clockwise; item 0 at the top).
    private func itemAngle(_ i: Int) -> Double { -Double.pi / 2 + Double(i) * 2 * .pi / Double(max(items.count, 1)) }

    private func name(_ t: Target?) -> String {
        switch t {
        case .none: "-"
        case .close?: "close"
        case .item(let i)?: items.indices.contains(i) ? items[i].id : "?"
        }
    }

    private func carryOut(_ t: Target, perform: (MenuItem) -> Void) {
        guard phase == .open else { return }
        switch t {
        case .close:
            close()
        case .item(let i):
            guard items.indices.contains(i) else { return }
            let item = items[i]
            stats.chosen += 1
            stats.log(performed: item.id)
            chosenIndex = i; chosenAt = clock
            chosenSpring = Spring()
            bump[i].v += 14
            sound(.select, 0.9, 1)
            beginClosing()
            perform(item)
        }
    }

    /// Close without a sound and without a choice. For the shell: on screen, source or replay-generation changes
    /// (a menu opened for one screen must not offer its choices on the next). A pinch that is the menu's stays
    /// the menu's until it ends, so its release does not reach the new screen either.
    func cancelPending() {
        guard phase == .open else { return }
        stats.closed += 1
        beginClosing()
    }

    private func close() {
        stats.closed += 1
        sound(.close, 0.7, 1)
        beginClosing()
    }

    private func beginClosing() {
        phase = .closing
        isOpen = false
        focus = [:]; lead = nil; leadAt = nil; shown = nil
        for k in held.keys { held[k]!.target = nil }
    }

    // MARK: animation

    private func animate(_ dt: Double) {
        let n = items.count
        guard isVisible, n > 0 else { return }
        let closing = phase == .closing
        let o = min(max(openSpring.x, 0), 1)
        openSpring.step(to: closing ? 0 : 1, dt: dt, response: closing ? 0.24 : 0.32, damping: closing ? 1 : 0.8)
        var onItem: Int?
        if case .item(let f)? = shown { onItem = f }
        for i in 0..<n {
            // bloom order: from the top item outwards in both directions, so the ring unfolds symmetrically
            let started = clock - openedAt >= Double(min(i, n - i)) * 0.022
            let target: Double = closing ? (i == chosenIndex ? 1 : 0) : (started ? 1 : 0)
            bloom[i].step(to: target, dt: dt, response: closing ? 0.22 : 0.34, damping: closing ? 1 : 0.68)
            focusSpring[i].step(to: onItem == i || (closing && i == chosenIndex) ? 1 : 0, dt: dt, response: 0.2, damping: 0.78)
            bump[i].step(to: 0, dt: dt, response: 0.28, damping: 0.42)
        }
        closeSpring.step(to: shown == .close ? 1 : 0, dt: dt, response: 0.2, damping: 0.78)
        if let f = onItem ?? (closing ? chosenIndex : nil) {
            let a = itemAngle(f)
            if sectorOn.x < 0.02 { sectorAngle.x = a; sectorAngle.v = 0 }
            sectorAngle.x = a + angleDelta(sectorAngle.x, a)  // unwrap to the nearest turn
            sectorAngle.step(to: a, dt: dt, response: 0.14, damping: 1)
        }
        sectorOn.step(to: onItem != nil ? 1 : 0, dt: dt, response: 0.18, damping: 1)
        chosenSpring.step(to: closing && chosenIndex != nil ? 1 : 0, dt: dt, response: 0.36, damping: 1)

        var v = MenuVisual()
        v.centre = centre
        v.ringRadius = ring
        v.itemSize = Self.itemSize
        v.closeSize = Self.closeRadius * 1.6
        v.open = openSpring.x
        v.hand = leadAt ?? centre
        v.handStrength = leadAt != nil ? o : 0
        v.sectorAngle = sectorAngle.x
        v.sectorWidth = 2 * .pi / Double(n)
        if let i = onItem ?? chosenIndex, items[i] == AppModel.controlMacItem || items[i] == AppModel.returnToAppItem {
            v.sectorWidth = min(v.sectorWidth, .pi / 2)
        }
        v.sectorStrength = sectorOn.x * o
        v.closeFocus = closeSpring.x
        v.confirm = chosenSpring.x
        v.confirmIndex = chosenIndex
        v.closing = closing
        v.items = (0..<n).map { i in
            let a = itemAngle(i)
            let b = bloom[i].x
            var iv = ItemVisual(item: items[i])
            iv.pos = centre + CGPoint(x: cos(a), y: sin(a)) * (ring * (0.3 + 0.7 * CGFloat(b)))
            iv.bloom = b
            iv.focus = focusSpring[i].x
            iv.scale = (0.5 + 0.5 * b) * (1 + 0.14 * focusSpring[i].x + 0.07 * bump[i].x)
            iv.alpha = min(max(b * 1.5, 0), 1)
            if i == chosenIndex { iv.scale *= 1 + 0.12 * chosenSpring.x }
            return iv
        }
        if closing, let c = chosenIndex {
            // the choice made lingers as the confirmation, then fades
            let k = min(max((clock - chosenAt - Self.linger) / 0.22, 0), 1)
            v.items[c].alpha *= 1 - k
            v.items[c].scale *= 1 + 0.1 * k
        }
        visual = v
        if closing && openSpring.x < 0.01 && abs(openSpring.v) < 0.05 && (chosenIndex == nil || clock - chosenAt > Self.linger + 0.25) {
            phase = .closed
            isVisible = false
            items = []
            visual = MenuVisual()
        }
    }

    // MARK: mouse / keyboard stand-in for "palm up"

    private func installMonitors() {
        let keys = self.keys
        let mask: NSEvent.EventTypeMask = [.keyDown, .keyUp, .rightMouseDown, .rightMouseUp]
        // MenuKeys owns the registrations and removes them when it goes (with this menu)
        // (a consumed event must stay consumed: `handle` returns nil for it)
        if let m = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak keys] e in
            guard let keys else { return e }
            return keys.handle(e)
        }) { keys.monitors.append(m) }
        keys.observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak keys] _ in
            keys?.resignActive()
        })
    }

    // MARK: self-check

    /// The menu with scripted pointers (no window, no audio), one small case per thing a person would feel.
    static func selfCheck() -> [String: Any] {
        let size = CGSize(width: 1280, height: 800)
        // four choices: a at the top, b on the right, c at the bottom, Reset on the left
        let items = [MenuItem(id: "a", title: "Alpha", symbol: "a.circle"), MenuItem(id: "b", title: "Beta", symbol: "b.circle"),
                     MenuItem(id: "c", title: "Gamma", symbol: "c.circle"), AppModel.resetItem]
        let dt = 1.0 / 120
        let ring: CGFloat = 136                      // 0.17 of the shorter side, 800
        let c = CGPoint(x: 640, y: 400), top = c + CGPoint(x: 0, y: -ring), right = c + CGPoint(x: ring, y: 0)
        let far = CGPoint(x: 150, y: 650)
        func hand(_ id: Int, _ pos: CGPoint, up: Bool = false) -> Pointer {
            let q = CGPoint(x: pos.x / size.width, y: pos.y / size.height)
            var p = Pointer(id: id, pos: q, pinchPos: q, isPinching: false, began: false, ended: false, isRight: true, isFist: false,
                            aperture: 1, size: 0.2, isMouse: false, hand: nil)
            p.isPalmUp = up; p.palmFacing = up ? 0.95 : -1
            return p
        }
        /// A pinch on a pointer: `phase` 0 began, 1 held, 2 ended. `commit`: on this frame the engine commits it.
        func pinched(_ p: Pointer, _ phase: Int, serial: Int, commit: Bool = false, fist: Bool = false, pressedAt: CGPoint? = nil) -> Pointer {
            var p = p
            p.isPinching = phase < 2; p.began = phase == 0; p.ended = phase == 2; p.pinchSerial = serial
            p.pinchAmount = phase < 2 ? 1 : 0; p.aperture = phase < 2 ? 0.1 : 1
            p.committed = commit
            if fist { p.cancelled = phase == 2; p.cancelledAsFist = phase == 2 }
            if let at = pressedAt { p.pressPos = CGPoint(x: at.x / size.width, y: at.y / size.height) }
            return p
        }
        @MainActor final class Rig {
            let menu = HandMenu(interactive: false)
            var t = 100.0, sample = 100.0, performed: [String] = [], sounds: [String] = [], leaked = 0, otherBegan = 0
            init() { menu.sound = { [unowned self] e, _, _ in self.sounds.append("\(e)") } }
        }
        func go(_ r: Rig, _ n: Int, fresh: Bool = true, offering: [MenuItem]? = nil, _ make: (Int) -> [Pointer]) {
            for k in 0..<n {
                if fresh { r.sample = r.t }
                let f = InputFrame(time: r.t, pointers: make(k), imageSize: CGSize(width: 1920, height: 1080), engineTwoHand: nil, sampleTime: r.sample)
                let out = r.menu.update(f, dt: dt, size: size, items: offering ?? items) { r.performed.append($0.id) }
                for o in out.pointers where o.id == 1 && (o.isPinching || o.began || o.committed || o.ended) { r.leaked += 1 }
                for o in out.pointers where o.id == 2 && o.began { r.otherBegan += 1 }
                r.t += dt
            }
        }
        /// Palm up at the centre until the menu is open, the palm turned back down, then on to `at` and rest there.
        func openThenGo(_ r: Rig, to at: CGPoint) {
            go(r, 70) { _ in [hand(1, c, up: true)] }
            go(r, 20) { _ in [hand(1, c)] }
            go(r, 12) { k in [hand(1, c + (at - c) * CGFloat(Double(k + 1) / 12))] }
            go(r, 10) { _ in [hand(1, at)] }
        }
        var result: [String: Any] = [:]

        // 1. palm up opens it after the hand's age and the dwell (not before); it stays when the palm turns back
        //    down, and when the hand is gone
        do {
            let r = Rig()
            go(r, 30) { _ in [hand(1, c, up: true)] }
            let early = r.menu.isOpen
            go(r, 40) { _ in [hand(1, c, up: true)] }
            let opened = r.menu.isOpen
            go(r, 120) { _ in [hand(1, c)] }
            let afterTurn = r.menu.isOpen
            go(r, 120) { _ in [] }
            let ok = !early && opened && afterTurn && r.menu.isOpen && !r.sounds.contains("close") && r.performed.isEmpty
            result["staysOpenWhenThePalmTurnsBack"] = ["pass": ok, "openAt0_25s": early, "openAt0_58s": opened, "openAfterTheTurn": afterTurn,
                                                       "openWithNoHand": r.menu.isOpen]
        }
        // 2. the focus is what the pointer is on: each choice in turn around the ring (one tick per change), Close in
        //    the middle, nothing far away
        do {
            let r = Rig()
            openThenGo(r, to: top)
            go(r, 120) { k in let a = -Double.pi / 2 + 1.5 * Double.pi * Double(k) / 119; return [hand(1, c + CGPoint(x: cos(a), y: sin(a)) * ring)] }
            go(r, 10) { _ in [hand(1, c)] }
            go(r, 10) { _ in [hand(1, far)] }
            let seq = r.menu.stats.focusSequence, ticks = r.sounds.filter { $0 == "tick" }.count
            let ok = seq == items.map(\.id) + ["close", "-"] && ticks == 5 && r.menu.isOpen
            result["theFocusIsWhatThePointerIsOn"] = ["pass": ok, "focusSequence": seq, "ticks": ticks]
        }
        // 3. a pinch on a choice chooses it once, when it commits (not when it begins), with one select sound, and
        //    the menu closes; none of that pinch reaches the demo, the hold after the choice and the release
        //    included, while another hand's pinch on the same frames does
        do {
            let r = Rig()
            openThenGo(r, to: top)
            let other = hand(2, far)
            go(r, 1) { _ in [pinched(hand(1, top), 0, serial: 11), pinched(other, 0, serial: 12, commit: true)] }
            go(r, 17) { _ in [pinched(hand(1, top), 1, serial: 11), pinched(other, 1, serial: 12)] }
            let before = r.performed
            go(r, 1) { _ in [pinched(hand(1, top), 1, serial: 11, commit: true), pinched(other, 1, serial: 12)] }
            let closedAtOnce = !r.menu.isOpen
            go(r, 30) { _ in [pinched(hand(1, top), 1, serial: 11)] }
            go(r, 1) { _ in [pinched(hand(1, top), 2, serial: 11)] }
            go(r, 30) { _ in [hand(1, top)] }
            let selects = r.sounds.filter { $0 == "select" }.count
            let ok = before.isEmpty && r.performed == ["a"] && closedAtOnce && selects == 1 && r.leaked == 0 && r.otherBegan == 1
            result["aPinchChoosesOnceOnItsCommit"] = ["pass": ok, "beforeTheCommit": before, "performed": r.performed, "selectSounds": selects,
                                                      "pinchLeaked": r.leaked, "otherHandBegan": r.otherBegan]
        }
        // 4. a pinch taken back as a fist (cancelled before it committed) chooses nothing; the menu stays
        do {
            let r = Rig()
            openThenGo(r, to: top)
            go(r, 1) { _ in [pinched(hand(1, top), 0, serial: 21)] }
            go(r, 9) { _ in [pinched(hand(1, top), 1, serial: 21)] }
            go(r, 1) { _ in [pinched(hand(1, top), 2, serial: 21, fist: true)] }
            go(r, 30) { _ in [hand(1, top)] }
            let ok = r.performed.isEmpty && !r.sounds.contains("select") && r.menu.isOpen && r.leaked == 0
            result["aFistChoosesNothing"] = ["pass": ok, "performed": r.performed, "stillOpen": r.menu.isOpen]
        }
        // 5. a pinch in the middle closes it, with the close sound, and chooses nothing
        do {
            let r = Rig()
            openThenGo(r, to: c)
            go(r, 1) { _ in [pinched(hand(1, c), 0, serial: 31, commit: true)] }
            go(r, 1) { _ in [pinched(hand(1, c), 2, serial: 31)] }
            go(r, 10) { _ in [hand(1, c)] }
            let ok = !r.menu.isOpen && r.sounds.contains("close") && r.performed.isEmpty && r.leaked == 0
            result["aPinchInTheMiddleCloses"] = ["pass": ok, "open": r.menu.isOpen, "performed": r.performed, "pinchLeaked": r.leaked]
        }
        // 6. a pinch begun away from the ring is the demo's, and the menu stays
        do {
            let r = Rig()
            openThenGo(r, to: far)
            go(r, 1) { _ in [pinched(hand(1, far), 0, serial: 41, commit: true)] }
            go(r, 20) { _ in [pinched(hand(1, far), 1, serial: 41)] }
            go(r, 1) { _ in [pinched(hand(1, far), 2, serial: 41)] }
            let ok = r.leaked == 22 && r.menu.isOpen && r.performed.isEmpty
            result["aPinchAwayFromItIsTheDemos"] = ["pass": ok, "pinchFramesTheDemoSaw": r.leaked, "stillOpen": r.menu.isOpen]
        }
        // 7. the other hand, which never turned up, chooses too
        do {
            let r = Rig()
            openThenGo(r, to: c)
            go(r, 10) { _ in [hand(1, c), hand(2, right)] }
            go(r, 1) { _ in [hand(1, c), pinched(hand(2, right), 0, serial: 51, commit: true)] }
            go(r, 1) { _ in [hand(1, c), pinched(hand(2, right), 2, serial: 51)] }
            let ok = r.performed == ["b"] && !r.menu.isOpen && r.otherBegan == 0
            result["eitherHandChooses"] = ["pass": ok, "performed": r.performed, "otherHandBeganInTheDemo": r.otherBegan]
        }
        // 8. what is pressed is what the pointer was on before the fingers began to close
        do {
            let r = Rig()
            openThenGo(r, to: top)
            go(r, 1) { _ in [pinched(hand(1, far), 0, serial: 61, commit: true, pressedAt: top)] }
            go(r, 1) { _ in [pinched(hand(1, far), 2, serial: 61, pressedAt: top)] }
            let ok = r.performed == ["a"] && r.leaked == 0
            result["thePressIsWhereThePointerStood"] = ["pass": ok, "performed": r.performed]
        }
        // 9. a palm turned up again, somewhere else, brings the ring there
        do {
            let r = Rig()
            let there = CGPoint(x: 320, y: 300)
            openThenGo(r, to: there)
            go(r, 30) { _ in [hand(1, there, up: true)] }
            let at = r.menu.visual.centre
            let ok = r.menu.stats.opened == 2 && r.menu.isOpen && abs(at.x - there.x) < 1 && abs(at.y - there.y) < 1 && r.performed.isEmpty
            result["aPalmTurnedUpAgainBringsItThere"] = ["pass": ok, "opened": r.menu.stats.opened, "centre": "\(Int(at.x)),\(Int(at.y))"]
        }
        // 10. with nothing to offer any more it closes, choosing nothing
        do {
            let r = Rig()
            openThenGo(r, to: top)
            go(r, 2, offering: []) { _ in [hand(1, top)] }
            let ok = !r.menu.isOpen && r.performed.isEmpty
            result["nothingToOfferClosesIt"] = ["pass": ok, "open": r.menu.isOpen]
        }
        // 11. a stale or frozen hand opens nothing: palm up for 1 s with no new observation after the first
        do {
            let r = Rig()
            go(r, 1) { _ in [hand(1, c, up: true)] }
            go(r, 120, fresh: false) { _ in [hand(1, c, up: true)] }
            let ok = r.menu.stats.opened == 0
            result["frozenHandOpensNothing"] = ["pass": ok, "opened": r.menu.stats.opened]
        }
        result["pass"] = result.values.allSatisfy { ($0 as? [String: Any])?["pass"] as? Bool ?? false }
        return result
    }
}

/// Keyboard and right-button state for the mouse stand-in. Touched only on the main thread (local event monitors
/// run there); a plain class so that the monitor closure need not hop actors.
final class MenuKeys {
    var mHeld = false
    var rightHeld = false
    /// The mouse fallback pointer exists (set by the menu every frame): only then are M and the right button ours.
    var mouseActive = false
    /// The menu is open (set by the menu every frame), and Escape was pressed while it was: the menu closes.
    var menuOpen = false
    var escape = false
    var monitors: [Any] = []
    var observers: [NSObjectProtocol] = []

    /// M and the right button are released without their key-up when the app resigns active.
    func resignActive() { mHeld = false; rightHeld = false }

    deinit {
        for m in monitors { NSEvent.removeMonitor(m) }
        for o in observers { NotificationCenter.default.removeObserver(o) }
    }

    func handle(_ e: NSEvent) -> NSEvent? {
        if e.type == .keyDown, e.keyCode == 53, menuOpen { escape = true }      // not consumed: Escape is others' too
        guard mouseActive else { if e.type == .keyUp { mHeld = false }; return e }
        switch e.type {
        case .keyDown, .keyUp:
            let typing = NSApp.keyWindow?.firstResponder is NSText
            guard !typing, e.charactersIgnoringModifiers?.lowercased() == "m",
                  e.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return e }
            mHeld = e.type == .keyDown
            return nil
        case .rightMouseDown:
            rightHeld = true
            return nil
        case .rightMouseUp:
            rightHeld = false
            return nil
        default:
            return e
        }
    }
}

/// A damped spring on one value, integrated with small semi-implicit Euler substeps (stable at any frame time).
struct Spring {
    var x = 0.0, v = 0.0
    mutating func step(to target: Double, dt: Double, response: Double, damping: Double) {
        let w = 2 * Double.pi / max(response, 0.01)
        let k = w * w, c = 2 * damping * w
        var left = dt
        while left > 1e-9 {
            let h = min(left, 1.0 / 480)
            v += (k * (target - x) - c * v) * h
            x += v * h
            left -= h
        }
    }
}

// MARK: - what the overlay draws

struct ItemVisual {
    var item: MenuItem
    var pos = CGPoint.zero
    var bloom = 0.0
    var focus = 0.0
    var scale = 1.0
    var alpha = 0.0
}

struct MenuVisual {
    var centre = CGPoint.zero
    var ringRadius: CGFloat = 136
    var itemSize: CGFloat = 72
    /// Diameter of the Close disc in the middle.
    var closeSize: CGFloat = 64
    var open = 0.0
    /// The pointer whose focus is drawn, and how strongly to draw it (0: no pointer is on the menu).
    var hand = CGPoint.zero
    var handStrength = 0.0
    var sectorAngle = 0.0
    var sectorWidth = 1.0
    var sectorStrength = 0.0
    /// 0...1: the pointer is on Close.
    var closeFocus = 0.0
    var confirm = 0.0
    var confirmIndex: Int?
    var closing = false
    var items: [ItemVisual] = []
}

extension HandMenu {
    /// `AIRCONTROL_MENU_SCRIPT=1`: a synthetic hand (id 999) that turns palm up at the canvas centre after 1 s,
    /// turns back down a second later, circles slowly through the choices from 3 s and pinches at 10 s. For
    /// snapshots of the menu without hands.
    static let scripted = ProcessInfo.processInfo.environment["AIRCONTROL_MENU_SCRIPT"] == "1"

    fileprivate func scriptedHand(_ size: CGSize) -> Pointer {
        let t = clock
        let c = CGPoint(x: size.width * 0.5, y: size.height * 0.55)
        var pos = c
        if t > 3.0 {
            let a = -Double.pi / 2 + (t - 3.0) * 0.9
            pos = c + CGPoint(x: cos(a), y: sin(a)) * min(CGFloat(t - 3.0) * 300, ring)
        }
        let pinch = t > 10.0 && t < 10.4, began = pinch && t - 10.0 < 0.009
        let q = CGPoint(x: pos.x / size.width, y: pos.y / size.height)
        var p = Pointer(id: 999, pos: q, pinchPos: q, isPinching: pinch, began: began, ended: false, isRight: true, isFist: false,
                        aperture: pinch ? 0.1 : 1, size: 0.2, isMouse: false, hand: nil)
        p.committed = began
        p.isPalmUp = t > 1 && t < 2
        p.palmFacing = p.isPalmUp ? 0.95 : -1
        return p
    }
}
