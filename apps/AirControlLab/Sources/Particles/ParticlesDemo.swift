import ACInteraction
import ACWire
import Metal
import Observation
import QuartzCore
import SwiftUI
import simd

/// What the self-test reads (`particles.particles.count`).
struct ParticleCount { let count: Int }

/// A dense field of light that the hands are inside. Every knuckle and fingertip of every tracked hand is a
/// capsule in the field: it pushes particles aside and drags them along (a hand through smoke), so a fast swipe
/// leaves a wake. A pinch gathers everything nearby into a tight glowing knot that grows while held and bursts
/// when the fingers open. An open palm moving towards the screen or up blows a gust. At rest the field drifts on
/// a slow divergence-free flow. Simulation and drawing run on the GPU (one command buffer per displayed frame,
/// encoded from `step`); without Metal a small CPU field stands in.
@MainActor final class ParticlesDemo: DemoActions {
    // MARK: tunables (guessed; tune with real hands)

    static let densities = [60_000, 150_000, 300_000]
    static let defaultDensity = 1
    /// Calm drift speed (points/s) and the stiffness that brings a disturbed particle home (rad/s).
    nonisolated static let flowSpeed: Float = 15
    nonisolated static let homeOmega: Float = 2.0
    /// Hand capsules: radius as a fraction of the wrist-to-middle-knuckle length, the soft margin around them,
    /// how strongly they carry particles with them (1/s) and push them out (points/s^2).
    static let fingerRadius: CGFloat = 0.065
    static let palmRadius: CGFloat = 0.07
    static let coupling: Float = 10
    static let push: Float = 2600
    /// Pinch knot: capture radius (fraction of the shorter side), seconds to full charge, burst speed range and
    /// radius (points).
    static let knotRadius: CGFloat = 0.3
    static let knotChargeSeconds = 0.8
    static let burstSpeed: ClosedRange<Float> = 650...2000
    static let burstRadius: Float = 130
    /// Blow: palm speed towards the screen or up (m/s) where it starts / is full, and its strength.
    static let blowStart = 0.45
    static let blowFull = 1.1
    static let blowAccel: Float = 9_000
    static let blowRadius: CGFloat = 0.35
    /// "Up" must be this much faster than "towards the screen" (depth is the coarse axis).
    static let blowUpExtra = 0.25
    /// Only with the palm down (palmFacing below this), and not while it turns faster than this (per second).
    static let blowMaxFacing = -0.3
    static let blowMaxTurnRate = 2.5
    /// Trails: time constant of the fade, short (default) and long.
    static let trailShort = 0.028
    static let trailLong = 0.14
    static let pointSize: Float = 2.4
    /// Hand presence in the field by palm orientation: none below |palmFacing| `exclusionEdgeOn`, full above
    /// `exclusionFlat`; none while the palm turns.
    static let exclusionEdgeOn = 0.3
    static let exclusionFlat = 0.65
    /// Hand-driven motion limits: capsule speed (points/s) handed to the particles, and the largest per-frame move
    /// (fraction of the shorter side) swept through the field; a bigger jump relocates the hand without a sweep.
    static let maxHandSpeed: CGFloat = 4000
    static let maxHandStep: CGFloat = 0.25

    /// Interface sounds for the knot (grab) and the burst (release), quiet. Only while the demo is on screen (a layer
    /// is attached), so headless runs never start the audio engine.
    private func playSound(_ e: SoundEffect, gain: Float, pitch: Float) {
        guard layer != nil else { return }
        SoundEngine.shared.play(e, gain: gain, pitch: pitch)
    }

    struct Palette { let name: String; let stops: [SIMD4<Float>] }
    static let palettes: [Palette] = [
        Palette(name: "Aurora", stops: [[0.06, 0.13, 0.32, 1], [0.10, 0.42, 0.86, 1], [0.30, 0.82, 1.0, 1], [0.80, 0.95, 1.0, 1], [1.0, 0.86, 0.62, 1]]),
        Palette(name: "Ember", stops: [[0.22, 0.05, 0.03, 1], [0.78, 0.20, 0.06, 1], [1.0, 0.52, 0.14, 1], [1.0, 0.84, 0.48, 1], [1.0, 0.97, 0.90, 1]]),
        Palette(name: "Iris", stops: [[0.14, 0.06, 0.32, 1], [0.46, 0.18, 0.86, 1], [0.90, 0.38, 0.86, 1], [1.0, 0.72, 0.82, 1], [1.0, 0.95, 0.95, 1]]),
        Palette(name: "Moonlight", stops: [[0.10, 0.11, 0.14, 1], [0.35, 0.38, 0.45, 1], [0.70, 0.74, 0.82, 1], [0.92, 0.94, 1.0, 1], [1.0, 1.0, 1.0, 1]]),
    ]

    static let paletteItem = MenuItem(id: "particles.palette", title: "Colour", symbol: "paintpalette")
    static let densityItem = MenuItem(id: "particles.density", title: "Density", symbol: "circle.grid.3x3")
    static let trailsItem = MenuItem(id: "particles.trails", title: "Trails", symbol: "wind")

    // MARK: state

    /// Set by the shell for exact landmark placement; when nil, landmarks are placed around `Pointer.pos` with the
    /// default mapping's orientation and scale (exact unless the mapping was changed).
    var mapping: ImageMapping?
    private(set) var paletteIndex = 0
    private(set) var densityIndex = ParticlesDemo.defaultDensity
    private(set) var longTrails = false
    private(set) var time = 0.0
    /// Particles actually allocated and simulated (0 until the first seed is adopted).
    var count: Int { if let gpuStore { return gpuStore.count }; return gpuFailed ? CPUField.count : 0 }
    var particles: ParticleCount { ParticleCount(count: count) }
    var usesMetal: Bool { !gpuFailed }
    let hint = ParticlesHint()

    private(set) var stats = Stats()
    struct Stats {
        var knots = 0, bursts = 0, dissolved = 0, blowFrames = 0, maxBones = 0, lastBones = 0, frames = 0, framesDrawn = 0, framesSkipped = 0
        /// Frames simulated but not presented (a layer attached, no drawable or no accumulation texture).
        var framesNotPresented = 0
        /// Bursts that went to the GPU on a frame that was seen (or headless), and bursts dropped after waiting too long.
    }

