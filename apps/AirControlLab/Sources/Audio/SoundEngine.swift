import AVFoundation
import AudioToolbox
import CoreAudio
import Foundation
import os

/// Short interface sounds. `tick`: one detent of a picker; `select`: a choice confirmed; `open` / `close`: the
/// palm-up menu appearing and leaving; `grab` / `release`: an object picked up and let go; `impact`: a collision
/// (use `gain` for its strength).
enum SoundEffect: CaseIterable {
    case tick, select, open, close, grab, release, impact
}

/// The one queue for every engine start and restart.
private let soundQueue = DispatchQueue(label: "aircontrol.sound", qos: .userInteractive)

/// What the audio hardware path costs, as Core Audio and AVAudioEngine report it. All seconds.
struct AudioLatency: CustomStringConvertible {
    var running = false
    var sampleRate = 0.0
    /// Frames per I/O cycle actually in use, and that as time.
    var ioBufferFrames = 0
    var ioBufferSeconds = 0.0
    /// `AVAudioOutputNode.presentationLatency`: from the engine's output to the speaker.
    var presentationLatency = 0.0
    var deviceLatency = 0.0
    var safetyOffset = 0.0
    var deviceName = ""
    /// Rough total from `play` to air: one I/O buffer (worst case wait for the next render) + presentation.
    var totalEstimate: Double { ioBufferSeconds + max(presentationLatency, deviceLatency + safetyOffset) }
    var description: String {
        String(format: "%@ %.0f Hz, io %d frames (%.2f ms), presentation %.2f ms, device %.2f + safety %.2f ms, total ~%.2f ms",
               deviceName, sampleRate, ioBufferFrames, ioBufferSeconds * 1000, presentationLatency * 1000,
               deviceLatency * 1000, safetyOffset * 1000, totalEstimate * 1000)
    }
    var dictionary: [String: Any] {
        ["running": running, "sampleRate": sampleRate, "ioBufferFrames": ioBufferFrames,
         "ioBufferMs": (ioBufferSeconds * 1e5).rounded() / 100, "presentationLatencyMs": (presentationLatency * 1e5).rounded() / 100,
         "deviceLatencyMs": (deviceLatency * 1e5).rounded() / 100, "safetyOffsetMs": (safetyOffset * 1e5).rounded() / 100,
         "totalEstimateMs": (totalEstimate * 1e5).rounded() / 100, "device": deviceName]
    }
}

/// Synthesized interface sounds through one `AVAudioSourceNode`: every effect is rendered into a buffer once at
/// start; `play` drops a time-stamped trigger into a lock-guarded queue that the render thread takes with a try-lock at
/// the start of a render cycle (it never waits; when the lock is busy the trigger waits for a later cycle). Up to 32
/// voices mix additively; beyond that the voice nearest its end is replaced. A voice is resampled for `pitch`. The
/// I/O buffer is asked for `preferredIOFrames`; whether that runs without dropouts on every Mac is not measured.
/// `gain` 0...1.5, `pitch` is a frequency ratio (1 = as designed; ticks get a little random variation on top).
///
/// What can leave the app (see `SoundMixer`): one master stage for effects and instrument together, with a
/// sample-accurate ceiling of 0.8 of full scale, a non-finite guard, a mute fade and a fade-in after any restart.
/// Triggers are refused while muted or while the output is down, and discarded at render time when older than
/// `SoundMixer.maxTriggerAge`.
///
/// Self-test: when the process runs with `--selftest` (`offline`), the real engine is never created and the
/// hardware is never queried: `play` only counts. The checks render the mixer offline instead.
@MainActor final class SoundEngine {
    static let shared = SoundEngine()

    /// True in a `--selftest` process: no AVAudioEngine, no Core Audio device query, `play` is silent by construction.
    nonisolated static let offline: Bool = CommandLine.arguments.contains("--selftest")
    /// How many times this process asked for the real engine (for the self-test JSON: must stay 0 there).
    nonisolated static var realEngineRequests: Int { requestLock.lock(); defer { requestLock.unlock() }; return _realEngineRequests }
    private nonisolated static let requestLock = NSLock()
    private nonisolated(unsafe) static var _realEngineRequests = 0

    /// 128 frames is 2.7 ms at 48 kHz. Chosen, not measured for dropouts under load; tune with real use.
    nonisolated static let preferredIOFrames: UInt32 = 128
    /// Sample rate the effects are rendered at (the hardware rate when the engine starts, else this).
    nonisolated static let defaultRate = 48_000.0
    /// Minimum spacing per effect; calls closer than this are dropped and counted (`droppedRateLimit`). Whether a
    /// dropped tick is noticed by ear is not tested.
    static let minInterval: [SoundEffect: Double] = [.tick: 0.014, .select: 0.05, .open: 0.08, .close: 0.08,
                                                     .grab: 0.03, .release: 0.03, .impact: 0.025]
    /// Random variation applied to every tick (pitch ratio +-, gain +-). The tick is a note now: its pitch is the
    /// same every time (a run of detuned notes sounds wrong, where a run of detuned clicks sounded alive) and only
    /// its level moves a little.
    static let tickPitchJitter: Float = 0
    static let tickGainJitter: Float = 0.08

