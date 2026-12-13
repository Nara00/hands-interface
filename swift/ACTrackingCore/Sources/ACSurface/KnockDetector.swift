// Impacts on the desk, heard: when a fingertip tap or a knuckle knock hit the desk, and roughly which.
//
// The sound half of Surface Mode. The camera says WHERE a finger came down, at 60 frames a second; the microphone
// says WHEN, to about a millisecond, and roughly WHAT (`SoundOnset.Kind`). This file only finds onsets: grouping
// them into double or triple knocks, and pairing them with a fingertip seen by the camera, is done elsewhere.
//
// NOT TUNED ON REAL RECORDINGS. There were none when this was written. Every threshold in `Tuning` is a first
// value chosen from the physics of the sounds (a knuckle on wood rings low and long, a fingertip pad is short and
// quieter, speech and music swell and stay) and checked only against SYNTHETIC signals in the tests. Those tests
// prove the plumbing (timing, one onset per impact, the floor, chunk independence, own-sound windows), not
// real-world accuracy. Every finished onset leaves its measurements in `lastFeatures` and `onFeatures`, so the
// thresholds can be fitted to recordings of real desks (see `DeskMicrophone.recordTo` in the app).
//
// How it works, per sample (any chunk length; every decision is taken at a fixed absolute sample index, so the
// result does not depend on how the audio was cut into chunks):
//   1. A DC blocker (`dcCutoffHz`), then two second-order band filters: below `lowBandHz` and above `highBandHz`.
//      The three signals go into ring buffers.
//   2. Every hop (`hopMs`) the mean-square level of the DC-blocked signal, in dB. A noise floor follows the hop
//      levels in dB, falling fast and rising slowly (a low quantile of the room's level); it is frozen while an
//      impact is being measured and while the app's own sound is in the air.
//   3. A hop TRIGGERS when it is `thresholdDB` above the floor AND `riseDB` above the mean of the hops just before
//      it (a sudden rise, not a slow swell), and `refractoryMs` have passed since the last trigger. The decay of
//      an impact never rises, so it never triggers again.
//   4. After `analysisMs` (or earlier, when the next impact begins) the onset is placed at the first sample, near
//      the trigger, whose magnitude passes both a multiple of the noise amplitude and a fraction of the impact's
//      peak: the sample-accurate start of the transient. Then the features (`Features`) and the kind.
//
// Real-time use: no locks, no I/O; after `init` the only allocation is the returned array when an onset is
// finished (an empty array does not allocate). The detector is a value owned by one thread at a time: call
// `expectOwnSound` on the same thread as `process`, or guard both with the same lock.
import Foundation

public struct KnockDetector {
    /// Every threshold, with its unit. First values, not fitted to recordings (see the header).
    public struct Tuning: Equatable, Sendable {
        // MARK: front end
        /// Milliseconds per analysis hop. 1 ms: fine enough for a few-millisecond onset search window, coarse
        /// enough that a hop of room noise has a stable level (48 samples at 48 kHz).
        public var hopMs: Double = 1.0
        /// Hz, cut-off of the DC blocker. 30 Hz: removes DC and rumble from a table being leant on, keeps the
        /// body of a knock (about 80-300 Hz on wood).
        public var dcCutoffHz: Double = 30
        /// Hz, top of the "low" band. 250 Hz: the knuckle's thud and a desk's lowest modes live below it; a
        /// fingertip pad puts little there.
        public var lowBandHz: Double = 250
        /// Hz, bottom of the "high" band. 2500 Hz: the click of a nail or a key; reported in features only.
        public var highBandHz: Double = 2500