    /// The GPU field: its pipelines are built on a background queue (started at init); until they are ready the frame
    /// path does not wait for them (nothing is drawn). The checks (`synchronousForChecks`) wait. Without Metal, or if
    /// a pipeline cannot be built, the CPU field stands in.
    var gpu: ParticlesGPU? { obtainGPU(wait: synchronousForChecks) }
    private var gpuStore: ParticlesGPU?
    private var gpuFailed = false
    private var cpuStore: CPUField?
    var cpu: CPUField? {
        guard gpuFailed else { return nil }
        if cpuStore == nil { cpuStore = CPUField() }
        return cpuStore
    }
    /// Test seam: behave as if Metal were unavailable (the CPU field).
    var testForceCPU = false { didSet { if testForceCPU { gpuFailed = true } } }

    private func obtainGPU(wait: Bool) -> ParticlesGPU? {
        if let gpuStore { return gpuStore }
        if gpuFailed { return nil }
        switch ParticlesGPU.pipelines(wait: wait) {
        case .ready(let pl):
            let g = ParticlesGPU(pl)
            gpuStore = g
            if let layer { layer.device = g.device; drawables.setLayer(layer) }
            return g
        case .failed:
            gpuFailed = true
            return nil
        case .pending:
            return nil
        }
    }
    private weak var layer: CAMetalLayer?
    private var laidOut = CGSize.zero
    private var needsSeed = true
    private var bigBang = false
    private var tracks: [Int: HandTrack] = [:]
    private var flashes: [(p: CGPoint, t0: Double, k: Double)] = []
    private var lastHands = -10.0
    private var pendingRescale = SIMD2<Float>(1, 1)
    /// Bursts not yet shown, each with the host time it was released (its own age).
    private var pendingBursts: [(v: SIMD4<Float>, born: Double)] = []
    /// A display has been attached (once): without one now, a frame is not seen and bursts wait. Never attached
    /// (headless: the checks, the replay check), every submitted frame counts as seen.
    private var displayAttached = false

    private var pendingDt = 0.0
    /// The self-checks run the simulation headless and need every frame: seeding then happens synchronously and a
    /// frame waits for GPU admission instead of being skipped. Never set in the app.
    var synchronousForChecks = false
    var debugProbe = ProcessInfo.processInfo.environment["AIRCONTROL_PARTICLES_PROBE"] != nil
    private var lastProbeLog = 0.0
    private(set) var lastProbe = ""

    struct HandTrack {
        var pts: [CGPoint] = []
        var start: [CGPoint] = []
        var vel: [CGPoint] = []
        var pinchHeld = 0.0
        var knot = CGPoint.zero
        var wasPinching = false
        var blow = 0.0
        var lastFacing = -1.0
        var turnHold = 0.0
        var facingRate = 0.0
        var presence = 1.0
        var seen = 0.0
    }

    init() {
        ParticlesGPU.prewarm()
    }

    // MARK: DemoActions

    func reset() { needsSeed = true; bigBang = true; cancelInteraction() }

    /// Forget the hands: tracks (so a knot held on an earlier visit cannot burst when the same id returns open),
    /// knots, flashes and one-shot effects not yet submitted.
    func cancelInteraction() {
        tracks.removeAll()
        flashes.removeAll()
        pendingBursts.removeAll()
    }
    var menuItems: [MenuItem] { [Self.paletteItem, Self.densityItem, Self.trailsItem] }
    func perform(_ item: MenuItem) {
        switch item.id {
        case Self.paletteItem.id: paletteIndex = (paletteIndex + 1) % Self.palettes.count
        case Self.densityItem.id: densityIndex = (densityIndex + 1) % Self.densities.count; needsSeed = true; bigBang = true
        case Self.trailsItem.id: longTrails.toggle()
        default: break
        }
    }

    func attach(_ l: CAMetalLayer) {
        layer = l
        displayAttached = true
        if let g = obtainGPU(wait: false) { l.device = g.device; drawables.setLayer(l) }
    }
    func detach(_ l: CAMetalLayer) { if layer === l { layer = nil; drawables.setLayer(nil) } }
    /// Drawables come from here (fetched off the frame path).
    let drawables = DrawableSource()
    /// One-shot bursts held back from frames that were not presented are dropped after this long (s).
    static let burstHoldLimit = 0.5

    // MARK: step

