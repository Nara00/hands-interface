import CoreGraphics
import Foundation

/// The path from one frame's input to the things that act on it, run through `AppModel.route` itself with the
/// real palm-up menu, the real Mac-pointer class posting into a list instead of the desktop, and the real
/// Targets demo: a pinch that chose a menu item must not also click on the desktop or in the demo, and the
/// Mac pointer's safety stops must stop it. For the self-test JSON; nothing is posted or drawn.
@MainActor enum RoutingSelfCheck {
    static func run() -> [String: Any] {
        var out: [String: Any] = [:]
        var ok = true
        func check(_ name: String, _ pass: Bool, _ seen: String = "") {
            out[name] = pass ? "ok" : "FAILED: \(seen)"
            ok = ok && pass
        }
        let size = CGSize(width: 1280, height: 800)
        let items = [MenuItem(id: "a", title: "Alpha", symbol: "a.circle"), MenuItem(id: "b", title: "Beta", symbol: "b.circle"),
                     MenuItem(id: "c", title: "Gamma", symbol: "c.circle"), AppModel.resetItem]
        let dt = 1.0 / 120

        /// One run: its own menu, desktop and demo, and a scripted hand with the engine's commit rule.
        @MainActor final class World {
            let menu = HandMenu(interactive: false)
            /// The button and drag events posted, in order ("down", "up", "drag"); moves are only counted.
            var posted: [String] = []
            var failNextDown = false
            var moves = 0
            var lastAt: CGPoint?
            /// Where the trackpad put the pointer (nil: where the last posted event left it).
            var strayPointer: CGPoint?
            /// The system applies a posted move this many reads late (0: at once).
            var readbackDelay = 0
            var applied: [CGPoint] = []
            lazy var pointer: SystemPointer = SystemPointer(desk: .init(
                post: { [unowned self] type, p in
                    let name = type == .leftMouseDown ? "down" : (type == .leftMouseUp ? "up" : (type == .leftMouseDragged ? "drag" : "move"))
                    if name == "down", self.failNextDown { self.failNextDown = false; return false }
                    self.lastAt = p
                    self.applied.append(p)
                    if name == "move" { self.moves += 1 } else { self.posted.append(name) }
                    return true
                },
                location: { [unowned self] in
                    if let stray = self.strayPointer { return stray }
                    // a late desktop: the pointer is still where an earlier post put it (or where it was before any)
                    guard self.readbackDelay > 0 else { return self.lastAt }
                    let k = self.applied.count - 1 - self.readbackDelay
                    return k >= 0 ? self.applied[k] : CGPoint(x: 5, y: 5)
                },
                bounds: { CGRect(x: 0, y: 0, width: 1001, height: 1001) }))
            let targets = TargetsDemo()
            var choices: [MenuItem]?
            var performed: [String] = []
            var commitsSeenByDemo = 0, pinchFramesSeenByDemo = 0, handFramesSeenByDemo = 0
            var t = 0.0
            var beganAt: Double?, committed = false
        }

        func hand(_ pos: CGPoint, up: Bool = false, pinch: Bool = false, began: Bool = false, ended: Bool = false, id: Int = 7) -> Pointer {
            let q = CGPoint(x: pos.x / size.width, y: pos.y / size.height)
            var p = Pointer(id: id, pos: q, pinchPos: q, isPinching: pinch, began: began, ended: ended, isRight: true, isFist: false,
                            aperture: pinch ? 0.1 : 1, size: 0.2, isMouse: false, hand: nil)
            p.isPalmUp = up; p.palmFacing = up ? 0.95 : -1; p.pinchAmount = pinch ? 1 : 0
            if pinch || began || ended { p.pressPos = q; p.dragPos = q }
            return p
        }
        func run(_ w: World, _ seconds: Double, also other: Pointer? = nil, _ make: (Double) -> Pointer) {
            for k in 0..<max(Int((seconds / dt).rounded()), 1) {
                var p = make(Double(k) * dt)
                // the engine's commit: once per pinch, 150 ms after it began or when it ends by opening
                if p.began { w.beganAt = w.t; w.committed = false }
                if let b = w.beganAt, !w.committed {
                    if p.ended { p.committed = !p.cancelled; w.committed = true }
                    else if p.isPinching, w.t - b >= 0.15 - 1e-9 { p.committed = true; w.committed = true }
                }
                p.pinchIsProvisional = p.isPinching && !w.committed
                let input = InputFrame(time: w.t, pointers: [p] + (other.map { [$0] } ?? []), imageSize: CGSize(width: 1920, height: 1080), engineTwoHand: nil)
                AppModel.route(input, menu: w.menu, items: w.choices ?? items, dt: dt, size: size, pointer: w.pointer, live: true, now: w.t,
                               perform: { item in
                                   w.performed.append(item.id)
                                   if item == AppModel.controlMacItem { w.pointer.setEnabled(true) }
                                   if item == AppModel.returnToAppItem { w.pointer.setEnabled(false) }
                               },
                               demo: { rest in
                                   for q in rest.pointers {
                                       w.handFramesSeenByDemo += 1
                                       if q.committed { w.commitsSeenByDemo += 1 }
                                       if q.isPinching || q.began || q.ended || q.pinchIsProvisional { w.pinchFramesSeenByDemo += 1 }
                                   }
                                   w.targets.step(rest, dt: dt, size: size)
                               })
                w.t += dt
            }
        }
        func world() -> World {
            let w = World()
            w.pointer.setEnabled(true)
            w.pointer.clicksEnabled = true
            return w
        }
        let c = CGPoint(x: 640, y: 400), top = CGPoint(x: 640, y: 330)
        /// Palm down, palm up (the menu opens), up to the top item.
        func openAndFocus(_ w: World) {
            run(w, 0.5) { _ in hand(c) }
            run(w, 0.25) { _ in hand(c, up: true) }
            run(w, 0.3) { s in hand(CGPoint(x: 640, y: 400 - 70 * min(s / 0.1, 1)), up: true) }
        }

        // No live source means no Mac shortcut. The largest demos still fit all nine items.
        do {
            let w = World()
            let six = (0..<6).map { MenuItem(id: "demo.\($0)", title: "Demo", symbol: "star") }
            let replay = AppModel.palmChoices(screen: .map, demo: six, live: false, controlling: false, inApp: true)
            let hidden = AppModel.palmChoices(screen: .home, demo: [], live: true, controlling: false, inApp: false)
            let live = AppModel.palmChoices(screen: .map, demo: six, live: true, controlling: false, inApp: true)
            w.choices = live
            openAndFocus(w)
            check("macChoiceOnlyForLiveVisibleHands", hidden.isEmpty && replay == six + [AppModel.resetItem, AppModel.homeItem]
                  && live == [AppModel.controlMacItem] + replay && w.menu.visual.items.map(\.item) == live)
        }
        do {
            let w = world()
            w.choices = AppModel.palmChoices(screen: .surface, demo: [], live: true, controlling: true, inApp: true)
            openAndFocus(w)
            let home = CGPoint(x: 640, y: 500)
            run(w, dt) { _ in hand(home, pinch: true, began: true) }
            let open = w.menu.isOpen && w.menu.visual.items.map(\.item) == [AppModel.returnToAppItem, AppModel.homeItem]
            w.choices = AppModel.palmChoices(screen: .surface, demo: [], live: true, controlling: true, inApp: false)
            run(w, dt) { _ in hand(home, ended: true) }
            check("changingAppsCancelsDeskChoice", open && !w.menu.isOpen && w.performed.isEmpty && w.posted.isEmpty)
        }
        do {
            let w = World()
            w.pointer.does = .init(clicks: true, scrolls: true, pulls: true, points: true)
            w.choices = AppModel.palmChoices(screen: .home, demo: [], live: true, controlling: false, inApp: true)
            openAndFocus(w)
            // With one item, pinching below the ring's centre must never start desktop control.
            let away = CGPoint(x: 640, y: 500)
            run(w, dt) { _ in hand(away, pinch: true, began: true) }
            run(w, dt) { _ in hand(away, ended: true) }
            let stillOff = !w.pointer.isEnabled && w.menu.isOpen
            func choose() {
                run(w, dt) { _ in hand(top, pinch: true, began: true) }
                run(w, 0.2) { _ in hand(top, pinch: true) }
                run(w, dt) { _ in hand(top, ended: true) }
            }
            choose()
            let on = w.pointer.isEnabled
            w.choices = AppModel.palmChoices(screen: .home, demo: [], live: true, controlling: true, inApp: false)
            openAndFocus(w)
            choose()
            check("palmSwitchAndReturnWithoutDesktopClicks", stillOff && on && !w.pointer.isEnabled && w.moves > 0
                  && w.performed == [AppModel.controlMacItem.id, AppModel.returnToAppItem.id] && w.posted.isEmpty,
                  "off \(stillOff) on \(on) choices \(w.performed) events \(w.posted)")
        }

        // 1. A held pinch confirms a menu item. The commit, the frame the menu closes on, the rest of the hold
        //    and the release: none of it reaches the desktop or the demo.
        do {
            let w = world()
            openAndFocus(w)
            let opened = w.menu.isOpen
            run(w, dt) { _ in hand(top, up: true, pinch: true, began: true) }
            run(w, 0.5) { _ in hand(top, up: true, pinch: true) }
            run(w, dt) { _ in hand(top, ended: true) }
            run(w, 0.3) { _ in hand(top) }
            let trials = w.targets.hits + w.targets.misses
            check("heldPinchConfirmsTheMenuOnly", opened && w.performed == ["a"] && w.posted.isEmpty && w.commitsSeenByDemo == 0
                    && w.pinchFramesSeenByDemo == 0 && trials == 0 && !w.menu.isOpen,
                  "opened \(opened) performed \(w.performed) posted \(w.posted) demoCommits \(w.commitsSeenByDemo) demoPinchFrames \(w.pinchFramesSeenByDemo) trials \(trials)")
            // 2. ...and the same hand's next pinch, the menu closed, is an ordinary one. The hand is allowed to
            //    click on the desktop, so that is where it goes, and only there: one press and one release
            //    posted, and the demo sees an open hand throughout (review 06, finding 5).
            run(w, dt) { _ in hand(c, pinch: true, began: true) }
            run(w, 0.3) { _ in hand(c, pinch: true) }
            run(w, dt) { _ in hand(c, ended: true) }
            run(w, 0.1) { _ in hand(c) }
            let after = w.targets.hits + w.targets.misses
            check("desktopClickIsNotADemoClick", w.posted.filter { $0 != "drag" } == ["down", "up"] && w.commitsSeenByDemo == 0
                    && w.pinchFramesSeenByDemo == 0 && after == 0,
                  "posted \(w.posted.filter { $0 != "drag" }) demoCommits \(w.commitsSeenByDemo) demoPinchFrames \(w.pinchFramesSeenByDemo) trials \(after)")
        }
        // 2b. The hand moves the Mac's pointer but may not click there: the pinch is the demo's, and no button
        //     event is posted.
        do {
            let w = world()
            w.pointer.clicksEnabled = false
            run(w, 0.3) { _ in hand(c) }
            run(w, dt) { _ in hand(c, pinch: true, began: true) }
            run(w, 0.3) { _ in hand(c, pinch: true) }
            run(w, dt) { _ in hand(c, ended: true) }
            run(w, 0.1) { _ in hand(c) }
            let trials = w.targets.hits + w.targets.misses
            check("withoutDesktopClicksThePinchIsTheDemos", w.posted.isEmpty && w.commitsSeenByDemo == 1 && trials == 1 && w.moves > 0,
                  "posted \(w.posted) demoCommits \(w.commitsSeenByDemo) trials \(trials) moves \(w.moves)")
        }
        // 3. A quick pinch (begun, committed and over within a frame) confirms just the same.
        do {
            let w = world()
            openAndFocus(w)
            run(w, dt) { _ in hand(top, up: true, began: true, ended: true) }
            run(w, 0.5) { _ in hand(top, up: true) }
            run(w, 0.3) { _ in hand(top) }
            let trials = w.targets.hits + w.targets.misses
            check("quickPinchConfirmsTheMenuOnly", w.performed == ["a"] && w.posted.isEmpty && w.commitsSeenByDemo == 0 && trials == 0,
                  "performed \(w.performed) posted \(w.posted) demoCommits \(w.commitsSeenByDemo) trials \(trials)")
        }
        // 4. The other hand opens the menu while the Mac's button is held by a drag: the button comes up at
        //    once and stays up while the menu is open, though the dragging hand goes on pinching.
        do {
            let w = world()
            let far = CGPoint(x: 1000, y: 500)
            run(w, 0.5, also: hand(far, id: 9)) { _ in hand(c) }
            run(w, dt, also: hand(far, id: 9)) { _ in hand(c, pinch: true, began: true) }
            run(w, 0.3, also: hand(far, id: 9)) { _ in hand(c, pinch: true) }
            let down = w.posted.filter { $0 != "drag" }
            run(w, 0.4, also: hand(far, up: true, id: 9)) { _ in hand(c, pinch: true) }
            let drags = w.posted.count
            run(w, 0.2, also: hand(far, up: true, id: 9)) { s in hand(CGPoint(x: 640 + 200 * s, y: 400), pinch: true) }
            check("menuOpenedByTheOtherHandLetsTheButtonGo", down == ["down"] && w.posted.filter { $0 != "drag" } == ["down", "up"] && w.menu.isOpen
                    && w.posted.count == drags,
                  "\(w.posted.filter { $0 != "drag" }) open \(w.menu.isOpen) posted while open \(w.posted.count - drags)")
        }
        // 5. A press the system would not post is not released later, and the next press works.
        do {
            let w = world()
            run(w, 0.3) { _ in hand(c) }
            w.failNextDown = true
            run(w, dt) { _ in hand(c, pinch: true, began: true) }
            run(w, 0.3) { _ in hand(c, pinch: true) }
            run(w, dt) { _ in hand(c, ended: true) }
            run(w, 0.1) { _ in hand(c) }
            let first = w.posted.filter { $0 != "drag" }
            run(w, dt) { _ in hand(c, pinch: true, began: true) }
            run(w, 0.3) { _ in hand(c, pinch: true) }
            run(w, dt) { _ in hand(c, ended: true) }
            run(w, 0.1) { _ in hand(c) }
            check("failedPressIsNotReleased", first.isEmpty && w.posted.filter { $0 != "drag" } == ["down", "up"],
                  "\(first) then \(w.posted.filter { $0 != "drag" })")
        }
        // 8. The trackpad moves the pointer during a drag: the button is let go and hand control ends.
        do {
            let w = world()
            run(w, 0.3) { _ in hand(c) }
            run(w, dt) { _ in hand(c, pinch: true, began: true) }
            run(w, 0.3) { _ in hand(c, pinch: true) }
            let held = w.posted.filter { $0 != "drag" }
            w.strayPointer = CGPoint(x: 10, y: 10)
            run(w, 0.05) { _ in hand(c, pinch: true) }
            check("trackpadTakesOver", held == ["down"] && w.posted.filter { $0 != "drag" } == ["down", "up"] && !w.pointer.isEnabled
                    && w.pointer.status == .stopped("the mouse or trackpad took over"),
                  "held \(held) then \(w.posted.filter { $0 != "drag" }) enabled \(w.pointer.isEnabled) status \(w.pointer.status)")
        }
        // 9. A replayed take never drives the desktop, and a hand that was driving it lets go.
        do {
            let w = world()
            run(w, 0.3) { _ in hand(c) }
            run(w, dt) { _ in hand(c, pinch: true, began: true) }
            run(w, 0.3) { _ in hand(c, pinch: true) }
            let input = InputFrame(time: w.t, pointers: [hand(c, pinch: true)], imageSize: CGSize(width: 1920, height: 1080), engineTwoHand: nil)
            var demoPinches = 0
            AppModel.route(input, menu: w.menu, items: items, dt: dt, size: size, pointer: w.pointer, live: false, now: w.t,
                           perform: { _ in }, demo: { rest in demoPinches += rest.pinching.count })
            check("replayNeverDrivesTheDesktop", w.posted.filter { $0 != "drag" } == ["down", "up"] && !w.pointer.isEnabled && demoPinches == 1,
                  "\(w.posted.filter { $0 != "drag" }) enabled \(w.pointer.isEnabled) demo pinches \(demoPinches)")
        }
        // 10. The hands start coming from somebody else during a drag (another source, another phone): the
        //     button is let go and hand control is off until it is switched on again; the new hands' pinch is
        //     then the demo's, not the desktop's.
        do {
            let w = world()
            run(w, 0.3) { _ in hand(c) }
            run(w, dt) { _ in hand(c, pinch: true, began: true) }
            run(w, 0.3) { _ in hand(c, pinch: true) }
            w.pointer.disarm("the hands now come from another sender")
            let after = w.posted.filter { $0 != "drag" }, enabled = w.pointer.isEnabled
            w.beganAt = nil; w.committed = false
            run(w, 0.2) { _ in hand(c) }
            run(w, dt) { _ in hand(c, pinch: true, began: true) }
            run(w, 0.3) { _ in hand(c, pinch: true) }
            run(w, dt) { _ in hand(c, ended: true) }
            check("anotherProducerDisarmsTheDesktop", after == ["down", "up"] && !enabled && w.pointer.status == .stopped("the hands now come from another sender")
                    && w.posted.filter { $0 != "drag" } == ["down", "up"] && w.commitsSeenByDemo == 1,
                  "\(after) enabled \(enabled) status \(w.pointer.status) then \(w.posted.filter { $0 != "drag" }) demo commits \(w.commitsSeenByDemo)")
        }
        // 13b. Review 08, finding 6: two quick clicks on consecutive frames, each with its own pinch number as the
        //      engine gives them. The first one's release and the second one's press are both posted, in that
        //      order. (Letting go "as soon as the engine no longer holds the pinch" used to rewrite the second
        //      click's frame, and the second click was never pressed.)
        do {
            let w = world()
            run(w, 0.2) { _ in hand(c) }
            func click(_ serial: Int) -> Pointer {
                var p = hand(c, began: true, ended: true)
                p.pinchSerial = serial; p.enginePinchSerial = 0
                return p
            }
            run(w, dt) { _ in click(51) }
            run(w, dt) { _ in click(52) }
            run(w, 3 * dt) { _ in hand(c) }
            check("twoNumberedClicksInARow", w.posted == ["down", "up", "down", "up"], "\(w.posted)")
        }
        // 13d. Review 08, finding 5: the trackpad moves the pointer three pixels on every reading while the hand
        //      is still. Each step is inside the tolerance; together they are not, and it is noticed on the
        //      second.
        do {
            let w = world()
            run(w, 0.3) { _ in hand(c) }
            let rest = w.lastAt ?? .zero
            var steps = 0
            for k in 1...10 where w.pointer.isEnabled {
                w.strayPointer = CGPoint(x: rest.x + 3 * Double(k), y: rest.y)
                w.pointer.update(pointers: [], live: true, now: w.t); w.t += dt
                steps = k
            }
            check("creepingPointerIsATakeover", !w.pointer.isEnabled && steps <= 2, "enabled \(w.pointer.isEnabled) after \(steps) steps")
        }
        // 14. Review 07, finding 3: the desktop applies posted moves three reads late, from the first move on.
        //     Reading the pointer where it was before this class moved it is not the trackpad taking over.
        do {
            let w = world()
            w.readbackDelay = 3
            run(w, 0.5) { s in hand(CGPoint(x: 300 + 600 * s, y: 400)) }
            let stillOn = w.pointer.isEnabled
            // ...while a pointer that moves to where nobody sent it still is
            w.strayPointer = CGPoint(x: 900, y: 900)
            run(w, 2 * dt) { _ in hand(CGPoint(x: 600, y: 400)) }
            check("lateReadbackIsNotATakeover", stillOn && !w.pointer.isEnabled && w.moves > 30, "on \(stillOn) then \(w.pointer.isEnabled) moves \(w.moves)")
        }
        // 15. Hand control was just switched on (with the mouse, which is still moving away) and no hand has
        //     moved the pointer yet: there is nothing to take over, and it stays on. Once a hand has, the same
        //     movement ends it.
        do {
            let w = world()
            for (k, x) in [100.0, 180, 260, 340].enumerated() {
                w.strayPointer = CGPoint(x: x, y: 200)
                w.pointer.update(pointers: [], live: true, now: Double(k) * dt)
            }
            let before = w.pointer.isEnabled
            w.strayPointer = nil
            w.t = 1
            run(w, 0.2) { _ in hand(c) }
            let driving = w.pointer.isEnabled && w.moves > 0
            w.strayPointer = CGPoint(x: 900, y: 100)
            run(w, 2 * dt) { _ in hand(c) }
            check("mouseBeforeAnyHandIsNotATakeover", before && driving && !w.pointer.isEnabled, "before \(before) driving \(driving) after \(w.pointer.isEnabled)")
        }
        out["pass"] = ok
        return out
    }
}
