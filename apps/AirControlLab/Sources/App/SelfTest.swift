import ACInteraction
import ACWire
import Foundation

/// `--selftest <acrec>`: the whole recording through the same pipeline, input tracker, mapping and demo logic
/// the app uses, ticked at 60 Hz of recording time on a 1280x800 canvas. Prints a JSON summary. Exit status:
/// 0 when the recording was read, produced hands, the pointers said what a second engine on the same packets
/// reported (every pinch's begin, commit and end: same hand, same order, same press point, same way of ending,
/// same release velocity), and every scripted check passed; 1 no hands; 2 unreadable recording; 3 a check
/// failed or the pointers said something else; 4 the summary could not be written.
///
/// What this does not run: the display link, presentation, the Physics demo's scene, the real desktop, and
/// live timing (packets and frames are on the recording's clock, 60 frames per second, never stalled).
@MainActor enum SelfTest {
    static func pct(_ v: [Double]) -> [Double] {
        let s = v.sorted()
        guard !s.isEmpty else { return [] }
        return [0.02, 0.98].map { (s[Int(Double(s.count - 1) * $0)] * 1000).rounded() / 1000 }
    }

    static func run(_ url: URL) -> Int32 {
        let packets: [HandPacket]
        do { packets = try TrackRecording.read(url).sorted { $0.captureTimeNs < $1.captureTimeNs } } catch {
            print("{\"error\": \"cannot read \(url.lastPathComponent): \(error.localizedDescription)\"}")
            return 2
        }
        let started = Date()
        let pipeline = HandPipeline()
        let tracker = InputTracker()
        var mouse = MouseState()
        let mapping = ImageMapping()
        let size = CGSize(width: 1280, height: 800)
        let board = BoardDemo(), targets = TargetsDemo(), paint = PaintDemo(), object = ObjectDemo(), particles = ParticlesDemo()
        let water = WaterDemo(), instrument = InstrumentDemo()
        water.mapping = mapping
        let dt = 1.0 / 60
        var nextTick = packets.first.map { Double($0.captureTimeNs) * 1e-9 } ?? 0
        var ticks = 0, ticksWithHands = 0, ticksTwoPointers = 0, pinchBegan = 0, pinchEnded = 0
        var packetsWithHands = 0, twoHandPackets = 0, maxPointers = 0
        var cursorMin = CGPoint(x: 9, y: 9), cursorMax = CGPoint(x: -9, y: -9)
        var rightTicks = 0, leftTicks = 0
        var ox: [Double] = [], oy: [Double] = []
        // a second engine on the same packets: what the demos are told is compared with what it reports
        let reference = InteractionEngine()
        var engineBegan = 0, engineEnded = 0, committed = 0, takenBack = 0
        struct Said { var what: String; var point: CGPoint?; var velocity: SIMD3<Double>? }
        var expected: [(said: Said, serial: Int, tick: Int)] = []
        var delivered: [Said] = []
        /// hand : what happened (b, k, e, ex cancelled, ef fist) # the pinch's number
        func label(_ id: Int, _ kind: String, _ serial: Int, cancelled: Bool = false, fist: Bool = false) -> String {
            "\(id):\(kind)\(fist ? "f" : (cancelled ? "x" : ""))#\(serial)"
        }
        var pressOf: [Int: CGPoint] = [:]       // the reference's press point of every pinch, as the demos would get it
        // The same hands on a desktop that only keeps a list (`DeskRecord`): what the recording's pinches and
        // fists would have clicked, scrolled, dragged and pulled on the Mac, with every switch on.
        let record = DeskRecord()
        let desk = record.pointer()
        // `AIRCONTROL_DESK_TRACE=<file>`: every hand of every frame as the desk driver is given it (time from the
        // first packet, hand, fist, pinching, committed, ended, cancelled, the pointer and the dragged point in
        // points of that screen, the height above the phone in metres), one line each: what the driver's
        // distances and waits are chosen from.
        var trace = ProcessInfo.processInfo.environment["AIRCONTROL_DESK_TRACE"].map { _ in "t,id,fist,pinching,committed,ended,cancelled,x,y,dragX,dragY,height\n" }
        let start = packets.first.map { Double($0.captureTimeNs) * 1e-9 } ?? 0
        func tick(_ t: Double) {
            let s = pipeline.drain()
            let input = tracker.update(snapshot: s, mouse: &mouse, mouseEnabled: false, mapping: mapping, time: t)
            for p in input.pointers {
                if p.began { delivered.append(Said(what: label(p.id, "b", p.pinchSerial), point: p.pressPos)) }
                // the press point on the commit too: it is what a click is carried out at
                if p.committed { delivered.append(Said(what: label(p.id, "k", p.pinchSerial), point: p.pressPos)) }
                if p.ended { delivered.append(Said(what: label(p.id, "e", p.pinchSerial, cancelled: p.cancelled, fist: p.cancelledAsFist), velocity: p.releaseVelocity)) }
            }
            ticks += 1
            if !input.pointers.isEmpty { ticksWithHands += 1 }
            if input.pinching.count >= 2 { ticksTwoPointers += 1 }
            maxPointers = max(maxPointers, input.pointers.count)
            for p in input.pointers {
                if p.began { pinchBegan += 1 }
                if p.ended { pinchEnded += 1 }
                if p.committed { committed += 1 }
                if p.ended, p.cancelledAsFist { takenBack += 1 }
                if p.isRight { rightTicks += 1 } else { leftTicks += 1 }
                if let h = s.frame?.hands.first(where: { $0.id == p.id }) {
                    let o = mapping.orient(h.cursor); ox.append(Double(o.x)); oy.append(Double(o.y))
                }
                cursorMin = CGPoint(x: min(cursorMin.x, p.pos.x), y: min(cursorMin.y, p.pos.y))
                cursorMax = CGPoint(x: max(cursorMax.x, p.pos.x), y: max(cursorMax.y, p.pos.y))
            }
            record.now = t
            desk.update(pointers: input.pointers, live: true, now: t)
            if trace != nil {
                for p in input.pointers {
                    let d = p.dragPos ?? p.pos
                    trace! += String(format: "%.4f,%d,%d,%d,%d,%d,%d,%.1f,%.1f,%.1f,%.1f,%.4f\n", t - start, p.id, p.isFist ? 1 : 0, p.isPinching ? 1 : 0, p.committed ? 1 : 0,
                                     p.ended ? 1 : 0, p.cancelled ? 1 : 0, p.pos.x * 1512, p.pos.y * 982, d.x * 1512, d.y * 982, p.space.y)
                }
            }
            board.step(input, dt: dt, size: size)
            targets.step(input, dt: dt, size: size)
            paint.step(input, dt: dt, size: size)
            object.step(input, dt: dt, size: size)
            particles.step(input, dt: dt, size: size)
            water.step(input, dt: dt, size: size)
            instrument.step(input, dt: dt, size: size)
        }
        for p in packets {
            let t = Double(p.captureTimeNs) * 1e-9
            while t >= nextTick { tick(nextTick); nextTick += dt }
            pipeline.ingest(p, time: t)
            for h in reference.update(p, time: t).hands {
                if h.pinch == .began {
                    engineBegan += 1
                    pressOf[h.pinchSerial] = h.pressPoint.map(mapping.map)
                    expected.append((Said(what: label(h.id, "b", h.pinchSerial), point: pressOf[h.pinchSerial]), h.pinchSerial, ticks))
                }
                if h.pinchCommitted { expected.append((Said(what: label(h.id, "k", h.pinchSerial), point: pressOf[h.pinchSerial]), h.pinchSerial, ticks)) }
                if h.pinch == .ended {
                    engineEnded += 1
                    let v = h.cancelledAsFist ? SIMD3<Double>.zero : (h.releaseVelocity.map { SpatialEstimator.user($0, mapping) } ?? .zero)
                    expected.append((Said(what: label(h.id, "e", h.pinchSerial, cancelled: h.cancelled, fist: h.cancelledAsFist), velocity: v), h.pinchSerial, ticks))
                }
            }
            if p.handCount > 0 { packetsWithHands += 1 }
            if p.handCount > 1 { twoHandPackets += 1 }
        }
        // more frames until nothing is waiting its turn (one pinch per hand per frame)
        var tail = 0
        repeat { tick(nextTick); nextTick += dt; tail += 1 } while (tracker.backlog > 0 || tail < 3) && tail < 600
        let stats = pipeline.drain().stats
        if let trace, let path = ProcessInfo.processInfo.environment["AIRCONTROL_DESK_TRACE"] { try? trace.write(toFile: path, atomically: true, encoding: .utf8) }
        // A pinch that began and was cancelled before it committed, all between two frames, may be left untold
        // (nothing happened). Such a pinch is taken out of what is expected only if the pointers said nothing
        // of it at all: told in part, or told when it was not allowed to be dropped, is a mismatch.
        var first: [Int: Int] = [:], commits = Set<Int>(), silent = Set<Int>()
        let toldSerials = Set(delivered.compactMap { Int($0.what.split(separator: "#").last ?? "") })
        for e in expected {
            if e.said.what.contains(":b") { first[e.serial] = e.tick }
            if e.said.what.contains(":k") { commits.insert(e.serial) }
            if e.said.what.contains(":e"), e.said.what.contains("x#") || e.said.what.contains("f#"), !commits.contains(e.serial), first[e.serial] == e.tick,
               !toldSerials.contains(e.serial) {
                silent.insert(e.serial)
            }
        }
        let told = expected.filter { !silent.contains($0.serial) }.map(\.said)
        var mismatch: String?
        var worstPoint = 0.0, worstVelocity = 0.0
        if told.count != delivered.count { mismatch = "expected \(told.count) events, the pointers said \(delivered.count)" }
        for (i, (a, b)) in zip(told, delivered).enumerated() {
            if a.what != b.what { mismatch = mismatch ?? "event \(i): expected \(a.what), the pointers said \(b.what)"; break }
            if let p = a.point, let q = b.point { worstPoint = max(worstPoint, Double(abs(p.x - q.x) + abs(p.y - q.y))) }
            else if (a.point == nil) != (b.point == nil) { mismatch = mismatch ?? "event \(i) (\(a.what)): press point present on one side only" }
            if let v = a.velocity, let u = b.velocity { let d = v - u; worstVelocity = max(worstVelocity, (d * d).sum().squareRoot()) }
            else if (a.velocity == nil) != (b.velocity == nil) { mismatch = mismatch ?? "event \(i) (\(a.what)): release velocity present on one side only" }
        }
        if mismatch == nil, worstPoint > 1e-9 { mismatch = "a press point differs by \(worstPoint)" }
        if mismatch == nil, worstVelocity > 1e-9 { mismatch = "a release velocity differs by \(worstVelocity) m/s" }
        let duration = packets.isEmpty ? 0 : Double(packets.last!.captureTimeNs - packets.first!.captureTimeNs) * 1e-9
        // scripted checks of the pieces a recording cannot exercise, and the one it can: edge conservation
        var checks: [String: [String: Any]] = [
            "menu": HandMenu.selfCheck(), "sound": SoundEngine.selfCheck(), "particles": ParticlesDemo.selfCheck(),
            "macPointer": DeskDriver.selfCheck(), "deskEvents": DeskEvents.selfCheck(), "offAxis": OffAxis.selfCheck(), "input": InputSelfCheck.run(),
            "routing": RoutingSelfCheck.run(),
            "surfaceHub": SurfaceHub.selfCheck(), "actionDispatcher": ActionDispatcher.selfCheck(), "deskGestures": DeskGestures.selfCheck(),
            "canvas": CanvasModel.selfCheck(), "surfaceEditor": EditorChecks.run(), "deskInspector": EditorInspector.selfCheck(), "deskSetup": DeskSetup.selfCheck(), "deskPlacement": DeskPlacement.selfCheck(), "deskReadiness": DeskReadiness.selfCheck(), "deskMicrophone": DeskMicrophone.selfCheck(),
            "stage": StageChecks.run(), "water": WaterDemo.selfCheck(), "instrument": InstrumentDemo.selfCheck(),
            "targets2D": TargetsDemo.selfCheck(), "board2D": BoardDemo.selfCheck(), "paint2D": PaintDemo.selfCheck(),
            "sceneView": SceneHostView.selfCheck(), "airUI": AirControls.selfCheck(), "deskDictation": DeskDictation.selfCheck(),
            "map": MapDemo.selfCheck(), "reader": ReaderDemo.selfCheck(), "deskHUD": DeskHUD.selfCheck(), "headphones": HeadphoneMotion.selfCheck(),
        ]
        checks["edges"] = ["engineBegan": engineBegan, "engineEnded": engineEnded, "deliveredBegan": pinchBegan, "deliveredEnded": pinchEnded,
                           "expectedEvents": told.count, "deliveredEvents": delivered.count, "notToldBecauseCancelledWithinAFrame": silent.count,
                           "mismatch": mismatch ?? "none", "pass": mismatch == nil]
        // the take's hands on the stand-in desktop: hand control must not have stopped itself on the way
        let deskRun = record.summary(from: start)
        checks["deskOnTake"] = ["stillOnAtTheEnd": deskRun["stillOnAtTheEnd"] ?? false, "pass": (deskRun["stillOnAtTheEnd"] as? Bool) == true]
        let failed = checks.filter { ($0.value["pass"] as? Bool) != true }.keys.sorted()
        let summary: [String: Any] = [
            "recording": url.lastPathComponent,
            "take": url.deletingLastPathComponent().lastPathComponent,
            "packets": packets.count,
            "durationS": (duration * 100).rounded() / 100,
            "packetsWithHands": packetsWithHands,
            "packetsWithTwoHands": twoHandPackets,
            "lostPackets": stats.lostPackets,
            "ticks60Hz": ticks,
            "ticksWithPointers": ticksWithHands,
            "ticksWithTwoPinching": ticksTwoPointers,
            "maxPointers": maxPointers,
            "pinchBegan": pinchBegan,
            "pinchEnded": pinchEnded,
            "pointerTicksRight": rightTicks,
            "pointerTicksLeft": leftTicks,
            "cursorRangeScreenNorm": [Double(cursorMin.x), Double(cursorMin.y), Double(cursorMax.x), Double(cursorMax.y)].map { ($0 * 1000).rounded() / 1000 },
            "orientedCursorP2P98": pct(ox) + pct(oy),
            "board": board.summary,
            "targets": targets.summary,
            "paint": paint.summary,
            "object": object.summary,
            "particles": ["count": particles.particles.count],
            "water": water.summary,
            "instrument": instrument.summary,
            "pinchCommitted": committed,
            "desk": deskRun,
            "pinchTakenBackAsFist": takenBack,
            "checks": checks,
            "failedChecks": failed,
            "wallSeconds": (Date().timeIntervalSince(started) * 100).rounded() / 100,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: summary, options: [.prettyPrinted, .sortedKeys]), !data.isEmpty else {
            print("{\"error\": \"the summary could not be written\"}")
            return 4
        }
        print(String(decoding: data, as: UTF8.self))
        if packetsWithHands == 0 { return 1 }
        return failed.isEmpty ? 0 : 3
    }
}
