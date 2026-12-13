import Darwin
import Foundation
import os

/// Timbres of the air instrument. Continuous voices (Theremin): Glass = sine with gentle self phase-modulation,
/// Reed = band-limited saw through a low-pass, Soft = triangle through a low-pass. Plucks (Pluck mode) are
/// Karplus-Strong strings whose excitation and loop filter follow the same three characters.
enum SynthTimbre: Int, CaseIterable {
    case glass, reed, soft
    var title: String { ["Glass", "Reed", "Soft"][rawValue] }
}

/// The host clock (`mach_absolute_time`) in seconds, for stamping control messages that the render thread may
/// discard as stale. Safe on the render thread (no locks, no allocation).
enum HostClock {
    static let secondsPerTick: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return Double(info.numer) / Double(info.denom) * 1e-9
    }()
    @inline(__always) static func now() -> UInt64 { mach_absolute_time() }
    @inline(__always) static func ticks(_ seconds: Double) -> UInt64 { UInt64(max(seconds, 0) / secondsPerTick) }
    @inline(__always) static func age(_ stamp: UInt64, at now: UInt64) -> Double { now > stamp ? Double(now - stamp) * secondsPerTick : 0 }
}

/// The air instrument's synthesizer, rendered inside SoundEngine's render callback (and offline for checks).
///
/// Control: the main thread writes targets (`setVoice`, `pluck`, `killPlucks`) into a lock-guarded block; the render
/// thread copies them with a try-lock at the start of each render cycle (when the lock is busy it keeps the previous
/// targets for that cycle). Every parameter is smoothed per sample: frequency in the log domain, gain with a 2.5 ms
/// attack and a release time set by the caller (normal ~40 ms; `kill` ~1.5 ms, short enough to stop a note without a
/// tail but long enough not to click).
///
/// Safety on the audio clock: a continuous voice's target is a lease. The demo refreshes it on every display frame
/// (assumed 30-120 Hz, so at most ~33 ms apart); when no refresh has arrived for `voiceLease` (150 ms) of rendered
/// samples, the voice fades out with `expiredRelease`, whatever the main thread last asked. A queued pluck older than
/// `pluckMaxAge` when the render thread reaches it is discarded.
///
/// The lease is also dated on the host clock: a target set more than `voiceLease` ago (by the setter's clock) is expired
/// whatever the sample count says, so a target set just before the output stopped cannot sound again after an outage;
/// every output restart (`silenceRenderState`) invalidates the targets until a newer one arrives.
///
/// Render-thread bounds: nothing allocates or frees; at most `maxPluckStartsPerRender` plucks start per device
/// callback, however many chunks the mixer renders it in (the
/// rest wait in the fixed queue); a pluck clears only the part of its delay line it uses; non-finite state is reset
/// (`faults`); filter and limiter states are floored so they never decay into subnormals.
final class InstrumentSynth: @unchecked Sendable {
    static let voices = 2
    static let plucks = 10
    static let pluckBuffer = 4096
    /// Fixed queue sizes (main -> render).
    static let pluckQueueCapacity = 64
    static let killQueueCapacity = 32
    /// Plucks started per render callback at most (each excites up to `pluckBuffer` samples).
    static let maxPluckStartsPerRender = 4
    /// A continuous voice not refreshed for this long (audio clock) fades out.
    static let voiceLease = 0.15
    static let expiredRelease = 0.02
    /// A queued pluck older than this when the render thread reaches it is dropped (output was down or stalled).
    static let pluckMaxAge = 0.08
    /// Instrument bus ceiling (the master ceiling in `SoundMixer` applies on top).
    static let busCeiling: Float = 0.8

    /// One continuous voice, as the main thread wants it.
    struct VoiceTarget {
        var freq: Double = 220
        var gain: Float = 0
        var brightness: Float = 0.3
        /// Glide time constant for frequency changes (s).
        var glide: Double = 0.012
        /// Release time constant (s) used when the gain falls.
        var release: Double = 0.04
    }

