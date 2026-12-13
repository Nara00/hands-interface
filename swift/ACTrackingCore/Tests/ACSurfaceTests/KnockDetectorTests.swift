// KnockDetector on SYNTHETIC signals generated here: a decaying low thump with a click for a knock, a short bright
// tick for a tap, band-limited noise for the room, amplitude-modulated noise for speech, steady chords for music,
// very short bright clicks for a keyboard. These prove the plumbing (timing, one onset per impact, the floor,
// chunk independence, own-sound windows, the classifier's wiring). They say NOTHING about accuracy on a real desk:
// no recording of a real desk was available when they were written. Nothing here touches a microphone or a speaker.
import Foundation
import XCTest
@testable import ACSurface

private struct Rng {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func uniform() -> Double { Double(next() >> 11) / Double(1 << 53) }
    mutating func gauss() -> Double { sqrt(-2 * log(max(uniform(), 1e-300))) * cos(2 * .pi * uniform()) }
}

private enum Synth {
    /// One-pole low-pass and high-pass, in place.
    static func lowPass(_ x: inout [Double], _ f: Double, _ fs: Double) {
        let a = exp(-2 * .pi * f / fs); var y = 0.0
        for i in x.indices { y = (1 - a) * x[i] + a * y; x[i] = y }
    }
    static func highPass(_ x: inout [Double], _ f: Double, _ fs: Double) {
        let a = exp(-2 * .pi * f / fs); var y = 0.0, p = 0.0
        for i in x.indices { y = a * (y + x[i] - p); p = x[i]; x[i] = y }
    }
    static func rms(_ x: [Double]) -> Double { sqrt(x.reduce(0) { $0 + $1 * $1 } / Double(max(1, x.count))) }

    /// Band-limited Gaussian noise (two poles each side) at `db` dBFS RMS.
    static func noise(seconds: Double, db: Double, lo: Double = 100, hi: Double = 5000, fs: Double, seed: UInt64) -> [Float] {
        var r = Rng(state: seed)
        var x = (0..<Int(seconds * fs)).map { _ in r.gauss() }
        highPass(&x, lo, fs); highPass(&x, lo, fs); lowPass(&x, hi, fs); lowPass(&x, hi, fs)
        let g = pow(10, db / 20) / max(rms(x), 1e-12)
        return x.map { Float($0 * g) }
    }

    static func decaying(_ f: Double, tau: Double, amp: Double, seconds: Double, fs: Double) -> [Double] {
        (0..<Int(seconds * fs)).map { i in let t = Double(i) / fs; return amp * sin(2 * .pi * f * t) * exp(-t / tau) }
    }
    static func sum(_ parts: [Double]...) -> [Float] {
        let n = parts.map(\.count).max() ?? 0
        return (0..<n).map { i in Float(parts.reduce(0) { $0 + (i < $1.count ? $1[i] : 0) }) }
    }