    /// Muting flushes the trigger queue, fades the whole output (effects and instrument) to silence in a few ms,
    /// drops ringing effect voices and kills ringing plucks; unmuting fades back in with nothing stale left.
    var isMuted = false { didSet { if isMuted != oldValue { mixer.setMuted(isMuted) } } }
    /// Latest latency figures (updated when the engine starts and on device changes).
    nonisolated var latency: AudioLatency { state.latency }
    /// Since launch: triggers accepted into the queue, dropped by the rate limit, dropped because the queue was full,
    /// refused (muted, output down, offline process), and started by the render thread (a voice began playing it).
    private(set) var accepted = 0
    private(set) var droppedRateLimit = 0
    private(set) var droppedQueueFull = 0
    private(set) var refused = 0
    /// Refused by the offline guard only (a down or muted mixer does not count here).
    private(set) var refusedOffline = 0
    nonisolated var rendered: Int { mixer.renderedCount }
    var counters: [String: Int] {
        var c = ["accepted": accepted, "droppedRateLimit": droppedRateLimit, "droppedQueueFull": droppedQueueFull, "refused": refused,
                 "rendered": rendered, "engineStartFailures": state.startFailures]
        for (k, v) in mixer.counters { c[k] = v }
        return c
    }

    private let mixer: SoundMixer
    private let state = EngineState()
    private var last: [SoundEffect: Double] = [:]
    private var rng = SystemRandomNumberGenerator()

    private init() {
        let rate = Self.offline ? Self.defaultRate : (Self.hardwareRate() ?? Self.defaultRate)
        mixer = SoundMixer(sampleRate: rate, buffers: SoundEffect.allCases.map { SoundSynth.render($0, sampleRate: rate) })
        // nothing is accepted until the engine has started (then with a fade-in)
        mixer.outputDown()
        guard !Self.offline else { return }
        Self.requestLock.lock(); Self._realEngineRequests += 1; Self.requestLock.unlock()
        soundQueue.async { [mixer, state] in Self.startEngine(mixer: mixer, state: state) }
    }

    /// Touch the engine early (it starts on its own queue; this only makes sure `shared` exists).
    func prepare() {}

    /// Sample rate the mixer (and so an attached instrument synth) renders at.
    nonisolated var sampleRate: Double { mixer.sampleRate }

    /// Mix the air instrument's synth into the output (nil detaches whatever is attached).
    func attachInstrument(_ s: InstrumentSynth?) { mixer.attachInstrument(s); scheduleReap() }
    /// Detach `s` only if it is still the attached synth (a late detach from a previous screen must not unplug a
    /// newer synth).
    func detachInstrument(_ s: InstrumentSynth) { mixer.detachInstrument(s); scheduleReap() }