    struct PluckRequest { var freq: Double = 0; var gain: Float = 0; var id: Int32 = 0; var stamp: UInt64 = 0; var generation: UInt64 = 0 }

    /// The output generation of the mixer this synth plays through (nil: standalone, generation 0). Every command is
    /// stamped with the generation current when it is made; the render thread accepts only commands of the generation
    /// it renders, so nothing made before an output restart (however short) sounds after it.
    private var generationBox: OutputGeneration?
    /// Main thread (the mixer, on attach).
    func bind(_ g: OutputGeneration?) { os_unfair_lock_lock(lock); generationBox = g; os_unfair_lock_unlock(lock) }
    private var commandGeneration: UInt64 { generationBox?.value ?? 0 }

    let sampleRate: Double
    private let lock: UnsafeMutablePointer<os_unfair_lock>
    // main-side (under lock)
    private var targets = [VoiceTarget](repeating: VoiceTarget(), count: voices)
    private var targetStamp = [UInt32](repeating: 0, count: voices)
    private var targetMade = [UInt64](repeating: 0, count: voices)
    private var targetGen = [UInt64](repeating: 0, count: voices)
    private var timbre = SynthTimbre.glass
    private let pluckQueue: UnsafeMutablePointer<PluckRequest>
    private var pluckHead = 0, pluckCount = 0
    private let killQueue: UnsafeMutablePointer<Int32>
    private var killCount = 0
    private var killAll = false
    private var masterGain: Float = 1
    // render-side copies and state (render thread only)
    private var rTargets = [VoiceTarget](repeating: VoiceTarget(), count: voices)
    private var rStamp = [UInt32](repeating: 0, count: voices)
    private var staleSamples = [Int](repeating: Int.max / 2, count: voices)
    private var rMade = [UInt64](repeating: 0, count: voices)
    private var rGen = [UInt64](repeating: UInt64.max, count: voices)
    private var rLastGeneration: UInt64 = 0
    private var rPluckBudget = maxPluckStartsPerRender
    private var rTimbre = SynthTimbre.glass
    private var rMaster: Float = 1
    private var logF = [Double](repeating: log(220), count: voices)
    private var gain = [Float](repeating: 0, count: voices)
    private var phase = [Double](repeating: 0, count: voices)
    private var lpState = [(Float, Float)](repeating: (0, 0), count: voices)
    private var limiterEnv: Float = 0
    private let pluckBuf: UnsafeMutablePointer<Float>
    private var pl = [PluckState](repeating: PluckState(), count: plucks)
    private var rng: UInt64 = 0x51AB_C0DE
    private let rKills: UnsafeMutablePointer<Int32>
    private let rStarts: UnsafeMutablePointer<PluckRequest>

    struct PluckState {
        var active = false
        var id: Int32 = -1
        var len = 100.0          // delay in samples (fractional)
        var write = 0
        var prev: Float = 0
        var loopGain: Float = 0.996
        var smooth: Float = 0.5  // loop low-pass mix
        var amp: Float = 0
        var fade: Float = 1      // 1 = playing; decays towards 0 when killed
        var killing = false
        var age = 0
        var sinePhase = 0.0, sineInc = 0.0, sineAmp: Float = 0, sineDecay: Float = 1
        var hp: Float = 0, hpPrev: Float = 0
    }

    init(sampleRate: Double) {
        self.sampleRate = sampleRate
        lock = .allocate(capacity: 1)
        lock.initialize(to: os_unfair_lock())
        pluckBuf = .allocate(capacity: Self.plucks * Self.pluckBuffer)
        pluckBuf.initialize(repeating: 0, count: Self.plucks * Self.pluckBuffer)
        pluckQueue = .allocate(capacity: Self.pluckQueueCapacity)
        pluckQueue.initialize(repeating: PluckRequest(), count: Self.pluckQueueCapacity)
        killQueue = .allocate(capacity: Self.killQueueCapacity)
        killQueue.initialize(repeating: 0, count: Self.killQueueCapacity)
        rKills = .allocate(capacity: Self.killQueueCapacity)
        rKills.initialize(repeating: 0, count: Self.killQueueCapacity)
        rStarts = .allocate(capacity: Self.maxPluckStartsPerRender)
        rStarts.initialize(repeating: PluckRequest(), count: Self.maxPluckStartsPerRender)
        _ = HostClock.secondsPerTick    // resolve the timebase here, not on the render thread
    }