    func step(_ input: InputFrame, dt: Double, size: CGSize) {
        guard size.width > 10, size.height > 10 else { consumeEndings(input); return }
        let dt = min(max(dt, 1.0 / 480), 1.0 / 20)
        time += dt
        stats.frames += 1
        var rescale = SIMD2<Float>(1, 1)
        if laidOut != size {
            if laidOut.width > 0 { rescale = SIMD2(Float(size.width / laidOut.width), Float(size.height / laidOut.height)) }
            laidOut = size
        }
        let short = min(size.width, size.height)

        // --- hands -> capsules, knots, bursts, gusts
        var bones: [GPUBone] = []
        var knots: [SIMD4<Float>] = []
        var bursts: [(v: SIMD4<Float>, born: Double)] = []
        var blows: [SIMD4<Float>] = []
        var glows: [SIMD4<Float>] = []
        let scale = Float(layer?.contentsScale ?? 2)
        var live = Set<Int>()
        for p in input.pointers {
            live.insert(p.id)
            var tr = tracks[p.id] ?? HandTrack()
            let raw = landmarks(p, input: input, size: size)
            if tr.pts.count != raw.count {
                tr.pts = raw; tr.start = raw; tr.vel = Array(repeating: .zero, count: raw.count)
            } else {
                tr.start = tr.pts
                let a = CGFloat(1 - exp(-dt / 0.012)), b = CGFloat(1 - exp(-dt / 0.035))
                // a jump larger than `maxHandStep` (a tracking glitch, a hand re-acquired elsewhere) is not swept through
                // the field: the hand is placed there without a sweep and without carrying speed
                let jump = raw.indices.contains { (raw[$0] - tr.pts[$0]).length > Self.maxHandStep * short }
                for i in raw.indices {
                    if jump { tr.pts[i] = raw[i]; tr.start[i] = raw[i]; tr.vel[i] = .zero; continue }
                    let np = tr.pts[i] + (raw[i] - tr.pts[i]) * a
                    let v = (np - tr.pts[i]) * CGFloat(1 / dt)
                    tr.vel[i] = tr.vel[i] + (v - tr.vel[i]) * b
                    let sp = tr.vel[i].length
                    if sp > Self.maxHandSpeed { tr.vel[i] = tr.vel[i] * (Self.maxHandSpeed / sp) }
                    tr.pts[i] = np
                }
            }
            let pinching = p.isPinching
            // palm turning: the rate of palmFacing, smoothed (~80 ms) so frame-to-frame jitter at 120 Hz does not count
            // (a real turn is about 6 per second), held for a moment so a turn is one event
            let rawRate = abs(p.palmFacing - tr.lastFacing) / dt
            tr.facingRate += (rawRate - tr.facingRate) * (1 - exp(-dt / 0.08))
            let turning = tr.facingRate > Self.blowMaxTurnRate
            tr.lastFacing = p.palmFacing
            if turning { tr.turnHold = 0.25 } else { tr.turnHold = max(tr.turnHold - dt, 0) }
            // Only a hand that is clearly palm-down or palm-up parts the field: an edge-on or turning hand would sweep
            // a hand-sized hole into it. The weight fades in and out (critically, ~80 ms).
            let flat = min(max((abs(p.palmFacing) - Self.exclusionEdgeOn) / (Self.exclusionFlat - Self.exclusionEdgeOn), 0), 1)
            let wantPresence = p.isMouse || pinching ? 1.0 : flat * flat * (3 - 2 * flat) * (tr.turnHold > 0 ? 0 : 1)
            tr.presence += (wantPresence - tr.presence) * (1 - exp(-dt / 0.08))
            let w = Float(tr.presence)
            let pinchAt = p.isMouse ? p.px(size) : p.pinchPx(size)
            // capsules (none on a pointer's `ended` frame: it may be the terminal state of a hand that is gone)
            let terminal = p.ended && !p.isPinching
            if terminal {
            } else if raw.count == 21, w > 0.02 {
                let palmLen = max((tr.pts[0] - tr.pts[9]).length, 20)
                let fr = min(max(Self.fingerRadius * palmLen, 5), 16), pr = min(max(Self.palmRadius * palmLen, 5), 18)
                for (i, j, palm) in Self.handBones {
                    let pinchFinger = pinching && Self.pinchBones.contains(i * 32 + j)
                    let r = palm ? pr : (pinchFinger ? fr * 0.5 : fr)
                    bones.append(GPUBone(a0: tr.start[i], b0: tr.start[j], a1: tr.pts[i], b1: tr.pts[j], va: tr.vel[i], vb: tr.vel[j],
                                         radius: Float(r) * w, soft: Float(r * 1.3 + 12) * w, coupling: Self.coupling * w,
                                         push: (pinchFinger ? Self.push * 0.08 : Self.push) * w))
                }
                // one disc at the palm centre (mean of wrist and knuckles), where the cursor ring is drawn: the hand's
                // presence shows at the pointer, without a closed palm outline that would sweep the palm area empty
                let idx = [0, 5, 9, 13, 17]
                func centre(_ q: [CGPoint]) -> CGPoint { idx.reduce(CGPoint.zero) { $0 + q[$1] } * (1 / CGFloat(idx.count)) }
                let c0 = centre(tr.start), c1 = centre(tr.pts), cv = centre(tr.vel)
                let cr = pr * 1.4
                bones.append(GPUBone(a0: c0, b0: c0, a1: c1, b1: c1, va: cv, vb: cv, radius: Float(cr) * w, soft: Float(cr * 1.3 + 12) * w,
                                     coupling: Self.coupling * w, push: Self.push * w))
            } else if raw.count == 1, let c = tr.pts.first {
                // the mouse: one disc (a real hand whose presence has faded draws nothing, not this)
                bones.append(GPUBone(a0: tr.start[0], b0: tr.start[0], a1: c, b1: c, va: tr.vel[0], vb: tr.vel[0],
                                     radius: 20, soft: 40, coupling: Self.coupling, push: Self.push))
            }
            // knot while pinching; burst on release
            if pinching {
                if !tr.wasPinching { stats.knots += 1; tr.pinchHeld = 0; playSound(.grab, gain: 0.3, pitch: 1.15) }
                tr.pinchHeld += dt
                tr.knot = tr.wasPinching ? tr.knot + (pinchAt - tr.knot) * CGFloat(1 - exp(-dt / 0.02)) : pinchAt
                let charge = min(tr.pinchHeld / Self.knotChargeSeconds, 1)
                let s = 0.3 + 0.7 * charge * charge * (3 - 2 * charge)
                if knots.count < 2 { knots.append([Float(tr.knot.x), Float(tr.knot.y), Float(s), Float(Self.knotRadius * short)]) }
                glows.append([Float(tr.knot.x), Float(tr.knot.y), Float(70 + 170 * charge) * scale, Float(0.08 + 0.32 * charge)])
            } else if tr.wasPinching, p.cancelled {
                // the pinch was taken back (a fist closing, or the hand lost): the knot just dissolves (no burst, no sound)
                stats.dissolved += 1
            } else if tr.wasPinching {
                // one age decision for everything the release does: a release already older than the hold limit
                // makes no burst (GPU or CPU), no flash and no sound
                let born = edgeTime(p, input)
                if input.time - born <= Self.burstHoldLimit {
                    let charge = Float(min(tr.pinchHeld / Self.knotChargeSeconds, 1))
                    if bursts.count < 2 {
                        let speed = Self.burstSpeed.lowerBound + (Self.burstSpeed.upperBound - Self.burstSpeed.lowerBound) * charge
                        bursts.append(([Float(tr.knot.x), Float(tr.knot.y), speed, Self.burstRadius + 50 * charge], born))
                    }
                    flashes.append((tr.knot, time, Double(charge)))
                    stats.bursts += 1
                    playSound(.release, gain: 0.22 + 0.3 * charge, pitch: 1.1 - 0.2 * charge)
                }
            }
            tr.wasPinching = pinching
            // gust: an open palm, in the normal palm-down pose and not turning, moving towards the screen (-z) or up
            // (+y). Turning the palm changes its apparent size, which the provisional depth reads as fast vertical
            // motion: hence the pose gate, the turn gate and the higher bar for "up".
            if !p.isMouse, !pinching, !p.isFist, p.pinchAmount < 0.5, p.palmFacing < Self.blowMaxFacing, tr.turnHold == 0 {
                let v = max(-p.spaceVelocity.z, p.spaceVelocity.y - Self.blowUpExtra)
                let k = min(max((v - Self.blowStart) / (Self.blowFull - Self.blowStart), 0), 1)
                tr.blow += (k - tr.blow) * (1 - exp(-dt / (k > tr.blow ? 0.03 : 0.15)))
            } else {
                tr.blow *= exp(-dt / 0.1)
            }
            if tr.blow > 0.03, blows.count < 2 {
                let c = p.px(size)
                blows.append([Float(c.x), Float(c.y), Self.blowAccel * Float(tr.blow), Float(Self.blowRadius * short)])
                stats.blowFrames += 1
            }
            tr.seen = time
            if debugProbe {
                let f = { (q: CGPoint) in "(\(Int(q.x)),\(Int(q.y)))" }
                lastProbe = "pos \(f(p.px(size))) pinch \(f(pinchAt)) wrist \(f(tr.pts.first ?? .zero)) mid \(tr.pts.count > 9 ? f(tr.pts[9]) : "-") tip8 \(tr.pts.count > 8 ? f(tr.pts[8]) : "-") facing \(String(format: "%.2f", p.palmFacing)) presence \(String(format: "%.2f", tr.presence)) mapping \(mapping != nil) img \(input.imageSize)"
                if ProcessInfo.processInfo.environment["AIRCONTROL_PARTICLES_PROBE"] != nil, time - lastProbeLog > 1 {
                    lastProbeLog = time
                    FileHandle.standardError.write("particles probe: \(lastProbe) size \(size) bones \(bones.count) layer \(layer != nil)\n".data(using: .utf8)!)
                }
            }
            tracks[p.id] = tr
        }
        // a hand that vanished mid-pinch: its knot dissolves (a lost hand is not a release)
        for (id, tr) in tracks where !live.contains(id) {
            if tr.wasPinching { stats.dissolved += 1 }
            tracks[id] = nil
        }
        flashes.removeAll { time - $0.t0 > 0.5 }
        for f in flashes {
            let k = (time - f.t0) / 0.5
            glows.append([Float(f.p.x), Float(f.p.y), Float(120 + 380 * k) * scale * Float(0.6 + 0.4 * f.k), Float((1 - k) * (1 - k) * (0.25 + 0.5 * f.k))])
        }
        stats.maxBones = max(stats.maxBones, bones.count)
        stats.lastBones = bones.count
        if !input.pointers.isEmpty { lastHands = time }
        hint.update(handsPresent: time - lastHands < 1.5, time: time)

        let pal = Self.palettes[paletteIndex].stops
        if let gpu = obtainGPU(wait: synchronousForChecks) {
            // one-shot changes wait here until a frame is actually submitted
            pendingRescale *= rescale
            queueBursts(bursts, now: input.time)
            pendingDt = min(pendingDt + dt, 1.0 / 20)
            if needsSeed {
                // built off the frame path (synchronously only for the checks); adopted when ready
                gpu.requestSeed(count: Self.densities[densityIndex], size: size, bigBang: bigBang, synchronous: synchronousForChecks)
                needsSeed = false; bigBang = false
            }
            if let seeded = gpu.adoptSeed() {
                pendingRescale = [Float(size.width / max(seeded.width, 1)), Float(size.height / max(seeded.height, 1))]
            }
            guard gpu.count > 0 else { return }
            let dt = pendingDt
            let fade = exp(-dt / (longTrails ? Self.trailLong : Self.trailShort))
            var P = GPUParams()
            P.a = [Float(size.width), Float(size.height), Float(dt), Float(time.truncatingRemainder(dividingBy: 10_000))]
            P.b = [Self.flowSpeed, Self.homeOmega, Float(gpu.count), 0]   // bone count: set by `encode` from what it uploads
            P.c = [pendingRescale.x, pendingRescale.y, Float(dt > 1.0 / 90 ? 3 : 2), 0]
            // brightness per frame scaled so the steady state does not depend on frame rate or trail length,
            // and a sparser field is drawn a little brighter
            let density = Float(150_000) / Float(gpu.count)
            P.d = [Self.pointSize * scale, 0.34 * Float(1 - fade) / Float(1 - exp(-1.0 / 120 / Self.trailShort)) * powf(density, 0.6), 0, 1.0 / 900]
            if knots.count > 0 { P.knot0 = knots[0] }; if knots.count > 1 { P.knot1 = knots[1] }
            if pendingBursts.count > 0 { P.burst0 = pendingBursts[0].v }; if pendingBursts.count > 1 { P.burst1 = pendingBursts[1].v }
            if blows.count > 0 { P.blow0 = blows[0] }; if blows.count > 1 { P.blow1 = blows[1] }
            // What a frame that is not presented consumes: simulated time, rescale and the hand's motion (the field
            // keeps up with the hands); not the one-shot bursts, which wait (up to `burstHoldLimit`) for a frame that
            // is seen. A frame skipped for GPU admission consumes nothing.
            let drawable = layer.map { drawables.take(size: $0.drawableSize) } ?? nil
            switch gpu.encode(params: P, bones: bones, glows: glows, palette: pal, fade: Float(fade), drawable: drawable,
                              presentExpected: layer != nil || displayAttached, blocking: synchronousForChecks) {
            case .skipped:
                stats.framesSkipped += 1
            case .submitted(let drew, let effects):
                if drew { stats.framesDrawn += 1 } else if layer != nil { stats.framesNotPresented += 1 }
                pendingRescale = [1, 1]; pendingDt = 0
                if effects { pendingBursts = [] }
            }
        } else if let cpu {
            // the CPU field takes its bursts through the same queue and age filter (including a release queued while
            // the canvas was too small); it has no presentation of its own to wait for
            queueBursts(bursts, now: input.time)
            cpu.step(dt: dt, time: time, size: size, rescale: rescale, bones: bones, knots: knots, bursts: pendingBursts.map(\.v), blows: blows, reseed: needsSeed)
            pendingBursts = []
            needsSeed = false
        } else {
            // pipelines still being built: keep one-shot changes for the first submitted frame
            pendingRescale *= rescale
            queueBursts(bursts, now: input.time)
        }
    }

