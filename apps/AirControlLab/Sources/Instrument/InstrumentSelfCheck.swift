import ACWire
import Foundation

extension InstrumentDemo {
    /// Offline (no audio device): scripted hands drive the demo, which drives a synth rendered to a buffer.
    /// Checks: not silent, peak < 1, f0 rises with height and sits within 5 cents of the scale at three heights,
    /// height wobble does not flutter between lanes, one note per scripted pinch, nothing sounding after
    /// `cancelInteraction()` or a lost hand, and a pinch cancelled as a fist leaves no tail.
    static func selfCheck() -> [String: Any] {
        let sr = 48_000.0
        let size = CGSize(width: 1280, height: 800)
        let dtBlock = 256 / sr
        var out: [String: Any] = ["sampleRate": sr]
        var pass = true
        // every scripted hand differs from the previous one by a nanometre in x (unused by the instrument), as live
        // engine data always does: frames are fresh unless a check repeats one pointer on purpose
        var sampleSeq = 0.0
        func hand(_ h: Double, amount: Double = 0, pinch: Bool = false, began: Bool = false, ended: Bool = false,
                  fist: Bool = false, id: Int = 1) -> Pointer {
            var p = Pointer(id: id, pos: CGPoint(x: 0.5, y: 0.5), pinchPos: CGPoint(x: 0.5, y: 0.5), isPinching: pinch, began: began, ended: ended,
                            isRight: true, isFist: false, aperture: pinch ? 0.1 : 1, size: 0.2, isMouse: false, hand: nil)
            sampleSeq += 1
            p.space = SIMD3(sampleSeq * 1e-9, h, 0)
            p.pinchAmount = pinch ? 1 : amount
            if ended && fist { p.cancelled = true; p.cancelledAsFist = true }
            return p
        }
        func frame(_ ps: [Pointer]) -> InputFrame { InputFrame(time: 0, pointers: ps, imageSize: CGSize(width: 1920, height: 1080), engineTwoHand: nil) }
        func rms(_ b: [Float], _ t0: Double, _ t1: Double) -> Double {
            let a = max(Int(t0 * sr), 0), z = min(Int(t1 * sr), b.count)
            guard z > a else { return 0 }
            return (b[a..<z].reduce(0.0) { $0 + Double($1 * $1) } / Double(z - a)).squareRoot()
        }
        func heightFor(lane i: Int, of n: Int) -> Double { heightLow * pow(heightHigh / heightLow, Double(i) / Double(n - 1)) }

        // A. Theremin, pentatonic: three heights (lanes 2, 5, 8), fingers closed (full level)
        do {
            let demo = InstrumentDemo(), synth = InstrumentSynth(sampleRate: sr)
            demo.useSynth(synth)
            let n = demo.lanes.count
            let lanesUsed = [2, 5, 8]
            let seg = 0.7
            let buf = synth.renderOffline(seconds: seg * 3) { t in
                let k = min(Int(t / seg), 2)
                demo.step(frame([hand(heightFor(lane: lanesUsed[k], of: n), amount: 1)]), dt: dtBlock, size: size)
            }
            var f0s: [Double] = [], cents: [Double] = []
            for (k, lane) in lanesUsed.enumerated() {
                let a = Int((Double(k) * seg + 0.35) * sr), z = Int((Double(k) * seg + 0.65) * sr)
                let f = InstrumentSynth.estimateF0(buf[a..<z], sampleRate: sr)
                f0s.append((f * 100).rounded() / 100)
                cents.append((1200 * log2(f / demo.midiFreq(demo.lanes[lane])) * 100).rounded() / 100)
            }
            let peak = Double(buf.map(abs).max() ?? 0), level = rms(buf, 0.2, seg * 3)
            let ok = level > 0.01 && peak < 1 && f0s[0] < f0s[1] && f0s[1] < f0s[2] && cents.allSatisfy { abs($0) < 5 }
            pass = pass && ok
            out["thereminPitch"] = ["pass": ok, "f0Hz": f0s, "centsFromScale": cents, "expectedNotes": lanesUsed.map { noteName(demo.lanes[$0]) },
                                    "peak": (peak * 1000).rounded() / 1000, "rms": (level * 1000).rounded() / 1000]
        }
        // B. Height wobble at a lane centre: +-6 % at 3 Hz for 2 s must not change the lane
        do {
            let demo = InstrumentDemo()
            let n = demo.lanes.count
            var changes = 0, last: Int?
            let h0 = heightFor(lane: 4, of: n)
            for k in 0..<240 {
                let h = h0 * (1 + 0.06 * sin(2 * .pi * 3 * Double(k) / 120))
                demo.step(frame([hand(h, amount: 1)]), dt: 1.0 / 120, size: size)
                let l = demo.shown.first?.lane
                if let a = last, a != l { changes += 1 }
                last = l
            }
            let ok = changes == 0
            pass = pass && ok
            out["noFlutter"] = ["pass": ok, "laneChangesWith6pctWobble": changes]
        }
        // C. Pluck: three pinches at one height -> exactly three notes; their strings ring
        do {
            let demo = InstrumentDemo(), synth = InstrumentSynth(sampleRate: sr)
            demo.perform(InstrumentDemo.modeItem)
            demo.useSynth(synth)
            let h = heightFor(lane: 5, of: demo.lanes.count)
            let buf = synth.renderOffline(seconds: 1.5) { t in
                let k = Int(t / 0.5), local = t - Double(k) * 0.5
                let began = local < dtBlock, pinching = local < 0.2, ended = local >= 0.2 && local < 0.2 + dtBlock
                demo.step(frame([hand(h, pinch: pinching && !ended, began: began, ended: ended)]), dt: dtBlock, size: size)
            }
            let f = InstrumentSynth.estimateF0(buf[Int(0.05 * sr)..<Int(0.3 * sr)], sampleRate: sr)
            let cents = 1200 * log2(f / demo.midiFreq(demo.lanes[5]))
            let ok = demo.stats.plucks == 3 && demo.stats.strums == 0 && rms(buf, 0.02, 0.3) > 0.01 && (buf.map(abs).max() ?? 0) < 1
            pass = pass && ok
            out["pluck"] = ["pass": ok, "noteOns": demo.stats.plucks, "strums": demo.stats.strums,
                            "f0Hz": (f * 100).rounded() / 100, "centsFromScale": (cents * 10).rounded() / 10]
        }
        // D. cancelInteraction() and a lost hand: nothing sounding 100 ms later (below -60 dBFS)
        do {
            let demo = InstrumentDemo(), synth = InstrumentSynth(sampleRate: sr)
            demo.useSynth(synth)
            let h = heightFor(lane: 5, of: demo.lanes.count)
            var cancelled = false
            let buf = synth.renderOffline(seconds: 0.8) { t in
                if t < 0.4 { demo.step(frame([hand(h, amount: 1)]), dt: dtBlock, size: size) } else if !cancelled { demo.cancelInteraction(); cancelled = true }
            }
            let demo2 = InstrumentDemo(), synth2 = InstrumentSynth(sampleRate: sr)
            demo2.useSynth(synth2)
            let buf2 = synth2.renderOffline(seconds: 0.8) { t in
                demo2.step(frame(t < 0.4 ? [hand(h, amount: 1)] : []), dt: dtBlock, size: size)
            }
            let before = rms(buf, 0.2, 0.4), afterCancel = rms(buf, 0.5, 0.8), afterLost = rms(buf2, 0.5, 0.8)
            let ok = before > 0.01 && afterCancel < 1e-3 && afterLost < 1e-3
            pass = pass && ok
            out["stops"] = ["pass": ok, "rmsPlaying": (before * 1000).rounded() / 1000,
                            "rmsAfterCancelInteraction": afterCancel, "rmsAfterHandLost": afterLost]
        }
        // E. A pinch taken back as a fist: its pluck stops without the ringing tail (compared with a normal pluck)
        do {
            func run(fist: Bool) -> [Float] {
                let demo = InstrumentDemo(), synth = InstrumentSynth(sampleRate: sr)
                demo.perform(InstrumentDemo.modeItem)
                demo.useSynth(synth)
                let h = heightFor(lane: 6, of: demo.lanes.count)
                return synth.renderOffline(seconds: 0.6) { t in
                    let began = t < dtBlock, ended = t >= 0.08 && t < 0.08 + dtBlock
                    demo.step(frame([hand(h, pinch: !ended && t < 0.08, began: began, ended: ended, fist: fist)]), dt: dtBlock, size: size)
                }
            }
            let normal = run(fist: false), fist = run(fist: true)
            let tailNormal = rms(normal, 0.12, 0.4), tailFist = rms(fist, 0.12, 0.4)
            let ok = tailNormal > 0.005 && tailFist < tailNormal * 0.01
            pass = pass && ok
            out["fistNoTail"] = ["pass": ok, "tailRmsNormalPluck": (tailNormal * 1e4).rounded() / 1e4, "tailRmsFistCancelled": tailFist]
        }
        out["pass"] = pass
        out["constants"] = ["heightLowM": heightLow, "heightHighM": heightHigh, "heightSmoothingS": heightSmoothing, "laneHysteresis": laneHysteresis]
        return out
    }
}
