import Foundation
import QuartzCore
import SwiftUI

enum InstrumentMode: Int { case theremin, pluck }

enum InstrumentScale: Int, CaseIterable {
    case pentatonic, major, chromatic, glide
    var title: String { ["Pentatonic", "Major", "Chromatic", "Free glide"][rawValue] }
    /// MIDI notes of the lanes, low to high. Glide shows the pentatonic lanes as landmarks but plays between them.
    var notes: [Int] {
        switch self {
        case .pentatonic, .glide: return [57, 60, 62, 64, 67, 69, 72, 74, 76, 79, 81]   // A minor pentatonic, A3...A5
        case .major: return [60, 62, 64, 65, 67, 69, 71, 72, 74, 76, 77, 79, 81, 83, 84]  // C major, C4...C6
        case .chromatic: return Array(60...72)                                            // one octave, C4...C5
        }
    }
}

/// The air instrument: hand height above the phone is pitch.
///
/// - Theremin: a continuous voice while a hand is in view; closing thumb and index (`pinchAmount`) swells it, so
///   closing the fingers plays. A second hand's height is brightness (shown as the bar on the right).
/// - Pluck: each pinch plucks the note at the hand's height; moving pinched across the lanes strums. A second hand
///   plays a second voice.
///
/// Height is mapped on a logarithmic scale between `heightLow` and `heightHigh` (the depth estimate's error is
/// proportional to height, so equal lanes in log height get equal jitter), smoothed, and quantised to the scale's
/// lanes with hysteresis. Sound comes from `InstrumentSynth`, mixed in SoundEngine's render path while the screen is
/// visible.
@MainActor final class InstrumentDemo: DemoActions {
    // MARK: tunables (guessed from the takes; tune with real hands)

    /// Height range (m above the phone) that spans the lanes.
    static let heightLow = 0.16
    static let heightHigh = 0.44
    /// Smoothing of log height (s) and lane hysteresis (fraction of a lane beyond the half-way point).
    static let heightSmoothing = 0.07
    static let laneHysteresis = 0.3
    /// Theremin: pinchAmount below which it is silent and at which it is full; level at full.
    static let pinchSilentBelow = 0.15
    static let pinchFullAt = 0.85
    static let thereminLevel: Float = 0.55
    static let pluckLevel: Float = 0.7
    /// Pluck mode: a pinched hand back after this long without new samples re-anchors its strum instead of strumming
    /// the lanes between where it was last seen and where it is (motion nobody observed).
    static let strumGap = 0.1
    /// The pitch marker's spring (rad/s): critically damped, settles in about 4/omega = 76 ms.
    static let markerOmega = 2 * Double.pi / 0.12

    static let modeItem = MenuItem(id: "instrument.mode", title: "Mode", symbol: "pianokeys")
    static let scaleItem = MenuItem(id: "instrument.scale", title: "Scale", symbol: "music.note.list")
    static let soundItem = MenuItem(id: "instrument.sound", title: "Sound", symbol: "waveform")

    // MARK: state

    private(set) var mode = InstrumentMode.theremin
    private(set) var scale = InstrumentScale.pentatonic
    private(set) var timbre = SynthTimbre.glass
    private(set) var time = 0.0
    private(set) var synth: InstrumentSynth?
    var muted: () -> Bool = { false }
    /// Where the synth plays (the sound engine; the checks put an offline mixer here).
    var audioHost = AudioHost.engine

    struct Shown {
        var id: Int
        var x: CGFloat           // canvas-normalised
        var position: Double     // continuous lane position (0 = lowest lane)
        var lane: Int?           // quantised lane (nil in glide)
        var shownLane: Double    // what the marker shows (follows `lane`, critically damped)
        var gain: Double
        var freq: Double
        var pinching: Bool
        var role: Role
    }
    enum Role { case pitch, brightness, second }
    private(set) var shown: [Shown] = []
    private(set) var ripples: [(lane: Double, x: CGFloat, t0: Double, k: Double)] = []
    private(set) var brightness = 0.35
    var lanes: [Int] { scale.notes }

    struct Stats {
        var notes = 0, plucks = 0, strums = 0, killed = 0
        var lowHz = Double.infinity, highHz = 0.0
        var soundingSeconds = 0.0
        var heights: [Double] = []
    }
    private(set) var stats = Stats()