    /// New bursts join the pending ones (the two newest kept); any older than `burstHoldLimit` on the host clock
    /// (`InputFrame.time`) is dropped (counted), whatever the simulation's own clock did meanwhile. Each burst is
    /// dated from the release that caused it, not from when the demo got to it.
    private func queueBursts(_ new: [(v: SIMD4<Float>, born: Double)], now: Double) {
        pendingBursts = Array((pendingBursts + new).suffix(2))
        pendingBursts.removeAll { now - $0.born > Self.burstHoldLimit }
    }

    /// Host time of a release: on its `ended` frame the reader says how long ago the fingers opened (or the hand
    /// was last seen), `endedAge`, on the same clock as `InputFrame.time`. The one date for the burst, its flash
    /// and its sound.
    private func edgeTime(_ p: Pointer, _ input: InputFrame) -> Double {
        p.ended ? input.time - max(p.endedAge, 0) : input.time
    }

    /// A frame the demo cannot simulate (the canvas below the size guard) still consumes its gesture endings, so a
    /// knot cannot outlive its pinch: a cancelled end dissolves it; a normal release queues its burst (dated from
    /// the release, shown if the canvas comes back in time; no sound for a release nobody sees); a lost hand
    /// dissolves its knot. Pending bursts age.
    private func consumeEndings(_ input: InputFrame) {
        let live = Set(input.pointers.map(\.id))
        var released: [(v: SIMD4<Float>, born: Double)] = []
        for p in input.pointers {
            guard var tr = tracks[p.id], tr.wasPinching, !p.isPinching else { continue }
            if p.cancelled { stats.dissolved += 1 } else {
                let charge = Float(min(tr.pinchHeld / Self.knotChargeSeconds, 1))
                let speed = Self.burstSpeed.lowerBound + (Self.burstSpeed.upperBound - Self.burstSpeed.lowerBound) * charge
                let born = edgeTime(p, input)
                if input.time - born <= Self.burstHoldLimit {
                    released.append(([Float(tr.knot.x), Float(tr.knot.y), speed, Self.burstRadius + 50 * charge], born))
                    stats.bursts += 1
                }
            }
            tr.wasPinching = false
            tracks[p.id] = tr
        }
        for (id, tr) in tracks where !live.contains(id) {
            if tr.wasPinching { stats.dissolved += 1 }
            tracks[id] = nil
        }
        queueBursts(released, now: input.time)
    }