    /// Knuckle: a 160 Hz thud (amplitude time constant `ring`), a 600 Hz desk mode, a short 3 kHz click.
    static func knock(amp: Double, ring: Double = 0.015, fs: Double) -> [Float] {
        let len = max(0.15, ring * 10)
        return sum(decaying(160, tau: ring, amp: amp, seconds: len, fs: fs),
                   decaying(600, tau: 0.010, amp: 0.4 * amp, seconds: len, fs: fs),
                   decaying(3000, tau: 0.0004, amp: 0.5 * amp, seconds: 0.01, fs: fs))
    }
    /// Fingertip pad: a 1.8 kHz tick that dies in a few milliseconds, a little 400 Hz.
    static func tap(amp: Double, fs: Double) -> [Float] {
        sum(decaying(1800, tau: 0.0025, amp: amp, seconds: 0.04, fs: fs),
            decaying(400, tau: 0.004, amp: 0.3 * amp, seconds: 0.04, fs: fs))
    }
    /// A key: half a millisecond of differenced noise and a 6 kHz plastic ring of a millisecond.
    static func keyClick(amp: Double, fs: Double, seed: UInt64) -> [Float] {
        var r = Rng(state: seed)
        let n = Int(0.0005 * fs)
        var burst = (0..<(n + 1)).map { _ in r.gauss() }
        burst = (0..<n).map { amp * 0.5 * (burst[$0 + 1] - burst[$0]) }
        return sum(burst, decaying(6000, tau: 0.0008, amp: 0.6 * amp, seconds: 0.01, fs: fs))
    }
    /// Speech stand-in: 300-3000 Hz noise in syllables of 180 ms (raised-cosine swell), 4 a second, uneven loudness.
    static func speech(seconds: Double, db: Double, fs: Double, seed: UInt64) -> [Float] {
        let carrier = noise(seconds: seconds, db: db, lo: 300, hi: 3000, fs: fs, seed: seed)
        var r = Rng(state: seed ^ 0xABCD)
        var loud: [Double] = []
        return carrier.enumerated().map { i, c in
            let t = Double(i) / fs
            let syl = Int(t / 0.25), inSyl = t - Double(syl) * 0.25
            while loud.count <= syl { loud.append(0.5 + 0.5 * r.uniform()) }
            let e = inSyl < 0.18 ? pow(sin(.pi * inSyl / 0.18), 2) : 0
            return c * Float(e * loud[syl] * 1.6)
        }
    }
    /// Music stand-in: two triads alternating every 0.5 s, 15 ms attack, held, 20 ms release.
    static func music(seconds: Double, amp: Double, fs: Double) -> [Float] {
        let chords: [[Double]] = [[220, 277.18, 329.63], [196, 246.94, 293.66]]
        return (0..<Int(seconds * fs)).map { i in
            let t = Double(i) / fs
            let k = Int(t / 0.5), inNote = t - Double(k) * 0.5
            let env = min(1, inNote / 0.015, max(0, (0.5 - inNote) / 0.02))
            return Float(chords[k % 2].reduce(0) { $0 + amp * env * sin(2 * .pi * $1 * t) })
        }
    }
    static func add(_ event: [Float], into x: inout [Float], atSample s: Int) {
        for (i, v) in event.enumerated() where s + i < x.count { x[s + i] += v }
    }
}

final class KnockDetectorTests: XCTestCase {
    let fs = 48_000.0
    let t0 = 1000.0     // host time of the first sample

    private func run(_ x: [Float], fs: Double = 48_000, chunk: Int = 512, sizes: [Int]? = nil,
                     prepare: (inout KnockDetector) -> Void = { _ in }) -> (onsets: [SoundOnset], features: [KnockDetector.Features], detector: KnockDetector) {
        var d = KnockDetector(sampleRate: fs)
        var features: [KnockDetector.Features] = []
        let box = FeatureBox()
        d.onFeatures = { box.all.append($0) }
        prepare(&d)
        var onsets: [SoundOnset] = []
        var at = 0, k = 0
        x.withUnsafeBufferPointer { all in
            while at < all.count {
                let n = min(sizes.map { $0[k % $0.count] } ?? chunk, all.count - at)
                let part = UnsafeBufferPointer(rebasing: all[at..<(at + n)])
                onsets += d.process(part, hostTime: t0 + Double(at) / fs)
                at += n; k += 1
            }
        }
        features = box.all
        return (onsets, features, d)
    }
    private final class FeatureBox { var all: [KnockDetector.Features] = [] }

    private func time(_ sample: Int, fs: Double = 48_000) -> Double { t0 + Double(sample) / fs }

    // MARK: timing