    /// Never runs on the render thread: `SoundMixer` holds the render thread's reference unretained and retires
    /// detached synths on the main thread.
    deinit { pluckBuf.deallocate(); pluckQueue.deallocate(); killQueue.deallocate(); rKills.deallocate(); rStarts.deallocate(); lock.deallocate() }

    // MARK: control (main thread)

    /// Refreshes voice `i`'s lease too, dated `stamp` (now): call it on every frame with fresh hand data.
    func setVoice(_ i: Int, _ t: VoiceTarget, stamp: UInt64 = HostClock.now()) {
        guard i >= 0, i < Self.voices else { return }
        var t = t
        if !t.freq.isFinite { t.freq = 220 }
        if !t.gain.isFinite { t.gain = 0 }
        if !t.brightness.isFinite { t.brightness = 0.3 }
        os_unfair_lock_lock(lock)
        targets[i] = t; targetStamp[i] &+= 1; targetMade[i] = stamp; targetGen[i] = commandGeneration
        os_unfair_lock_unlock(lock)
    }

    func setTimbre(_ t: SynthTimbre) { os_unfair_lock_lock(lock); timbre = t; os_unfair_lock_unlock(lock) }
    func setMaster(_ g: Float) { os_unfair_lock_lock(lock); masterGain = g.isFinite ? max(0, min(g, 1)) : 0; os_unfair_lock_unlock(lock) }

    /// A plucked note; `id` groups the plucks of one pinch so they can be killed together. Dropped (and counted) when
    /// the fixed queue is full.
    func pluck(freq: Double, gain: Float, id: Int32, stamp: UInt64 = HostClock.now()) {
        guard freq.isFinite, gain.isFinite, gain > 0 else { return }
        os_unfair_lock_lock(lock)
        if pluckCount < Self.pluckQueueCapacity {
            pluckQueue[(pluckHead + pluckCount) % Self.pluckQueueCapacity] = PluckRequest(freq: freq, gain: min(gain, 1), id: id, stamp: stamp,
                                                                                           generation: commandGeneration)
            pluckCount += 1
        }
        os_unfair_lock_unlock(lock)
    }

    /// Stop every pluck of this pinch at once, without its ringing tail (queued ones never start).
    func killPlucks(id: Int32) {
        os_unfair_lock_lock(lock)
        removeQueued { $0.id == id }
        if killCount < Self.killQueueCapacity { killQueue[killCount] = id; killCount += 1 } else { killAll = true }
        os_unfair_lock_unlock(lock)
    }

    /// Everything silent quickly (voices to zero with the kill release, all plucks killed, the queue emptied).
    func stopAll() {
        os_unfair_lock_lock(lock)
        let now = HostClock.now()
        let g = commandGeneration
        for i in targets.indices { targets[i].gain = 0; targets[i].release = 0.002; targetStamp[i] &+= 1; targetMade[i] = now; targetGen[i] = g }
        pluckHead = 0; pluckCount = 0
        killAll = true
        os_unfair_lock_unlock(lock)
    }

    /// The output went away or was muted: queued plucks are stale and ringing ones are killed. Continuous voices keep
    /// their targets (the demo drives them every frame; the mixer fades the output back in).
    func discardPending() {
        os_unfair_lock_lock(lock)
        pluckHead = 0; pluckCount = 0
        killAll = true
        os_unfair_lock_unlock(lock)
    }

    /// Mute: queued plucks never start. Ringing ones are left to the mixer's mute ramp (then dropped when it is done),
    /// so the mute is one clean linear fade of everything.
    func discardQueued() {
        os_unfair_lock_lock(lock); pluckHead = 0; pluckCount = 0; os_unfair_lock_unlock(lock)
    }