    /// Landmarks of a pointer in canvas points (21 for a hand, 1 for the mouse).
    private func landmarks(_ p: Pointer, input: InputFrame, size: CGSize) -> [CGPoint] {
        guard let h = p.hand else { return [p.px(size)] }
        let m = mapping ?? ImageMapping()
        func px(_ q: CGPoint) -> CGPoint { CGPoint(x: q.x * size.width, y: q.y * size.height) }
        var pts = (0..<21).map { i in px(m.map(SIMD2(Double(h.landmarks[3 * i]), Double(h.landmarks[3 * i + 1])))) }
        if mapping == nil {
            // anchor the shape at the cursor: right wherever the default mapping is right, and never far off
            let w = max(Int(input.imageSize.width), 1), hh = max(Int(input.imageSize.height), 1)
            let c = HandGeometry(h, imageWidth: w, imageHeight: hh).palmCentre
            let cm = px(m.map(SIMD2(Double(c.x) / Double(w), Double(c.y) / Double(hh))))
            let d = p.px(size) - cm
            pts = pts.map { $0 + d }
        }
        return pts
    }

    /// (from, to, isKnuckle). Finger bones and discs at the knuckles and wrist, never a closed outline: a fence
    /// around the palm swept the palm area empty and kept it empty (the hand is large on the canvas).
    static let handBones: [(Int, Int, Bool)] = [
        (1, 2, false), (2, 3, false), (3, 4, false),
        (5, 6, false), (6, 7, false), (7, 8, false), (9, 10, false), (10, 11, false), (11, 12, false),
        (13, 14, false), (14, 15, false), (15, 16, false), (17, 18, false), (18, 19, false), (19, 20, false),
        (5, 5, true), (9, 9, true), (13, 13, true), (17, 17, true), (0, 0, true),
    ]
    /// Thumb and index distal bones: softened while pinching so they do not blow the knot apart.
    static let pinchBones: Set<Int> = [2 * 32 + 3, 3 * 32 + 4, 6 * 32 + 7, 7 * 32 + 8]

    var summary: [String: Any] {
        ["count": count, "metal": usesMetal, "knots": stats.knots, "bursts": stats.bursts, "blowFrames": stats.blowFrames,
         "maxCapsules": stats.maxBones, "frames": stats.frames]
    }
}

/// "Move through it" hint: shown while no hand has been seen for a moment. Observed, changes rarely.
@Observable final class ParticlesHint {
    private(set) var visible = true
    @ObservationIgnored private var since = 0.0
    func update(handsPresent: Bool, time: Double) {
        let want = !handsPresent
        if want != visible { visible = want }
    }
}

// MARK: - GPU

struct GPUParticle { var pos: SIMD2<Float>; var vel: SIMD2<Float>; var home: SIMD2<Float>; var seed: Float; var heat: Float }

struct GPUParams {
    var a = SIMD4<Float>(), b = SIMD4<Float>(), c = SIMD4<Float>(), d = SIMD4<Float>()
    var knot0 = SIMD4<Float>(), knot1 = SIMD4<Float>()
    var burst0 = SIMD4<Float>(), burst1 = SIMD4<Float>()
    var blow0 = SIMD4<Float>(), blow1 = SIMD4<Float>()
}

struct GPUBone {
    var p0: SIMD4<Float>, p1: SIMD4<Float>, vel: SIMD4<Float>, shape: SIMD4<Float>
    init(a0: CGPoint, b0: CGPoint, a1: CGPoint, b1: CGPoint, va: CGPoint, vb: CGPoint, radius: Float, soft: Float, coupling: Float, push: Float) {
        p0 = [Float(a0.x), Float(a0.y), Float(b0.x), Float(b0.y)]
        p1 = [Float(a1.x), Float(a1.y), Float(b1.x), Float(b1.y)]
        vel = [Float(va.x), Float(va.y), Float(vb.x), Float(vb.y)]
        shape = [radius, soft, coupling, push]
    }
}

/// Owns the Metal objects. Main thread only (encoding); completion handlers only signal and record GPU time.
final class ParticlesGPU {
    /// Everything that is slow to make (device, queue, shader library, five pipeline states), built once, on a
    /// background queue: the frame path never compiles.
    struct Pipelines {
        let device: MTLDevice, queue: MTLCommandQueue
        let simulate: MTLComputePipelineState
        let drawPoints: MTLRenderPipelineState, drawGlows: MTLRenderPipelineState
        let fadePass: MTLRenderPipelineState, composite: MTLRenderPipelineState
    }
    enum Build { case pending, ready(Pipelines), failed }
    private static let buildLock = NSLock()
    private static var build: Build = .pending
    private static var started = false
    private static let buildGroup = DispatchGroup()
    private static var buildError: String?

    /// Start building the pipelines in the background (once).
    static func prewarm() {
        buildLock.lock()
        if started { buildLock.unlock(); return }
        started = true
        buildGroup.enter()
        buildLock.unlock()
        DispatchQueue.global(qos: .userInitiated).async {
            let r = makePipelines()
            buildLock.lock(); build = r; buildLock.unlock()
            buildGroup.leave()
        }
    }

    /// The pipelines: `.pending` while they are being built (unless `wait`), `.failed` without Metal or on an error.
    static func pipelines(wait: Bool) -> Build {
        prewarm()
        if wait { buildGroup.wait() }
        buildLock.lock(); defer { buildLock.unlock() }
        return build
    }