    func testKnockAndTapOnsetTimesWithin3ms() {
        var x = Synth.noise(seconds: 3, db: -55, fs: fs, seed: 1)
        let knocks = [28_800, 54_577, 91_790], taps = [70_003, 120_011]
        for s in knocks { Synth.add(Synth.knock(amp: 0.3, fs: fs), into: &x, atSample: s) }
        for s in taps { Synth.add(Synth.tap(amp: 0.05, fs: fs), into: &x, atSample: s) }
        let r = run(x)
        let truth = (knocks + taps).sorted()
        XCTAssertEqual(r.onsets.count, truth.count, "\(r.onsets)")
        guard r.onsets.count == truth.count else { return }
        var worst = 0.0
        for (o, s) in zip(r.onsets, truth) {
            let err = o.time - time(s)
            worst = max(worst, abs(err))
            XCTAssertEqual(o.time, time(s), accuracy: 0.003)
        }
        print(String(format: "KnockDetector timing: worst onset error %.3f ms over %d impacts", worst * 1000, truth.count))
    }

    func testOtherSampleRatesKeepTheTiming() {
        for rate in [44_100.0, 16_000.0] {
            var x = Synth.noise(seconds: 2, db: -55, hi: min(5000, rate * 0.4), fs: rate, seed: 7)
            let s1 = Int(0.7 * rate) + 13, s2 = Int(1.3 * rate) + 5
            Synth.add(Synth.knock(amp: 0.3, fs: rate), into: &x, atSample: s1)
            Synth.add(Synth.tap(amp: 0.05, fs: rate), into: &x, atSample: s2)
            let r = run(x, fs: rate, chunk: 300)
            XCTAssertEqual(r.onsets.count, 2, "at \(rate) Hz: \(r.onsets)")
            guard r.onsets.count == 2 else { continue }
            XCTAssertEqual(r.onsets[0].time, time(s1, fs: rate), accuracy: 0.003)
            XCTAssertEqual(r.onsets[1].time, time(s2, fs: rate), accuracy: 0.003)
        }
    }

    // MARK: one onset per impact

    func testOneOnsetPerImpactEvenWithALongRing() {
        var x = Synth.noise(seconds: 5, db: -55, fs: fs, seed: 2)
        // ten knocks 0.4 s apart, the desk ringing for ages (amplitude time constant 60 ms: 0.6 s to fade 40 dB)
        for i in 0..<10 { Synth.add(Synth.knock(amp: 0.4, ring: 0.06, fs: fs), into: &x, atSample: 24_000 + i * 19_200) }
        let r = run(x)
        XCTAssertEqual(r.onsets.count, 10, "\(r.onsets.map { ($0.time - self.t0, $0.kind) })")
    }

    func testDoubleKnock120msApartIsTwoOnsets() {
        var x = Synth.noise(seconds: 2, db: -55, fs: fs, seed: 3)
        let a = 30_000, b = 30_000 + Int(0.120 * fs)
        Synth.add(Synth.knock(amp: 0.3, fs: fs), into: &x, atSample: a)
        Synth.add(Synth.knock(amp: 0.3, fs: fs), into: &x, atSample: b)
        // and a double tap, same spacing
        let c = 72_000, d = 72_000 + Int(0.120 * fs)
        Synth.add(Synth.tap(amp: 0.05, fs: fs), into: &x, atSample: c)
        Synth.add(Synth.tap(amp: 0.05, fs: fs), into: &x, atSample: d)
        let r = run(x)
        XCTAssertEqual(r.onsets.count, 4, "\(r.onsets)")
        guard r.onsets.count == 4 else { return }
        for (o, s) in zip(r.onsets, [a, b, c, d]) { XCTAssertEqual(o.time, time(s), accuracy: 0.003) }
        XCTAssertEqual(r.onsets.map(\.kind), [.knock, .knock, .tap, .tap])
    }

    // MARK: the floor

    func testNothingInTenSecondsOfSteadyNoise() {
        for (db, seed) in [(-60.0, UInt64(4)), (-30.0, UInt64(5))] {
            let r = run(Synth.noise(seconds: 10, db: db, fs: fs, seed: seed))
            XCTAssertEqual(r.onsets.count, 0, "noise at \(db) dBFS: \(r.onsets)")
        }
    }