    private struct Play {
        var logH: Double?
        var position = 0.0
        var lane: Int?
        var shownLane = 0.0, shownVel = 0.0
        var sounding = false
        var muteLatch = false
        var pinchId: Int32 = 0
        var strumLane: Int?
        /// The scale changed under this hand: its strum anchor restarts at its new lane (nothing plucked for the change).
        var rebaseStrum = false
        /// This hand's last observation (freshness).
        var lastSampleTime: Double?
        var lastValue: SIMD4<Double>?
        /// Seconds since this hand was last fresh, and display time not yet folded into its height smoothing.
        var staleFor = 0.0
        var heightDt = 0.0
    }
    private var plays: [Int: Play] = [:]
    private var nextPinch: Int32 = 1

    init() {}

    // MARK: audio attachment (the view calls these; headless runs never touch the audio device)

    /// How many views are showing the instrument. More than one for a moment at launch: every screen is built
    /// once where nobody sees it (`ScreenWarmUp`), and a hand may open the real one before that copy has gone;
    /// the copy leaving must not take the sound away from the screen in use.
    private var showing = 0

    func attachAudio() {
        showing += 1
        guard synth == nil else { return }
        let s = InstrumentSynth(sampleRate: audioHost.sampleRate())
        s.setTimbre(timbre)
        synth = s
        muted = audioHost.isMuted
        audioHost.attach(s)
    }

    func detachAudio() {
        showing = max(showing - 1, 0)
        guard showing == 0 else { return }
        cancelInteraction()     // every voice off as the screen goes
        guard let s = synth else { return }
        s.stopAll()
        synth = nil
        // let the quick fade finish before the synth leaves the mix; only this synth (a newer one may be attached by
        // then, if the screen came back within the delay)
        let host = audioHost
        host.after(0.08) { host.detach(s) }
    }

    /// For the offline checks.
    func useSynth(_ s: InstrumentSynth?) { synth = s; s?.setTimbre(timbre) }

    // MARK: DemoActions

    func reset() {
        cancelInteraction()
        stats = Stats()
        ripples.removeAll()
    }

    /// Stop every voice at once (no release tail) and forget the hands.
    func cancelInteraction() {
        synth?.stopAll()
        plays.removeAll()
        shown.removeAll()
    }

    var menuItems: [MenuItem] {
        [MenuItem(id: Self.modeItem.id, title: mode == .theremin ? "Pluck mode" : "Theremin mode", symbol: mode == .theremin ? "hand.point.up" : "waveform"),
         MenuItem(id: Self.scaleItem.id, title: "Scale: \(scale.title)", symbol: Self.scaleItem.symbol),
         MenuItem(id: Self.soundItem.id, title: "Sound: \(timbre.title)", symbol: Self.soundItem.symbol)]
    }

    func perform(_ item: MenuItem) {
        switch item.id {
        case Self.modeItem.id: cancelInteraction(); mode = mode == .theremin ? .pluck : .theremin
        case Self.scaleItem.id: setScale(InstrumentScale(rawValue: (scale.rawValue + 1) % InstrumentScale.allCases.count)!)
        case Self.soundItem.id: timbre = SynthTimbre(rawValue: (timbre.rawValue + 1) % SynthTimbre.allCases.count)!; synth?.setTimbre(timbre)
        default: break
        }
    }

    /// Change scale under hands that may be pinched: every lane-indexed state is rebased to the new lanes (the marker
    /// keeps its place on screen, the strum anchor restarts at the hand's new lane on the next frame).
    func setScale(_ new: InstrumentScale) {
        guard new != scale else { return }
        let oldN = scale.notes.count, newN = new.notes.count
        scale = new
        let f = Double(max(newN - 1, 1)) / Double(max(oldN - 1, 1))
        for k in plays.keys {
            plays[k]?.lane = nil
            plays[k]?.strumLane = nil
            plays[k]?.rebaseStrum = true
            plays[k]?.position *= f
            plays[k]?.shownLane *= f
            plays[k]?.shownVel *= f
        }
    }