    private var reapScheduled = false
    /// Detached synths are released on the main thread once the render thread has let go of them: checked every
    /// 250 ms while any is held (no new attach is needed for that).
    private func scheduleReap() {
        guard !reapScheduled, mixer.reapRetired() > 0 else { return }
        reapScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            MainActor.assumeIsolated {
                let e = SoundEngine.shared
                e.reapScheduled = false
                e.scheduleReap()
            }
        }
    }

    func play(_ effect: SoundEffect, gain: Float = 1, pitch: Float = 1) {
        guard !isMuted, gain.isFinite, pitch.isFinite, gain > 0.001 else { return }
        guard !Self.offline else { refused += 1; refusedOffline += 1; return }
        let now = CACurrentMediaTime()
        if let t = last[effect], now - t < Self.minInterval[effect, default: 0.01] { droppedRateLimit += 1; return }
        last[effect] = now
        var g = min(gain, 1.5), p = max(0.25, min(pitch, 4))
        if effect == .tick {
            p *= 1 + Float.random(in: -Self.tickPitchJitter...Self.tickPitchJitter, using: &rng)
            g *= 1 + Float.random(in: -Self.tickGainJitter...Self.tickGainJitter, using: &rng)
        }
        switch mixer.trigger(effect: SoundEffect.allCases.firstIndex(of: effect)!, gain: g, rate: p) {
        case .accepted: accepted += 1
        case .full: droppedQueueFull += 1
        case .refused: refused += 1
        }
    }

    // MARK: engine (on `queue`)

    private nonisolated static func startEngine(mixer: SoundMixer, state: EngineState) {
        noteHardwareTouch()
        let engine = AVAudioEngine()
        guard let format = AVAudioFormat(standardFormatWithSampleRate: mixer.sampleRate, channels: 1) else { return }
        let source = AVAudioSourceNode(format: format) { isSilence, _, frames, abl -> OSStatus in
            mixer.render(frames: Int(frames), abl: abl, isSilence: isSilence)
            return noErr
        }
        engine.attach(source)
        engine.connect(source, to: engine.mainMixerNode, format: format)
        engine.prepare()
        state.engine = engine
        // Device or format changes stop the engine: everything queued is stale (dropped at once, ringing voices
        // cleared), then it restarts with the same graph and buffer request, serialised on the one sound queue, and
        // fades in. Installed before the first start, so a failed first start is retried on the next change.
        state.observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { _ in
            mixer.outputDown()
            soundQueue.async { start(engine, mixer: mixer, state: state) }
        }
        start(engine, mixer: mixer, state: state)
    }

    /// On `soundQueue` only.
    private nonisolated static func start(_ engine: AVAudioEngine, mixer: SoundMixer, state: EngineState) {
        mixer.outputDown()
        setBufferFrames(engine)
        do {
            try engine.start()
            mixer.outputUp()
        } catch {
            state.addStartFailure()
            FileHandle.standardError.write("sound: engine failed to start: \(error)\n".data(using: .utf8)!)
        }
        state.latency = measure(engine)
        if ProcessInfo.processInfo.environment["AIRCONTROL_DEBUG"] != nil {
            FileHandle.standardError.write("sound: \(state.latency)\n".data(using: .utf8)!)
        }
    }

    private nonisolated static func device(of engine: AVAudioEngine) -> AudioDeviceID? {
        guard let au = engine.outputNode.audioUnit else { return nil }
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let err = AudioUnitGetProperty(au, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &id, &size)
        return err == noErr && id != 0 ? id : nil
    }

    private nonisolated static func setBufferFrames(_ engine: AVAudioEngine) {
        guard let au = engine.outputNode.audioUnit else { return }
        var frames = preferredIOFrames
        if let dev = device(of: engine), let range: AudioValueRange = property(dev, kAudioDevicePropertyBufferFrameSizeRange) {
            frames = UInt32(min(max(Double(frames), range.mMinimum), range.mMaximum))
        }
        AudioUnitSetProperty(au, kAudioDevicePropertyBufferFrameSize, kAudioUnitScope_Global, 0, &frames, UInt32(MemoryLayout<UInt32>.size))
    }

    private nonisolated static func property<T>(_ dev: AudioObjectID, _ selector: AudioObjectPropertySelector,
                                                scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> T? {
        var addr = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<T>.size)
        let p = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<T>.alignment)
        defer { p.deallocate() }
        guard AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, p) == noErr else { return nil }
        return p.load(as: T.self)
    }

    /// Counted where the process touches audio hardware at all: engine creation and the device query.
    nonisolated static var hardwareTouches: Int { requestLock.lock(); defer { requestLock.unlock() }; return _hardwareTouches }
    private nonisolated(unsafe) static var _hardwareTouches = 0
    private nonisolated static func noteHardwareTouch() { requestLock.lock(); _hardwareTouches += 1; requestLock.unlock() }

    private nonisolated static func hardwareRate() -> Double? {
        noteHardwareTouch()
        var dev = AudioDeviceID(0)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &dev) == noErr, dev != 0,
              let r: Float64 = property(dev, kAudioDevicePropertyNominalSampleRate), r >= 22_050 else { return nil }
        return r
    }

    private nonisolated static func measure(_ engine: AVAudioEngine) -> AudioLatency {
        var l = AudioLatency()
        l.running = engine.isRunning
        l.presentationLatency = engine.outputNode.presentationLatency
        l.sampleRate = engine.outputNode.outputFormat(forBus: 0).sampleRate
        if let dev = device(of: engine) {
            let frames: UInt32? = property(dev, kAudioDevicePropertyBufferFrameSize)
            l.ioBufferFrames = Int(frames ?? 0)
            let rate: Float64 = property(dev, kAudioDevicePropertyNominalSampleRate) ?? l.sampleRate
            if rate > 0 { l.sampleRate = rate }
            l.ioBufferSeconds = Double(l.ioBufferFrames) / max(l.sampleRate, 1)
            let lat: UInt32? = property(dev, kAudioDevicePropertyLatency, scope: kAudioObjectPropertyScopeOutput)
            let safety: UInt32? = property(dev, kAudioDevicePropertySafetyOffset, scope: kAudioObjectPropertyScopeOutput)
            l.deviceLatency = Double(lat ?? 0) / max(l.sampleRate, 1)
            l.safetyOffset = Double(safety ?? 0) / max(l.sampleRate, 1)
            var addr = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName, mScope: kAudioObjectPropertyScopeGlobal,
                                                  mElement: kAudioObjectPropertyElementMain)
            var name: Unmanaged<CFString>?
            var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            if AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &name) == noErr, let n = name?.takeRetainedValue() { l.deviceName = n as String }
        }
        return l
    }

    // MARK: self-check

    /// Renders every effect and measures it, then the mixer offline (no audio device). For the self-test JSON.
    nonisolated static func selfCheck(sampleRate: Double = defaultRate) -> [String: Any] {
        var out: [String: Any] = [:]
        var ok = true
        for e in SoundEffect.allCases {
            let b = SoundSynth.render(e, sampleRate: sampleRate)
            let m = SoundSynth.measure(b, sampleRate: sampleRate)
            out["\(e)"] = m.dictionary
            ok = ok && m.peak < 0.99 && m.rms > 1e-4 && m.peak > 0.01 && abs(m.dc) < 0.002 && m.duration > 0.003 && m.edgesQuiet
        }
        for (k, v) in SoundChecks.run(sampleRate: sampleRate) {
            out[k] = v
            if let d = v as? [String: Any], let p = d["pass"] as? Bool { ok = ok && p }
        }
        // This must run in a `--selftest` process (it fails otherwise, without touching the engine): the guard is
        // exercised by asking the shared engine to play, which must be refused and make no engine request.
        var offlineOK = false
        var probe: [String: Any] = ["selftestArgument": offline]
        if offline && Thread.isMainThread {
            MainActor.assumeIsolated {
                let e = SoundEngine.shared
                let before = e.refusedOffline, requests = realEngineRequests, touches = hardwareTouches
                e.play(.select, gain: 1)
                probe["playRefusedByOfflineGuard"] = e.refusedOffline == before + 1
                probe["engineRequestsByPlay"] = realEngineRequests - requests
                probe["hardwareTouchesByPlay"] = hardwareTouches - touches
                offlineOK = e.refusedOffline == before + 1 && realEngineRequests == 0 && hardwareTouches == 0
            }
        }
        probe["realEngineRequests"] = realEngineRequests
        probe["hardwareTouchesInProcess"] = hardwareTouches
        probe["pass"] = offlineOK
        out["offlineProcess"] = probe
        ok = ok && offlineOK
        out["sampleRate"] = sampleRate
        out["pass"] = ok
        return out
    }
}

