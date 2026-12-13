import AudioToolbox
import Foundation

/// Offline checks of `SoundMixer` and `InstrumentSynth` (no audio device). Each entry has "pass".
enum SoundChecks {
    /// A mixer rendered offline into one mono buffer, on a simulated host clock.
    final class Harness {
        let mixer: SoundMixer
        let sampleRate: Double
        private let abl: UnsafeMutableAudioBufferListPointer
        private let data: UnsafeMutablePointer<Float>
        private(set) var clock: UInt64 = HostClock.now()
        var silence = ObjCBool(false)
        /// Callbacks that said silent although their buffer held a non-zero sample.
        private(set) var silenceViolations = 0

        init(sampleRate: Double, capacity: Int = 4096) {
            self.sampleRate = sampleRate
            mixer = SoundMixer(sampleRate: sampleRate, buffers: SoundEffect.allCases.map { SoundSynth.render($0, sampleRate: sampleRate) })
            abl = AudioBufferList.allocate(maximumBuffers: 1)
            data = .allocate(capacity: capacity)
            data.initialize(repeating: 0, count: capacity)
            abl[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(capacity * 4), mData: data)
        }
        deinit { data.deallocate(); abl.unsafeMutablePointer.deallocate() }

        /// One callback of `n` frames at the simulated clock (which then advances by n frames).
        @discardableResult
        func render(_ n: Int) -> [Float] {
            abl[0].mDataByteSize = UInt32(n * 4)
            silence = ObjCBool(false)
            mixer.render(frames: n, abl: abl.unsafeMutablePointer, isSilence: &silence, now: clock)
            clock &+= HostClock.ticks(Double(n) / sampleRate)
            let b = Array(UnsafeBufferPointer(start: data, count: n))
            if silence.boolValue && b.contains(where: { $0 != 0 }) { silenceViolations += 1 }
            return b
        }
        func advance(seconds: Double) { clock &+= HostClock.ticks(seconds) }
    }

    static let impact = SoundEffect.allCases.firstIndex(of: .impact)!
    static let tick = SoundEffect.allCases.firstIndex(of: .tick)!

    static func round(_ x: Double, _ digits: Double = 1e6) -> Double { (x * digits).rounded() / digits }
    static func rms(_ b: ArraySlice<Float>) -> Double { b.isEmpty ? 0 : (b.reduce(0.0) { $0 + Double($1 * $1) } / Double(b.count)).squareRoot() }
    static func peak(_ b: ArraySlice<Float>) -> Float { b.reduce(0) { max($0, $1.isFinite ? abs($1) : .infinity) } }

    static func run(sampleRate sr: Double) -> [String: Any] {
        ["mixer": basic(sr), "ceiling": ceiling(sr), "mute": mute(sr), "outputRestart": restart(sr)]
    }

    /// Three overlapping triggers produce sound and are counted as started; a full queue refuses rather than drops.
    static func basic(_ sr: Double) -> [String: Any] {
        let h = Harness(sampleRate: sr)
        var acceptedAll = true
        for k in 0..<3 { acceptedAll = h.mixer.trigger(effect: tick, gain: 1, rate: 1 + Float(k) * 0.02, stamp: h.clock) == .accepted && acceptedAll }
        let p = peak(h.render(512)[...])
        var full = 0
        for _ in 0..<(SoundMixer.maxPending + 5) where h.mixer.trigger(effect: tick, gain: 1, rate: 1, stamp: h.clock) == .full { full += 1 }
        let ok = acceptedAll && h.mixer.renderedCount == 3 && p > 0.05 && full == 5
        return ["pass": ok, "startedVoices": h.mixer.renderedCount, "peak": round(Double(p), 1000), "refusedWhenFull": full]
    }