    func testFloorFollowsRisingNoise() {
        // -60 dBFS for 1 s, a ramp up to -35 over 2 s, then held for 3 s: no onset anywhere
        let quiet = Synth.noise(seconds: 6, db: -60, fs: fs, seed: 6)
        var x = quiet
        for i in x.indices {
            let t = Double(i) / fs
            let db = t < 1 ? 0 : min(25, (t - 1) / 2 * 25)
            x[i] *= Float(pow(10, db / 20))
        }
        let before = run(Array(x.prefix(Int(0.9 * fs)))).detector.noiseFloorDB
        let r = run(x)
        XCTAssertEqual(r.onsets.count, 0, "\(r.onsets)")
        let rose = r.detector.noiseFloorDB - before
        print(String(format: "KnockDetector floor: %.1f dB before the ramp, %.1f dB after (+%.1f; the noise rose 25 dB)",
                     before, r.detector.noiseFloorDB, rose))
        XCTAssertEqual(rose, 25, accuracy: 3)
        // after it: a tap that stood 25 dB over the old floor is now lost in the noise; a loud knock is still heard,
        // with its strength counted from the new floor
        var y = x
        let tapAt = Int(5.0 * fs), knockAt = Int(5.5 * fs)
        let tapAmp = 0.05 * pow(10, -16.0 / 20)       // ~25 dB over -60 dBFS noise, about 0 dB over -35
        Synth.add(Synth.tap(amp: tapAmp, fs: fs), into: &y, atSample: tapAt)
        Synth.add(Synth.knock(amp: 0.3, fs: fs), into: &y, atSample: knockAt)
        let q = run(Array(y.prefix(tapAt + Int(0.2 * fs))))
        XCTAssertEqual(q.onsets.count, 0, "the faint tap should be under the risen floor: \(q.onsets)")
        let quietTap = run({ var z = quiet; Synth.add(Synth.tap(amp: tapAmp, fs: fs), into: &z, atSample: Int(0.6 * fs)); return Array(z.prefix(Int(0.9 * fs))) }())
        XCTAssertEqual(quietTap.onsets.count, 1, "the same tap over the quiet room should be heard")
        let k = run(y)
        XCTAssertEqual(k.onsets.count, 1, "\(k.onsets)")
        if let o = k.onsets.first {
            XCTAssertEqual(o.time, time(knockAt), accuracy: 0.003)
            XCTAssertLessThan(o.strength, 40, "strength should be counted from the risen floor")
            XCTAssertGreaterThan(o.strength, 15)
        }
    }

    // MARK: own sounds

    func testOwnSoundWindowGetsConfidenceZero() {
        var x = Synth.noise(seconds: 3, db: -55, fs: fs, seed: 8)
        let beepAt = Int(0.8 * fs), knockInside = Int(0.85 * fs), knockOutside = Int(2.0 * fs)
        // the app's own sound: a 1 kHz beep, 120 ms, with a 1 ms attack (an impact by every measure we take)
        let beep = (0..<Int(0.12 * fs)).map { i -> Float in
            let t = Double(i) / fs
            return Float(0.2 * min(1, t / 0.001) * exp(-t / 0.02) * sin(2 * .pi * 1000 * t))
        }
        Synth.add(beep, into: &x, atSample: beepAt)
        Synth.add(Synth.knock(amp: 0.3, fs: fs), into: &x, atSample: knockInside)
        Synth.add(Synth.knock(amp: 0.3, fs: fs), into: &x, atSample: knockOutside)
        let r = run(x) { $0.expectOwnSound(from: self.time(beepAt), to: self.time(beepAt) + 0.12) }
        let inside = r.onsets.filter { $0.time < time(knockOutside) - 0.1 }
        let outside = r.onsets.filter { $0.time >= time(knockOutside) - 0.1 }
        XCTAssertFalse(inside.isEmpty, "the beep and the knock inside the window are still reported")
        XCTAssertTrue(inside.allSatisfy { $0.confidence == 0 }, "\(inside)")
        XCTAssertEqual(outside.count, 1)
        XCTAssertGreaterThan(outside.first?.confidence ?? 0, 0.5)
        // the windows themselves (asked of a detector that has not been fed yet: windows long past are pruned)
        var w = KnockDetector(sampleRate: fs)
        w.expectOwnSound(from: time(beepAt), to: time(beepAt) + 0.12)
        XCTAssertTrue(w.isMuted(at: time(beepAt) + 0.05))
        XCTAssertTrue(w.isMuted(at: time(beepAt) + 0.14), "the margin after the window")
        XCTAssertTrue(w.isMuted(at: time(beepAt) - 0.02), "the margin before it")
        XCTAssertFalse(w.isMuted(at: time(knockOutside)))
        XCTAssertTrue(r.features.filter(\.ownSound).count == inside.count)
    }

