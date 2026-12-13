import ACInteraction
import ACWire
import Foundation

/// Scripted packets through the real pipeline and input tracker, with the display reading at its own pace:
/// what the demos are told must be exactly what happened, in order, once. Each case is a way the earlier
/// frame-comparing tracker lost, invented or misattributed a pinch (review 04, finding 1) or acted on a pinch
/// that was later taken back (finding 2). For the self-test JSON; nothing is drawn or posted.
@MainActor enum InputSelfCheck {
    /// A schematic hand, 300 px palm, at `x` of the image width. `fist`: the outer fingers and the index finger
    /// are curled in (what the engine takes a young pinch back for).
    /// `y`: where the wrist is, of the image height (0.6: fingertips in view; 0.3: above the image's top edge).
    /// `turned`: the same hand mirrored left to right, which is the other side of it: the palm up.
    static func hand(aperture: Float, x: Float = 0.5, fist: Bool = false, y: Float = 0.6, turned: Bool = false) -> WireHand {
        let palm: Float = 300, w: Float = 1920, h: Float = 1080
        var px = [SIMD2<Float>](repeating: SIMD2(0, 0), count: 21)
        px[5] = SIMD2(0.35, -0.9) * palm; px[9] = SIMD2(0, -1.0) * palm
        px[13] = SIMD2(-0.2, -0.9) * palm; px[17] = SIMD2(-0.35, -0.7) * palm
        let ext: Float = fist ? 0.9 : 1.9
        px[12] = SIMD2(0, -ext) * palm; px[16] = SIMD2(-0.2, -ext * 0.95) * palm; px[20] = SIMD2(-0.4, -ext * 0.8) * palm
        px[8] = (fist ? SIMD2<Float>(0.3, -1.0) : SIMD2<Float>(0.3, -1.6)) * palm
        // the engine's hand size: the longest side of the wrist / index knuckle / little-finger knuckle triangle
        let a = px[5], b = px[5] - px[17], c = px[17]
        let size = max((a * a).sum().squareRoot(), (b * b).sum().squareRoot(), (c * c).sum().squareRoot())
        px[4] = px[8] + SIMD2(aperture * size, 0)
        var lm = SIMD64<Float>(repeating: 0)
        for i in 0..<21 {
            lm[3 * i] = x + (turned ? -px[i].x : px[i].x) / w
            lm[3 * i + 1] = y + px[i].y / h
        }
        return WireHand(presence: 0.99, handednessRaw: 0.9, landmarks: lm)
    }

    /// One pipeline, one tracker, packets at 240 per second; the display reads when the script says so.
    private final class Rig {
        let pipeline = HandPipeline()
        let tracker = InputTracker()
        var mouse = MouseState()
        var mouseEnabled = false
        var i = 0
        var epoch: Int
        /// Added to the host clock: the script's way of letting time pass with nothing arriving.
        var skew = 0.0

        init() { epoch = pipeline.epoch }

        func packet(_ hands: [WireHand], at index: Int) -> HandPacket {
            HandPacket(seq: UInt32(index), captureTimeNs: UInt64(index) * 4_166_667, sendTimeNs: 0, imageWidth: 1920, imageHeight: 1080, hands: hands)
        }

        /// Packets arrive; nobody reads. `ageMs`: how long ago each was captured, as a source with a clock says it.
        /// `stamped`: the arrival time each carries is this much earlier than now (a packet that was given its
        /// time and then waited to be handed over).
        func feed(_ hands: [WireHand], _ frames: Int, ageMs: Double? = nil, stamped back: Double = 0) {
            for _ in 0..<frames { pipeline.ingest(packet(hands, at: i), time: Double(i) / 240, ageMs: ageMs, epoch: epoch, now: hostNow() + skew - back); i += 1 }
        }

        /// The newest packet again, as a network can deliver it twice.
        func repeatLast(_ hands: [WireHand], _ times: Int) {
            for _ in 0..<times { pipeline.ingest(packet(hands, at: i - 1), time: Double(i - 1) / 240, epoch: epoch, now: hostNow() + skew) }
        }

        /// Time passes on the host clock and nothing arrives.
        func stall(_ seconds: Double) { skew += seconds }

        /// One display frame.
        @MainActor func frame() -> [Pointer] { input().pointers }

        /// One display frame, whole (what a demo is stepped with).
        @MainActor func input() -> InputFrame {
            tracker.update(snapshot: pipeline.drain(now: hostNow() + skew), mouse: &mouse, mouseEnabled: mouseEnabled, mapping: ImageMapping(),
                           time: Double(i) / 240, now: hostNow() + skew)
        }

        /// Packets arrive and the display reads every second one (120 Hz). Returns every frame.
        @MainActor func show(_ hands: [WireHand], _ frames: Int) -> [[Pointer]] {
            var out: [[Pointer]] = []
            for k in 0..<frames {
                feed(hands, 1)
                if k % 2 == 1 { out.append(frame()) }
            }
            return out
        }
    }

    /// b began, e ended, x cancelled, f cancelled as a fist, k committed, v provisional, P pinching, . nothing.
    static func code(_ ps: [Pointer]) -> String {
        guard let p = ps.first else { return "none" }
        return code(p)
    }

    /// Every pointer of a frame, in the order a consumer reads them: "3:bvP 5:e".
    static func codes(_ ps: [Pointer]) -> String { ps.isEmpty ? "none" : ps.map { "\($0.id):\(code($0))" }.joined(separator: " ") }

    static func code(_ p: Pointer) -> String {
        var s = ""
        if p.began { s += "b" }
        if p.ended { s += "e" }
        if p.cancelledAsFist { s += "f" } else if p.cancelled { s += "x" }
        if p.committed { s += "k" }
        if p.pinchIsProvisional { s += "v" }
        if p.isPinching { s += "P" }
        return s.isEmpty ? "." : s
    }