    /// Whether a hand brings new data on this frame. Freshness is per hand: a hand's voice lease is renewed only by
    /// that hand's own new samples, so a stalled source, a paused replay or a hand the engine still holds without
    /// seeing it lets it lapse (neither `InputFrame.time` nor `InputFrame.sampleTime` can tell for one hand).
    /// With `Pointer.sampleTime` (when this hand was last observed; the mouse carries its frame time): true exactly
    /// when it is later than this hand's last (more than a second earlier is a seek or a replay loop: fresh).
    /// Without (scripted pointers): true when the hand is new, its values (height, depth, pinch) differ from its
    /// previous frame's, a pinch edge is on this frame, or it is the mouse.
    private func handFresh(_ p: Pointer, _ s: inout Play) -> Bool {
        let v = SIMD4(p.space.x, p.space.y, p.space.z, p.pinchAmount)
        defer { s.lastValue = v; s.lastSampleTime = p.sampleTime }
        if let st = p.sampleTime {
            guard let last = s.lastSampleTime else { return true }
            return st > last || st < last - 1
        }
        guard let lv = s.lastValue else { return true }
        return p.isMouse || p.began || p.ended || p.committed || lv != v
    }

    /// The analytic critically damped spring (exact for a target held over dt; stable at any dt). Starting at rest it
    /// does not overshoot.
    static func springStep(_ x: inout Double, _ v: inout Double, to target: Double, omega: Double, dt: Double) {
        let x0 = x - target
        let e = exp(-omega * dt)
        let k = v + omega * x0
        x = target + (x0 + k * dt) * e
        v = (v - omega * k * dt) * e
    }

    // MARK: step