    /// The worst case: both voices at full gain, plucks restarted all the time, the effects queue refilled with
    /// impacts at gain 1.5 every callback, NaN injected into the synth and into an effect voice. Every sample must be
    /// finite and at most `SoundMixer.ceiling`, and sound must come back after each NaN.
    static func ceiling(_ sr: Double) -> [String: Any] {
        let h = Harness(sampleRate: sr)
        let synth = InstrumentSynth(sampleRate: sr)
        synth.setTimbre(.reed)
        h.mixer.attachInstrument(synth)
        var all: [Float] = []
        let callbacks = Int(1.5 * sr / 128)
        for k in 0..<callbacks {
            var t = InstrumentSynth.VoiceTarget(); t.gain = 1; t.brightness = 1
            t.freq = 220; synth.setVoice(0, t, stamp: h.clock)
            t.freq = 330; synth.setVoice(1, t, stamp: h.clock)
            if k % 6 == 0 { for j in 0..<4 { synth.pluck(freq: 196 * Double(j + 1), gain: 1, id: Int32(k), stamp: h.clock) } }
            if k == callbacks / 4 { synth.debugInjectNaN() }
            while h.mixer.trigger(effect: impact, gain: 1.5, rate: 1, stamp: h.clock) == .accepted {}
            if k == callbacks / 2 { h.mixer.debugInjectNaN() }
            all += h.render(128)
        }
        let p = peak(all[...]), nonFinite = all.filter { !$0.isFinite }.count, end = rms(all[(all.count - Int(0.3 * sr))...])
        let ok = p <= SoundMixer.ceiling && nonFinite == 0 && end > 0.05
        return ["pass": ok, "ceiling": Double(SoundMixer.ceiling), "peak": round(Double(p)), "nonFiniteSamples": nonFinite,
                "rmsLast300ms": round(end, 1000)]
    }

    /// A voice and plucks sounding; mute: the output fades (no hard cut) and is exact zeros once the fade is done,
    /// triggers are refused; unmute: the driven voice comes back.
    static func mute(_ sr: Double) -> [String: Any] {
        let h = Harness(sampleRate: sr)
        let synth = InstrumentSynth(sampleRate: sr)
        h.mixer.attachInstrument(synth)
        var t = InstrumentSynth.VoiceTarget(); t.gain = 0.4; t.freq = 330
        synth.pluck(freq: 1046.5, gain: 0.25, id: 1, stamp: h.clock)
        func drive(_ seconds: Double) -> [Float] {
            var b: [Float] = []
            for _ in 0..<Int(seconds * sr / 128) { synth.setVoice(0, t, stamp: h.clock); b += h.render(128) }
            return b
        }
        let before = drive(0.05)
        h.mixer.setMuted(true)
        let refused = h.mixer.trigger(effect: impact, gain: 1, rate: 1, stamp: h.clock) == .refused
        let muted = drive(0.1)
        let fadeN = Int(SoundMixer.muteFade * sr) / 128 * 128 + 128
        h.mixer.setMuted(false)
        let back = drive(0.15)
        let fades = peak(muted[0..<64]) > 0.01
        let ok = rms(before[...]) > 0.01 && refused && fades && peak(muted[fadeN...]) == 0 && rms(back[Int(0.05 * sr)...]) > 0.01
            && h.silenceViolations == 0
        return ["pass": ok, "refusedWhileMuted": refused, "soundAtStartOfFade": fades, "peakAfterFade": Double(peak(muted[fadeN...])),
                "rmsAfterUnmute": round(rms(back[Int(0.05 * sr)...]), 1000), "muteFadeMs": SoundMixer.muteFade * 1000]
    }

    /// The output restarts (50 ms down) with a voice, plucks and effects sounding and an unread update queued: when
    /// rendering resumes nothing old sounds (exact zeros); a fresh voice update sounds.
    static func restart(_ sr: Double) -> [String: Any] {
        let h = Harness(sampleRate: sr)
        let synth = InstrumentSynth(sampleRate: sr)
        h.mixer.attachInstrument(synth)
        var t = InstrumentSynth.VoiceTarget(); t.gain = 0.55; t.freq = 330
        for j in 0..<3 { synth.pluck(freq: 262 * Double(j + 1), gain: 0.7, id: 1, stamp: h.clock) }
        for _ in 0..<5 { _ = h.mixer.trigger(effect: impact, gain: 1, rate: 1, stamp: h.clock) }
        var before: [Float] = []
        for _ in 0..<10 { synth.setVoice(0, t, stamp: h.clock); before += h.render(128) }
        synth.setVoice(0, t, stamp: h.clock)              // never read before the output stops
        h.mixer.outputDown(); h.advance(seconds: 0.05); h.mixer.outputUp()
        var after: [Float] = [], again: [Float] = []
        for _ in 0..<Int(0.2 * sr / 128) { after += h.render(128) }
        for _ in 0..<Int(0.1 * sr / 128) { synth.setVoice(0, t, stamp: h.clock); again += h.render(128) }
        let ok = rms(before[...]) > 0.01 && peak(after[...]) == 0 && rms(again[Int(0.05 * sr)...]) > 0.01
        return ["pass": ok, "rmsBefore": round(rms(before[...]), 1000), "peakAfterRestart": Double(peak(after[...])),
                "rmsAfterFreshUpdate": round(rms(again[Int(0.05 * sr)...]), 1000)]
    }
}