        // MARK: detection
        /// dB that a hop must stand above the noise floor to trigger. 12 dB: steady noise almost never puts a
        /// 1 ms hop 12 dB over a low quantile of itself, and a light tap on a desk an arm's length from the
        /// microphone is guessed to be 15-30 dB over a quiet room.
        public var thresholdDB: Double = 12
        /// dB that a hop must rise above the mean of the `riseLookbackMs` before it. 9 dB in a few milliseconds is
        /// an impact; a voice or a note swells more slowly, and a ringing desk only falls.
        public var riseDB: Double = 9
        /// Milliseconds of hops before the current one that the rise is measured against. 4 ms: shorter than any
        /// impact's ring, long enough to average a hop of noise.
        public var riseLookbackMs: Double = 4
        /// Milliseconds after a trigger during which nothing new triggers. 40 ms: a quick double knock is about
        /// 100-150 ms apart, so two impacts 120 ms apart stay two onsets; a bounce of the same finger within
        /// 40 ms is one impact.
        public var refractoryMs: Double = 40
        /// Seconds, time constant of the floor when the room gets quieter. 0.2 s: follows the room down quickly.
        public var floorFallSeconds: Double = 0.2
        /// Seconds, time constant of the floor when the room gets louder. 0.5 s: a fan or a rising noise is
        /// followed within a second or two, while a 50 ms impact moves it by nothing (it is frozen then anyway).
        public var floorRiseSeconds: Double = 0.5
        /// Seconds at the start during which the floor settles (fast, both ways) and nothing triggers. 0.3 s.
        public var warmupSeconds: Double = 0.3

        // MARK: where the onset is
        /// Times the noise amplitude (from the floor) the first sample of a transient must pass. 5: a Gaussian
        /// noise sample passes 5 sigma about once in two million.
        public var onsetNoiseFactor: Double = 5
        /// Fraction of the impact's first peak the first sample of a transient must pass. 0.2: the first quarter
        /// cycle of the thud, well clear of the noise before it.
        public var onsetPeakFraction: Double = 0.2

        // MARK: measuring the impact
        /// Milliseconds of sound after the onset that the features are measured on. Also the delay before an
        /// onset is reported. 50 ms: a knuckle's ring has fallen 20 dB by then on the desks imagined; a voice
        /// or a note has not.
        public var analysisMs: Double = 50
        /// dB below the peak of the envelope that ends the ring (`Features.decayMs`). 20 dB.
        public var decayDropDB: Double = 20
        /// dB above the noise floor at which the ring is also over, for impacts less than `decayDropDB` above the
        /// room (else a quiet tap would ring until the noise happened to dip). 3 dB.
        public var decayFloorMarginDB: Double = 3
        /// Milliseconds the envelope used for rise and decay is averaged over (centred). 6 ms: a 1 ms hop of a
        /// 160 Hz thud swings by 10 dB between a crest and a zero crossing; averaged over about one period of the
        /// lowest body it does not, so a zero crossing is not taken for the end of the ring.
        public var envelopeMs: Double = 6

        // MARK: what it was
        /// Milliseconds from the onset to the peak of the envelope above which it is not an impact. 10 ms: an
        /// impact peaks in its first cycle or two (the 6 ms envelope itself puts that peak about 3 ms in); a
        /// syllable or a note takes tens of milliseconds to swell.
        public var maxRiseMs: Double = 10
        /// dB the end of the analysis window must have fallen below the peak, or it is a sound that stays
        /// (speech, music, a held or struck note). 10 dB: an exponential ring falls 10 dB by 47 ms when its
        /// amplitude time constant is under about 40 ms (a knuckle on wood, guessed); a piano note or a voice falls
        /// a few dB. A desk that rings longer (glass, metal, a hollow top) will read as `.sustained` here: the
        /// first thing to check on real recordings.
        public var minTailDropDB: Double = 10
        /// Hz, spectral centroid above which a click is too bright for a finger or knuckle on a desk: a keyboard
        /// key, a pen on glass. 4000 Hz. (Typing is told apart from tapping mostly by where the hands are, which
        /// the camera sees; this is a weak second line.)
        public var maxImpactCentroidHz: Double = 4000
        /// Fraction of the energy below `lowBandHz` from which an impact votes "knock". 0.3.
        public var knockMinLowRatio: Double = 0.3
        /// Milliseconds of ring (`decayMs`) from which an impact votes "knock". 12 ms: a fingertip pad is damped
        /// by the flesh within a few milliseconds; a knuckle sets the desk ringing.
        public var knockMinDecayMs: Double = 12
        /// Hz, spectral centroid below which an impact votes "knock". 1200 Hz.
        public var knockMaxCentroidHz: Double = 1200
        /// Confidence given to an onset judged `.other`. 0.1: reported, so it can be looked at, never acted on.
        public var otherConfidence: Double = 0.1
        /// Seconds added on both sides of an own-sound window (`expectOwnSound`): the output latency, the room's
        /// echo and the difference between the two clocks' estimates. 30 ms.
        public var ownSoundMarginSeconds: Double = 0.03

        public init() {}
    }