/// Sound-queue-written, any-thread-read box.
private final class EngineState: @unchecked Sendable {
    private let lock = NSLock()
    private var _latency = AudioLatency()
    private var _startFailures = 0
    /// Kept alive here; only touched on the sound queue.
    var engine: AVAudioEngine?
    var observer: NSObjectProtocol?
    var startFailures: Int { lock.lock(); defer { lock.unlock() }; return _startFailures }
    func addStartFailure() { lock.lock(); _startFailures += 1; lock.unlock() }
    var latency: AudioLatency {
        get { lock.lock(); defer { lock.unlock() }; return _latency }
        set { lock.lock(); _latency = newValue; lock.unlock() }
    }
}

/// The render side, and the one master stage for everything that leaves the app.
///
/// Shared state (trigger queue, flags, the attached synth) is guarded by an `os_unfair_lock` that the render thread
/// only try-locks; when it is busy the render thread keeps its previous copies for that cycle.
///
/// Per render callback, bounded: stale triggers (older than `maxTriggerAge`) are dropped, at most `maxStartsPerRender`
/// start (the rest wait for the next callback, still subject to the age limit), the instrument renders through a
/// preallocated scratch buffer, then the master stage: mute/fade-in ramp, non-finite guard (the whole block becomes
/// silence and every voice, the synth's render state and the limiter restart from zero), a peak limiter (instant
/// attack, 120 ms release) at `ceiling`, and a hard clamp at `ceiling`. Nothing allocates or frees on the render
/// thread: the attached synth is held there unretained, and a detached synth is released on the main thread only
/// after the render thread has acknowledged the change.
final class SoundMixer: @unchecked Sendable {
    struct Trigger { var effect: Int32; var gain: Float; var rate: Float; var stamp: UInt64; var generation: UInt64 = 0 }
    struct Voice { var effect: Int32 = -1; var pos: Double = 0; var rate: Double = 1; var gain: Float = 0 }
    enum TriggerResult { case accepted, full, refused }

    let sampleRate: Double
    static let maxVoices = 32
    static let maxPending = 128
    /// Effect voices started per render callback at most.
    static let maxStartsPerRender = 8
    /// A trigger older than this when the render thread reaches it is dropped (it would be late and out of place).
    static let maxTriggerAge = 0.04
    /// Master ceiling (fraction of full scale) for everything that leaves the app.
    static let ceiling: Float = 0.8
    /// Linear ramp lengths (s): mute fade-out to exact silence; fade-in after a restart, unmute or non-finite reset.
    static let muteFade = 0.005
    static let fadeIn = 0.015
    static let scratchFrames = 1024
    /// Callbacks further apart than this (host clock) mean the output stopped in between: what was ringing is
    /// dropped, targets are invalidated and the output fades in, as after `outputDown`/`outputUp`.
    static let maxRenderGap = 0.25

    private let data: [UnsafeMutableBufferPointer<Float>]
    private let voices: UnsafeMutablePointer<Voice>
    private let pending: UnsafeMutablePointer<Trigger>
    private let lock: UnsafeMutablePointer<os_unfair_lock>
    private let scratch: UnsafeMutablePointer<Float>
    private let rStarts: UnsafeMutablePointer<Trigger>
    // under lock
    private var pendingCount = 0
    private var started = 0, discardedStale = 0, flushed = 0, nonFinite = 0
    private var accepting = true
    private var muted = false
    /// Counts mute requests: a mute is acted on by a callback even if unmute came before that callback ran.
    private var muteRequests: UInt64 = 0
    private var clearRequested = false
    private var fadeInRequested = false
    private var instrumentRef: Unmanaged<InstrumentSynth>?
    private var instrumentGen = 0
    private var ackGen = 0
    // render thread only
    private var rInstrument: Unmanaged<InstrumentSynth>?
    private var rMuted = false
    private var rMuteSeen: UInt64 = 0, rMutePending: UInt64 = 0
    /// A mute request seen but not yet carried out (faded to silence, ringing dropped): mutes until it is.
    private var forcedMute = false
    /// Host time of the previous callback: a gap longer than `maxRenderGap` is an output restart.
    private var lastRenderAt: UInt64 = 0
    /// Output epoch: one atomic word bumped by `outputDown` and `outputUp`. It is the restart state itself: the render
    /// thread reads it on every callback (no lock, so it can never fail to), and a change of it means clear what was
    /// ringing, invalidate targets and fade in, whether or not the control lock was free. The attached synth stamps
    /// its commands with it and accepts only those of the epoch being rendered.
    let generation = OutputGeneration()
    private var rGeneration: UInt64 = 0
    private var master: Float = 1
    private var limiterEnv: Float = 0
    private var rNonFinite = 0
    // main thread only: the attached synth (strong) and detached ones the render thread may still hold
    private var current: InstrumentSynth?
    private var retired: [(synth: InstrumentSynth, gen: Int)] = []

