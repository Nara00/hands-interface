import Foundation
import simd

/// What one hand asks of the Mac's desktop on each display frame, decided apart from posting it so that it can
/// be checked without touching the desktop. Positions are 0...1 of the screen; scroll amounts are points.
///
/// The grammar is a touch screen's, because everybody already knows it and macOS already understands what it
/// turns into (decision record ADR-0002):
///
/// * a quick pinch is a click, where the pointer was before the fingers closed;
/// * a pinch that rises or sinks scrolls, as two fingers do on a trackpad: the hand goes up and the page goes
///   up with it. Began, changed, ended, and then it coasts when the hand was moving as the fingers opened
///   (the Mac generates no momentum for posted events: it is made here, 0.96 per 1/60 s). Up and down only:
///   sliding the pinched hand over the desk scrolls nothing (2026-12-09, the first live session: it used to,
///   either way, and a page is something one moves up and down);
/// * a pinch held still for `holdTime` takes the left button: from then on moving drags;
/// * a closed fist that has come to rest takes hold of the desktop: pulling it one of four ways and opening
///   the hand switches desktop or opens Mission Control (`DeskActivity.Direction`). Opening it where it
///   closed, or bringing it back first, does nothing; nor does a fist that only drifts.
///
/// The button goes down only for a pinch that is `committed` (see `Pointer.committed`): a pinch the engine may
/// still take back as a fist closing presses and scrolls nothing, and one it does take back never did. The
/// price is that a scroll or a drag starts 150 ms after the fingers close, and a quick click is posted when
/// the fingers open.
///
/// With scrolling switched off a committed pinch takes the button at once (what this did before scrolling
/// existed). When the hand does not move the pointer (`Does.points` false: the mouse points, the hand
/// gestures) there is no drag: a pinch clicks or scrolls where the pointer is.
///
/// `slop`, `holdTime` and the fist's distances were chosen on the four recorded takes (ledger C-1: a pinch
/// meant as a click travels up to 48 points there, one meant to move at least 126; closing a fist moves the
/// palm up to 111). `liftSlop` and the slack of the scroll were chosen on the same takes (ledger C-2); the
/// scroll's gain and the coasting constants are first values.
struct DeskDriver {
    struct Hand {
        var isPinching: Bool
        /// This pinch can no longer be taken back (one frame per pinch; it may already have ended: a quick click).
        var committed: Bool
        /// The pinch ended on this frame (by the fingers opening, or cancelled).
        var ended: Bool
        /// With `ended`: the fingers were not seen to open (the hand was lost). Nothing is clicked or coasts.
        var cancelled = false
        var isFist = false
        /// 0 thumb and index apart ... 1 touching, for the mark beside the pointer.
        var closing = 0.0
        var cursor: SIMD2<Double>
        var press: SIMD2<Double>?
        var drag: SIMD2<Double>?
        /// Metres above the phone (`Pointer.space.y`, from the apparent size of the palm): what a scroll is read from.
        var height = 0.25
    }
    enum ScrollPhase: Equatable { case began, changed, ended, coastBegan, coast, coastEnded }
    enum Action: Equatable {
        case move(SIMD2<Double>), down(SIMD2<Double>), drag(SIMD2<Double>), up, lost
        /// Points; +y moves the content down, +x moves it right (the content follows the hand).
        case scroll(ScrollPhase, SIMD2<Double>)
        case pull(DeskActivity.Direction)
    }
    /// What the hand is allowed to do on the desktop (the app's switches).
    struct Does: Equatable {
        var clicks = false, scrolls = false, pulls = false
        /// The hand moves the pointer. False: the mouse does, and the hand only gestures where the pointer is.
        var points = true
        var takesHands: Bool { clicks || scrolls || pulls }
    }