    // MARK: chunks

    func testSameOnsetsWhateverTheChunkSize() {
        var x = Synth.noise(seconds: 2.5, db: -55, fs: fs, seed: 9)
        for s in [33_600, 72_000, 72_000 + 5_760] { Synth.add(Synth.knock(amp: 0.3, fs: fs), into: &x, atSample: s) }
        for s in [52_801, 100_000] { Synth.add(Synth.tap(amp: 0.05, fs: fs), into: &x, atSample: s) }
        let ref = run(x, chunk: 128).onsets
        XCTAssertEqual(ref.count, 5)
        for other in [run(x, chunk: 512).onsets, run(x, chunk: 4096).onsets, run(x, sizes: [1, 7, 333, 4096, 47]).onsets] {
            XCTAssertEqual(other.count, ref.count)
            for (a, b) in zip(ref, other) {
                XCTAssertEqual(a.time, b.time, accuracy: 1e-9)
                XCTAssertEqual(a.kind, b.kind)
                XCTAssertEqual(a.strength, b.strength, accuracy: 1e-9)
                XCTAssertEqual(a.confidence, b.confidence, accuracy: 1e-9)
            }
        }
    }

    // MARK: what it was (synthetic: proves the plumbing, not real-world accuracy)

    func testSyntheticTapAndKnockToldApart_plumbingOnlyNotRealWorldAccuracy() {
        var x = Synth.noise(seconds: 4, db: -55, fs: fs, seed: 10)
        let knocks = [24_000, 72_000, 120_000], taps = [48_000, 96_000, 144_000]
        for s in knocks { Synth.add(Synth.knock(amp: 0.3, fs: fs), into: &x, atSample: s) }
        for s in taps { Synth.add(Synth.tap(amp: 0.05, fs: fs), into: &x, atSample: s) }
        let r = run(x)
        XCTAssertEqual(r.onsets.map(\.kind), [.knock, .tap, .knock, .tap, .knock, .tap])
        XCTAssertTrue(r.onsets.allSatisfy { $0.confidence >= 0.7 }, "\(r.onsets)")
        for f in r.features {
            print(String(format: "KnockDetector features %@: strength %.1f dB rise %.2f ms decay %.1f ms tail %.1f dB low %.2f high %.2f centroid %.0f Hz conf %.2f",
                         f.kind.rawValue, f.strengthDB, f.riseMs, f.decayMs, f.tailDropDB, f.lowRatio, f.highRatio, f.centroidHz, f.confidence))
        }
        let k = r.features.filter { $0.kind == .knock }, t = r.features.filter { $0.kind == .tap }
        XCTAssertTrue(k.allSatisfy { $0.lowRatio > 0.5 && $0.decayMs > 15 } && t.allSatisfy { $0.lowRatio < 0.2 && $0.decayMs < 10 })
    }