    init(sampleRate: Double, buffers: [[Float]]) {
        self.sampleRate = sampleRate
        data = buffers.map { b in
            // two trailing zeros so linear interpolation never reads past the end
            let p = UnsafeMutableBufferPointer<Float>.allocate(capacity: b.count + 2)
            _ = p.initialize(from: b + [0, 0])
            return p
        }
        voices = .allocate(capacity: Self.maxVoices)
        voices.initialize(repeating: Voice(), count: Self.maxVoices)
        pending = .allocate(capacity: Self.maxPending)
        pending.initialize(repeating: Trigger(effect: -1, gain: 0, rate: 1, stamp: 0), count: Self.maxPending)
        rStarts = .allocate(capacity: Self.maxStartsPerRender)
        rStarts.initialize(repeating: Trigger(effect: -1, gain: 0, rate: 1, stamp: 0), count: Self.maxStartsPerRender)
        scratch = .allocate(capacity: Self.scratchFrames)
        scratch.initialize(repeating: 0, count: Self.scratchFrames)
        lock = .allocate(capacity: 1)
        lock.initialize(to: os_unfair_lock())
        _ = HostClock.secondsPerTick
    }

    deinit {
        for d in data { d.deallocate() }
        voices.deallocate(); pending.deallocate(); rStarts.deallocate(); scratch.deallocate(); lock.deallocate()
    }

    // MARK: control (any thread unless noted)

    /// `.refused` while muted, while the output is down or for a non-finite value; `.full` when the queue is full.
    func trigger(effect: Int, gain: Float, rate: Float, stamp: UInt64 = HostClock.now()) -> TriggerResult {
        guard gain.isFinite, rate.isFinite, rate > 0 else { return .refused }
        os_unfair_lock_lock(lock)
        defer { os_unfair_lock_unlock(lock) }
        guard accepting, !muted else { return .refused }
        guard pendingCount < Self.maxPending else { return .full }
        pending[pendingCount] = Trigger(effect: Int32(effect), gain: max(0, min(gain, 1.5)), rate: rate, stamp: stamp, generation: generation.value)
        pendingCount += 1
        return .accepted
    }

    /// The output stopped (device change, failed start): queued triggers are dropped, new ones refused, and when it
    /// renders again ringing effect voices and the synth's ringing state are cleared and the output fades in.
    func outputDown() {
        os_unfair_lock_lock(lock)
        flushed += pendingCount; pendingCount = 0
        accepting = false
        generation.bump()
        os_unfair_lock_unlock(lock)
    }

    /// The output runs again: triggers are accepted; the next callback fades in from silence.
    func outputUp() {
        os_unfair_lock_lock(lock)
        accepting = true
        generation.bump()
        os_unfair_lock_unlock(lock)
    }

    /// Main thread. Mute: the trigger queue and the synth's pluck queue are flushed, new triggers are refused, the
    /// output fades out linearly over `muteFade` (a request is carried out even if unmute comes before the next
    /// callback), and once silent every effect voice, ringing pluck and voice tail is dropped. Unmute ramps up from
    /// there.
    func setMuted(_ m: Bool) {
        os_unfair_lock_lock(lock)
        muted = m
        // unmute needs no fade-in request: the master ramps up from wherever the mute ramp left it (an abrupt
        // master = 0 here could cut a mute that has not been rendered yet)
        if m { flushed += pendingCount; pendingCount = 0; muteRequests &+= 1 }
        os_unfair_lock_unlock(lock)
        if m { current?.discardQueued() }
    }

    /// Main thread. Mix the synth into the output (nil detaches).
    func attachInstrument(_ s: InstrumentSynth?) {
        os_unfair_lock_lock(lock)
        instrumentRef = s.map { Unmanaged.passUnretained($0) }
        instrumentGen += 1
        let gen = instrumentGen
        os_unfair_lock_unlock(lock)
        if let old = current, old !== s { retired.append((old, gen)) }
        s?.bind(generation)
        current = s
        _ = reapRetired()
    }

    /// Main thread. Detach `s` only if it is the attached synth.
    func detachInstrument(_ s: InstrumentSynth) { if current === s { attachInstrument(nil) } }

    /// Main thread: release detached synths the render thread has acknowledged it no longer uses; returns how many
    /// are still held. `SoundEngine` calls it after every attach/detach and then periodically until none is left.
    /// (If the output never renders again they stay held: at most one per attach.)
    func reapRetired() -> Int {
        guard !retired.isEmpty else { return 0 }
        os_unfair_lock_lock(lock); let ack = ackGen; os_unfair_lock_unlock(lock)
        retired.removeAll { $0.gen <= ack }
        return retired.count
    }

    /// Triggers that a voice has started playing (counted under the queue lock).
    var renderedCount: Int {
        os_unfair_lock_lock(lock); defer { os_unfair_lock_unlock(lock) }
        return started
    }
    var queued: Int { os_unfair_lock_lock(lock); defer { os_unfair_lock_unlock(lock) }; return pendingCount }
    var counters: [String: Int] {
        os_unfair_lock_lock(lock); defer { os_unfair_lock_unlock(lock) }
        return ["discardedStale": discardedStale, "flushed": flushed, "nonFiniteBlocks": nonFinite]
    }

    // MARK: render