    func step(_ input: InputFrame, dt: Double, size: CGSize) {
        let dt = min(max(dt, 0), 0.1)
        time += dt
        let hands = Array(input.pointers.filter { $0.id != 1001 }.sorted { $0.id < $1.id }.prefix(2))
        let lanesNow = lanes
        let n = lanesNow.count
        let isMuted = muted()
        var shownNow: [Shown] = []
        var usedVoices = Set<Int>()
        let live = Set(hands.map(\.id))
        // a lane index is always in 0..<n
        func noteAt(_ i: Int) -> Int { lanesNow[min(max(i, 0), n - 1)] }

        // hands that left: their voices stop (quick, no tail)
        for (id, p) in plays where !live.contains(id) {
            if p.pinchId > 0 { synth?.killPlucks(id: p.pinchId) }
            plays[id] = nil
        }

        for (index, p) in hands.enumerated() {
            var s = plays[p.id] ?? Play()
            let prevSampleTime = s.lastSampleTime
            let fresh = handFresh(p, &s)
            // A gap: more than `strumGap` between this hand's previous fresh observation and this one, on its own
            // sample clock (a display stall while it kept being sampled, or a capture-time jump, counts even with no
            // stale display step in between) or on the display's (stale steps in between). Its motion in between was
            // not seen: the first frame after a gap starts from the new pose alone (no strum across it, no height
            // smoothed against the old pose, no note or bend computed from it).
            var gap = 0.0
            if fresh {
                // the larger of the two intervals since the previous fresh observation: on the hand's sample clock and
                // on the display's (either can show a gap the other hides)
                gap = s.staleFor + dt
                if let st = p.sampleTime, let last = prevSampleTime { gap = max(gap, st >= last ? st - last : .infinity) }
            }
            let resumedAfterGap = fresh && s.logH != nil && gap > Self.strumGap
            s.staleFor = fresh ? 0 : s.staleFor + dt
            s.heightDt += dt
            // --- height -> continuous lane position -> quantised lane
            let h: Double = p.isMouse
                ? Self.heightLow * pow(Self.heightHigh / Self.heightLow, 1 - Double(min(max(p.pos.y, 0), 1)))
                : max(p.space.y, 0.02)
            if !p.isMouse, stats.heights.count < 20_000 { stats.heights.append(h) }
            let lh = log(h)
            // only this hand's new samples move its height (a republished or read-ahead pose does not); the smoothing
            // covers the time since the last one
            if resumedAfterGap {
                s.logH = lh; s.lane = nil; s.heightDt = 0
            } else if fresh || s.logH == nil {
                s.logH = s.logH.map { $0 + (lh - $0) * (1 - exp(-s.heightDt / Self.heightSmoothing)) } ?? lh
                s.heightDt = 0
            }
            let u = min(max((s.logH! - log(Self.heightLow)) / log(Self.heightHigh / Self.heightLow), 0), 1)
            s.position = u * Double(n - 1)
            let prevLane = s.lane
            if let l = s.lane, l >= 0, l < n, abs(s.position - Double(l)) <= 0.5 + Self.laneHysteresis {
                // stay
            } else {
                s.lane = Int(min(max(s.position.rounded(), 0), Double(n - 1)))
            }
            let lane = min(max(s.lane ?? 0, 0), n - 1)
            s.lane = lane
            let glideFreq = midiFreq(noteAt(0)) * pow(midiFreq(noteAt(n - 1)) / midiFreq(noteAt(0)), u)
            let freq = scale == .glide ? glideFreq : midiFreq(noteAt(lane))
            let targetShown = scale == .glide ? s.position : Double(lane)
            // marker: critically damped spring, exact step (the explicit step diverged at 60 Hz)
            Self.springStep(&s.shownLane, &s.shownVel, to: targetShown, omega: Self.markerOmega, dt: dt)
            if plays[p.id] == nil || !s.shownLane.isFinite || !s.shownVel.isFinite { s.shownLane = targetShown; s.shownVel = 0 }

            var role = Role.pitch
            var gainShown = 0.0
            switch mode {
            case .theremin:
                if index == 1 {
                    // the second hand's height is brightness
                    role = .brightness
                    if fresh { brightness = u }   // a stale brightness hand changes nothing
                    s.sounding = false; s.muteLatch = false
                } else {
                    if p.ended && p.cancelledAsFist { s.muteLatch = true; stats.killed += 1 }
                    if s.muteLatch && p.pinchAmount < 0.3 && !p.isPinching { s.muteLatch = false }
                    let amount = p.isMouse ? (p.isPinching ? 1 : 0) : p.pinchAmount
                    var a = smoothstep(Self.pinchSilentBelow, Self.pinchFullAt, amount)
                    if p.isFist || s.muteLatch { a = 0 }
                    let g = Float(a) * Self.thereminLevel * (isMuted ? 0 : 1)
                    var t = InstrumentSynth.VoiceTarget()
                    t.freq = freq; t.gain = g; t.brightness = Float(hands.count > 1 ? brightness : 0.35)
                    t.glide = scale == .glide ? 0.035 : 0.012
                    t.release = s.muteLatch ? 0.0015 : 0.05
                    // only fresh hand data renews the voice's lease; silencing is always passed on
                    if fresh || g == 0 { synth?.setVoice(0, t) }
                    usedVoices.insert(0)
                    gainShown = Double(g)
                    let nowSounding = a > 0.08
                    if nowSounding { stats.soundingSeconds += dt }
                    if nowSounding && (!s.sounding || (scale != .glide && prevLane != lane)) {
                        noteEvent(freq: freq, lane: targetShown, x: p.pos.x, k: a)
                    }
                    s.sounding = nowSounding
                }
            case .pluck:
                role = index == 0 ? .pitch : .second
                let level = Self.pluckLevel * (isMuted ? 0 : 1)
                if s.rebaseStrum {
                    // the scale changed while this hand was pinched: anchor the strum at its lane in the new scale
                    s.strumLane = p.isPinching && !p.began ? lane : nil
                    s.rebaseStrum = false
                }
                if p.began {
                    s.pinchId = nextPinch; nextPinch &+= 1
                    pluck(freq: freq, level: level, s: &s, lane: targetShown, x: p.pos.x)
                    s.strumLane = lane
                    stats.plucks += 1
                } else if p.isPinching && resumedAfterGap {
                    // back after a gap in this hand's samples: the lanes it may have crossed unseen are not a strum;
                    // the anchor restarts where it is now
                    s.strumLane = lane
                } else if fresh, p.isPinching, let anchor = s.strumLane, anchor != lane, scale != .glide || abs(s.position - Double(anchor)) >= 1 {
                    // strum: every lane crossed while pinched (the anchor is clamped to the lanes there are)
                    let sl = min(max(anchor, 0), n - 1)
                    let step = lane > sl ? 1 : -1
                    var l = sl
                    while l != lane {
                        l += step
                        let f = scale == .glide ? glideFreq : midiFreq(noteAt(l))
                        pluck(freq: f, level: level * 0.85, s: &s, lane: Double(l), x: p.pos.x)
                        stats.strums += 1
                    }
                    s.strumLane = lane
                }
                if p.ended {
                    if p.cancelledAsFist {
                        // the pinch was a fist closing: its notes stop now, without their ringing tail
                        synth?.killPlucks(id: s.pinchId)
                        stats.killed += 1
                    }
                    s.strumLane = nil
                }
                gainShown = p.isPinching ? 1 : 0
            }
            plays[p.id] = s
            shownNow.append(Shown(id: p.id, x: p.pos.x, position: s.position, lane: scale == .glide ? nil : lane, shownLane: s.shownLane,
                                  gain: gainShown, freq: freq, pinching: p.isPinching, role: role))
        }
        // voices nobody drives go quiet (a lost or role-changed hand)
        for v in 0..<InstrumentSynth.voices where !usedVoices.contains(v) {
            var t = InstrumentSynth.VoiceTarget(); t.gain = 0; t.release = 0.012
            synth?.setVoice(v, t)
        }
        if hands.count < 2 { brightness += (0.35 - brightness) * (1 - exp(-dt / 0.5)) }
        ripples.removeAll { time - $0.t0 > 0.9 }
        shown = shownNow
    }