    /// Why an onset was, or was not, taken as an impact on the desk.
    public enum Verdict: String, Sendable, Codable {
        /// Sudden, short, and not too bright: a tap or a knock.
        case impact
        /// It took longer than `maxRiseMs` to reach its peak: a voice, a note.
        case slowRise
        /// It had not fallen `minTailDropDB` by the end of the window: speech, music, a door's long rumble.
        case sustained
        /// Its spectral centroid is above `maxImpactCentroidHz`: a keyboard, a click of plastic.
        case tooBright
    }

    /// What was measured on one onset: everything the kind and the confidence were decided from. For tuning.
    public struct Features: Equatable, Sendable {
        /// Host time of the first sample of the transient (the onset's `time`).
        public var time: Double
        /// Index of that sample since the detector started.
        public var sampleIndex: Int64
        /// dB of the loudest 1-hop level above the floor (the onset's `strength`).
        public var strengthDB: Double
        /// The noise floor at the trigger, dB of mean square (full scale sine = -3 dB).
        public var floorDB: Double
        /// Milliseconds from the onset to the peak of the envelope (`envelopeMs`).
        public var riseMs: Double
        /// Milliseconds from the peak of the envelope until it fell `decayDropDB` below it, or to within
        /// `decayFloorMarginDB` of the floor (the window's length after the peak when it did neither).
        public var decayMs: Double
        /// dB between the peak of the envelope and the last 5 ms of the window.
        public var tailDropDB: Double
        /// Fraction of the energy in the window below `lowBandHz`.
        public var lowRatio: Double
        /// Fraction of the energy in the window above `highBandHz`.
        public var highRatio: Double
        /// Hz: the spectral centroid as the RMS frequency (square root of the power-weighted mean of f²), taken
        /// from the energy of the first difference against the energy of the signal (Parseval), so no FFT.
        public var centroidHz: Double
        /// Milliseconds of sound measured (shorter than `analysisMs` when the next impact cut it short).
        public var windowMs: Double
        /// The next impact began before the window ended.
        public var truncated: Bool
        public var verdict: Verdict
        public var kind: SoundOnset.Kind
        public var confidence: Double
        /// It fell inside an own-sound window: confidence 0.
        public var ownSound: Bool
    }

    public let sampleRate: Double
    public let tuning: Tuning
    /// Called with the features of every finished onset (on the thread that called `process`).
    public var onFeatures: ((Features) -> Void)?
    /// The features of the last finished onset.
    public private(set) var lastFeatures: Features?
    /// The noise floor now, dB of mean square.
    public private(set) var noiseFloorDB: Double = -140
    /// Samples seen since the start.
    public private(set) var samplesProcessed: Int64 = 0

    // sizes, in samples or hops
    private let hop: Int
    private let preHops: Int
    private let envelopeHops: Int64
    private let refractoryHops: Int64
    private let analysisSamples: Int64
    private let warmupSamples: Int64
    private let floorFall: Double, floorRise: Double, floorWarm: Double

    // filters (Double state: the low band's poles are close to 1)
    private let dcR: Double
    private var dcX1 = 0.0, dcY1 = 0.0
    private var lowF: Biquad, highF: Biquad

    // ring buffers of the filtered signals, and of the hop levels (mean square, linear)
    private var ringHP: [Float], ringLow: [Float], ringHigh: [Float]
    private let ringMask: Int64
    private var hopMS: [Double]
    private let hopMask: Int64
    private var hopIndex: Int64 = 0
    private var hopEnergy = 0.0
    private var hopFill = 0

    // events
    private struct Pending { var triggerHop: Int64; var endSample: Int64; var floorDB: Double }
    private var pending: Pending?
    private var lastTriggerHop: Int64 = .min / 2
    private var lastOnsetSample: Int64 = 0

    // the host clock: sample `anchorIndex` was at host time `anchorHost`
    private var anchorIndex: Int64 = 0
    private var anchorHost = 0.0

    // own sounds: host-time windows
    private var ownWindows: [(from: Double, to: Double)] = []