    /// Render thread (or offline). `now` is the host clock (injectable for checks).
    func render(frames: Int, abl: UnsafeMutablePointer<AudioBufferList>, isSilence: UnsafeMutablePointer<ObjCBool>,
                now: UInt64 = HostClock.now()) {
        var starts = 0
        var clear = false, fade = false
        // the output epoch, read without a lock: a change is a restart (down, up, or both) since the last callback
        // One epoch per callback: read once here. Commands (effect triggers, synth targets and plucks) carry the epoch
        // they were made in; this callback consumes only its own epoch's, drops older ones and leaves newer ones (an
        // output restart that lands after this read) for the next callback, which sees the new epoch and restarts.
        let epoch = generation.value
        if epoch != rGeneration { rGeneration = epoch; clear = true; fade = true }
        if os_unfair_lock_trylock(lock) {
            rMuted = muted
            if muteRequests != rMuteSeen { forcedMute = true; rMutePending = muteRequests }
            // while a mute is being carried out nothing new starts (it would be cut when the mute completes): new
            // triggers wait in the queue, still subject to their age limit
            let holdStarts = rMuted || forcedMute
            var kept = 0
            for i in 0..<pendingCount {
                let t = pending[i]
                if HostClock.age(t.stamp, at: now) > Self.maxTriggerAge || t.generation < rGeneration { discardedStale += 1; continue }
                // a trigger of a newer epoch than this callback renders waits for the callback of that epoch
                if t.generation > rGeneration { pending[kept] = t; kept += 1; continue }
                if !holdStarts && starts < Self.maxStartsPerRender { rStarts[starts] = t; starts += 1 } else { pending[kept] = t; kept += 1 }
            }
            pendingCount = kept
            started += starts
            if clearRequested { clear = true }; clearRequested = false
            if fadeInRequested { fade = true }; fadeInRequested = false
            rInstrument = instrumentRef
            ackGen = instrumentGen
            nonFinite += rNonFinite; rNonFinite = 0
            os_unfair_lock_unlock(lock)
        }
        if lastRenderAt != 0 && HostClock.age(lastRenderAt, at: now) > Self.maxRenderGap { clear = true; fade = true }
        lastRenderAt = now
        if clear {
            for v in 0..<Self.maxVoices { voices[v].effect = -1 }
            rInstrument?.takeUnretainedValue().silenceRenderState()
            limiterEnv = 0
        }
        if fade { master = 0 }
        for k in 0..<starts { start(rStarts[k]) }

        let list = UnsafeMutableAudioBufferListPointer(abl)
        guard let first = list.first, let outRaw = first.mData else { return }
        let out = outRaw.assumingMemoryBound(to: Float.self)
        let n = min(frames, Int(first.mDataByteSize) / MemoryLayout<Float>.size)
        out.update(repeating: 0, count: n)
        var any = false
        // the instrument on its own bus (its limiter sees only itself), through the scratch buffer
        if let inst = rInstrument?.takeUnretainedValue() {
            var at = 0
            while at < n {
                let m = min(Self.scratchFrames, n - at)
                scratch.update(repeating: 0, count: m)
                if inst.render(into: scratch, frames: m, now: now, newCallback: at == 0, generation: rGeneration,
                               allowStarts: !(rMuted || forcedMute)) { any = true }
                for i in 0..<m { out[at + i] += scratch[i] }
                at += m
            }
        }
        for v in 0..<Self.maxVoices where voices[v].effect >= 0 {
            any = true
            let buf = data[Int(voices[v].effect)]
            let len = Double(buf.count - 2)
            var pos = voices[v].pos
            let rate = voices[v].rate, gain = voices[v].gain
            var i = 0
            while i < n && pos < len {
                let k = Int(pos)
                let f = Float(pos - Double(k))
                out[i] += (buf[k] + (buf[k + 1] - buf[k]) * f) * gain
                pos += rate
                i += 1
            }
            if pos >= len || !pos.isFinite { voices[v].effect = -1 } else { voices[v].pos = pos }
        }
        // master: ramp (mute / fade-in), non-finite guard, peak limiter, hard clamp
        let srf = Float(sampleRate)
        let mutedNow = rMuted || forcedMute
        let target: Float = mutedNow ? 0 : 1
        // linear ramps: the mute fade reaches exact silence in `muteFade`, a fade-in reaches full level in `fadeIn`
        let rampStep = 1 / (srf * Float(mutedNow ? Self.muteFade : Self.fadeIn))
        let relL = expf(-1 / (srf * 0.12))
        let c = Self.ceiling
        var bad = false
        let scaled = any || master != target
        if scaled {
            for i in 0..<n {
                master = master < target ? min(master + rampStep, target) : max(master - rampStep, target)
                let x = out[i] * master
                if !x.isFinite { bad = true; break }
                let a = abs(x)
                limiterEnv = a > limiterEnv ? a : limiterEnv * relL + a * (1 - relL)
                var y = limiterEnv > c ? x * (c / limiterEnv) : x
                y = min(max(y, -c), c)
                out[i] = y
            }
        }
        if bad {
            out.update(repeating: 0, count: n)
            for v in 0..<Self.maxVoices { voices[v].effect = -1 }
            rInstrument?.takeUnretainedValue().resetRenderState()
            limiterEnv = 0; master = 0
            rNonFinite += 1
            any = false
        }
        if !limiterEnv.isFinite || limiterEnv < 1e-12 { limiterEnv = 0 }
        if mutedNow && master == 0 {
            // silent and muted: nothing that was ringing comes back on unmute (effects, plucks, a voice's tail)
            for v in 0..<Self.maxVoices { voices[v].effect = -1 }
            rInstrument?.takeUnretainedValue().silenceRenderState(invalidateTargets: false)
            limiterEnv = 0
            if forcedMute { forcedMute = false; rMuteSeen = rMutePending }   // this mute request is carried out
            // samples already through the ramp are the fade itself (zero from where it reached zero): keep them; only
            // a block the master stage did not touch still holds unscaled sound
            if any && !scaled { out.update(repeating: 0, count: n) }
            any = false
        }
        // silent only if every sample of this buffer is zero (a buffer holding the end of a mute ramp is not)
        var allZero = true
        for i in 0..<n where out[i] != 0 { allZero = false; break }
        isSilence.pointee = ObjCBool(allZero)
        // further channels (if the format ever has them) get the same signal
        for c in 1..<max(list.count, 1) { if let d = list[c].mData { d.copyMemory(from: outRaw, byteCount: n * MemoryLayout<Float>.size) } }
    }