    static func run() -> [String: Any] {
        var out: [String: Any] = [:]
        var ok = true
        func check(_ name: String, _ pass: Bool, _ seen: String = "") {
            out[name] = pass ? "ok" : "FAILED: \(seen)"
            ok = ok && pass
        }
        let open = [hand(aperture: 1.0)], closed = [hand(aperture: 0.1)]
        func edges(_ frames: [[Pointer]]) -> [String] { frames.map(code).filter { $0 != "." && $0 != "P" && $0 != "vP" && $0 != "none" } }

        // 1. An ordinary pinch held for a while: began (provisional), committed once after 150 ms, ended once.
        do {
            let r = Rig()
            var all = r.show(open, 40) + r.show(closed, 80) + r.show(open, 40)
            all += [r.frame(), r.frame()]            // reading again with nothing new says nothing new
            let e = edges(all)
            check("pinchBeganCommittedEnded", e == ["bvP", "kP", "e"], e.joined(separator: " "))
            let began = all.firstIndex { $0.first?.began == true } ?? 0, committed = all.firstIndex { $0.first?.committed == true } ?? 0
            let wait = Double(committed - began) / 120
            check("committedAfter150ms", wait > 0.13 && wait < 0.18, "\(wait)")
        }
        // 2. The display stalls while the hand lets go and grips again: both edges arrive, in order, one per frame.
        do {
            let r = Rig()
            _ = r.show(open, 40) + r.show(closed, 80)
            r.feed(open, 60); r.feed(closed, 60)       // 0.5 s without a display frame
            let e = [r.frame(), r.frame(), r.frame(), r.frame()].map(code)
            check("stallReleaseThenRegrip", e == ["e", "bkP", "P", "P"], e.joined(separator: " "))
        }
        // 3. A whole click, then the hand leaves, before the display reads once: one click frame, not cancelled.
        do {
            let r = Rig()
            _ = r.show(open, 40)
            r.feed(closed, 20); r.feed(open, 10); r.feed([], 60)
            let e = [r.frame(), r.frame()].map(code)
            check("clickThenGoneIsOneClick", e == ["bek", "none"], e.joined(separator: " "))
        }
        // 4. The hand is missing from one packet while pinching: it stays where it was, still pinching, no edge;
        //    and it is the same pinch when it comes back.
        do {
            let r = Rig()
            _ = r.show(open, 40) + r.show(closed, 80)
            r.feed([], 1)
            let gone = r.frame()
            r.feed(closed, 2)
            let back = r.frame()
            check("oneMissingPacketKeepsThePinch", code(gone) == "P" && code(back) == "P", code(gone) + " " + code(back))
            // 5. ...and missing for good: one cancelled end, then nothing.
            r.feed([], 40)
            let e = [r.frame(), r.frame()].map(code)
            check("lostHandEndsCancelledOnce", e == ["ex", "none"], e.joined(separator: " "))
        }
        // 6. A fist closing is first read as a pinch and then taken back: it never commits.
        do {
            let r = Rig()
            let all = r.show(open, 40) + r.show(closed, 12) + r.show([hand(aperture: 0.1, fist: true)], 24) + r.show(open, 20)
            let e = edges(all)
            check("fistIsTakenBackAndNeverCommits", e == ["bvP", "ef"], e.joined(separator: " "))
        }
        // 7. Another source takes over while a pinch is held: it ends cancelled, and a packet still arriving
        //    from the old source is not read.
        do {
            let r = Rig()
            _ = r.show(open, 40) + r.show(closed, 80)
            r.pipeline.reset(stats: true, newSource: true)
            r.tracker.reset()
            r.feed(closed, 4)                          // the old source's token
            let e = [r.frame(), r.frame()].map(code)
            check("sourceChangeCancelsAndOldPacketsAreDropped", e == ["ex", "none"], e.joined(separator: " "))
        }
        // 8. A packet that arrives late, with the fingers open, does not end what is held.
        do {
            let r = Rig()
            _ = r.show(open, 40) + r.show(closed, 80)
            r.pipeline.ingest(r.packet(open, at: r.i - 12), time: Double(r.i - 12) / 240, epoch: r.epoch)
            let late = r.frame()
            check("latePacketChangesNothing", code(late) == "P", code(late))
            // 9. The source stops delivering: what is held ends cancelled, once.
            r.stall(0.6)
            let e = [r.frame(), r.frame()].map(code)
            check("stoppedSourceCancelsOnce", e == ["ex", "none"], e.joined(separator: " "))
        }
        // --- Review 05 ---
        // 10. The newest packet delivered again and again is not a source that is alive: the hold ends when
        //     the source has been silent for half a second, repeats or no repeats; and when packets come
        //     again with the fingers still closed, nothing begins until they have opened.
        do {
            let r = Rig()
            _ = r.show(open, 40) + r.show(closed, 80)
            var seen: [String] = []
            for _ in 0..<8 { r.stall(0.1); r.repeatLast(closed, 3); seen.append(code(r.frame())) }
            let ends = seen.filter { $0 != "P" && $0 != "none" }
            check("repeatedPacketDoesNotKeepTheSourceAlive", ends == ["ex"] && seen.last == "none", seen.joined(separator: " "))
            let after = edges(r.show(closed, 60))
            check("noPressFromAHoldThatWasCutOff", after.isEmpty, after.joined(separator: " "))
            let again = edges(r.show(open, 40) + r.show(closed, 60))
            check("pressAgainAfterOpening", again == ["bvP", "kP"], again.joined(separator: " "))
            let stats = r.pipeline.drain(now: hostNow() + r.skew + 1).stats
            check("repeatsAreCountedNotUsed", stats.latePackets == 24, "\(stats.latePackets)")
        }
        // 11. A whole click, and the display reads 0.2 s later (the source has not stopped): one click.
        do {
            let r = Rig()
            _ = r.show(open, 40)
            r.feed(closed, 20); r.feed(open, 10)
            r.stall(0.2)
            let e = [r.frame(), r.frame()].map(code)
            check("clickReadALittleLateIsAClick", e == ["bek", "."], e.joined(separator: " "))
        }
        // 11b. (review 06) The same click read 0.8 s later: nobody was shown it and it is too old to carry out.
        //      Nothing is delivered, not a click and not a cancellation.
        do {
            let r = Rig()
            _ = r.show(open, 40)
            r.feed(closed, 20); r.feed(open, 10)
            r.stall(0.8)
            let e = [r.frame(), r.frame()].map(code)
            check("clickNobodySawIsNotCarriedOutLate", e == ["none", "none"] && r.tracker.droppedStale == 1, e.joined(separator: " "))
        }
        // 11c. A pinch the consumers hold, let go while the display was away for 0.8 s: its own release, with
        //      its velocity, not a made-up cancellation. The hand is moving (about 0.15 m/s) so that the velocity
        //      can be told from the zero that stands in for an unknown one (review 07, finding 5).
        do {
            let r = Rig()
            _ = r.show(open, 40)
            func moving(_ k: Int, _ aperture: Float) -> [WireHand] { [hand(aperture: aperture, x: 0.4 + 0.001 * Float(k))] }
            var shown: [[Pointer]] = []
            for k in 0..<80 { r.feed(moving(k, 0.1), 1); if k % 2 == 1 { shown.append(r.frame()) } }
            for k in 80..<90 { r.feed(moving(k, 1.0), 1) }
            r.stall(0.8)
            let f = r.frame()
            let v = f.first?.releaseVelocity ?? .zero
            let speed = (v * v).sum().squareRoot()
            let heldBefore = shown.last.map(code) == "P"
            check("releaseOfAHeldPinchSurvivesALongStall", heldBefore && code(f) == "e" && speed > 0.05, "before \(shown.last.map(code) ?? "-") then \(code(f)) speed \(speed)")
        }
        // 11e. (review 07, finding 5) The consumers were shown a pinch that had just begun, still provisional.
        //      The display is away for 0.8 s while the engine commits it and the fingers open. Its commit and
        //      its end are delivered (what was shown is ended by its own end), and the commit says how old it
        //      is, so that whoever cannot undo what a commit asks for (a button on the desktop) does not carry
        //      it out; and the pointer says the engine holds no pinch for this hand any more. A commit
        //      delivered in time says so too, and names the pinch the engine holds.
        do {
            let r = Rig()
            let prompt = (r.show(open, 40) + r.show(closed, 60)).compactMap(\.first)
            let k = prompt.first(where: \.committed)
            let promptOK = k.map { $0.commitAge < 0.05 && $0.enginePinchSerial == $0.pinchSerial && $0.pinchSerial != 0 } ?? false
            _ = r.show(open, 40) + r.show(closed, 6)                    // "bvP" on screen
            r.feed(closed, 60); r.feed(open, 10)
            r.stall(0.8)
            let f = r.frame()
            let age = f.first?.commitAge ?? -1
            check("oldCommitSaysHowOldItIs", promptOK && code(f) == "ek" && age > 0.7 && f.first?.enginePinchSerial == 0,
                  "prompt \(promptOK) (age \(k?.commitAge ?? -1)) then \(code(f)) age \(age) engine \(f.first?.enginePinchSerial ?? -1)")
        }
        // 11d. A change of screen with a whole click not yet handed over: the new screen does not get it.
        do {
            let r = Rig()
            _ = r.show(open, 40)
            r.feed(closed, 20); r.feed(open, 10)
            r.tracker.dropGestures(at: hostNow() + r.skew)
            let e = edges([r.frame(), r.frame()])
            check("clickFromBeforeAScreenChangeIsNotDelivered", e.isEmpty, e.joined(separator: " "))
        }
        // 11e. Every pinch flag carries the pinch's number, the same from its begin to its end and different
        //      for the next pinch of the same hand.
        do {
            let r = Rig()
            let all = r.show(open, 40) + r.show(closed, 60) + r.show(open, 40) + r.show(closed, 60) + r.show(open, 40)
            var numbers: [Int] = [], consistent = true, current = 0
            for f in all {
                guard let p = f.first else { continue }
                let flagged = p.began || p.committed || p.ended || p.isPinching
                if flagged != (p.pinchSerial != 0) { consistent = false }
                if p.began { current = p.pinchSerial; numbers.append(current) }
                if flagged, p.pinchSerial != current { consistent = false }
            }
            check("pinchNumbersOnPointers", consistent && numbers.count == 2 && Set(numbers).count == 2 && !numbers.contains(0), "\(numbers) consistent \(consistent)")
        }
        // 12. The display stops reading for minutes of clicks while it shows a pinch that had just begun: the
        //     queue is not handed out in part. What was shown ends cancelled, nothing that happened meanwhile
        //     is delivered, and no commit ever arrives without its own begin.
        do {
            let r = Rig()
            _ = r.show(open, 40) + r.show(closed, 6)                    // "bvP" on screen
            r.feed([hand(aperture: 0.1, fist: true)], 12); r.feed(open, 40)
            for _ in 0..<200 { r.feed(closed, 12); r.feed(open, 36) }   // 200 clicks: 600 events
            var all = [r.frame(), r.frame(), r.frame()]
            let first = code(all[0])
            all += r.show(open, 30) + r.show(closed, 60)
            var orphan = false, holding = false
            for f in all {
                guard let p = f.first else { continue }
                if p.began { holding = true }
                if p.committed && !holding { orphan = true }
                if p.ended { holding = false }
            }
            let later = edges(Array(all.dropFirst()))
            // 12b. The boundary itself, at the pipeline (the reader has a limit of its own that would hide it):
            //      512 events are kept, the 513th starts the stream again and publishes neither the events
            //      nor the frame that carried it, and the stream goes on from there.
            func queued(_ clicks: Int, then more: (Rig) -> Void) -> (events: Int, generation: Int, hands: Int?) {
                let q = Rig()
                q.feed(open, 40)
                let g0 = q.pipeline.drain(now: hostNow()).generation
                for _ in 0..<clicks { q.feed(closed, 60); q.feed(open, 36) }        // each: began, committed, ended
                more(q)
                let s = q.pipeline.drain(now: hostNow())
                return (s.events.count, s.generation - g0, s.frame?.hands.count)
            }
            let at510 = queued(170) { _ in }
            let at512 = queued(170) { $0.feed(closed, 60) }                          // + began, committed
            // + ended, one too many, reported on the sixth open packet (20 ms of open fingers): the last one fed
            let at513 = queued(170) { $0.feed(closed, 60); $0.feed(open, 6) }
            let at514 = queued(170) { $0.feed(closed, 60); $0.feed(open, 36); $0.feed(closed, 8) }   // ...and a new pinch after it
            check("overflowBoundary", at510.events == 510 && at510.generation == 0 && at512.events == 512 && at512.generation == 0
                    && at513.events == 0 && at513.generation == 1 && at513.hands == nil
                    && at514.events == 1 && at514.generation == 1,
                  "510: \(at510) 512: \(at512) 513: \(at513) 514: \(at514)")
            check("overflowCancelsWhatWasShown", first == "ex", first)
            check("overflowDeliversNothingInPart", !orphan && later == ["bvP", "kP"], later.joined(separator: " "))
        }
        // 13. A seek warms the engine on the quarter second before the place it jumps to; a click in that
        //     quarter second is not delivered.
        do {
            let r = Rig()
            var warm: [(packet: HandPacket, time: Double)] = []
            for (hands, n) in [(open, 30), (closed, 16), (open, 14)] {
                for _ in 0..<n { warm.append((r.packet(hands, at: r.i), Double(r.i) / 240)); r.i += 1 }
            }
            r.pipeline.reset(epoch: r.epoch, warmUp: warm)
            let e = edges([r.frame()] + r.show(open, 20))
            check("seekDoesNotReplayAClick", e.isEmpty, e.joined(separator: " "))
            // 14. ...and a reset asked for by a producer that has been replaced resets nothing.
            let old = r.epoch
            _ = r.show(closed, 60)
            let before = r.pipeline.drain(now: hostNow() + r.skew).generation
            r.epoch = r.pipeline.reset(newSource: true)
            let mid = r.pipeline.drain(now: hostNow() + r.skew).generation
            r.pipeline.reset(epoch: old)
            let after = r.pipeline.drain(now: hostNow() + r.skew).generation
            check("resetFromAReplacedProducerIsIgnored", mid == before + 1 && after == mid, "\(before) \(mid) \(after)")
            // 14b. Who produces the hands (review 06, finding 5: hand control of the Mac's pointer is given to
            //      one producer). A seek or a loop is the same producer; another source, or another sender of
            //      the same source, is not; and a replaced producer cannot announce itself.
            let p0 = r.pipeline.drain(now: hostNow() + r.skew).producer
            r.pipeline.reset(epoch: r.epoch)
            let seek = r.pipeline.drain(now: hostNow() + r.skew).producer
            r.pipeline.reset(stats: true, epoch: r.epoch, newProducer: true)
            let sender = r.pipeline.drain(now: hostNow() + r.skew).producer
            r.pipeline.reset(epoch: old, newProducer: true)
            let stale = r.pipeline.drain(now: hostNow() + r.skew).producer
            r.epoch = r.pipeline.reset(newSource: true)
            let source = r.pipeline.drain(now: hostNow() + r.skew).producer
            // 14c. The sender starts numbering again on the same connection, after gaps that filled the memory of
            //      skipped numbers (review 07, finding 12: pruning that memory subtracted an old, larger
            //      number from the new, smaller one, which traps). Reaching the check at all is the result.
            do {
                let q = Rig()
                var t = 0.0
                for seq: UInt32 in [20000, 20513, 21026, 0, 3, 4, 600, 601, 1200] {
                    t += 1.0 / 240
                    q.pipeline.ingest(HandPacket(seq: seq, captureTimeNs: UInt64(t * 1e9), sendTimeNs: 0, imageWidth: 1920, imageHeight: 1080, hands: open),
                                      time: t, epoch: q.epoch, now: hostNow())
                }
                let st = q.pipeline.drain(now: hostNow()).stats
                check("senderNumberingRestartIsSurvived", st.lostPackets > 0, "lost \(st.lostPackets)")
            }
            check("producerChangesWithTheSenderNotWithASeek", seek == p0 && sender == p0 + 1 && stale == sender && source == sender + 1,
                  "\(p0) \(seek) \(sender) \(stale) \(source)")
        }
        // 15. Two hands. The one with the higher identity lets go and then the other one presses, before the
        //     display reads: a consumer reading the pointers in order must not see the press first, so the
        //     press comes one frame later. The other way round both fit in one frame.
        do {
            let r = Rig()
            func two(_ a: Float, _ b: Float) -> [WireHand] { [hand(aperture: a, x: 0.3), hand(aperture: b, x: 0.7)] }
            _ = r.show(two(1, 1), 40) + r.show(two(1, 0.1), 80)
            r.feed(two(1, 1), 30); r.feed(two(0.1, 1), 10)
            let f1 = r.frame(), f2 = r.frame()
            let ids = f1.map(\.id).sorted()
            let ok15 = ids.count == 2 && f1.first(where: { $0.id == ids[1] })?.ended == true && f1.first(where: { $0.id == ids[0] })?.began == false
                && f2.first(where: { $0.id == ids[0] })?.began == true
            check("releaseThenPressOfALowerHandKeepsItsOrder", ok15, codes(f1) + " | " + codes(f2))
            _ = r.show(two(0.1, 1), 60)
            r.feed(two(1, 1), 30); r.feed(two(1, 0.1), 10)
            let g = r.frame()
            let ok15b = g.first(where: { $0.id == ids[0] })?.ended == true && g.first(where: { $0.id == ids[1] })?.began == true
            check("releaseThenPressOfAHigherHandIsOneFrame", ok15b, codes(g))
        }
        // 16. The commit is the engine's: a pinch watched for 150 ms commits even if the hand is missing from
        //     the newest packet when the display reads, and a loss afterwards is a cancelled end, not an undo.
        do {
            let r = Rig()
            _ = r.show(open, 40) + r.show(closed, 20)                    // begun, shown, still provisional
            r.feed(closed, 22); r.feed([], 1)
            let f = r.frame()
            r.feed([], 40)
            let e = [code(f), code(r.frame()), code(r.frame())]
            check("commitDoesNotDependOnWhenTheDisplayReads", e == ["kP", "ex", "none"], e.joined(separator: " "))
        }
        // 17. A pinch that begins and is taken back as a fist between two frames never reaches a consumer.
        do {
            let r = Rig()
            _ = r.show(open, 40)
            r.feed(closed, 8); r.feed([hand(aperture: 0.1, fist: true)], 16)
            let e = edges([r.frame()] + r.show(open, 20))
            check("pinchTakenBackWithinAFrameNeverHappened", e.isEmpty, e.joined(separator: " "))
        }
        // 18. A change of screen: the pinch that is held ends cancelled, its real release says nothing more,
        //     and the next pinch is a pinch.
        do {
            let r = Rig()
            _ = r.show(open, 40) + r.show(closed, 80)
            r.tracker.dropGestures(at: hostNow() + r.skew)
            let e = edges([r.frame()] + r.show(closed, 20) + r.show(open, 40) + r.show(closed, 60))
            check("screenChangeEndsTheHoldForGood", e == ["ex", "bvP", "kP"], e.joined(separator: " "))
        }
        // 19. The stream starts again and a hand is there at once: one pointer for the old hand (its hold
        //     cancelled), another one, with another identity, for the new.
        do {
            let r = Rig()
            let held = r.show(open, 40) + r.show(closed, 80)
            let oldID = held.last?.first?.id ?? -1
            r.pipeline.reset(epoch: r.epoch)
            r.feed(open, 4)
            let f = r.frame()
            let okIDs = f.count == 2 && Set(f.map(\.id)).count == 2 && f.first(where: { $0.id == oldID }).map(code) == "ex"
                && f.first(where: { $0.id != oldID }).map(code) == "."
            check("aHandRightAfterARestartIsNotTheOldOne", okIDs, codes(f))
        }
        // 20. The mouse stand-in: a click shorter than a frame is one click; switched off with the button down
        //     it ends cancelled, and switched on again with the button still down it does not press.
        do {
            let r = Rig()
            r.mouseEnabled = true
            r.mouse.pos = CGPoint(x: 0.5, y: 0.5)
            var e: [String] = [code(r.frame())]
            r.mouse.downCount = 1; r.mouse.upCount = 1
            e.append(code(r.frame()))
            r.mouse.down = true; r.mouse.downCount = 1
            e.append(code(r.frame()))
            r.mouseEnabled = false
            e.append(code(r.frame()))
            r.mouseEnabled = true
            e.append(code(r.frame()))
            r.mouse.down = false; r.mouse.upCount = 1
            e.append(code(r.frame()))
            r.mouse.down = true; r.mouse.downCount = 1
            e.append(code(r.frame()))
            check("mouseEdges", e == [".", "bek", "bkP", "ex", ".", ".", "bkP"], e.joined(separator: " "))
            // held across a change of screen: it ends cancelled and has to come up before it presses again
            r.tracker.dropGestures(at: hostNow() + r.skew)
            var g: [String] = [code(r.frame()), code(r.frame())]
            r.mouse.down = false; r.mouse.upCount = 1
            g.append(code(r.frame()))
            r.mouse.down = true; r.mouse.downCount = 1
            g.append(code(r.frame()))
            check("mouseHeldAcrossAScreenChange", g == ["ex", ".", ".", "bkP"], g.joined(separator: " "))
        }
        // 21. (review 07, finding 13) A press nobody has read yet when the screen changes was made on the old
        //     screen: it does not begin on the new one, whether the button is still down or was already let
        //     go. And with Option held the mirror's pinch ends with the mouse's, cancelled, on that change.
        do {
            let r = Rig()
            r.mouseEnabled = true
            r.mouse.pos = CGPoint(x: 0.5, y: 0.5)
            _ = r.frame()
            r.mouse.down = true; r.mouse.downCount = 1            // pressed and held, not read yet
            r.tracker.dropGestures(at: hostNow() + r.skew)
            var a = [code(r.frame()), code(r.frame())]
            r.mouse.down = false; r.mouse.upCount = 1
            a.append(code(r.frame()))
            r.mouse.downCount = 1; r.mouse.upCount = 1            // a whole click, not read yet
            r.tracker.dropGestures(at: hostNow() + r.skew)
            a.append(code(r.frame()))
            r.mouse.down = true; r.mouse.downCount = 1            // and after that the button works
            a.append(code(r.frame()))
            check("unreadMousePressDoesNotCrossAScreenChange", a == [".", ".", ".", ".", "bkP"], a.joined(separator: " "))
            r.mouse.down = false; r.mouse.upCount = 1
            _ = r.frame()
            r.mouse.option = true; r.mouse.down = true; r.mouse.downCount = 1
            let both = codes(r.frame())
            r.tracker.dropGestures(at: hostNow() + r.skew)
            let dropped = codes(r.frame()), after = codes(r.frame())
            check("mirrorEndsWithTheMouseOnAScreenChange", both == "1000:bkP 1001:bkP" && dropped == "1000:ex 1001:ex" && after == "1000:.",
                  "\(both) | \(dropped) | \(after)")
        }
        // 22. (review 08, finding 3) A pinch held through a change of who the hands go to is over for the new
        //     consumer, and while the fingers stay as they were it shows it nothing to act on: not a pinch,
        //     not closed fingers (the instrument plays on them), not a fist (Paint clears on one), though the
        //     hand is all three. It is a hand again when the engine sees that pinch end.
        do {
            let r = Rig()
            let curled = [hand(aperture: 0.02, fist: true)]
            _ = r.show(open, 40); _ = r.show(closed, 60)
            let before = r.show(curled, 60).last?.first                    // the held pinch, the other fingers curled in
            r.tracker.dropGestures(at: hostNow() + r.skew)
            let change = code(r.frame())
            let during = r.show(curled, 240).compactMap(\.first)            // a second of holding it on the new screen
            let quiet = during.allSatisfy { !$0.isFist && !$0.isPinching && !$0.began && $0.pinchAmount == 0 && $0.aperture >= 1 && $0.pinchSerial == 0 }
            _ = r.show(open, 60)                                           // let go: the hand is a hand again
            let after = r.show([hand(aperture: 0.6, fist: true)], 60).last?.first
            let again = r.show(open, 40) + r.show(closed, 60)
            check("heldPinchIsNothingToTheNextConsumer",
                  before?.isPinching == true && change == "ex" && during.count == 120 && quiet && after?.isFist == true
                      && again.contains { $0.first?.began == true },
                  "before pinching \(before?.isPinching ?? false) fist \(before?.isFist ?? false) | change \(change) | during \(during.count) quiet \(quiet)"
                      + " (fist \(during.filter(\.isFist).count), pinching \(during.filter(\.isPinching).count), amount \(during.map(\.pinchAmount).max() ?? -1), aperture \(during.map(\.aperture).min() ?? -1))"
                      + " | after fist \(after?.isFist ?? false) | again \(edges(again).joined(separator: " "))")
        }
        // 24. (review 09, finding 3) The fence holds for a hand shown from an earlier frame, and until the hand
        //     has been seen open. (a) The held, curled pinch is missing from the one packet that is newest when
        //     the consumers change: the hand is shown from the frame before, and is still nothing. (b) The
        //     consumers change during a pinch too young to count, which then curls into a fist: the engine
        //     takes that pinch back, and the fist, held from before the change, is still not a fist to the new
        //     consumer for the half second Paint needs; opened once and made again, it is.
        do {
            let curled = [hand(aperture: 0.02, fist: true)], fist = [hand(aperture: 0.6, fist: true)]
            let r = Rig()
            _ = r.show(open, 40); _ = r.show(closed, 60); _ = r.show(curled, 60)
            r.feed([], 1)                                                  // one packet without the hand, the newest
            r.tracker.dropGestures(at: hostNow() + r.skew)
            let first = r.frame()
            let after = r.show(curled, 120).compactMap(\.first)
            let quietA = (first + after).allSatisfy { !$0.isFist && !$0.isPinching && $0.pinchAmount == 0 && $0.aperture >= 1 }
            let r2 = Rig()
            _ = r2.show(open, 40); _ = r2.show(closed, 12)                 // 50 ms old: still provisional
            let provisional = r2.frame().first?.pinchIsProvisional ?? false
            r2.tracker.dropGestures(at: hostNow() + r2.skew)
            let during = r2.show(fist, 240).compactMap(\.first)            // curls into a fist: taken back; held a second
            let quietB = during.allSatisfy { !$0.isFist && !$0.isPinching && $0.pinchAmount == 0 && $0.aperture >= 1 }
            _ = r2.show(open, 40)
            let again = r2.show(fist, 40).last?.first?.isFist ?? false
            check("theFenceHoldsUntilTheHandWasSeenOpen",
                  first.count == 1 && after.count == 60 && quietA && provisional && during.count == 120 && quietB && again,
                  "a: shown \(first.count) on the change, quiet \(quietA) (fist frames \((first + after).filter(\.isFist).count))"
                      + " | b: provisional \(provisional), frames \(during.count), quiet \(quietB) (fist frames \(during.filter(\.isFist).count)), a fist after opening \(again)")
        }
        // 25. (review 09, finding 6) A pinch that begins after the consumers changed and before the next read
        //     is the new consumer's: it is delivered whole. One that began before the change is not, though
        //     both are read on the same frame. And a hand that is fenced takes no part in a two-hand gesture.
        do {
            let r = Rig()
            func two(_ a: Float, _ b: Float) -> [WireHand] { [hand(aperture: a, x: 0.3), hand(aperture: b, x: 0.7)] }
            _ = r.show(two(1, 1), 40); _ = r.show(two(0.1, 1), 60)          // A holds, B open
            r.tracker.dropGestures(at: hostNow() + r.skew)
            r.stall(0.001)
            r.feed(two(0.1, 0.1), 30)                                      // B begins after the change, before the read
            let f = r.input()
            // (the default mapping mirrors the image: A, at 0.3 of the image, is on the RIGHT of the canvas. Review
            // 10, section C: looked for on the left, "A" could be B itself, and "quiet" passed if A was not there)
            let a = f.pointers.first { $0.pos.x > 0.5 }, b = f.pointers.first { $0.began }
            let later = r.show(two(0.1, 0.1), 60)
            let bHeld = later.allSatisfy { ps in ps.first { $0.id == b?.id }?.isPinching == true }
            let aQuiet = later.allSatisfy { ps in ps.first { $0.id == a?.id }.map { $0.fenced && !$0.isPinching && !$0.isFist && $0.pinchAmount == 0 } ?? false }
            check("aPinchBegunAfterTheChangeIsTheNewConsumers",
                  b != nil && a != nil && a?.id != b?.id && (b?.pos.x ?? 1) < 0.5 && a?.fenced == true && a?.isPinching == false
                      && f.pointers.filter(\.began).count == 1 && f.pointers.filter(\.isPinching).count == 1 && f.engineTwoHand == nil
                      && later.count == 30 && bHeld && aQuiet,
                  "on the read: \(codes(f.pointers)) twoHand \(f.engineTwoHand != nil) | later \(later.count) frames, B held \(bHeld), A there and quiet \(aQuiet)")
        }
        // 26. (review 09, finding 10) A begin says how long ago the fingers closed, not how long ago the engine
        //     said so: a shallow pinch is announced a dwell (20 ms) after the sample that closed, and read at
        //     once it is that old; a deep one is announced on its own sample and is new.
        do {
            func age(_ aperture: Float) -> Double {
                let r = Rig()
                _ = r.show(open, 40)
                for _ in 0..<24 {
                    r.feed([hand(aperture: aperture)], 1)
                    if let p = r.frame().first(where: \.began) { return p.beganAge }
                }
                return -1
            }
            let shallow = age(0.23), deep = age(0.1)
            check("aBeginIsDatedFromWhenTheFingersClosed", shallow > 0.015 && shallow < 0.06 && deep >= 0 && deep < 0.008,
                  "shallow \(shallow) deep \(deep)")
        }
        // 27. (review 09, finding 17) A hand that left the packets is shown from the reader's last frame, but
        //     it says when the ENGINE last saw it: packets that arrived with it since that frame count.
        do {
            let r = Rig()
            func two(_ a: Bool) -> [WireHand] { a ? [hand(aperture: 1, x: 0.3), hand(aperture: 1, x: 0.7)] : [hand(aperture: 1, x: 0.7)] }
            _ = r.show(two(true), 40)
            // (the default mapping mirrors the image: the hand at 0.3 of the image is on the right of the canvas)
            let readAt = r.frame().first { $0.pos.x > 0.5 }?.sampleTime ?? -1
            r.feed(two(true), 6)                               // six more packets with both hands, nobody reads
            let lastWithA = Double(r.i - 1) / 240
            r.feed(two(false), 3)                              // then three without the first hand
            let f = r.input()
            let a = f.pointers.first { $0.pos.x > 0.5 }, b = f.pointers.first { $0.pos.x < 0.5 }
            check("aHandThatLeftSaysWhenItWasLastSeen",
                  a != nil && abs((a?.sampleTime ?? -1) - lastWithA) < 1e-6 && lastWithA > readAt + 0.02 && b?.sampleTime == f.sampleTime,
                  "read at \(readAt), last packet with it \(lastWithA), says \(a?.sampleTime ?? -1); the other \(b?.sampleTime ?? -1) frame \(f.sampleTime ?? -1)")
        }
        // 28. (review 10, finding 3) A pinch belongs to whoever had the pinches when the fingers CLOSED.
        //     (a) A shallow pinch closes 12 ms before the consumers change; the engine says so a dwell later,
        //     after the change, and it used to be the new consumer's by the arrival of that packet. Nothing of
        //     it is delivered, held or let go. (b) A packet that was given its arrival time before the change
        //     and handed over after the read that followed it (it waited for the lock): its begin is the old
        //     consumer's all the same, on whichever read it arrives. (c) The change was at a moment earlier
        //     than the read that noticed it (the pointer switched itself off between two frames): a pinch made
        //     after that moment is the new consumer's.
        do {
            let shallow = [hand(aperture: 0.23)]
            let r = Rig()
            _ = r.show(open, 40)
            r.feed(shallow, 3)                                             // closed for 12 ms, not announced yet
            let before = r.frame().contains { $0.began || $0.isPinching }
            r.tracker.dropGestures(at: hostNow() + r.skew)
            let straddling = r.show(shallow, 60) + r.show(open, 20)
            let quietA = straddling.joined().allSatisfy { !$0.began && !$0.isPinching && !$0.committed && !$0.ended }
            let againA = edges(r.show(open, 20) + r.show(closed, 60) + r.show(open, 20))
            let r2 = Rig()
            _ = r2.show(open, 40)
            r2.tracker.dropGestures(at: hostNow() + r2.skew)
            let onTheChange = code(r2.frame())                             // the read that follows the change
            r2.feed(closed, 1, stamped: 0.005)                             // stamped 5 ms ago, before the change; handed over now
            let late = r2.show(closed, 60) + r2.show(open, 20)
            let quietB = late.joined().allSatisfy { !$0.began && !$0.isPinching && !$0.committed && !$0.ended }
            let r3 = Rig()
            _ = r3.show(open, 40)
            let switchedOff = hostNow() + r3.skew                          // nobody reads, nobody notices yet
            r3.stall(0.004)
            r3.feed(closed, 2)                                             // the fingers close 4 ms later
            r3.stall(0.004)
            r3.tracker.dropGestures(at: switchedOff)                       // noticed now, dated then
            let c = edges([r3.frame()] + r3.show(closed, 60) + r3.show(open, 20))
            check("aPinchIsTheirsWhoHadThePinchesWhenTheFingersClosed",
                  !before && quietA && againA == ["bvP", "kP", "e"] && onTheChange == "." && quietB && c == ["bvP", "kP", "e"],
                  "a: begun before the change \(before), quiet \(quietA) (\(edges(straddling).joined(separator: " "))), then \(againA.joined(separator: " "))"
                      + " | b: on the change \(onTheChange), quiet \(quietB) (\(edges(late).joined(separator: " "))) | c: \(c.joined(separator: " "))")
        }
        // 29. (review 10, finding 4) The fence does not depend on the hand being shown. (a) A pinch too young to
        //     count crosses the change and is taken back as a fist; then ONE packet comes without the hand and
        //     is read; the hand is back on the next, still a fist. It used to be a fist to the new consumer from
        //     there on (Paint clears on one held half a second). (b) A hand appears, pinches and misses the
        //     newest packets, all between two reads, and the consumers change: the reader never drew it, and
        //     used to leave it out and forget the fence with it. It is shown, fenced, and stays so while it
        //     holds on.
        do {
            let fist = [hand(aperture: 0.6, fist: true)], curled = [hand(aperture: 0.02, fist: true)]
            let r = Rig()
            _ = r.show(open, 40); _ = r.show(closed, 12)
            r.tracker.dropGestures(at: hostNow() + r.skew)
            r.feed(fist, 1)                                                // taken back as a fist on this very packet
            let takenBack = r.frame()                                      // ...which is read
            r.feed([], 1)                                                  // then one packet without the hand, read too
            let gap = r.frame()
            let after = r.show(fist, 240).compactMap(\.first)
            // (the fist itself is what must not show: `fenced` is asked for too, but a reader without that field
            // fails on the fist)
            let fistFrames = (takenBack + gap + after).filter(\.isFist).count
            let quietA = fistFrames == 0 && (takenBack + gap + after).allSatisfy { $0.fenced && !$0.isPinching }
            _ = r.show(open, 40)
            let again = r.show(fist, 40).last?.first
            let r2 = Rig()
            _ = r2.show([], 20)
            r2.feed(open, 40); r2.feed(closed, 30); r2.feed([], 2)          // nobody reads
            r2.tracker.dropGestures(at: hostNow() + r2.skew)
            let first = r2.frame()
            let held = r2.show(curled, 120).compactMap(\.first)
            let quietB = (first + held).allSatisfy { $0.fenced && !$0.isFist && !$0.isPinching && !$0.began && $0.aperture >= 1 && $0.pinchAmount == 0 }
            check("theFenceDoesNotDependOnTheHandBeingShown",
                  takenBack.count == 1 && gap.count == 1 && after.count == 120 && quietA && again?.isFist == true && again?.fenced == false
                      && first.count == 1 && held.count == 60 && quietB,
                  "a: frames \(takenBack.count)+\(gap.count)+\(after.count), quiet \(quietA) (fist frames \(fistFrames),"
                      + " unfenced \((takenBack + gap + after).filter { !$0.fenced }.count)), a fist after opening \(again?.isFist ?? false)"
                      + " | b: shown on the change \(first.count), frames \(held.count), quiet \(quietB)")
        }
        // 30. (review 10, finding 7) What the fence is for, and what ends it. (a) A click that was whole before
        //     the change, only not delivered yet, is not delivered and fences nothing: the hand, relaxed with
        //     its fingers 0.4 apart, makes a fist afterwards and it is a fist. (It used to be fenced until
        //     "seen open", which a relaxed hand never is.) (b) A hand that held a pinch across the change opens
        //     for 25 ms BETWEEN two reads and then makes a fist: it was seen doing nothing, and the fist is its
        //     own. (c) Fingers that look open with the fingertips outside the image were not seen open: still
        //     fenced. (d) A fenced hand's palm is not up for anybody, though it is; when the fence ends with
        //     the palm still up, that is the frame it turns up.
        do {
            let fist = [hand(aperture: 0.6, fist: true)], relaxed = [hand(aperture: 0.40)]
            let r = Rig()
            _ = r.show(open, 40)
            r.feed(closed, 60); r.feed(open, 10); r.feed(relaxed, 10)        // a whole click, then relaxed; nobody reads
            r.tracker.dropGestures(at: hostNow() + r.skew)
            let onChange = r.frame()
            let fistA = r.show(relaxed, 20) + r.show(fist, 40)
            let a = onChange.allSatisfy { !$0.fenced && !$0.began && !$0.ended && !$0.committed } && fistA.last?.first?.isFist == true
            let r2 = Rig()
            _ = r2.show(open, 40); _ = r2.show(closed, 60)
            r2.tracker.dropGestures(at: hostNow() + r2.skew)
            let fencedB = r2.frame().first?.fenced ?? false
            r2.feed(open, 6); r2.feed(fist, 30)                              // opens and closes into a fist; nobody reads
            let b = r2.frame().first
            let r3 = Rig()
            _ = r3.show(open, 40); _ = r3.show(closed, 60)
            r3.tracker.dropGestures(at: hostNow() + r3.skew)
            let outOfView = r3.show([hand(aperture: 1.0, y: 0.3)], 240).compactMap(\.first)
            let c = outOfView.count == 120 && outOfView.allSatisfy { $0.fenced && !$0.isPinching } && r3.show(open, 20).last?.first?.fenced == false
            let r4 = Rig()
            let turnedOpen = [hand(aperture: 1.0, turned: true)], turnedClosed = [hand(aperture: 0.1, turned: true)]
            let free = r4.show(turnedOpen, 80).last?.first?.isPalmUp ?? false     // (the schematic hand, turned, is palm up)
            _ = r4.show(open, 60); _ = r4.show(closed, 60)
            r4.tracker.dropGestures(at: hostNow() + r4.skew)
            let whileFenced = r4.show(turnedClosed, 120).compactMap(\.first)
            let masked = whileFenced.allSatisfy { $0.fenced && !$0.isPalmUp && !$0.palmUpBegan }
            let lifting = (r4.show(turnedOpen, 40)).compactMap(\.first)
            let turnsUp = lifting.filter(\.palmUpBegan).count == 1 && lifting.first(where: \.palmUpBegan)?.isPalmUp == true
                && lifting.first(where: { !$0.fenced })?.palmUpBegan == true
            check("theFenceIsForWhatWasHeldAcrossTheChange",
                  a && fencedB && b?.fenced == false && b?.isFist == true && c && free && whileFenced.count == 60 && masked && turnsUp,
                  "a: \(codes(onChange)) fenced \(onChange.filter(\.fenced).count), a fist later \(fistA.last?.first?.isFist ?? false)"
                      + " | b: fenced on the change \(fencedB), after opening unread: fenced \(b?.fenced ?? true) fist \(b?.isFist ?? false)"
                      + " | c: \(outOfView.count) frames, fenced \(outOfView.filter(\.fenced).count), still pinching \(outOfView.last?.isPinching ?? true)"
                      + " | d: palm up when free \(free), masked \(masked), turns up once as it lifts \(turnsUp) (\(lifting.filter(\.palmUpBegan).count))")
        }
        // 31. (review 10, finding 8) A pointer's time is the time of the pose it shows. (a) A hand is read, moves
        //     on for six packets nobody reads, and is then missing from the newest packets: it used to be shown
        //     where the READER last had it, under the time of the engine's last observation. It is shown where
        //     the engine last saw it. (b) A click that is whole before it is read, with the hand still there
        //     twenty packets later: the frame that reports the release shows the release's place, and its time,
        //     not the newest packet's.
        do {
            let r = Rig()
            func two(_ ax: Float?) -> [WireHand] { (ax.map { [hand(aperture: 1, x: $0)] } ?? []) + [hand(aperture: 1, x: 0.7)] }
            _ = r.show(two(0.30), 40)
            let read = r.frame().first { $0.pos.x > 0.5 }
            for k in 1...6 { r.feed(two(0.30 - 0.01 * Float(k)), 1) }        // it moves on; nobody reads
            let lastWithA = Double(r.i - 1) / 240
            r.feed(two(nil), 3)
            let f = r.input()
            let a = f.pointers.first { $0.pos.x > 0.5 }
            let moved = Double((a?.pos.x ?? 0) - (read?.pos.x ?? 0))
            let frozen = r.input().pointers.first { $0.pos.x > 0.5 }        // and it stays exactly there while it is away
            let r2 = Rig()
            _ = r2.show(open, 40)
            r2.feed(closed, 30); r2.feed(open, 5)
            let released = Double(r2.i - 5) / 240                           // the first open sample
            r2.feed(open, 20)
            let g = r2.input()
            let p = g.pointers.first
            check("aPointersTimeIsThatOfThePoseItShows",
                  a != nil && abs((a?.sampleTime ?? -1) - lastWithA) < 1e-6 && moved > 0.01 && frozen?.pos == a?.pos && frozen?.sampleTime == a?.sampleTime
                      && p?.ended == true && p?.began == true && abs((p?.sampleTime ?? -1) - released) < 0.03 && (g.sampleTime ?? 0) - (p?.sampleTime ?? 0) > 0.06,
                  "a: last seen \(lastWithA) says \(a?.sampleTime ?? -1), moved \(moved) since it was read, frozen \(frozen?.pos == a?.pos)"
                      + " | b: \(p.map(code) ?? "none") released \(released) says \(p?.sampleTime ?? -1) frame \(g.sampleTime ?? -1)")
        }
        // 32. (review 10, finding 11) A click's release is dated by the engine to the sample the fingers opened
        //     on, 20 ms before the packet that decides it, and its commit comes with it: both are as old as
        //     the release, not as the packet that reported it. A commit made while the pinch is held is as old
        //     as its own packet.
        do {
            let r = Rig()
            _ = r.show(open, 40)
            r.feed(closed, 12, ageMs: 100); r.feed(open, 24, ageMs: 100)
            let click = r.frame().first
            let r2 = Rig()
            _ = r2.show(open, 40)
            r2.feed(closed, 60, ageMs: 100)
            let held = r2.frame().first
            check("aQuickClicksCommitIsAsOldAsItsRelease",
                  click.map(code) == "bek" && (click?.endedAge ?? 0) > 0.115 && (click?.endedAge ?? 1) < 0.14 && click?.commitAge == click?.endedAge
                      && held.map(code) == "bkP" && (held?.commitAge ?? 0) >= 0.1 && (held?.commitAge ?? 1) < 0.11 && held?.endedAge == 0,
                  "click \(click.map(code) ?? "none") ended \(click?.endedAge ?? -1) commit \(click?.commitAge ?? -1) | held \(held.map(code) ?? "none") commit \(held?.commitAge ?? -1)")
        }
        // 23. (review 08, finding 6) A click that was captured 0.8 s before it arrived (a network that held it)
        //     and is read at once says it is that old, at its begin and at its commit: the reader's own wait
        //     is not the only age there is. The same click arriving as it was captured says it is new.
        do {
            func ages(_ ageMs: Double?) -> (began: Double, commit: Double, code: String) {
                let r = Rig()
                _ = r.show(open, 40)
                r.feed(closed, 60, ageMs: ageMs); r.feed(open, 10, ageMs: ageMs)
                let f = r.frame()
                return (f.first?.beganAge ?? -1, f.first?.commitAge ?? -1, code(f))
            }
            let late = ages(800), prompt = ages(nil)
            check("aClickCapturedLongAgoSaysSo", late.code == "bek" && late.began > 0.75 && late.commit > 0.75
                    && prompt.code == "bek" && prompt.began >= 0 && prompt.began < 0.1 && prompt.commit < 0.1,
                  "late \(late.code) began \(late.began) commit \(late.commit) | prompt \(prompt.code) began \(prompt.began) commit \(prompt.commit)")
        }
        // 22b. The same through the real Paint demo, which clears its canvas on a fist held half a second: a
        //      stroke is on the canvas; a pinch with the other fingers curled is held somewhere Paint is not
        //      given it (the desktop has it); the hands become Paint's with that pinch still held, for a second.
        //      The canvas is as it was. Then the hand lets go and makes a fist, a gesture of its own, and that
        //      clears it.
        do {
            let r = Rig()
            let paint = PaintDemo()
            let size = CGSize(width: 1280, height: 800)
            /// Packets at 240 per second, Paint stepped on every second one with what the reader shows.
            func play(_ frames: Int, toPaint: Bool, _ hands: (Int) -> [WireHand]) {
                for k in 0..<frames {
                    r.feed(hands(k), 1)
                    guard k % 2 == 1 else { continue }
                    let f = r.input()
                    if toPaint { paint.step(f, dt: 1.0 / 120, size: size) }
                }
            }
            play(40, toPaint: true) { _ in open }
            play(120, toPaint: true) { k in [hand(aperture: 0.1, x: 0.4 + 0.001 * Float(k))] }       // a stroke
            play(60, toPaint: true) { _ in [hand(aperture: 1.0, x: 0.52)] }
            let drawn = paint.pointCount, strokes = paint.strokes.count
            let curled = [hand(aperture: 0.02, x: 0.52, fist: true)]
            r.tracker.dropGestures(at: hostNow() + r.skew)                                                                 // the desktop takes the pinches
            play(120, toPaint: false) { k in k < 60 ? [hand(aperture: 0.1, x: 0.52)] : curled }      // held there, fingers curling in
            r.tracker.dropGestures(at: hostNow() + r.skew)                                                                 // and gives them back, still held
            play(240, toPaint: true) { _ in curled }
            let held = (paint.pointCount, paint.strokes.count, paint.clears)
            play(60, toPaint: true) { _ in [hand(aperture: 1.0, x: 0.52)] }
            play(240, toPaint: true) { _ in [hand(aperture: 0.6, x: 0.52, fist: true)] }
            check("heldPinchDoesNotClearPaintWhenTheHandsBecomeIts",
                  drawn > 10 && strokes == 1 && held.0 == drawn && held.1 == strokes && held.2 == 0 && paint.clears == 1,
                  "drawn \(drawn) strokes \(strokes) | held a second: points \(held.0) strokes \(held.1) clears \(held.2) | after a real fist: clears \(paint.clears)")
        }
        out["pass"] = ok
        return out
    }
}
