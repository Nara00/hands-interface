import ACInteraction
import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

/// Runs main-actor code from a callback the system makes on the main thread without saying so in its type (an
/// event monitor, a notification block on the main queue): at once, because what these callbacks do here is
/// let go of the Mac's mouse button, and that must not wait for a hop that may never run (the app is quitting).
/// Off the main thread it hops there with GCD.
func onMainNow(_ body: @escaping @MainActor () -> Void) {
    if Thread.isMainThread { unsafeBitCast(body, to: (() -> Void).self)() } else { DispatchQueue.main.async { body() } }
}

/// The hand on the real macOS desktop: what `DeskDriver` decides on each frame is posted here as the events a
/// mouse, a trackpad and a keyboard would send. The palm moves the pointer, a pinch clicks, scrolls or drags,
/// a fist switches desktop (the grammar is `DeskDriver`'s; the events are made in `DeskEvents`).
///
/// Opt-in and conservative, because it acts on the whole desktop:
/// * off until switched on in the app, and only fed from live sources (never from a replayed take);
/// * moving, scrolling, clicking and the fist are a switch each (`does`), all but moving off at first;
/// * while the hand moves the pointer, hand control switches itself off when the physical mouse or trackpad
///   moves it; Escape (in this app or any other) always switches it off; every way of stopping lets a held
///   button go first; when the hand is lost for more than a moment it lets a held button go and waits for a
///   hand, still switched on;
/// * while a key was pressed a moment ago nothing new begins (hands that type are not gesturing);
/// * macOS only lets an app post input after the user grants it Accessibility access; without it nothing
///   happens and `status` says why.
///
/// With `does.points` off the mouse or trackpad keeps the pointer and the hand only gestures where it is: the
/// hand posts no moves, so there is nothing to take over, and a pinch clicks or scrolls at the pointer.
///
/// Kept simple on purpose (2026-12-08): the button is pressed and released, nothing more. Four review rounds
/// had grown a protocol for telling whose press the system's button bit is, against event orderings nobody had
/// observed. NEVER EXERCISED on a real desktop: what protection it needs is to be learnt there
/// (`AIRCONTROL_POINTER_LOG`), starting with scrolling only, the mouse keeping the pointer.
@MainActor final class SystemPointer {
    enum Status: Equatable { case off, needsPermission, waitingForHand, active, stopped(String) }

    /// What this class asks of the desktop, so that the scripted checks can stand in for it: posting an event
    /// (false: it could not be posted), reading where the pointer is now (nil: unknown), and the display the
    /// positions are mapped onto.
    struct Desk {
        var post: (CGEventType, CGPoint) -> Bool
        var location: () -> CGPoint?
        var bounds: () -> CGRect
        /// One scroll event, in points (false: it could not be posted).
        var scroll: (DeskDriver.ScrollPhase, CGVector) -> Bool = { _, _ in true }
        /// The shortcut of a pull of the fist. Nil: posted; otherwise why it was not.
        var pull: (DeskActivity.Direction) -> String? = { _ in nil }
        /// Seconds since a key was last pressed on the keyboard.
        var sinceKey: () -> Double = { .infinity }
    }

    private(set) var status: Status = .off
    private(set) var isEnabled = false { didSet { if isEnabled != oldValue { switchedAt = hostNow() } } }
    /// When `isEnabled` last changed (host clock): hand control can end between two frames (Escape, the trackpad).
    private(set) var switchedAt = -Double.infinity
    /// What the hand may do on the desktop (the app's switches).
    var does = DeskDriver.Does()
    var clicksEnabled: Bool { get { does.clicks } set { does.clicks = newValue } }
    /// What the hand is doing to the desktop now, for the mark beside the pointer.
    var activity: DeskActivity { isEnabled ? driver.activity : .none }
    /// Where the Mac's pointer is (global display coordinates, y down), for the mark beside it.
    var location: CGPoint? { desk.location() }
    /// The last pull of the fist that could not be carried out, and why (for the status line).
    private(set) var pullNote: String?
    /// A key pressed less than this long ago means the hands are typing: nothing new begins.
    static let typingQuiet = 0.4
    /// For whoever acts on what the hand did on the desktop (`DeskDictation`): the button went down; the button
    /// came up by the hand opening, this many pixels from where it went down (not called when a held button is
    /// let go for another reason).
    var onPress: (() -> Void)?
    var onClick: ((CGFloat) -> Void)?
    private var pressedAt: CGPoint?