    /// Offline checks only (same thread as `render`): poison an effect voice with a NaN gain.
    func debugInjectNaN() { voices[0] = Voice(effect: 0, pos: 0, rate: 1, gain: .nan) }

    private func start(_ t: Trigger) {
        guard t.effect >= 0, Int(t.effect) < data.count else { return }
        var slot = -1
        var oldest = -1.0
        for v in 0..<Self.maxVoices {
            if voices[v].effect < 0 { slot = v; break }
            // steal the voice closest to its end
            let progress = voices[v].pos / Double(data[Int(voices[v].effect)].count)
            if progress > oldest { oldest = progress; slot = v }
        }
        voices[slot] = Voice(effect: t.effect, pos: 0, rate: Double(t.rate), gain: t.gain)
    }
}

/// The sound design, as code. One family, kept minimal: every interface sound is one or two soft notes of the
/// same voice (a sine with a rounded attack, an exponential decay and one quieter overtone that dies sooner), on
/// six pitches a fifth or an octave apart (D3, D4, A4, D5, A5, D6). No noise, no sweeps, no clicks; all of them
/// short and quiet. What the ear makes of them has not been judged by anybody but the code's author: listen.
enum SoundSynth {
    struct Measure {
        var duration: Double, peak: Float, rms: Float, dc: Float, centroidHz: Double, edgesQuiet: Bool, energy90Ms: Double
        var dictionary: [String: Any] {
            ["durationMs": (duration * 1e4).rounded() / 10, "peak": (Double(peak) * 1000).rounded() / 1000,
             "rms": (Double(rms) * 1e4).rounded() / 1e4, "dc": (Double(dc) * 1e6).rounded() / 1e6,
             "centroidHz": centroidHz.rounded(), "edgesQuiet": edgesQuiet, "energy90pctMs": (energy90Ms * 10).rounded() / 10]
        }
    }