    /// How long the hand may be unseen before a held button is let go and the hand forgotten.
    var lostAfter = 0.25
    /// The screen in points: travel is judged, and scrolling measured, in points.
    var screen = SIMD2<Double>(1512, 982)
    /// A pinch that has slid further than this over the desk (points, either axis) is not a click any more,
    /// and will not become a drag.
    var slop = 60.0
    /// One that has slid further than this will not become a scroll either: it is going somewhere, and a hand
    /// that travels also rises and sinks.
    var straySlop = 150.0
    /// A pinch whose hand has risen or sunk by more than this since it committed scrolls. A ratio of heights,
    /// as its natural logarithm (0.10 is 10 %: 2.5 cm at 25 cm; see `LiftScroll`). On the takes no pinch
    /// meant as a click rose or sank by more (0.099 at most), and one meant to lift by 0.4 to 0.9.
    var liftSlop = 0.10
    /// Points scrolled per unit of that logarithm, and the slack the page follows the height through.
    var liftGain = LiftScroll.gain, liftBand = LiftScroll.band
    /// A held button does not move until the hand has gone this far from where it pressed: a long click stays
    /// a click, and does not drag what it clicked by the tremble of a hand in the air.
    var dragSlop = 15.0
    /// A pinch held closer than `slop` to where it closed for this long, counted from the fingers closing,
    /// takes the button. Longer than a touch screen's half second: on the takes, a hand asked to "pinch, then
    /// drag" took up to 0.67 s to get going, and a scroll mistaken for a drag moves things.
    var holdTime = 0.7
    /// A release slower than this (points per second) does not coast; a faster one is taken as this at most.
    var coastFrom = 250.0, coastMost = 9000.0
    /// Coasting: what is left of the speed after 1/60 s, and the speed (points per 1/60 s) it ends below.
    var coastDecay = 0.96, coastStop = 0.3
    /// A fist that has stayed within `fistStill` points for `fistHold` seconds holds the desktop (closing the
    /// hand moves the palm, and a fist passing through is not holding anything); pulled `pullTravel` points
    /// from there it has chosen a way; opened for `fistOpen` seconds it has let go. While no way is chosen the
    /// place it holds from follows the hand with a time constant of `fistFollow` seconds, so a slow drift
    /// never adds up to a pull.
    var fistHold = 0.25, fistStill = 40.0, pullTravel = 180.0, fistOpen = 0.08, fistFollow = 1.5

    private(set) var isDown = false
    /// What the hand is doing to the desktop, for the mark beside the pointer.
    private(set) var activity = DeskActivity.none
    /// The pinch that pressed is already over: the button comes up on the next frame, so the down and the up are
    /// never posted together.
    private var upNext = false
    private var lastSeen: Double?
    private var known = false

    /// `lift`: the logarithm of the hand's height when the pinch was taken. `strayed`: the hand has slid
    /// further than `slop` since (it will click and drag nothing; past `straySlop` it will scroll nothing either).
    private enum Pinch { case none, waiting(since: Double, at: SIMD2<Double>, lift: Double, strayed: Bool), scrolling(LiftScroll) }
    private var pinch = Pinch.none
    /// When the fingers of the pinch now held were first seen closed.
    private var closedAt: Double?
    /// The scroll under way, in points, with times: the speed it is let go at is read from here.
    private var trail: [(t: Double, p: SIMD2<Double>)] = []
    private var travelled = SIMD2<Double>(0, 0)
    /// Coasting speed, points per second.
    private var coast: SIMD2<Double>?
    private var coastNew = false
    private var lastStep: Double?
    private struct Fist { var anchor: SIMD2<Double>; var stillSince: Double; var held = false; var chosen: DeskActivity.Direction?; var openSince: Double? }
    private var fist: Fist?
    /// Where the held button was pressed, until the hand has gone `dragSlop` from it.
    private var dragFrom: SIMD2<Double>?