    func testSpeechMusicAndTypingAreNeverTapsOrKnocks() {
        let d = KnockDetector(sampleRate: fs)
        var report: [String] = []
        let cases: [(String, [Float])] = [
            ("speech", { var x = Synth.noise(seconds: 6, db: -60, fs: fs, seed: 11)
                         Synth.add(Synth.speech(seconds: 5, db: -25, fs: fs, seed: 12), into: &x, atSample: Int(0.5 * fs)); return x }()),
            ("music", { var x = Synth.noise(seconds: 6, db: -60, fs: fs, seed: 13)
                        Synth.add(Synth.music(seconds: 5, amp: 0.08, fs: fs), into: &x, atSample: Int(0.5 * fs)); return x }()),
            ("typing", { var x = Synth.noise(seconds: 6, db: -60, fs: fs, seed: 14)
                         var r = Rng(state: 15)
                         var t = 0.5
                         var n = 0
                         while t < 5.5 {     // a key down and its release 80 ms later, about 7 keys a second
                             Synth.add(Synth.keyClick(amp: 0.15, fs: fs, seed: UInt64(100 + n)), into: &x, atSample: Int(t * fs))
                             Synth.add(Synth.keyClick(amp: 0.08, fs: fs, seed: UInt64(5000 + n)), into: &x, atSample: Int((t + 0.08) * fs))
                             t += 0.1 + 0.08 * r.uniform(); n += 1
                         }
                         return x }()),
        ]
        for (name, x) in cases {
            let r = run(x)
            let acted = r.onsets.filter { $0.kind != .other || $0.confidence > d.tuning.otherConfidence }
            XCTAssertEqual(acted.count, 0, "\(name): \(acted)")
            let verdicts = Dictionary(grouping: r.features, by: \.verdict).mapValues(\.count)
            report.append("\(name): \(r.onsets.count) onsets, \(verdicts.map { "\($0.key.rawValue) \($0.value)" }.sorted().joined(separator: ", "))")
        }
        print("KnockDetector rejections: " + report.joined(separator: "; "))
    }

    func testFeaturesAreExposedForTuning() {
        var x = Synth.noise(seconds: 1.2, db: -55, fs: fs, seed: 16)
        Synth.add(Synth.knock(amp: 0.3, fs: fs), into: &x, atSample: 24_000)
        let r = run(x)
        XCTAssertEqual(r.features.count, 1)
        XCTAssertEqual(r.detector.lastFeatures, r.features.first)
        guard let f = r.features.first else { return }
        XCTAssertEqual(f.time, r.onsets.first?.time)
        XCTAssertLessThanOrEqual(abs(f.sampleIndex - 24_000), 144)
        XCTAssertEqual(f.verdict, .impact)
        XCTAssertFalse(f.truncated)
        XCTAssertEqual(f.windowMs, 50, accuracy: 3)
    }

    // MARK: cost

    func testCPUCostPerSecondOfAudio() {
        // 60 s at 48 kHz: noise and a knock or tap every half second, fed 512 samples at a time
        let seconds = 60.0
        var x = Synth.noise(seconds: seconds, db: -55, fs: fs, seed: 17)
        for i in 0..<Int(seconds * 2) - 1 {
            Synth.add(i % 2 == 0 ? Synth.knock(amp: 0.3, fs: fs) : Synth.tap(amp: 0.05, fs: fs), into: &x, atSample: 24_000 + i * 24_000)
        }
        var d = KnockDetector(sampleRate: fs)
        var found = 0
        let start = DispatchTime.now().uptimeNanoseconds
        x.withUnsafeBufferPointer { all in
            var at = 0
            while at < all.count {
                let n = min(512, all.count - at)
                found += d.process(UnsafeBufferPointer(rebasing: all[at..<(at + n)]), hostTime: t0 + Double(at) / fs).count
                at += n
            }
        }
        let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
        #if DEBUG
        let build = "debug"
        #else
        let build = "release"
        #endif
        print(String(format: "KnockDetector CPU (%@ build): %.2f ms per second of 48 kHz audio (%.3f%% of one core), %d onsets",
                     build, ms / seconds, ms / seconds / 10, found))
        XCTAssertEqual(found, Int(seconds * 2) - 1)
        XCTAssertLessThan(ms / seconds, 50, "more than 5% of a core per second of audio")
    }
}