    static func render(_ e: SoundEffect, sampleRate sr: Double) -> [Float] {
        let srf = Float(sr)
        let tau = 2 * Float.pi
        func silence(_ seconds: Double) -> [Float] { [Float](repeating: 0, count: Int(seconds * sr)) }
        /// Adds one note of the family from `at` seconds on: a sine at `f` Hz (it starts `bend` Hz off and settles
        /// within `settle` s: a tap that presses in, or lifts), `attack` and `decay` are time constants in seconds,
        /// and `overtone` is the level of the one partial above it (`ratio` times the pitch), gone `overtoneDecay`
        /// after it began.
        func note(_ out: inout [Float], at: Float = 0, f: Float, bend: Float = 0, settle: Float = 0.004,
                  attack: Float, decay: Float, level: Float = 1,
                  overtone: Float = 0, ratio: Float = 2, overtoneDecay: Float = 0.01) {
            var phase: Float = 0, phase2: Float = 0
            let first = min(Int(at * srf), out.count)
            for i in first..<out.count {
                let t = Float(i - first) / srf
                let fi = f + bend * expf(-t / settle)
                phase += tau * fi / srf
                phase2 += tau * fi * ratio / srf
                let env = (1 - expf(-t / attack)) * expf(-t / decay)
                out[i] += level * env * (sinf(phase) + overtone * sinf(phase2) * expf(-t / overtoneDecay))
            }
        }
        let d3: Float = 146.83, d4: Float = 293.66, a4: Float = 440, d5: Float = 587.33, a5: Float = 880, d6: Float = 1174.66
        var out: [Float]
        let peak: Float
        switch e {
        case .tick:
            // A detent: the family's note cut to a few milliseconds, so it is a soft "tock" and not a tone.
            out = silence(0.030)
            note(&out, f: a5, bend: 220, settle: 0.0015, attack: 0.0003, decay: 0.006, overtone: 0.15, overtoneDecay: 0.0025)
            peak = 0.20
        case .select:
            // A choice confirmed: one clear note, the highest of the family, with its fifth barely there.
            out = silence(0.20)
            note(&out, f: d6, attack: 0.0015, decay: 0.045, overtone: 0.18, ratio: 1.5, overtoneDecay: 0.03)
            peak = 0.30
        case .open:
            // The menu arriving: two notes going up a fifth.
            out = silence(0.28)
            note(&out, f: d5, attack: 0.003, decay: 0.040, level: 0.7, overtone: 0.1, overtoneDecay: 0.02)
            note(&out, at: 0.055, f: a5, attack: 0.003, decay: 0.055, overtone: 0.1, overtoneDecay: 0.02)
            peak = 0.20
        case .close:
            // ...and leaving: the same two, coming down, shorter and quieter.
            out = silence(0.22)
            note(&out, f: a5, attack: 0.003, decay: 0.030, overtone: 0.1, overtoneDecay: 0.015)
            note(&out, at: 0.050, f: d5, attack: 0.003, decay: 0.042, level: 0.75, overtone: 0.1, overtoneDecay: 0.015)
            peak = 0.16
        case .grab:
            // Something taken: a low tap that presses in (it starts a little sharp and settles).
            out = silence(0.12)
            note(&out, f: d4, bend: 50, settle: 0.008, attack: 0.0012, decay: 0.026, overtone: 0.25, overtoneDecay: 0.012)
            peak = 0.34
        case .release:
            // ...and let go: the tap a fifth higher, lifting, shorter.
            out = silence(0.10)
            note(&out, f: a4, bend: -45, settle: 0.010, attack: 0.0015, decay: 0.020, overtone: 0.18, overtoneDecay: 0.009)
            peak = 0.26
        case .impact:
            // A collision: the lowest note as a soft thud. Its octave and its twelfth are there so that a laptop's
            // speakers, which have little to say at 147 Hz, still give it; the caller's gain is its strength.
            out = silence(0.20)
            note(&out, f: d3, bend: 45, settle: 0.015, attack: 0.001, decay: 0.040, overtone: 0.5, overtoneDecay: 0.02)
            note(&out, f: d3 * 3, bend: 135, settle: 0.015, attack: 0.001, decay: 0.010, level: 0.2)
            peak = 0.50
        }
        // 0.15 ms fade-in (no click from a non-zero first sample), DC blocker (one-pole high-pass ~20 Hz), a
        // 1.5 ms cosine fade-out and normalisation.
        let fadeIn = max(Int(0.00015 * sr), 2)
        for i in 0..<min(fadeIn, out.count) { out[i] *= 0.5 - 0.5 * cosf(Float.pi * Float(i) / Float(fadeIn)) }
        var x1: Float = 0, y1: Float = 0
        let r = 1 - (2 * Float.pi * 20 / srf)
        for i in out.indices { let y = out[i] - x1 + r * y1; x1 = out[i]; y1 = y; out[i] = y }
        let fade = min(Int(0.0015 * sr), out.count / 4)
        for i in 0..<fade { out[out.count - 1 - i] *= 0.5 - 0.5 * cosf(Float.pi * Float(i) / Float(fade)) }
        let mean = out.reduce(0, +) / Float(max(out.count, 1))
        // remove any residual offset under a smooth window so the ends stay at zero
        for i in out.indices { out[i] -= mean * sinf(Float.pi * Float(i) / Float(out.count - 1)) * Float.pi / 2 }
        let m = out.map(abs).max() ?? 1
        if m > 0 { for i in out.indices { out[i] *= peak / m } }
        return out
    }

    /// Peak, RMS, DC, spectral centroid (Hann-windowed DFT of the first 8192 samples, zero-padded), whether both
    /// ends are silent (no click), and the time by which 90 % of the energy has played.
    static func measure(_ b: [Float], sampleRate sr: Double) -> Measure {
        let n = b.count
        let peak = b.map(abs).max() ?? 0
        let rms = (b.reduce(0) { $0 + $1 * $1 } / Float(max(n, 1))).squareRoot()
        let dc = b.reduce(0, +) / Float(max(n, 1))
        var size = 256
        while size < min(n, 8192) { size *= 2 }
        let w = (0..<size).map { i -> Double in
            guard i < n else { return 0 }
            return Double(b[i]) * (0.5 - 0.5 * cos(2 * .pi * Double(i) / Double(max(min(n, size) - 1, 1))))
        }
        var num = 0.0, den = 0.0
        let bins = size / 2
        let step = max(1, bins / 512)  // centroid from <= 512 bins is plenty
        for k in Swift.stride(from: 1, to: bins, by: step) {
            var re = 0.0, im = 0.0
            let wk = 2 * Double.pi * Double(k) / Double(size)
            // recurrence for cos/sin
            let c = cos(wk), s = sin(wk)
            var cr = 1.0, ci = 0.0
            for i in 0..<min(n, size) {
                re += w[i] * cr; im -= w[i] * ci
                let t = cr * c - ci * s; ci = cr * s + ci * c; cr = t
            }
            let mag = (re * re + im * im).squareRoot()
            num += mag * Double(k) * sr / Double(size); den += mag
        }
        let total = b.reduce(0.0) { $0 + Double($1 * $1) }
        var acc = 0.0, t90 = 0.0
        for (i, x) in b.enumerated() { acc += Double(x * x); if acc >= 0.9 * total { t90 = Double(i) / sr * 1000; break } }
        let edge = max(Float(1e-3), peak * 0.02)
        return Measure(duration: Double(n) / sr, peak: peak, rms: rms, dc: dc, centroidHz: den > 0 ? num / den : 0,
                       edgesQuiet: abs(b.first ?? 0) < edge && abs(b.last ?? 0) < edge, energy90Ms: t90)
    }
}