    /// Under `lock`.
    private func removeQueued(_ drop: (PluckRequest) -> Bool) {
        var kept = 0
        for k in 0..<pluckCount {
            let r = pluckQueue[(pluckHead + k) % Self.pluckQueueCapacity]
            if !drop(r) { pluckQueue[(pluckHead + kept) % Self.pluckQueueCapacity] = r; kept += 1 }
        }
        pluckCount = kept
    }

    // MARK: render (render thread, or offline)

    /// Adds `n` samples into `out`. Returns whether anything is sounding. `now` is the host clock (injectable for checks).
    ///
    /// `newCallback`: this call begins a device callback (the pluck-start budget is per device callback; the mixer
    /// passes false for the later chunks of one callback).
    /// `generation`: the output generation being rendered (the mixer's; 0 standalone). nil: the mixer could not read
    /// it this callback; then no new command is accepted (targets and queued plucks wait), never a possibly stale one.
    /// `allowStarts`: false while a mute is being carried out (queued plucks wait for it to finish).
    @discardableResult
    func render(into out: UnsafeMutablePointer<Float>, frames n: Int, now: UInt64 = HostClock.now(), newCallback: Bool = true,
                generation knownGeneration: UInt64? = 0, allowStarts: Bool = true) -> Bool {
        var starts = 0
        if newCallback { rPluckBudget = Self.maxPluckStartsPerRender }
        if let g = knownGeneration { rLastGeneration = g }
        let generation = rLastGeneration
        let acceptCommands = knownGeneration != nil
        var kills = 0
        var killEverything = false
        if os_unfair_lock_trylock(lock) {
            // a target of a newer epoch than this callback renders (the output restarted after the callback read its
            // epoch) is left for the callback of that epoch: not read at all, not refused
            for i in 0..<Self.voices where acceptCommands && targetGen[i] <= generation {
                rTargets[i] = targets[i]
                if targetStamp[i] != rStamp[i] {
                    rStamp[i] = targetStamp[i]; rMade[i] = targetMade[i]; rGen[i] = targetGen[i]
                    // a new target renews the lease only if it was set within the lease (by the setter's clock)
                    if HostClock.age(rMade[i], at: now) <= Self.voiceLease && rGen[i] == generation { staleSamples[i] = 0 }
                }
            }
            rTimbre = timbre
            rMaster = masterGain
            killEverything = killAll; killAll = false
            for k in 0..<killCount { rKills[k] = killQueue[k] }
            kills = killCount; killCount = 0
            // start up to maxPluckStartsPerRender fresh plucks; stale ones are dropped; the rest wait
            while acceptCommands && allowStarts && pluckCount > 0 && starts < rPluckBudget {
                let r = pluckQueue[pluckHead]
                if r.generation > generation { break }          // a newer epoch's pluck waits for its own callback
                pluckHead = (pluckHead + 1) % Self.pluckQueueCapacity; pluckCount -= 1
                if HostClock.age(r.stamp, at: now) > Self.pluckMaxAge || r.generation != generation { continue }
                rStarts[starts] = r
                starts += 1
            }
            os_unfair_lock_unlock(lock)
        }
        if killEverything { for j in 0..<Self.plucks where pl[j].active { pl[j].killing = true } }
        for k in 0..<kills {
            let id = rKills[k]
            for j in 0..<Self.plucks where pl[j].active && pl[j].id == id { pl[j].killing = true }
        }
        for k in 0..<starts { startPluck(rStarts[k].freq, rStarts[k].gain, rStarts[k].id) }
        rPluckBudget -= starts

        let sr = sampleRate, srf = Float(sr)
        let attack = Float(1 - exp(-1 / (sr * 0.0025)))
        let leaseSamples = Int(Self.voiceLease * sr)
        var sounding = false
        // continuous voices
        for v in 0..<Self.voices {
            var t = rTargets[v]
            if staleSamples[v] > leaseSamples || HostClock.age(rMade[v], at: now) > Self.voiceLease || rGen[v] != generation {
                // the main thread has not refreshed this voice for a lease: fade it out
                t.gain = 0; t.release = Self.expiredRelease
            }
            staleSamples[v] = min(staleSamples[v] + n, Int.max / 2)
            if gain[v] < 1e-5 && t.gain < 1e-5 { gain[v] = 0; continue }
            sounding = true
            let targetLog = log(max(t.freq, 20))
            if gain[v] == 0 { logF[v] = targetLog }              // a new note starts on pitch, without a slide
            let glide = 1 - exp(-1 / (sr * max(t.glide, 0.0005)))
            let rel = Float(1 - exp(-1 / (sr * max(t.release, 0.0005))))
            var lf = logF[v], g = gain[v], ph = phase[v]
            var (s1, s2) = lpState[v]
            let b = max(0, min(t.brightness, 1))
            for i in 0..<n {
                lf += (targetLog - lf) * glide
                let target = t.gain
                g += (target - g) * (target > g ? attack : rel)
                let f = exp(lf)
                let inc = f / sr
                ph += inc; if ph >= 1 { ph -= 1 }
                let x: Float
                switch rTimbre {
                case .glass:
                    let p = Float(ph) * 2 * .pi
                    x = sinf(p + b * 1.1 * sinf(p)) * (1 - 0.15 * b) + 0.1 * sinf(2 * p)
                case .reed, .soft:
                    var raw: Float
                    if rTimbre == .reed {
                        // polyBLEP saw
                        raw = Float(2 * ph - 1)
                        let dt = Float(inc), tt = Float(ph)
                        if tt < dt { let q = tt / dt; raw -= q + q - q * q - 1 } else if tt > 1 - dt { let q = (tt - 1) / dt; raw -= q * q + q + q + 1 }
                        raw *= 0.7
                    } else {
                        raw = Float(4 * abs(ph - 0.5) - 1)
                    }
                    // two-pole low-pass (TPT state variable), cutoff follows pitch and brightness
                    let fc = min(Float(f) * (rTimbre == .reed ? 1.5 + 11 * b : 2 + 7 * b), srf * 0.42)
                    let gg = tanf(.pi * fc / srf), k: Float = 1.2
                    let a1 = 1 / (1 + gg * (gg + k)), a2 = gg * a1, a3 = gg * a2
                    let v3 = raw - s2, v1 = a1 * s1 + a2 * v3, v2 = s2 + a2 * s1 + a3 * v3
                    s1 = 2 * v1 - s1; s2 = 2 * v2 - s2
                    x = v2 * (rTimbre == .reed ? 1.3 : 1.1)
                }
                out[i] += x * g * 0.5 * rMaster
            }
            if !(lf.isFinite && g.isFinite && ph.isFinite && s1.isFinite && s2.isFinite) {
                // something produced a non-finite value: this voice restarts from silence (the mixer silences the block)
                lf = targetLog; g = 0; ph = 0; s1 = 0; s2 = 0
            }
            if abs(s1) < 1e-20 { s1 = 0 }
            if abs(s2) < 1e-20 { s2 = 0 }
            logF[v] = lf; gain[v] = g; phase[v] = ph; lpState[v] = (s1, s2)
        }
        // plucked strings
        for j in 0..<Self.plucks where pl[j].active {
            sounding = true
            var s = pl[j]
            let base = pluckBuf + j * Self.pluckBuffer
            let killRate: Float = 1 - expf(-1 / (srf * 0.0015))
            for i in 0..<n {
                // read the delayed sample (fractional, linear), loop-filter it, write it back
                var r = Double(s.write) - s.len
                if r < 0 { r += Double(Self.pluckBuffer) }
                let i0 = Int(r) % Self.pluckBuffer, i1 = (i0 + 1) % Self.pluckBuffer
                let fr = Float(r - Double(Int(r)))
                let y = base[i0] + (base[i1] - base[i0]) * fr
                let filtered = (y * (1 - s.smooth) + s.prev * s.smooth) * s.loopGain
                s.prev = y
                base[s.write] = filtered
                s.write = (s.write + 1) % Self.pluckBuffer
                var sample = y
                if s.sineAmp > 1e-4 {
                    s.sinePhase += s.sineInc; if s.sinePhase >= 1 { s.sinePhase -= 1 }
                    sample += sinf(Float(s.sinePhase) * 2 * .pi) * s.sineAmp
                    s.sineAmp *= s.sineDecay
                }
                // gentle high-pass on the output (removes the excitation's offset)
                let hp = sample - s.hpPrev + 0.995 * s.hp
                s.hpPrev = sample; s.hp = hp
                if s.killing { s.fade += (0 - s.fade) * killRate }
                out[i] += hp * s.amp * s.fade * rMaster
            }
            s.age += n
            if !(s.prev.isFinite && s.hp.isFinite && s.hpPrev.isFinite && s.fade.isFinite) { s.active = false }
            if abs(s.hp) < 1e-20 { s.hp = 0 }
            if abs(s.prev) < 1e-20 { s.prev = 0 }
            // retire when killed and silent, or when the string has died away (~-70 dB) after its first second
            if (s.killing && s.fade < 1e-4) || (s.age > Int(sampleRate) && abs(s.prev) * s.amp < 3e-4 && s.sineAmp < 1e-4) { s.active = false }
            pl[j] = s
        }
        // bus limiter: instant attack, 120 ms release, ceiling 0.8 (the envelope is floored: no subnormals)
        let relL = expf(-1 / (srf * 0.12))
        for i in 0..<n {
            let a = abs(out[i])
            limiterEnv = a > limiterEnv ? a : limiterEnv * relL + a * (1 - relL)
            if limiterEnv > Self.busCeiling { out[i] *= Self.busCeiling / limiterEnv }
        }
        if !limiterEnv.isFinite || limiterEnv < 1e-12 { limiterEnv = 0 }
        return sounding
    }