    public init(sampleRate: Double, tuning: Tuning = .init()) {
        precondition(sampleRate > 0, "sample rate must be positive")
        self.sampleRate = sampleRate
        self.tuning = tuning
        hop = max(8, Int((tuning.hopMs * sampleRate / 1000).rounded()))
        let hopSeconds = Double(hop) / sampleRate
        preHops = max(1, Int((tuning.riseLookbackMs / 1000 / hopSeconds).rounded()))
        envelopeHops = Int64(max(1, (tuning.envelopeMs / 1000 / hopSeconds).rounded()))
        refractoryHops = Int64(max(1, (tuning.refractoryMs / 1000 / hopSeconds).rounded(.up)))
        analysisSamples = Int64(max(Double(hop), (tuning.analysisMs / 1000 * sampleRate).rounded()))
        warmupSamples = Int64(tuning.warmupSeconds * sampleRate)
        floorFall = 1 - exp(-hopSeconds / max(tuning.floorFallSeconds, 1e-3))
        floorRise = 1 - exp(-hopSeconds / max(tuning.floorRiseSeconds, 1e-3))
        floorWarm = 1 - exp(-hopSeconds / 0.03)
        dcR = exp(-2 * .pi * tuning.dcCutoffHz / sampleRate)
        lowF = Biquad.lowPass(tuning.lowBandHz, sampleRate: sampleRate)
        highF = Biquad.highPass(tuning.highBandHz, sampleRate: sampleRate)
        let ringSize = Self.powerOfTwo(atLeast: Int(analysisSamples) + 6 * hop + 8)
        ringHP = [Float](repeating: 0, count: ringSize)
        ringLow = ringHP
        ringHigh = ringHP
        ringMask = Int64(ringSize - 1)
        let hopRing = Self.powerOfTwo(atLeast: Int(analysisSamples) / hop + preHops + Int(envelopeHops) + 16)
        hopMS = [Double](repeating: 0, count: hopRing)
        hopMask = Int64(hopRing - 1)
        ownWindows.reserveCapacity(16)
    }

    /// Feeds mono samples; `hostTime` is the host-clock second of the first one. Returns the onsets that were
    /// finished in this chunk (each `analysisMs` after it began), in order. Chunks of any length.
    public mutating func process(_ samples: UnsafeBufferPointer<Float>, hostTime: Double) -> [SoundOnset] {
        anchorIndex = samplesProcessed
        anchorHost = hostTime
        var out: [SoundOnset] = []
        let mask = ringMask
        for i in 0..<samples.count {
            let x = Double(samples[i])
            let hp = x - dcX1 + dcR * dcY1
            dcX1 = x; dcY1 = hp
            let low = lowF.run(hp), high = highF.run(hp)
            let j = Int(samplesProcessed & mask)
            ringHP[j] = Float(hp); ringLow[j] = Float(low); ringHigh[j] = Float(high)
            hopEnergy += hp * hp
            hopFill += 1
            samplesProcessed += 1
            if hopFill == hop { endHop(&out) }
            if let p = pending, samplesProcessed >= p.endSample { finish(endingAt: p.endSample, truncated: false, &out) }
        }
        if ownWindows.count > 0 {
            let now = time(of: samplesProcessed)
            ownWindows.removeAll { $0.to + tuning.ownSoundMarginSeconds + 1 < now }
        }
        return out
    }

    /// Host times between which the app's own feedback sound will be in the air: onsets inside (with
    /// `ownSoundMarginSeconds` on both sides) get confidence 0, and the floor does not learn from it.
    public mutating func expectOwnSound(from: Double, to: Double) {
        guard to >= from else { return }
        if ownWindows.count >= 64 { ownWindows.removeFirst() }
        ownWindows.append((from, to))
    }

    /// True when `time` (host clock) falls in an own-sound window, margins included.
    public func isMuted(at time: Double) -> Bool {
        let m = tuning.ownSoundMarginSeconds
        for w in ownWindows where time >= w.from - m && time <= w.to + m { return true }
        return false
    }

    // MARK: -

    private func time(of sample: Int64) -> Double { anchorHost + Double(sample - anchorIndex) / sampleRate }

    private static func level(_ ms: Double) -> Double { 10 * log10(max(ms, 1e-14)) }