    private static func makePipelines() -> Build {
        guard let d = MTLCreateSystemDefaultDevice(), let q = d.makeCommandQueue() else { buildError = "no Metal device"; return .failed }
        let lib: MTLLibrary
        do { lib = try d.makeLibrary(source: ParticleShaders.source, options: nil) } catch {
            buildError = "\(error)"
            FileHandle.standardError.write("particles: shader compile failed: \(error)\n".data(using: .utf8)!)
            return .failed
        }
        guard let sim = lib.makeFunction(name: "simulate"), let s = try? d.makeComputePipelineState(function: sim) else { return .failed }
        func pipe(_ v: String, _ f: String, _ format: MTLPixelFormat, blend: (MTLBlendFactor, MTLBlendFactor)?) -> MTLRenderPipelineState? {
            guard let vf = lib.makeFunction(name: v), let ff = lib.makeFunction(name: f) else { return nil }
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = vf
            desc.fragmentFunction = ff
            guard let c = desc.colorAttachments[0] else { return nil }
            c.pixelFormat = format
            if let (src, dst) = blend {
                c.isBlendingEnabled = true
                c.sourceRGBBlendFactor = src; c.destinationRGBBlendFactor = dst
                c.sourceAlphaBlendFactor = src; c.destinationAlphaBlendFactor = dst
            }
            return try? d.makeRenderPipelineState(descriptor: desc)
        }
        guard let p = pipe("particleVertex", "particleFragment", .rgba16Float, blend: (.one, .one)),
              let g = pipe("glowVertex", "glowFragment", .rgba16Float, blend: (.one, .one)),
              let f = pipe("fullscreenVertex", "fadeFragment", .rgba16Float, blend: (.zero, .oneMinusSourceAlpha)),
              let c = pipe("fullscreenVertex", "compositeFragment", .bgra8Unorm, blend: nil) else { return .failed }
        return .ready(Pipelines(device: d, queue: q, simulate: s, drawPoints: p, drawGlows: g, fadePass: f, composite: c))
    }

    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let simulate: MTLComputePipelineState
    private let drawPoints: MTLRenderPipelineState
    private let drawGlows: MTLRenderPipelineState
    private let fadePass: MTLRenderPipelineState
    private let composite: MTLRenderPipelineState
    private(set) var buffer: MTLBuffer?
    private(set) var count = 0
    static let maxBones = 60
    private let seedLock = NSLock()
    private var seedGeneration = 0
    private var ready: (buffer: MTLBuffer, count: Int, size: CGSize, gen: Int)?
    private var latest: (n: Int, size: CGSize, bigBang: Bool, gen: Int)?
    private var workerRunning = false
    var failedCommandBuffers: Int { timing.failures }
    private var accum: MTLTexture?
    private var accumFresh = true
    private let inFlight = DispatchSemaphore(value: 3)
    private let timing = GPUTiming()
    var lastGPUMs: Double { timing.last }
    var meanGPUMs: Double { timing.mean }

    init(_ pl: Pipelines) {
        device = pl.device; queue = pl.queue; simulate = pl.simulate
        drawPoints = pl.drawPoints; drawGlows = pl.drawGlows; fadePass = pl.fadePass; composite = pl.composite
    }

    /// New particles, built on a background queue (or synchronously for the checks); `adoptSeed` swaps them in on the
    /// frame path once ready. A failed allocation keeps the previous buffer and count. Requests coalesce: one worker
    /// at a time builds only the latest request, and a build abandons itself (before allocating the buffer, and every
    /// 16k particles while filling) as soon as a newer request arrives. So repeated density changes or resets cost at
    /// most the one build in progress plus the last.
    func requestSeed(count n: Int, size: CGSize, bigBang: Bool, synchronous: Bool) {
        seedLock.lock()
        seedGeneration += 1
        latest = (n, size, bigBang, seedGeneration)
        let start = !workerRunning
        if start { workerRunning = true }
        seedLock.unlock()
        guard start else { return }
        if synchronous { seedWorker() } else { DispatchQueue.global(qos: .userInitiated).async { [weak self] in self?.seedWorker() } }
    }

    private func seedWorker() {
        while true {
            seedLock.lock()
            guard let req = latest else { workerRunning = false; seedLock.unlock(); return }
            latest = nil
            seedLock.unlock()
            let gen = req.gen
            let stale = { [unowned self] () -> Bool in self.seedLock.lock(); defer { self.seedLock.unlock() }; return gen != self.seedGeneration }
            guard let ps = Self.makeParticles(count: req.n, size: req.size, bigBang: req.bigBang, abandon: stale) else { continue }
            if stale() { continue }
            let buf = device.makeBuffer(bytes: ps, length: req.n * MemoryLayout<GPUParticle>.stride, options: .storageModeShared)
            seedLock.lock()
            // published only if it exists and is still the latest request (a failed allocation keeps the old field)
            if let buf, gen == seedGeneration { ready = (buf, req.n, req.size, gen) }
            seedLock.unlock()
        }
    }

    /// The seeded buffer if one is ready (main thread): returns the canvas size it was laid out for.
    func adoptSeed() -> CGSize? {
        seedLock.lock()
        var r = ready
        ready = nil
        // a buffer published for a request that has since been superseded is not adopted: the newer one follows
        if let x = r, x.gen != seedGeneration { r = nil }
        seedLock.unlock()
        guard let r else { return nil }
        buffer = r.buffer; count = r.count; accumFresh = true
        return r.size
    }

    static func makeParticles(count n: Int, size: CGSize, bigBang: Bool, abandon: () -> Bool = { false }) -> [GPUParticle]? {
        if abandon() { return nil }
        var rng = ParticleRNG(seed: 23)
        let w = Float(size.width), h = Float(size.height)
        let c = SIMD2<Float>(w / 2, h / 2)
        var ps = [GPUParticle](repeating: GPUParticle(pos: .zero, vel: .zero, home: .zero, seed: 0, heat: 0), count: n)
        for i in 0..<n {
            if i & 0x3FFF == 0, i > 0, abandon() { return nil }
            let home = SIMD2<Float>(Float(rng.next()) * (w + 48) - 24, Float(rng.next()) * (h + 48) - 24)
            let seed = Float(rng.next())
            if bigBang {
                let a = Float(rng.next()) * 2 * .pi, r = Float(rng.next()).squareRoot() * 24
                let dir = SIMD2<Float>(cos(a), sin(a))
                let speed = (0.25 + 1.1 * Float(rng.next())) * min(w, h) * 1.6
                ps[i] = GPUParticle(pos: c + dir * r, vel: dir * speed, home: home, seed: seed, heat: 1)
            } else {
                ps[i] = GPUParticle(pos: home, vel: .zero, home: home, seed: seed, heat: 0)
            }
        }
        return ps
    }