    /// Render thread only (the mixer calls it when the mixed block was non-finite): every voice and pluck to silence.
    func resetRenderState() { silenceRenderState() }

    /// Render thread only: every voice and pluck to silence at once. `invalidateTargets` (an output restart): the
    /// targets are also invalid until a newer one arrives. Without (a mute carried out): a target still being driven
    /// starts again on the next block, from silence.
    func silenceRenderState(invalidateTargets: Bool = true) {
        if invalidateTargets { for v in 0..<Self.voices { staleSamples[v] = Int.max / 2 } }
        for v in 0..<Self.voices { gain[v] = 0; phase[v] = 0; lpState[v] = (0, 0); logF[v] = log(max(rTargets[v].freq, 20)) }
        for j in 0..<Self.plucks { pl[j].active = false }
        limiterEnv = 0
    }

    /// Offline checks only (same thread as `render`): poison voice `v`'s oscillator state with NaN.
    func debugInjectNaN(voice v: Int = 0) { phase[max(0, min(v, Self.voices - 1))] = .nan }

    private func nextNoise() -> Float {
        rng &+= 0x9E37_79B9_7F4A_7C15
        var z = rng
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z ^= z >> 31
        return Float(z >> 40) / Float(1 << 24) * 2 - 1
    }

    private func startPluck(_ freq: Double, _ g: Float, _ id: Int32) {
        // a free slot, else the oldest
        var slot = 0, oldest = -1
        for j in 0..<Self.plucks {
            if !pl[j].active { slot = j; oldest = Int.max; break }
            if pl[j].age > oldest { oldest = pl[j].age; slot = j }
        }
        let f = min(max(freq, 40), sampleRate / 8)
        var s = PluckState()
        s.active = true; s.id = id; s.write = 0; s.age = 0
        s.amp = g * 0.9
        let t60: Double
        switch rTimbre {
        case .glass: s.smooth = 0.18; t60 = 3.2; s.sineAmp = 0.25; s.sineDecay = expf(-1 / Float(sampleRate * 0.35))
        case .reed: s.smooth = 0.32; t60 = 2.2
        case .soft: s.smooth = 0.5; t60 = 1.6
        }
        // the loop filter y*(1-k) + prev*k delays the loop by k samples at low frequencies: take it off the line
        let len = min(max(sampleRate / f - Double(s.smooth), 4), Double(Self.pluckBuffer - 4))
        s.len = len
        s.loopGain = Float(pow(10, -3 / (t60 * f)))
        s.sinePhase = 0; s.sineInc = f / sampleRate
        // excitation: one period of noise, low-passed by timbre, with its mean removed. Only the excitation and the
        // two samples after it are ever read before being written, so only they are cleared.
        let base = pluckBuf + slot * Self.pluckBuffer
        let n = Int(len) + 2
        let lp: Float = rTimbre == .glass ? 0.15 : (rTimbre == .reed ? 0.3 : 0.6)
        var y: Float = 0, mean: Float = 0
        for i in 0..<min(n + 4, Self.pluckBuffer) { base[i] = 0 }
        for i in 0..<n { y = y * lp + nextNoise() * (1 - lp); base[i] = y; mean += y }
        mean /= Float(n)
        for i in 0..<n { base[i] -= mean }
        s.write = n % Self.pluckBuffer
        pl[slot] = s
    }