    private mutating func endHop(_ out: inout [SoundOnset]) {
        let ms = hopEnergy / Double(hop)
        hopEnergy = 0; hopFill = 0
        let k = hopIndex
        hopIndex += 1
        let L = Self.level(ms)
        var pre = 0.0
        var counted = 0
        for m in 1...preHops where k - Int64(m) >= 0 {
            pre += hopMS[Int((k - Int64(m)) & hopMask)]
            counted += 1
        }
        hopMS[Int(k & hopMask)] = ms
        if samplesProcessed <= warmupSamples || counted < preHops {
            noiseFloorDB = k == 0 ? L : noiseFloorDB + (L - noiseFloorDB) * floorWarm
            return
        }
        let preL = Self.level(pre / Double(counted))
        if k - lastTriggerHop >= refractoryHops, L - noiseFloorDB >= tuning.thresholdDB, L - preL >= tuning.riseDB {
            if let p = pending { finish(endingAt: min(p.endSample, k * Int64(hop)), truncated: true, &out) }
            lastTriggerHop = k
            pending = Pending(triggerHop: k, endSample: k * Int64(hop) + analysisSamples, floorDB: noiseFloorDB)
            return
        }
        guard pending == nil, !isMuted(at: time(of: k * Int64(hop))) else { return }
        noiseFloorDB += (L - noiseFloorDB) * (L < noiseFloorDB ? floorFall : floorRise)
    }

    private mutating func finish(endingAt endSample: Int64, truncated: Bool, _ out: inout [SoundOnset]) {
        guard let p = pending else { return }
        pending = nil
        let H = Int64(hop)
        let oldest = samplesProcessed - ringMask        // the oldest sample still in the ring
        let trigStart = p.triggerHop * H
        let searchLo = max(trigStart - 2 * H, lastOnsetSample + 1, oldest + 1, 1)
        let end = max(min(endSample, samplesProcessed), trigStart + H)
        let peakHi = min(end, trigStart + H + Int64(0.005 * sampleRate))

        // the first sample of the transient
        var peak: Float = 0
        var s = searchLo
        while s < peakHi { peak = max(peak, abs(ringHP[Int(s & ringMask)])); s += 1 }
        let noiseAmp = Float(sqrt(pow(10, p.floorDB / 10)))
        let thr = max(Float(tuning.onsetNoiseFactor) * noiseAmp, Float(tuning.onsetPeakFraction) * peak)
        var onset = trigStart
        s = searchLo
        while s < peakHi { if abs(ringHP[Int(s & ringMask)]) >= thr { onset = s; break }; s += 1 }
        lastOnsetSample = onset

        // band energies and the centroid over [onset, end)
        var eT = 0.0, eL = 0.0, eH = 0.0, eD = 0.0
        s = onset
        var prev = Double(ringHP[Int((s - 1) & ringMask)])
        while s < end {
            let j = Int(s & ringMask)
            let x = Double(ringHP[j]), l = Double(ringLow[j]), h = Double(ringHigh[j])
            eT += x * x; eL += l * l; eH += h * h
            eD += (x - prev) * (x - prev)
            prev = x
            s += 1
        }
        let lowRatio = eT > 0 ? min(1, eL / eT) : 0
        let highRatio = eT > 0 ? min(1, eH / eT) : 0
        // the first difference has |H(f)| = 2 sin(pi f / fs): invert it exactly
        let r = eT > 0 ? min(1, sqrt(eD / eT) / 2) : 0
        let centroid = sampleRate / .pi * asin(r)

        // the envelope in hops: rise, decay, tail
        let firstHop = max(onset / H, hopIndex - hopMask + envelopeHops)
        let lastHop = max(firstHop, min(hopIndex - 1, (end - 1) / H))
        var peakHop = firstHop, peakEnv = 0.0, peakMS = 0.0
        var h = firstHop
        while h <= lastHop {
            peakMS = max(peakMS, hopMS[Int(h & hopMask)])
            let e = envelope(h, upTo: lastHop)
            if e > peakEnv { peakEnv = e; peakHop = h }
            h += 1
        }
        let peakL = Self.level(peakMS), peakEnvL = Self.level(peakEnv)
        let hopSeconds = Double(hop) / sampleRate
        let riseMs = max(0, (Double(peakHop * H + H / 2 - onset)) / sampleRate * 1000)
        var decayHops = lastHop - peakHop + 1
        h = peakHop + 1
        while h <= lastHop {
            if Self.level(envelope(h, upTo: lastHop)) <= max(peakEnvL - tuning.decayDropDB, p.floorDB + tuning.decayFloorMarginDB) { decayHops = h - peakHop; break }
            h += 1
        }
        let decayMs = Double(decayHops) * hopSeconds * 1000
        let tailHops = max(Int64(1), min(Int64((0.005 / hopSeconds).rounded()), lastHop - peakHop))
        var tail = 0.0
        h = lastHop - tailHops + 1
        while h <= lastHop { tail += hopMS[Int(h & hopMask)]; h += 1 }
        let tailDrop = lastHop > peakHop ? peakEnvL - Self.level(tail / Double(tailHops)) : 0
        let strength = peakL - p.floorDB

        // what it was
        var verdict = Verdict.impact
        if riseMs > tuning.maxRiseMs { verdict = .slowRise }
        else if !truncated && tailDrop < tuning.minTailDropDB { verdict = .sustained }
        else if centroid > tuning.maxImpactCentroidHz { verdict = .tooBright }
        var kind = SoundOnset.Kind.other
        var confidence = tuning.otherConfidence
        if verdict == .impact {
            let votes = (lowRatio >= tuning.knockMinLowRatio ? 1 : 0) + (decayMs >= tuning.knockMinDecayMs ? 1 : 0)
                + (centroid <= tuning.knockMaxCentroidHz ? 1 : 0)
            kind = votes >= 2 ? .knock : .tap
            let agreeing = kind == .knock ? votes : 3 - votes
            let margin = agreeing == 3 ? 1.0 : 0.6
            let impulse = truncated ? 1 : Self.clamp01((tailDrop - tuning.minTailDropDB) / 10 + 0.5)
            let loud = Self.clamp01((strength - tuning.thresholdDB) / 12 + 0.5)
            confidence = margin * (0.5 + 0.5 * min(impulse, loud))
        }
        let t = time(of: onset)
        let own = isMuted(at: t)
        if own { confidence = 0 }
        let f = Features(time: t, sampleIndex: onset, strengthDB: strength, floorDB: p.floorDB, riseMs: riseMs, decayMs: decayMs,
                         tailDropDB: tailDrop, lowRatio: lowRatio, highRatio: highRatio, centroidHz: centroid,
                         windowMs: Double(end - onset) / sampleRate * 1000, truncated: truncated, verdict: verdict, kind: kind,
                         confidence: confidence, ownSound: own)
        lastFeatures = f
        onFeatures?(f)
        out.append(SoundOnset(time: t, kind: kind, strength: strength, confidence: confidence))
    }