    enum Submit { case skipped, submitted(drew: Bool, effectsApplied: Bool) }

    /// One frame: simulate, then draw into `drawable` when one is given. The drawable comes from `DrawableSource`
    /// (acquired off the frame path); this never asks the layer for one. When `presentExpected` (a layer is attached)
    /// but the frame cannot be presented (no drawable, or no accumulation texture), the simulation still advances
    /// but the one-shot bursts in `params` are left out (`effectsApplied` false): the caller keeps them for a frame
    /// that is seen. A drawable taken and not presented is simply released.
    func encode(params: GPUParams, bones: [GPUBone], glows: [SIMD4<Float>], palette: [SIMD4<Float>], fade: Float, drawable: CAMetalDrawable?,
                presentExpected: Bool, blocking: Bool = false) -> Submit {
        guard let buffer, count > 0 else { return .skipped }
        // never wait on the frame path: with three frames already in flight, skip this one (the caller keeps its
        // one-shot changes for the next submit)
        guard inFlight.wait(timeout: blocking ? .distantFuture : .now()) == .success else { return .skipped }
        guard let cb = queue.makeCommandBuffer(), let ce = cb.makeComputeCommandEncoder() else { inFlight.signal(); return .skipped }
        // the target first: whether this frame will be seen decides whether its one-shot effects go in
        var target: (drawable: CAMetalDrawable, accum: MTLTexture)?
        if let drawable {
            let w = drawable.texture.width, h = drawable.texture.height
            if accum?.width != w || accum?.height != h {
                let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
                d.usage = [.renderTarget, .shaderRead]
                d.storageMode = .private
                accum = device.makeTexture(descriptor: d)
                accumFresh = true
            }
            if let accum { target = (drawable, accum) }
        }
        let seen = target != nil || !presentExpected
        var P = params
        if !seen { P.burst0 = .zero; P.burst1 = .zero }
        // the shader loops over exactly what is uploaded: at most `maxBones`, zero for the placeholder entry
        let uploaded = Array(bones.prefix(Self.maxBones))
        P.b.w = Float(uploaded.count)
        var bs = uploaded.isEmpty ? [GPUBone(a0: .zero, b0: .zero, a1: .zero, b1: .zero, va: .zero, vb: .zero, radius: 0, soft: 0, coupling: 0, push: 0)] : uploaded
        ce.setComputePipelineState(simulate)
        ce.setBuffer(buffer, offset: 0, index: 0)
        ce.setBytes(&P, length: MemoryLayout<GPUParams>.stride, index: 1)
        ce.setBytes(&bs, length: bs.count * MemoryLayout<GPUBone>.stride, index: 2)
        let tg = min(simulate.maxTotalThreadsPerThreadgroup, 256)
        ce.dispatchThreads(MTLSize(width: count, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: tg, height: 1, depth: 1))
        ce.endEncoding()

        var drew = false
        if let (drawable, accum) = target {
            do {
                var pal = palette
                var f = fade
                let rp = MTLRenderPassDescriptor()
                rp.colorAttachments[0].texture = accum
                rp.colorAttachments[0].loadAction = accumFresh ? .clear : .load
                rp.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
                rp.colorAttachments[0].storeAction = .store
                // `accumFresh` is cleared only once this frame commits (below): a frame given up before that leaves
                // the texture uninitialised, so the retry must clear it again
                guard let re = cb.makeRenderCommandEncoder(descriptor: rp) else { inFlight.signal(); return .skipped }
                do {
                    re.setRenderPipelineState(fadePass)
                    re.setFragmentBytes(&f, length: 4, index: 0)
                    re.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                    re.setRenderPipelineState(drawPoints)
                    re.setVertexBuffer(buffer, offset: 0, index: 0)
                    re.setVertexBytes(&P, length: MemoryLayout<GPUParams>.stride, index: 1)
                    re.setVertexBytes(&pal, length: pal.count * MemoryLayout<SIMD4<Float>>.stride, index: 2)
                    re.drawPrimitives(type: .point, vertexStart: 0, vertexCount: count)
                    if !glows.isEmpty {
                        var gl = Array(glows.prefix(16))
                        re.setRenderPipelineState(drawGlows)
                        re.setVertexBytes(&gl, length: gl.count * MemoryLayout<SIMD4<Float>>.stride, index: 0)
                        re.setVertexBytes(&P, length: MemoryLayout<GPUParams>.stride, index: 1)
                        re.setVertexBytes(&pal, length: pal.count * MemoryLayout<SIMD4<Float>>.stride, index: 2)
                        re.drawPrimitives(type: .point, vertexStart: 0, vertexCount: gl.count)
                    }
                    re.endEncoding()
                }
                let fp = MTLRenderPassDescriptor()
                fp.colorAttachments[0].texture = drawable.texture
                fp.colorAttachments[0].loadAction = .dontCare
                fp.colorAttachments[0].storeAction = .store
                guard let re = cb.makeRenderCommandEncoder(descriptor: fp) else {
                    // not committed: the simulation and the burst in it never run; the frame consumed nothing
                    inFlight.signal(); return .skipped
                }
                do {
                    re.setRenderPipelineState(composite)
                    re.setFragmentTexture(accum, index: 0)
                    re.setFragmentBytes(&pal, length: pal.count * MemoryLayout<SIMD4<Float>>.stride, index: 0)
                    re.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                    re.endEncoding()
                }
                accumFresh = false
                cb.present(drawable)
                drew = true
            }
        }
        let sem = inFlight, timing = timing
        cb.addCompletedHandler { b in
            if b.status == .error { timing.fail() } else { timing.add((b.gpuEndTime - b.gpuStartTime) * 1000) }
            sem.signal()
        }
        cb.commit()
        return .submitted(drew: drew, effectsApplied: seen)
    }

    func waitIdle() {
        guard let cb = queue.makeCommandBuffer() else { return }
        cb.commit()
        cb.waitUntilCompleted()
    }

    /// Copy of the particles (waits for the GPU). For checks only.
    func snapshot() -> [GPUParticle] {
        waitIdle()
        guard let buffer else { return [] }
        let p = buffer.contents().bindMemory(to: GPUParticle.self, capacity: count)
        return Array(UnsafeBufferPointer(start: p, count: count))
    }
}