    /// `suspended`: the hand is busy with something else (the palm-up menu is open). `quiet`: the person is
    /// typing: nothing new begins and the pointer stays put, but what is held stays held.
    mutating func step(_ hand: Hand?, does: Does, suspended: Bool = false, quiet: Bool = false, now: Double) -> [Action] {
        let dt = lastStep.map { min(max(now - $0, 0), 0.1) } ?? 0
        lastStep = now
        var actions: [Action] = []
        // A button that has to come up comes up first, whether or not the hand is seen on this frame: the
        // click that pressed it is over, the menu opened, or clicks were switched off.
        if isDown, upNext || suspended || !does.clicks { isDown = false; upNext = false; actions.append(.up) }
        // Likewise a scroll and its coasting end with the menu opening or the switch going off, and a fist is let go.
        if suspended || !does.scrolls {
            if case .scrolling = pinch { pinch = .none; actions.append(.scroll(.ended, .zero)) }
            if case .waiting = pinch, suspended || !does.clicks { pinch = .none }
            if coast != nil { coast = nil; if !coastNew { actions.append(.scroll(.coastEnded, .zero)) } }
        }
        if suspended || !does.pulls { fist = nil }
        // fingers that touch stop the coasting, as on a trackpad
        if coast != nil, hand?.isPinching == true { coast = nil; if !coastNew { actions.append(.scroll(.coastEnded, .zero)) } }
        if var v = coast {
            v *= pow(coastDecay, dt * 60)
            let d = v * dt
            if max(abs(v.x), abs(v.y)) / 60 < coastStop {
                coast = nil
                if !coastNew { actions.append(.scroll(.coastEnded, .zero)) }
            } else {
                coast = v
                actions.append(.scroll(coastNew ? .coastBegan : .coast, d))
                coastNew = false
            }
        }

        guard let h = hand else {
            activity = .none
            guard known, let t = lastSeen, now - t > lostAfter else { return actions }
            known = false; closedAt = nil; fist = nil
            if isDown { isDown = false; actions.append(.up) }
            if case .scrolling = pinch { actions.append(.scroll(.ended, .zero)) }
            pinch = .none
            return actions + [.lost]
        }
        known = true; lastSeen = now
        activity = .ready(closing: h.closing)
        if h.isPinching { if closedAt == nil { closedAt = now } } else if !h.committed { closedAt = nil }
        let released = h.ended || !h.isPinching

        if isDown {
            if released { isDown = false; dragFrom = nil; return actions + [.up] }
            activity = .drag
            let at = h.drag ?? h.cursor
            if let from = dragFrom {
                let m = (at - from) * screen
                if max(abs(m.x), abs(m.y)) <= dragSlop { return actions }
                dragFrom = nil
            }
            return actions + [.drag(at)]
        }
        switch pinch {
        case .scrolling(var follow):
            activity = .scroll(vertical: true)
            if released {
                pinch = .none; closedAt = nil
                actions.append(.scroll(.ended, .zero))
                if !h.cancelled, let v = releaseSpeed(now), max(abs(v.x), abs(v.y)) >= coastFrom {
                    coast = simd_clamp(v, SIMD2(repeating: -coastMost), SIMD2(repeating: coastMost)); coastNew = true
                }
                trail = []
                return actions
            }
            // the hand goes up, the page goes up with it (+y moves the content down)
            let d = SIMD2(0, follow.step(height: h.height, gain: liftGain, band: liftBand))
            travelled += d
            trail.append((now, travelled))
            while trail.count > 2, let first = trail.first, now - first.t > 0.2 { trail.removeFirst() }
            pinch = .scrolling(follow)
            // (a hand trembling inside the slack scrolls nothing)
            return d.y == 0 ? actions : actions + [.scroll(.changed, d)]
        case .waiting(let since, let origin, let lift0, var strayed):
            if released {
                pinch = .none; closedAt = nil
                // a pinch let go where it closed is a click there; one that went somewhere first is not
                guard does.clicks, !h.cancelled, !strayed else { return actions }
                isDown = true; upNext = true
                return actions + [.down(origin)]
            }
            let moved = ((h.drag ?? h.cursor) - origin) * screen, slid = max(abs(moved.x), abs(moved.y))
            if does.scrolls, slid <= straySlop, abs(LiftScroll.lift(h.height) - lift0) > liftSlop {
                // (the rise so far was what told a scroll from a click: the content does not jump by it; the
                // page follows the hand from here)
                pinch = .scrolling(LiftScroll(height: h.height))
                travelled = .zero; trail = [(now, .zero)]
                activity = .scroll(vertical: true)
                return actions + [.scroll(.began, .zero)]
            }
            if slid > slop { strayed = true }
            if does.clicks, does.points, !strayed, now - since >= holdTime {
                pinch = .none; isDown = true; upNext = false; dragFrom = origin
                activity = .drag
                return actions + [.down(origin)]
            }
            pinch = .waiting(since: since, at: origin, lift: lift0, strayed: strayed)
            activity = does.clicks && does.points && !strayed ? .holding(progress: min(max((now - since) / holdTime, 0), 1)) : .ready(closing: 1)
            return actions
        case .none: break
        }
        if suspended { activity = .none; return actions }
        if quiet { fist = nil; return actions }

        if h.committed, does.clicks || does.scrolls {
            // press where the pointer was before the fingers closed (after the up of the click before, if
            // that was still owed)
            let origin = h.press ?? h.cursor
            if released {
                closedAt = nil
                guard does.clicks, !h.cancelled else { return actions }
                isDown = true; upNext = true
                return actions + [.down(origin)]
            }
            if !does.scrolls, does.points {
                isDown = true; upNext = false; dragFrom = origin
                activity = .drag
                return actions + [.down(origin)]
            }
            // held: a scroll, a drag or a click, told apart by what the hand does next; the pointer waits
            // where the fingers closed, because that is what will be scrolled, dragged or clicked
            pinch = .waiting(since: closedAt ?? now, at: origin, lift: LiftScroll.lift(h.height), strayed: false)
            activity = .ready(closing: 1)
            return actions + (does.points ? [.move(origin)] : [])
        }

        if does.pulls, let done = pull(h, dt: dt, now: now) { return actions + done }
        return actions.isEmpty && does.points ? [.move(h.cursor)] : actions
    }