    /// Mean square of the hops centred on `h`, `envelopeHops` wide, not reaching past `last`.
    private func envelope(_ h: Int64, upTo last: Int64) -> Double {
        let lo = h - envelopeHops / 2, hi = min(last, lo + envelopeHops - 1)
        var sum = 0.0
        var k = lo
        while k <= hi { sum += hopMS[Int(k & hopMask)]; k += 1 }
        return sum / Double(max(1, hi - lo + 1))
    }

    private static func clamp01(_ v: Double) -> Double { min(1, max(0, v)) }

    private static func powerOfTwo(atLeast n: Int) -> Int {
        var p = 1
        while p < n { p <<= 1 }
        return p
    }

    /// Second-order section, transposed direct form II (RBJ cookbook coefficients, Q = 1/sqrt 2).
    private struct Biquad {
        var b0, b1, b2, a1, a2: Double
        var z1 = 0.0, z2 = 0.0

        mutating func run(_ x: Double) -> Double {
            let y = b0 * x + z1
            z1 = b1 * x - a1 * y + z2
            z2 = b2 * x - a2 * y
            return y
        }

        static func lowPass(_ f: Double, sampleRate: Double) -> Biquad {
            let (c, a) = Self.shape(f, sampleRate)
            return Biquad(b0: (1 - c) / 2 / (1 + a), b1: (1 - c) / (1 + a), b2: (1 - c) / 2 / (1 + a), a1: -2 * c / (1 + a), a2: (1 - a) / (1 + a))
        }

        static func highPass(_ f: Double, sampleRate: Double) -> Biquad {
            let (c, a) = Self.shape(f, sampleRate)
            return Biquad(b0: (1 + c) / 2 / (1 + a), b1: -(1 + c) / (1 + a), b2: (1 + c) / 2 / (1 + a), a1: -2 * c / (1 + a), a2: (1 - a) / (1 + a))
        }

        private static func shape(_ f: Double, _ sampleRate: Double) -> (Double, Double) {
            let w = 2 * Double.pi * min(f, sampleRate * 0.45) / sampleRate
            return (cos(w), sin(w) / (2 * 0.5.squareRoot()))     // alpha = sin w / 2Q
        }
    }
}