    // MARK: offline

    /// Renders `seconds` offline (no audio device), calling `control(t)` every 256 frames before rendering them.
    func renderOffline(seconds: Double, control: (Double) -> Void = { _ in }) -> [Float] {
        let total = Int(seconds * sampleRate)
        var out = [Float](repeating: 0, count: total)
        var at = 0
        out.withUnsafeMutableBufferPointer { buf in
            while at < total {
                control(Double(at) / sampleRate)
                let n = min(256, total - at)
                render(into: buf.baseAddress! + at, frames: n)
                at += n
            }
        }
        return out
    }

    /// Fundamental frequency of a steady stretch (normalised autocorrelation, parabolic peak), for checks.
    static func estimateF0(_ x: ArraySlice<Float>, sampleRate sr: Double, minHz: Double = 60, maxHz: Double = 2000) -> Double {
        let a = Array(x)
        let n = a.count
        let minLag = Int(sr / maxHz), maxLag = min(Int(sr / minHz), n / 2)
        guard maxLag > minLag + 2 else { return 0 }
        var r = [Double](repeating: 0, count: maxLag + 2)
        for lag in minLag...(maxLag + 1) {
            var s = 0.0, e1 = 0.0, e2 = 0.0
            let m = n - lag
            for i in 0..<m { let u = Double(a[i]), v = Double(a[i + lag]); s += u * v; e1 += u * u; e2 += v * v }
            r[lag] = s / max((e1 * e2).squareRoot(), 1e-12)
        }
        // the first lag whose correlation is close to the best (avoids octave errors)
        let best = (minLag...maxLag).map { r[$0] }.max() ?? 0
        var lag = minLag
        for l in (minLag + 1)...maxLag where r[l] >= 0.9 * best && r[l] >= r[l - 1] && r[l] >= r[l + 1] { lag = l; break }
        let y0 = r[lag - 1], y1 = r[lag], y2 = r[lag + 1]
        let d = y0 - 2 * y1 + y2
        let off = abs(d) > 1e-12 ? 0.5 * (y0 - y2) / d : 0
        return sr / (Double(lag) + off)
    }
}

/// The output generation (epoch) of a mixer: one atomic word, bumped whenever its output goes down or comes back.
/// Producers stamp commands with it; the render thread reads it on every callback without a lock (it can never fail
/// to know it), and a change of it is itself the restart signal. (OSAtomic is deprecated in favour of C11 atomics,
/// which Swift cannot reach here without a bridging header or macOS 15's Synchronization; it is still the system's
/// full-barrier 64-bit atomic.)
final class OutputGeneration: @unchecked Sendable {
    private let word: UnsafeMutablePointer<Int64>
    init() { word = .allocate(capacity: 1); word.initialize(to: 0) }
    deinit { word.deallocate() }
    var value: UInt64 { UInt64(bitPattern: OSAtomicAdd64Barrier(0, word)) }
    @discardableResult func bump() -> UInt64 { UInt64(bitPattern: OSAtomicIncrement64Barrier(word)) }
}