    private func pluck(freq: Double, level: Float, s: inout Play, lane: Double, x: CGFloat) {
        synth?.pluck(freq: freq, gain: level, id: s.pinchId)
        noteEvent(freq: freq, lane: lane, x: x, k: 1)
    }

    private func noteEvent(freq: Double, lane: Double, x: CGFloat, k: Double) {
        stats.notes += 1
        stats.lowHz = min(stats.lowHz, freq); stats.highHz = max(stats.highHz, freq)
        if ripples.count < 40 { ripples.append((lane, x, time, k)) }
    }


    func midiFreq(_ m: Int) -> Double { 440 * pow(2, Double(m - 69) / 12) }
    func nearestMidi(_ f: Double) -> Int { Int((69 + 12 * log2(max(f, 1) / 440)).rounded()) }
    static func noteName(_ m: Int) -> String {
        let names = ["C", "C♯", "D", "D♯", "E", "F", "F♯", "G", "G♯", "A", "A♯", "B"]
        return names[((m % 12) + 12) % 12] + "\(m / 12 - 1)"
    }

    private func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let t = min(max((x - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }

    var summary: [String: Any] {
        let hs = stats.heights.sorted()
        func pct(_ q: Double) -> Double { hs.isEmpty ? 0 : (hs[Int(Double(hs.count - 1) * q)] * 1000).rounded() / 1000 }
        return ["notesPlayed": stats.notes, "plucks": stats.plucks, "strums": stats.strums, "killedByFist": stats.killed,
                "soundingSeconds": (stats.soundingSeconds * 10).rounded() / 10,
                "pitchRangeHz": stats.highHz > 0 ? [stats.lowHz.rounded(), stats.highHz.rounded()] : [],
                "pitchRangeNotes": stats.highHz > 0 ? [Self.noteName(nearestMidi(stats.lowHz)), Self.noteName(nearestMidi(stats.highHz))] : [],
                "handHeightM_p2_p50_p98": [pct(0.02), pct(0.5), pct(0.98)], "mode": mode == .theremin ? "theremin" : "pluck"]
    }
}

/// Where the instrument's synth is mixed. The app uses the sound engine; the checks use an offline mixer and run
/// the delayed calls themselves.
struct AudioHost {
    var sampleRate: @MainActor () -> Double
    var attach: @MainActor (InstrumentSynth) -> Void
    /// Detaches this synth only if it is still the attached one.
    var detach: @MainActor (InstrumentSynth) -> Void
    var isMuted: @MainActor () -> Bool
    var after: @MainActor (Double, @escaping @MainActor () -> Void) -> Void

    @MainActor static let engine = AudioHost(
        sampleRate: { SoundEngine.shared.sampleRate },
        attach: { SoundEngine.shared.attachInstrument($0) },
        detach: { SoundEngine.shared.detachInstrument($0) },
        isMuted: { SoundEngine.shared.isMuted },
        after: { d, f in DispatchQueue.main.asyncAfter(deadline: .now() + d) { MainActor.assumeIsolated { f() } } })
}