/// Drawables for the particle layer, acquired OFF the frame path. `nextDrawable()` can block (until one of the
/// layer's drawables is free; with `allowsNextDrawableTimeout`, up to 1 s, then nil), so it is only ever called
/// on this helper's own serial queue: one request at a time, started as soon as the previous drawable has been
/// taken. The frame path calls `take`, which never waits: the prefetched drawable if there is one of the right
/// size, otherwise nil (that frame is not presented).
final class DrawableSource: @unchecked Sendable {
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "particles.drawables", qos: .userInteractive)
    private weak var layer: CAMetalLayer?
    private var ready: CAMetalDrawable?
    private var fetching = false
    /// Test seam: `take` returns nil this many more times (as if no drawable were available).
    var testRefusals = 0

    func setLayer(_ l: CAMetalLayer?) {
        lock.lock(); layer = l; ready = nil; lock.unlock()
        prefetch()
    }

    /// Start fetching the next drawable in the background, unless one is ready or on its way.
    func prefetch() {
        lock.lock()
        guard let layer, ready == nil, !fetching, layer.drawableSize.width >= 1, layer.drawableSize.height >= 1 else { lock.unlock(); return }
        fetching = true
        lock.unlock()
        queue.async { [weak self] in
            let d = layer.nextDrawable()
            guard let self else { return }
            self.lock.lock()
            if self.layer === layer { self.ready = d }
            self.fetching = false
            self.lock.unlock()
            if d == nil { self.queue.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.prefetch() } }
        }
    }

    /// The prefetched drawable if it matches `size` (pixels); never waits. Starts fetching the next one.
    func take(size: CGSize) -> CAMetalDrawable? {
        lock.lock()
        if testRefusals > 0 { testRefusals -= 1; lock.unlock(); return nil }
        var d = ready
        ready = nil
        lock.unlock()
        if let t = d?.texture, t.width != Int(size.width) || t.height != Int(size.height) { d = nil }   // stale size: drop it
        prefetch()
        return d
    }
}

private final class GPUTiming: @unchecked Sendable {
    private let lock = NSLock()
    private var _last = 0.0, sum = 0.0, n = 0, _failures = 0
    func add(_ ms: Double) { lock.lock(); _last = ms; sum += ms; n += 1; lock.unlock() }
    func fail() { lock.lock(); _failures += 1; lock.unlock() }
    var failures: Int { lock.lock(); defer { lock.unlock() }; return _failures }
    var last: Double { lock.lock(); defer { lock.unlock() }; return _last }
    var mean: Double { lock.lock(); defer { lock.unlock() }; return n > 0 ? sum / Double(n) : 0 }
}

// MARK: - CPU fallback (no Metal): the same rules on a few thousand particles

final class CPUField {
    static let count = 5000
    struct P { var pos: SIMD2<Float>; var vel: SIMD2<Float>; var home: SIMD2<Float>; var seed: Float; var heat: Float }
    private(set) var ps: [P] = []

    func step(dt: Double, time: Double, size: CGSize, rescale: SIMD2<Float>, bones: [GPUBone], knots: [SIMD4<Float>],
              bursts: [SIMD4<Float>], blows: [SIMD4<Float>], reseed: Bool) {
        let w = Float(size.width), h = Float(size.height)
        if reseed || ps.isEmpty {
            var rng = ParticleRNG(seed: 29)
            ps = (0..<Self.count).map { _ in
                let home = SIMD2<Float>(Float(rng.next()) * w, Float(rng.next()) * h)
                return P(pos: home, vel: .zero, home: home, seed: Float(rng.next()), heat: 0)
            }
        }
        let dt = Float(dt), om = ParticlesDemo.homeOmega
        for i in ps.indices {
            var q = ps[i]
            q.pos *= rescale; q.home *= rescale
            let a = Float(time) * 0.2 + q.home.x * 0.006
            let hv = SIMD2<Float>(cos(a + q.home.y * 0.004), sin(a * 0.7 - q.home.y * 0.005)) * ParticlesDemo.flowSpeed
            q.home += hv * dt
            if q.home.x < 0 { q.home.x += w; q.pos.x += w } else if q.home.x > w { q.home.x -= w; q.pos.x -= w }
            if q.home.y < 0 { q.home.y += h; q.pos.y += h } else if q.home.y > h { q.home.y -= h; q.pos.y -= h }
            var acc = om * om * (q.home - q.pos) + 2 * 0.55 * om * (hv - q.vel)
            for k in knots {
                let d = SIMD2(k.x, k.y) - q.pos, l = simd_length(d) + 1e-3
                if l < k.w {
                    let pull: Float = min(l, 300) * 30 * k.z
                    let swirl: Float = 900 * k.z * min(60 / l, 1)
                    acc += d / l * pull
                    acc += SIMD2<Float>(-d.y, d.x) / l * swirl
                }
            }
            for b in blows { let d = q.pos - SIMD2(b.x, b.y), l = simd_length(d) + 1e-3; if l < b.w { acc += d / l * b.z * (1 - l / b.w) } }
            q.vel += acc * dt
            for b in bones {
                let p = SIMD2(b.p1.x, b.p1.y), e = SIMD2(b.p1.z, b.p1.w) - p
                let u = min(max(simd_dot(q.pos - p, e) / max(simd_dot(e, e), 1e-3), 0), 1)
                let d = q.pos - (p + e * u), l = simd_length(d)
                if l < b.shape.x + b.shape.y {
                    let n = l > 1e-3 ? d / l : SIMD2(1, 0)
                    let fall = 1 - min(max((l - b.shape.x) / b.shape.y, 0), 1)
                    q.vel += (SIMD2(b.vel.x, b.vel.y) - q.vel) * min(b.shape.z * fall * fall * dt, 1) + n * b.shape.w * fall * fall * dt
                    if l < b.shape.x { q.pos = p + e * u + n * b.shape.x }
                }
            }
            for b in bursts { let d = q.pos - SIMD2(b.x, b.y), l = simd_length(d); if l < b.w { q.vel += (l > 0.5 ? d / l : SIMD2(1, 0)) * b.z * (0.4 + 0.6 * q.seed); q.heat = 1 } }
            // the same speed cap as the GPU, before the move, and the same recovery from a non-finite state
            let sp = simd_length(q.vel)
            if sp > 5000 { q.vel *= 5000 / sp }
            q.pos += q.vel * dt
            if !(q.pos.x.isFinite && q.pos.y.isFinite && q.vel.x.isFinite && q.vel.y.isFinite) { q.pos = q.home; q.vel = .zero }
            q.heat *= exp(-dt / 1.1)
            ps[i] = q
        }
    }
}

/// Deterministic generator for seeding (own copy: the demos' `SplitMix` lives in a file owned elsewhere).
struct ParticleRNG {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> Double {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z ^= z >> 31
        return Double(z >> 11) / Double(1 << 53)
    }
}