    private var handID: Int?
    /// Where the left button this class pressed is held (its press, or the last drag of it): its release belongs
    /// there. nil: this class holds no button.
    private var heldAt: CGPoint?
    private var driver = DeskDriver()
    /// The points this class posted lately (the last quarter of a second, and never fewer than the last four).
    /// The system applies a posted move a moment later, so the pointer may still be at an earlier one of them
    /// when it is read back.
    private var recentPosts: [(at: Double, p: CGPoint)] = []
    /// Where the pointer was read while this class had not moved it yet, and when it first did: for a quarter
    /// of a second after that the pointer may still be read there (the first move is not applied yet).
    private var restingAt: CGPoint?
    private var firstPostAt = 0.0
    private var clock = 0.0
    private var escMonitor: Any?
    private var escLocalMonitor: Any?
    private var quitObserver: NSObjectProtocol?
    private let desk: Desk
    /// The real desktop. With a stand-in nothing is asked of the system: no permission, no key monitors.
    private let real: Bool
    private let log = PointerLog()
    /// Why hand control ended last, in detail, for the status line and the log: the first thing to know when it
    /// stops on a real desktop.
    private(set) var takeoverCause: String?

    init(desk: Desk? = nil) {
        real = desk == nil
        if let desk { self.desk = desk; return }
        let source = CGEventSource(stateID: .hidSystemState)
        var carry = CGVector.zero
        self.desk = Desk(
            post: { type, p in
                guard let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: p, mouseButton: .left) else { return false }
                e.post(tap: .cghidEventTap)
                return true
            },
            location: { CGEvent(source: nil)?.location },
            // Posted events use global display coordinates (origin at the top-left of the display with the menu bar).
            bounds: { CGDisplayBounds(CGMainDisplayID()) },
            scroll: { phase, d in
                guard let e = DeskEvents.scroll(phase, d, carry: &carry, source: source) else { return false }
                e.post(tap: .cghidEventTap)
                return true
            },
            pull: { way in
                guard let s = DeskEvents.shortcut(for: way) else {
                    return "\(way.title): its shortcut is switched off in System Settings > Keyboard > Keyboard Shortcuts > Mission Control"
                }
                let keys = DeskEvents.keys(s, source: source)
                guard keys.count == 2 else { return "\(way.title): the keys could not be made" }
                for k in keys { k.post(tap: .cghidEventTap) }
                return nil
            },
            sinceKey: { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .keyDown) })
    }

    /// A button this class pressed and could not release (the system would not take the event): `update` tries
    /// again on every frame, switched on or not, and posts nothing else meanwhile.
    var owesRelease: Bool { heldAt != nil && !(isEnabled && driver.isDown) }

    /// Asks for Accessibility access the first time (the system shows its own dialog).
    func setEnabled(_ on: Bool) {
        if !on { stop(.off); return }
        if real {
            guard !Dictation.isAutomatedRun, !HandMenu.scripted else { return }
            let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            guard AXIsProcessTrustedWithOptions(opts) else { isEnabled = false; status = .needsPermission; return }
        }
        isEnabled = true; status = .waitingForHand; handID = nil; recentPosts = []; restingAt = nil
        takeoverCause = nil; pullNote = nil
        log.write(hostNow(), "enabled", ["clicks": does.clicks ? "on" : "off", "scrolls": does.scrolls ? "on" : "off",
                                         "pulls": does.pulls ? "on" : "off", "points": does.points ? "on" : "off"])
        guard real else { return }
        if escLocalMonitor == nil {
            // the global monitor does not see keys pressed in this app's own windows
            escLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
                if e.keyCode == 53 { onMainNow { self?.stop(.stopped("Escape pressed")) } }
                return e
            }
        }
        if escMonitor == nil {
            escMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] e in
                if e.keyCode == 53 { onMainNow { self?.stop(.stopped("Escape pressed")) } }
            }
        }
        if quitObserver == nil {
            // never leave the left button held down behind us
            quitObserver = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
                onMainNow { self?.stop(.off) }
            }
        }
    }

    /// Hand control ends for a reason the caller knows (the hands now come from somewhere else).
    func disarm(_ why: String) { if isEnabled { stop(.stopped(why)) } }

    private func stop(_ s: Status) {
        release()               // if it cannot be posted now it stays owed, and `update` keeps trying
        pressedAt = nil
        driver = DeskDriver()
        let was = isEnabled
        isEnabled = false; status = s; handID = nil; recentPosts = []; restingAt = nil
        if was {
            log.write(hostNow(), "stopped", ["status": "\(s)", "cause": takeoverCause ?? ""])
            if let c = takeoverCause { NSLog("AirControlLab: hand control of the pointer stopped: %@", c) }
        }
        // The key monitors are retired once this call has returned: it can be one of them calling (Escape), and
        // a monitor is not removed from inside its own callback.
        let monitors = [escMonitor, escLocalMonitor].compactMap { $0 }
        escMonitor = nil; escLocalMonitor = nil
        if !monitors.isEmpty { DispatchQueue.main.async { for m in monitors { NSEvent.removeMonitor(m) } } }
    }

    /// Called once per display frame, switched on or not (a release still owed is retried here), with the
    /// hands that are the desktop's to act on: after the palm-up menu has taken what is its own (a pinch that
    /// chose a menu item is not a click on the desktop). Positions 0...1 of the screen area. `live` is false
    /// for a replayed take. `suspended`: the hand is busy with something else (the palm-up menu is open): the
    /// pointer stays where it is and a held button is let go.
    func update(pointers: [Pointer], live: Bool, suspended: Bool = false, now: Double) {
        clock = now
        if owesRelease { release() }
        guard isEnabled else { return }
        guard live else { stop(.stopped("replay is not a live source")); return }
        let bounds = desk.bounds()

        // The pointer is somewhere this class did not send it: the physical mouse or trackpad moved it, and hand
        // control ends. "Sent" is anything posted in the last quarter of a second (never fewer than the last
        // four posts: a posted move is applied a moment later), and, for a quarter of a second after the very
        // first post, where the pointer was resting before it. Before this class has moved the pointer at all
        // there is nothing to take over: whoever switched hand control on with the mouse is still moving it
        // away. Compared against what was sent, not against the last reading (a few pixels per reading would
        // add up to any distance unnoticed).
        // While the mouse keeps the pointer (`does.points` off) the hand sends it nowhere, and there is nothing
        // to take over.
        while recentPosts.count > 4, let first = recentPosts.first, now - first.at > 0.25 { recentPosts.removeFirst() }
        if !does.points { recentPosts = []; restingAt = nil }
        if does.points, let p = desk.location() {
            let near: (CGPoint) -> Bool = { abs(p.x - $0.x) <= 4 && abs(p.y - $0.y) <= 4 }
            if recentPosts.isEmpty {
                restingAt = p
            } else if !recentPosts.contains(where: { near($0.p) }), !(now - firstPostAt <= 0.25 && (restingAt.map(near) ?? false)) {
                let nearest = recentPosts.map { hypot($0.p.x - p.x, $0.p.y - p.y) }.min() ?? 0
                takeoverCause = String(format: "the pointer was %.0f px from anywhere this app sent it in the last quarter second", nearest)
                stop(.stopped("the mouse or trackpad took over")); return
            }
        }

        // One hand drives the pointer: the one already driving it, for as long as the driver knows it (a
        // drag never passes to the other hand); only when there is none, the first to appear.
        let hands = pointers.filter { !$0.isMouse }
        let hand = handID != nil ? hands.first(where: { $0.id == handID })
            : hands.filter { !($0.ended && $0.cancelled) }.min(by: { $0.id < $1.id })       // not a hand on its way out
        if let h = hand { handID = h.id; status = .active }
        let seen = hand.map { DeskDriver.Hand(isPinching: $0.isPinching, committed: $0.committed, ended: $0.ended, cancelled: $0.cancelled,
                                              isFist: $0.isFist, closing: $0.pinchAmount,
                                              cursor: SIMD2(Double($0.pos.x), Double($0.pos.y)),
                                              press: $0.pressPos.map { SIMD2(Double($0.x), Double($0.y)) },
                                              drag: $0.dragPos.map { SIMD2(Double($0.x), Double($0.y)) }, height: $0.space.y) }
        driver.screen = SIMD2(Double(bounds.width), Double(bounds.height))
        for action in driver.step(seen, does: does, suspended: suspended, quiet: desk.sinceKey() < Self.typingQuiet, now: now) {
            func toScreen(_ n: SIMD2<Double>) -> CGPoint {
                CGPoint(x: bounds.minX + min(max(n.x, 0), 1) * (bounds.width - 1),
                        y: bounds.minY + min(max(n.y, 0), 1) * (bounds.height - 1))
            }
            switch action {
            // (while a release is owed the system still has the button down: a move would be a drag)
            case .move(let p): if heldAt == nil { post(.mouseMoved, at: toScreen(p)) }
            case .down(let p):
                // (the mouse keeps the pointer: the click is where the pointer is, and nothing moves it there)
                guard let q = does.points ? toScreen(p) : desk.location() else { driver.pressFailed(); continue }
                // a press that could not be posted did not happen: the driver must not drag or release it
                guard heldAt == nil, !does.points || post(.mouseMoved, at: q), post(.leftMouseDown, at: q) else { driver.pressFailed(); continue }
                heldAt = q
                pressedAt = q
                onPress?()
            case .drag(let p):
                let q = toScreen(p)
                if heldAt != nil, post(.leftMouseDragged, at: q) { heldAt = q }
            case .up:
                let from = pressedAt, to = heldAt
                pressedAt = nil
                if release(), let from, let to { onClick?(hypot(to.x - from.x, to.y - from.y)) }
            case .scroll(let phase, let d):
                let ok = desk.scroll(phase, CGVector(dx: d.x, dy: d.y))
                if log.isOn { log.write(clock, "scroll", ["phase": "\(phase)", "dx": String(format: "%.1f", d.x), "dy": String(format: "%.1f", d.y), "ok": ok ? "yes" : "no"]) }
            case .pull(let way):
                pullNote = desk.pull(way)
                log.write(clock, "pull", ["way": way.rawValue, "refused": pullNote ?? ""])
            case .lost: handID = nil; status = .waitingForHand
            }
        }
    }

    /// Posts the up of the button this class holds, where the press or its last drag was. False: the system
    /// would not take it, and it is still owed.
    @discardableResult
    private func release() -> Bool {
        guard let p = heldAt else { return true }
        guard post(.leftMouseUp, at: p) else { return false }
        heldAt = nil
        return true
    }

    @discardableResult
    private func post(_ type: CGEventType, at p: CGPoint) -> Bool {
        let ok = desk.post(type, p)
        if log.isOn {
            let name = type == .leftMouseDown ? "down" : (type == .leftMouseUp ? "up" : (type == .leftMouseDragged ? "drag" : "move"))
            log.write(clock, "post", ["type": name, "x": "\(Int(p.x))", "y": "\(Int(p.y))", "ok": ok ? "yes" : "no"])
        }
        guard ok else { return false }
        if recentPosts.isEmpty { firstPostAt = clock }
        recentPosts.append((clock, p))
        if recentPosts.count > 64 { recentPosts.removeFirst() }
        return true
    }

    var statusText: String {
        if owesRelease { return "The left button could not be released yet: still trying (click the trackpad once to free it)" }
        switch status {
        case .off: return "Off"
        case .needsPermission: return "Needs Accessibility access: System Settings > Privacy & Security > Accessibility, then switch on again"
        case .waitingForHand: return "Waiting for a hand"
        case .active:
            let can = [does.points ? "moves the pointer" : nil, does.scrolls ? "scrolls" : nil,
                       does.clicks ? (does.points ? "clicks and drags" : "clicks") : nil, does.pulls ? "switches desktop" : nil].compactMap { $0 }
            return (can.isEmpty ? "Hand seen (every switch is off)" : "Hand " + can.joined(separator: ", ")) + (pullNote.map { " · \($0)" } ?? "")
        case .stopped(let why): return "Stopped: \(why)" + (takeoverCause.map { " · \($0)" } ?? "")
        }
    }
}

/// `AIRCONTROL_POINTER_LOG=<file>`: what `SystemPointer` posts and why it stopped, one JSON object per line with
/// the host clock's time: every post (type, place, whether the system took it), every start and stop of hand
/// control with its cause. For the first sessions on a real desktop. Nothing but pointer coordinates and times
/// is written. Off by default.
final class PointerLog {
    private let handle: FileHandle?
    var isOn: Bool { handle != nil }

    init() {
        guard let path = ProcessInfo.processInfo.environment["AIRCONTROL_POINTER_LOG"], !path.isEmpty else { handle = nil; return }
        FileManager.default.createFile(atPath: path, contents: nil)
        handle = FileHandle(forWritingAtPath: path)
    }

    func write(_ t: Double, _ event: String, _ fields: [String: String]) {
        guard let handle else { return }
        var line = String(format: "{\"t\":%.6f,\"e\":\"%@\"", t, event)
        for (k, v) in fields.sorted(by: { $0.key < $1.key }) {
            line += ",\"\(k)\":\"\(v.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\""))\""
        }
        handle.write(Data((line + "}\n").utf8))
    }
}