    /// The fist: nil while the hand is not holding the desktop (the pointer moves as usual), otherwise what to
    /// post on this frame (nothing while it is held; the way chosen, when the hand has opened).
    private mutating func pull(_ h: Hand, dt: Double, now: Double) -> [Action]? {
        if h.isFist, !h.isPinching {
            var f = fist ?? Fist(anchor: h.cursor, stillSince: now)
            f.openSince = nil
            var m = (h.cursor - f.anchor) * screen
            if !f.held {
                if max(abs(m.x), abs(m.y)) > fistStill { f.anchor = h.cursor; f.stillSince = now }
                else if now - f.stillSince >= fistHold { f.held = true }
                guard f.held else { fist = f; return nil }
            }
            if f.chosen == nil {
                f.anchor += (h.cursor - f.anchor) * (1 - exp(-dt / fistFollow))
                m = (h.cursor - f.anchor) * screen
            }
            let far = max(abs(m.x), abs(m.y))
            // back near where it held from: nothing is chosen any more (the way to change one's mind)
            if far > pullTravel {
                f.chosen = abs(m.x) >= abs(m.y) ? (m.x < 0 ? .left : .right) : (m.y < 0 ? .up : .down)
            } else if far < pullTravel / 2 {
                f.chosen = nil
            }
            fist = f
            activity = .grab(chosen: f.chosen)
            return []
        }
        guard var f = fist else { return nil }
        guard f.held else { fist = nil; return nil }
        // the fist flag can drop for a frame: the hand has opened when it has stayed open
        if f.openSince == nil { f.openSince = now; fist = f }
        if now - (f.openSince ?? now) < fistOpen, !h.isPinching {
            activity = .grab(chosen: f.chosen)
            return []
        }
        fist = nil
        return f.chosen.map { [.pull($0)] } ?? []
    }

    /// The speed of the scroll as the fingers opened, points per second, read from the travel that ends a
    /// moment before the release was seen (opening the fingers moves the hand, and the release is seen late).
    private func releaseSpeed(_ now: Double) -> SIMD2<Double>? {
        let usable = trail.filter { now - $0.t >= 0.03 }
        guard let a = usable.first, let b = usable.last, b.t - a.t >= 0.03 else { return nil }
        return (b.p - a.p) / (b.t - a.t)
    }

    /// The press just asked for could not be posted: there is nothing to drag or to let go.
    mutating func pressFailed() { isDown = false; upNext = false }

    /// How far a release at `speed` points per second coasts before it stops (for the checks and the README).
    func coastLength(_ speed: Double) -> Double { speed / (-60 * log(coastDecay)) }
}
