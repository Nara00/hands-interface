import ACInteraction
import ACWire
import Metal
import Observation
import QuartzCore
import SwiftUI
import simd

/// "Put your hands in the water". By default a large body of water floats in the middle of the canvas (zero-g: held
/// together by a pull towards the centre, like its own gravity) and the hands run through it: every finger bone, a fan
/// of capsules across the palm and the forearm are moving colliders with their own velocity, so fingers poke, slice and
/// stir, pieces tear off and drift back to merge, and a fast swipe throws water. "Gravity" pours it into the tank and
/// tops it up to ~65% of the height, so the fingers are under the surface at the usual hand height. A pinch holds a
/// ball of water at the pinch point; opening the fingers lets it go with the hand's motion, a pinch taken back as a fist
/// (or lost) just drops it. 2D MLS-MPM on the GPU (`WaterShaders`); the water lives in the canvas plane, so hands act
/// exactly where the canvas shows them, and hand depth is not used.
/// Frame path: the GPU side is built off the main thread (the screen says "warming up" until it exists); each frame is
/// encoded from `step` and skipped, never waited for, when three frames are still on the GPU (its time and one-shot
/// events carry over to the next).
@MainActor final class WaterDemo: DemoActions {
    // MARK: tunables (grid units: one cell = 1, seconds; chosen on recorded takes, not yet with live hands)

    /// Cells across the canvas; the height follows the canvas aspect. The grid extends `margin` cells beyond the canvas
    /// on every side (the tank's walls sit just outside it, so the water meets the canvas edges).
    static let gridWidth = 224
    static let margin: Float = 2.5
    /// Depth of the pool with gravity (fraction of the height), and the floating body's area (fraction of the canvas).
    static let fillFraction: Float = 0.65
    static let blobFraction: Float = 0.24
    /// Pouring when gravity is switched on: particles per second, spout width (cells) and speed (cells/s).
    static let pourRate: Float = 30_000
    static let spoutWidth: Float = 30
    static let pourSpeed: Float = 250
    /// Longest substep (s): the pressure wave must not cross more than about a cell per substep.
    static let baseSubstep = 1.0 / 1200
    static let maxSubsteps = 20
    /// Where a hand gives way: a grid node packed past this many times the rest density lets water through the hand
    /// (two hands closing on a pocket of water would otherwise compress it without limit). At 2 a hand pressing water
    /// into the floor leaked (~400 particles inside it); at 4 it does not (0-14), and the crossing's packing is bounded.
    static let reliefDensity: Float = 4.0
    /// Pressure stops growing past this density ratio (stability).
    static let pressureRatioCap: Float = 2.5
    /// A substep may be this much longer than `baseSubstep` before another is added: a 120 Hz frame (8.33 ms, often
    /// 8.4) is 10 substeps, not 11.
    static let substepSlack = 1.05
    /// Cells/s^2. The canvas is ~25 cm tall on the default mapping, so real gravity would be ~5600 cells/s^2 at this grid;
    /// at a quarter of that every hand motion threw the pool to the ceiling (moon gravity).
    static let gravity: Float = 2000
    /// Zero-g: pull towards the centre per cell of distance (1/s^2), capped (cells/s^2). At 9 the recorded hands
    /// (a palm and forearm across a third of the canvas) tore the body into a lace over the whole canvas in 8 s; at 30
    /// it stays one body wrapped around the hand (snapshots at air-v1-a 60 s, 2026-12-08).
    static let pullStrength: Float = 30
    static let pullMax: Float = 1400
    static let restDensity: Float = 4          // particles per cell (2 x 2 lattice)
    static let stiffness: Float = 1.1e6
    static let gamma: Float = 3
    static let viscosityThin: Float = 1.5
    static let viscosityThick: Float = 110
    /// Damps compression only (a weakly compressible fluid otherwise rings), and a drag (1/s) on full cells only.
    static let bulkViscosity: Float = 60
    static let drag: Float = 0.7
    /// Negative pressure allowed (cohesion), as a fraction of the stiffness: none with gravity, a little in zero-g.
    static let tensionWithGravity: Float = 0.0
    static let tensionZeroG: Float = 0.004
    /// Fastest a particle may move, in cells per substep, and fastest a collider follows the hand (cells/s).
    static let maxCellsPerSubstep: Float = 0.6
    static let maxColliderSpeed: Float = 700
    /// Finger, palm and forearm capsule radii as fractions of the wrist-to-middle-knuckle length (finger ~6 mm on an
    /// adult hand, a little slimmer than real so water visibly runs between them), clamped in points.
    static let fingerRadius: CGFloat = 0.06
    static let palmRadius: CGFloat = 0.15
    static let forearmRadius: CGFloat = 0.30
    /// Coulomb friction coefficient between the water and the hand.
    static let friction: Float = 0.3
    /// Pinch ball: capture radius (cells), most particles one ball holds, spring (1/s^2) and damping (1/s).
    static let captureRadius: Float = 10
    static let maxCaptured: Float = 1000
    static let ballSpring: Float = 1600
    static let ballDamping: Float = 60

    struct Palette { let name: String; let shallow: SIMD4<Float>; let deep: SIMD4<Float>; let light: SIMD4<Float>; let opacity: Float }
    static let palettes: [Palette] = [
        Palette(name: "Ocean", shallow: [0.12, 0.50, 0.66, 1], deep: [0.010, 0.050, 0.120, 1], light: [0.70, 0.92, 1.0, 1], opacity: 0.85),
        Palette(name: "Lagoon", shallow: [0.10, 0.62, 0.52, 1], deep: [0.005, 0.075, 0.070, 1], light: [0.72, 1.0, 0.90, 1], opacity: 0.85),
        Palette(name: "Ink", shallow: [0.42, 0.30, 0.92, 1], deep: [0.040, 0.015, 0.110, 1], light: [0.88, 0.80, 1.0, 1], opacity: 0.9),
        Palette(name: "Mercury", shallow: [0.62, 0.66, 0.72, 1], deep: [0.080, 0.085, 0.100, 1], light: [1.0, 1.0, 1.0, 1], opacity: 1.0),
        Palette(name: "Amber", shallow: [0.95, 0.58, 0.14, 1], deep: [0.20, 0.050, 0.005, 1], light: [1.0, 0.90, 0.66, 1], opacity: 0.92),
    ]

    static let gravityItemID = "water.gravity", thickItemID = "water.thick", colourItemID = "water.colour"

    // MARK: state

    /// Set by the shell before every step: where the canvas shows each landmark.
    var mapping: ImageMapping?
    private(set) var paletteIndex = 0
    private(set) var gravityOn = false
    private(set) var thick = false
    private(set) var time = 0.0
    let hint = WaterHint()

    private let builder = WaterGPU.Builder.start()
    private(set) var gpu: WaterGPU?
    private weak var layer: CAMetalLayer?
    private var needsSeed = true
    private var gridSize: (w: Int, h: Int)?
    private var tracks: [Int: Track] = [:]
    private var slots: [Slot?] = [nil, nil]
    private var slotGeneration: [UInt32] = [0, 0]
    /// The one generation per slot whose water can be held on the GPU (the pinch that was current at the last
    /// submitted frame; 0: none) and how it ended (drop or throw), kept until a submitted frame has let it go
    /// (review 09, finding 13: a window of eight recent generations forgot a drop after eight reuses of the slot, and
    /// read it as a throw). Pinches that began and ended between two submitted frames never held any water.
    private var residentGeneration: [UInt32] = [0, 0]
    private var residentDrop: [Bool] = [false, false]
    private func endPinch(_ s: Int, drop: Bool) {
        if let g = slots[s]?.generation, g == residentGeneration[s] { residentDrop[s] = drop }
        slots[s] = nil
    }
    private var pendingCounterReset = SIMD2<Float>(0, 0)
    private var pendingDt = 0.0
    /// Substeps one frame may have (`WaterGovernor`): with the checks' synchronous frames it stays at `maxSubsteps`.
    private var governor = WaterGovernor(maxSubsteps: WaterDemo.maxSubsteps, substep: WaterDemo.baseSubstep * WaterDemo.substepSlack)
    private var substepCap: Int { synchronousForChecks ? Self.maxSubsteps : governor.cap }
    private var governorTuned = false
    /// Checks only: the governor learns the cadence from the ticks the check gives it, even if a display clock runs.
    var ignoreFrameClockForChecks = false
    /// Checks only: the governor's state (display interval it assumes, cap, ceiling, real and simulated time).
    var governorForChecks: WaterGovernor { governor }
    private var pourRemaining = 0
    private var colliderSpeed = WaterDemo.maxColliderSpeed
    private var lastHands = -10.0
    private var lastLog = 0.0
    private let logging = ProcessInfo.processInfo.environment["AIRCONTROL_WATER_LOG"] == "1"
    /// Development only: `AIRCONTROL_WATER_TUNE="stiffness=5e5,drag=0.5"` overrides the named constants.
    private let tuning: [String: Float] = {
        var out: [String: Float] = [:]
        for kv in (ProcessInfo.processInfo.environment["AIRCONTROL_WATER_TUNE"] ?? "").split(separator: ",") {
            let p = kv.split(separator: "=")
            if p.count == 2, let v = Float(p[1]) { out[String(p[0])] = v }
        }
        return out
    }()
    private func tuned(_ name: String, _ value: Float) -> Float { tuning[name] ?? value }
    /// Checks only: capsules given directly in grid units (segment ends and radius), moved like a hand's.
    var scripted: [(a: SIMD2<Float>, b: SIMD2<Float>, r: Float)] = []
    private var scriptedPrev: [(a: SIMD2<Float>, b: SIMD2<Float>)] = []
    /// Checks only: every frame waits for the GPU (admission and completion) instead of being skipped.
    var synchronousForChecks = false

    private(set) var stats = Stats()
    struct Stats {
        var steps = 0, skipped = 0, substeps = 0, maxSubsteps = 0, pinches = 0, thrown = 0, drops = 0, maxCapsules = 0, frames = 0
        var menuChoices = 0, warmingFrames = 0, poured = 0
        /// Largest capsule displacement per substep over the limit it must respect (<= 1 always: finding 24).
        var worstSubstepDisplacementOverLimit: Float = 0
    }

    struct Track {
        var pts: [SIMD2<Float>] = []        // landmarks, smoothed, grid units
        var submitted: [SIMD2<Float>] = []  // where the colliders were on the last submitted frame
        var palmLen: Float = 30
        var pinch = SIMD2<Float>(0, 0)
        var pinchPrev = SIMD2<Float>(0, 0)
        var pinchVel = SIMD2<Float>(0, 0)
        var pinchSeen = false
        /// 0 when the hand appears (or jumps) ... 1: its capsules grow in rather than appear inside the water at once.
        var presence: Float = 0
        /// Radii as the water sees them (grid units): they grow no faster than the colliders may move.
        var fingerR: Float = 0, palmR: Float = 0, armR: Float = 0
    }

    /// A pinch holding water. `generation` tags the GPU ownership: water held by an earlier pinch in this slot is let go
    /// even if the slot is reused before a frame with it free reaches the GPU (review 06, finding 20).
    struct Slot { var pointer: Int; var pos: SIMD2<Float>; var vel: SIMD2<Float>; var generation: UInt32 }

    init() {
        if let i = Int(ProcessInfo.processInfo.environment["AIRCONTROL_WATER_PALETTE"] ?? "") { paletteIndex = min(max(i, 0), Self.palettes.count - 1) }
        if ProcessInfo.processInfo.environment["AIRCONTROL_WATER_GRAVITY"] == "1" { gravityOn = true }
    }

    // MARK: DemoActions

    func reset() {
        needsSeed = true
        releaseAll(drop: true)
        tracks.removeAll()
    }

    var menuItems: [MenuItem] {
        [MenuItem(id: Self.gravityItemID, title: gravityOn ? "Zero-g" : "Gravity", symbol: gravityOn ? "sparkles" : "arrow.down.to.line"),
         MenuItem(id: Self.thickItemID, title: thick ? "Thin" : "Thick", symbol: thick ? "drop" : "drop.fill"),
         MenuItem(id: Self.colourItemID, title: "Colour", symbol: "paintpalette")]
    }

    func perform(_ item: MenuItem) {
        stats.menuChoices += 1
        switch item.id {
        case Self.gravityItemID:
            gravityOn.toggle()
            // switching gravity on pours the tank full (to `fillFraction`)
            if gravityOn, let gpu { pourRemaining = max(gpu.capacity - gpu.count, 0) } else { pourRemaining = 0 }
        case Self.thickItemID: thick.toggle()
        case Self.colourItemID: paletteIndex = (paletteIndex + 1) % Self.palettes.count
        default: break
        }
    }

    /// Whatever the hands hold is dropped (not thrown).
    func cancelInteraction() {
        releaseAll(drop: true)
        tracks.removeAll()
    }

    private func releaseAll(drop: Bool) {
        for s in 0..<2 where slots[s] != nil { endPinch(s, drop: drop) }
    }

    func attach(_ l: CAMetalLayer) { layer = l; l.device = gpu?.device ?? MTLCreateSystemDefaultDevice() }
    /// Checks only: draw nowhere again.
    func detachForChecks() { layer = nil }

    var count: Int { gpu?.count ?? 0 }
    var paletteName: String { Self.palettes[paletteIndex].name }

    /// Checks only: wait for the GPU side to be built.
    func adoptGPUForChecks() -> WaterGPU? { if gpu == nil { gpu = builder.wait() }; return gpu }

    private func playSound(_ e: SoundEffect, gain: Float, pitch: Float) {
        guard layer != nil else { return }
        SoundEngine.shared.play(e, gain: gain, pitch: pitch)
    }

    // MARK: step

    func step(_ input: InputFrame, dt rawDt: Double, size: CGSize) {
        guard size.width > 10, size.height > 10 else { return }
        if gpu == nil {
            // the pipelines are compiled off the main thread; until then the screen says so
            gpu = builder.take()
            if let g = gpu { layer?.device = g.device }
        }
        guard let gpu else {
            stats.warmingFrames += 1
            hint.update(phase: builder.failed ? .unavailable(builder.failure ?? "") : .warming)
            return
        }
        hint.update(phase: .ready)
        let dt = min(max(rawDt, 1.0 / 480), 1.0 / 20)
        time += dt
        stats.frames += 1

        // the tank: a fixed grid for this canvas aspect (a new aspect, or Reset, lays the water out again)
        let vw = Self.gridWidth
        let vh = min(max(Int((Double(vw) * size.height / size.width).rounded()), 60), 300)
        let gw = vw + 5, gh = vh + 5
        if gridSize == nil || gridSize!.h != gh || needsSeed {
            let pool = Self.poolLayout(gridW: gw, gridH: gh, fill: tuned("fill", Self.fillFraction), g: tuned("gravity", Self.gravity),
                                       K: tuned("stiffness", Self.stiffness), gamma: tuned("gamma", Self.gamma))
            let layout = gravityOn ? pool : Self.blobLayout(gridW: gw, gridH: gh, fraction: tuned("blob", Self.blobFraction))
            if gpu.configure(gridW: gw, gridH: gh, capacity: pool.count, layout: layout) {
                gridSize = (gw, gh)
                releaseAll(drop: true)
                tracks.removeAll(); scriptedPrev = []
                pendingDt = 0
                pourRemaining = 0
                needsSeed = false
            }
            // on failure the previous tank stays and the next frame tries again
        }
        guard let grid = gridSize else { return }
        let cell = SIMD2<Float>(Float(size.width) / Float(grid.w - 5), Float(size.height) / Float(grid.h - 5))
        let m = SIMD2<Float>(repeating: Self.margin)
        colliderSpeed = tuned("collider", Self.maxColliderSpeed)

        // --- hands -> tracks and pinch slots
        var live = Set<Int>()
        for p in input.pointers {
            live.insert(p.id)
            var tr = tracks[p.id] ?? Track()
            let raw = landmarks(p, input: input, size: size).map { SIMD2<Float>(Float($0.x), Float($0.y)) / cell + m }
            if tr.pts.count != raw.count {
                tr.pts = raw; tr.submitted = raw; tr.presence = 0
            } else {
                let a = Float(1 - exp(-dt / 0.010))
                for i in raw.indices { tr.pts[i] += (raw[i] - tr.pts[i]) * a }
            }
            if raw.count == 21 { tr.palmLen = max(simd_length((tr.pts[0] - tr.pts[9]) * cell), 20) }
            let pinchAt = p.isMouse ? p.pos : p.pinchPos
            let pa = SIMD2<Float>(Float(pinchAt.x * size.width), Float(pinchAt.y * size.height)) / cell + m
            if !tr.pinchSeen { tr.pinch = pa; tr.pinchPrev = pa; tr.pinchSeen = true }
            tr.pinchPrev = tr.pinch
            tr.pinch += (pa - tr.pinch) * Float(1 - exp(-dt / 0.012))
            let v = (tr.pinch - tr.pinchPrev) / Float(dt)
            tr.pinchVel += (v - tr.pinchVel) * Float(1 - exp(-dt / 0.03))
            tracks[p.id] = tr

            // pinch slots: hold while pinching; let go (thrown) when the fingers open, drop when cancelled
            let slot = slots.firstIndex { $0?.pointer == p.id }
            if p.isPinching {
                if let s = slot {
                    slots[s]!.pos = tr.pinch; slots[s]!.vel = clampSpeed(tr.pinchVel)
                } else if let s = slots.firstIndex(where: { $0 == nil }) {
                    // a new generation: what an earlier pinch of this slot held is released (as its own release said:
                    // `residentDrop`) and never follows this hand
                    slotGeneration[s] = slotGeneration[s] % 4_000_000 + 1
                    slots[s] = Slot(pointer: p.id, pos: tr.pinch, vel: clampSpeed(tr.pinchVel), generation: slotGeneration[s])
                    pendingCounterReset[s] = 1
                    stats.pinches += 1
                    playSound(.grab, gain: 0.25, pitch: 0.9)
                    if logging { FileHandle.standardError.write("water: pinch began \(String(format: "%.2f", time)) s after the demo started\n".data(using: .utf8)!) }
                }
            } else if let s = slot {
                let drop = p.cancelled || p.cancelledAsFist
                endPinch(s, drop: drop)
                if drop { stats.drops += 1 } else { stats.thrown += 1; playSound(.release, gain: 0.25, pitch: 0.85) }
            }
        }
        for id in tracks.keys where !live.contains(id) { tracks[id] = nil }
        for s in 0..<2 { if let sl = slots[s], !live.contains(sl.pointer) { endPinch(s, drop: true); stats.drops += 1 } }
        if !input.pointers.isEmpty { lastHands = time }
        hint.update(visible: time - lastHands > 1.5, zeroG: !gravityOn)

        // never more time than the substeps this frame may have can cover: the simulation slows down rather than takes
        // longer steps or more of them (catching up a skipped frame with twice the work made the next frame late too:
        // runs that stayed in that state cost 2x)
        if !governorTuned { governor.budgetFraction = Double(tuned("budget", 0.75)); governorTuned = true }
        if !synchronousForChecks {
            // the display's own interval when its clock runs (review 09, finding 12); otherwise learnt from the ticks
            let clock = FrameClock.shared
            governor.observe(gpu: gpu, dt: dt, displayInterval: clock.isRunning && !ignoreFrameClockForChecks ? clock.interval : nil, log: logging)
        }
        pendingDt = min(pendingDt + dt, Self.baseSubstep * Double(substepCap) * Self.substepSlack)
        let frameDt = Float(pendingDt)

        // --- radii first: they set how far a collider may move per substep
        let cellPt = Float(cell.x)
        struct HandShape { var id: Int; var fr: Float; var pr: Float; var ar: Float; var pinching: Bool; var isHand: Bool }
        var shapes: [HandShape] = []
        for p in input.pointers {
            guard var tr = tracks[p.id] else { continue }
            // a pointer's `ended` frame may be the terminal state of a hand that is gone: no capsules
            if p.ended && !p.isPinching { continue }
            // a jump (a hand appearing, a tracking glitch) moves the capsules without sweeping the water
            let jump = zip(tr.pts, tr.submitted).map { simd_length($0 - $1) }.max() ?? 0
            if jump > Float(grid.w) * 0.2 { tr.submitted = tr.pts; tr.presence = 0 }
            // A hand that appears (or jumps) inside the water would push everything inside its capsules out in one
            // substep, an explosion (seen on demo3d-a around 173 s): its capsules grow in over 150 ms, and no radius grows
            // faster than a collider may move (a hand brought close to the camera balloons on the canvas).
            tr.presence = min(tr.presence + Float(dt) / 0.15, 1)
            let grow = colliderSpeed * Float(dt) * 0.5
            tr.fingerR = min(min(max(Float(Self.fingerRadius) * tr.palmLen, 5), 40) / cellPt, tr.fingerR + grow)
            tr.palmR = min(min(max(Float(Self.palmRadius) * tr.palmLen, 8), 110) / cellPt, tr.palmR + grow)
            tr.armR = min(min(max(Float(Self.forearmRadius) * tr.palmLen, 14), 160) / cellPt, tr.armR + grow)
            tracks[p.id] = tr
            if tr.pts.count == 21 {
                shapes.append(HandShape(id: p.id, fr: tr.fingerR * tr.presence, pr: tr.palmR * tr.presence, ar: tr.armR * tr.presence,
                                        pinching: p.isPinching, isHand: true))
            } else if !p.isPinching {
                shapes.append(HandShape(id: p.id, fr: 16 / cellPt * tr.presence, pr: 0, ar: 0, pinching: false, isHand: false))
            }
        }
        // Per substep no capsule may move more than half its radius (at least 0.25 cell) nor faster than the water may
        // (`maxCellsPerSubstep`). The frame's motion is clamped to what the most substeps can cover, so the cap on the
        // substep count can never break that limit (review 06, finding 24).
        func limit(_ r: Float) -> Float { min(max(0.5 * r, 0.25), Self.maxCellsPerSubstep) }
        var lmin = Self.maxCellsPerSubstep
        for s in shapes { lmin = min(lmin, limit(s.fr)); if s.isHand { lmin = min(lmin, limit(s.pr), limit(s.ar)) } }
        for s in scripted { lmin = min(lmin, limit(s.r)) }
        let reach = min(colliderSpeed * frameDt, Float(substepCap) * lmin)
        func follow(_ from: SIMD2<Float>, _ to: SIMD2<Float>) -> SIMD2<Float> {
            let d = to - from, l = simd_length(d)
            return l > reach ? from + d * (reach / l) : to
        }

        // --- capsules from where each collider was on the last submitted frame to where it is now (at most `reach`)
        var caps: [WaterCapsule] = []
        var maxDisp: Float = 0
        func add(_ a0: SIMD2<Float>, _ b0: SIMD2<Float>, _ a1: SIMD2<Float>, _ b1: SIMD2<Float>, r: Float) {
            guard r > 0.05 else { return }
            let va = clampSpeed((a1 - a0) / frameDt), vb = clampSpeed((b1 - b0) / frameDt)
            caps.append(WaterCapsule(p0: [a0.x, a0.y, b0.x, b0.y], p1: [a1.x, a1.y, b1.x, b1.y], vel: [va.x, va.y, vb.x, vb.y],
                                     shape: [r, Self.friction, 0, 0]))
            maxDisp = max(maxDisp, simd_length(a1 - a0), simd_length(b1 - b0))
        }
        var used: [Int: [SIMD2<Float>]] = [:]
        let tankSpan = Float(grid.w + grid.h)
        for s in shapes {
            guard let tr = tracks[s.id] else { continue }
            var from = tr.submitted, target = tr.pts
            if s.isHand {
                // the forearm: from the wrist away from the fingers, long enough to leave the canvas (an arm entering the
                // scene, so no water creeps under a floating wrist). Its far end is landmark 21.
                // It ends just past the tank wall (a longer arm would swing its far end a long way whenever the hand
                // turns, and every such frame would need the most substeps).
                func elbow(_ q: [SIMD2<Float>]) -> SIMD2<Float> {
                    let d0 = q[0] - q[9], l = simd_length(d0)
                    let d = l > 1e-3 ? d0 / l : SIMD2<Float>(0, 1)
                    var t = tankSpan
                    if d.x > 1e-4 { t = min(t, (Float(grid.w) - q[0].x) / d.x) } else if d.x < -1e-4 { t = min(t, -q[0].x / d.x) }
                    if d.y > 1e-4 { t = min(t, (Float(grid.h) - q[0].y) / d.y) } else if d.y < -1e-4 { t = min(t, -q[0].y / d.y) }
                    return q[0] + d * (max(t, 0) + s.ar + 4)
                }
                if from.count == 21 { from.append(elbow(from)) } else if from.count < 21 { continue }
                target.append(elbow(target))
            }
            let to = zip(from, target).map { follow($0, $1) }
            used[s.id] = Array(to.prefix(tr.pts.count))
            if s.isHand {
                for (i, j, palm) in Self.handBones {
                    if s.pinching, Self.pinchBones.contains(i * 32 + j) { continue }
                    add(from[i], from[j], to[i], to[j], r: palm ? s.pr : s.fr)
                }
                add(from[0], from[21], to[0], to[21], r: s.ar)
            } else if let c = to.first, let c0 = from.first {
                add(c0, c0, c, c, r: s.fr)
            }
        }
        if scriptedPrev.count != scripted.count { scriptedPrev = scripted.map { ($0.a, $0.b) } }
        let scriptedTo = scripted.enumerated().map { (follow(scriptedPrev[$0.offset].a, $0.element.a), follow(scriptedPrev[$0.offset].b, $0.element.b)) }
        for (k, s) in scripted.enumerated() { add(scriptedPrev[k].a, scriptedPrev[k].b, scriptedTo[k].0, scriptedTo[k].1, r: s.r) }
        stats.maxCapsules = max(stats.maxCapsules, caps.count)

        // substeps: short enough for the pressure wave, and for the colliders (see `limit`)
        let n1 = Int((pendingDt / (Self.substepSlack / Double(tuned("substepsPerSecond", Float(1 / Self.baseSubstep))))).rounded(.up))
        let n2 = caps.isEmpty ? 1 : Int((maxDisp / lmin).rounded(.up))
        let n = min(max(n1, n2, 2), substepCap)
        let sub = frameDt / Float(n)
        if !caps.isEmpty { stats.worstSubstepDisplacementOverLimit = max(stats.worstSubstepDisplacementOverLimit, maxDisp / Float(n) / lmin) }

        var P = WaterSimParams()
        P.grid = [Float(grid.w), Float(grid.h), sub, 0]        // the particle count is set by `encode`
        let K = tuned("stiffness", Self.stiffness)
        P.phys = [0, gravityOn ? tuned("gravity", Self.gravity) : 0, K, Self.restDensity]
        P.phys2 = [thick ? tuned("thick", Self.viscosityThick) : tuned("thin", Self.viscosityThin),
                   (gravityOn ? tuned("tension", Self.tensionWithGravity) : tuned("tensionZeroG", Self.tensionZeroG)) * K,
                   min(Self.maxCellsPerSubstep / sub, 1500), 0]
        P.sub = [0, 1, frameDt, tuned("gamma", Self.gamma)]
        func att(_ s: Int) -> (SIMD4<Float>, SIMD4<Float>) {
            // the resident generation and its ending, as one exact float (generation x 2 + drop; < 2^24)
            let drop = residentGeneration[s] == 0 ? 0 : Float(residentGeneration[s] * 2 + (residentDrop[s] ? 1 : 0))
            if let sl = slots[s] { return ([sl.pos.x, sl.pos.y, 1, Self.captureRadius], [sl.vel.x, sl.vel.y, Float(sl.generation), drop]) }
            return ([0, 0, 0, 0], [0, 0, Float(slotGeneration[s]), drop])
        }
        (P.att0, P.attv0) = att(0)
        (P.att1, P.attv1) = att(1)
        P.misc = [Self.ballSpring, Self.ballDamping, Self.maxCaptured, 0]
        P.extra = [tuned("bulk", Self.bulkViscosity), tuned("drag", Self.drag), tuned("relief", Self.reliefDensity), tuned("ratioCap", Self.pressureRatioCap)]
        P.pull = gravityOn ? .zero : [Float(grid.w) / 2, Float(grid.h) / 2, tuned("pull", Self.pullStrength), Self.pullMax]

        let pal = Self.palettes[paletteIndex]
        var L = WaterLook()
        L.view = [Float(size.width), Float(size.height), Float(grid.w), Float(grid.h)]
        L.field = [0, 0, 0, Float(time.truncatingRemainder(dividingBy: 1000))]
        L.shallow = pal.shallow; L.deep = pal.deep; L.light = pal.light
        L.shade = [0.006, pal.name == "Mercury" ? 1.4 : 0.9, 140, 420]
        L.misc = [0, 1, pal.name == "Mercury" ? 0.12 : 0.32, pal.opacity]   // count and box: from the upload, in `encode`
        L.frame = [Self.margin, 0, 0, 0]

        var frame = WaterGPU.Frame(params: P, substeps: n, capsules: caps, resetCounters: pendingCounterReset, look: L)
        frame.wantDiagnostics = logging
        if pourRemaining > 0 {
            frame.pour = min(pourRemaining, max(Int(Self.pourRate * frameDt), 1))
            frame.spout = [Float(grid.w) / 2, Self.margin + 2, Self.spoutWidth, Self.pourSpeed]
        }
        let result = gpu.encode(frame, target: layer, synchronous: synchronousForChecks)
        switch result {
        case .skipped:
            stats.skipped += 1
        case .submitted:
            governor.submitted(simulated: Double(frameDt))
            // this frame let go of every generation that was not current; what is held now is what the GPU holds
            for s in 0..<2 { residentGeneration[s] = slots[s]?.generation ?? 0; residentDrop[s] = false }
            stats.steps += 1
            stats.substeps += n
            stats.maxSubsteps = max(stats.maxSubsteps, n)
            pendingDt = 0
            pendingCounterReset = .zero
            pourRemaining -= frame.pour; stats.poured += frame.pour
            for id in tracks.keys { tracks[id]!.submitted = used[id] ?? tracks[id]!.pts }
            scriptedPrev = scriptedTo
        }
        if logging, time - lastLog > 2 {
            lastLog = time
            FileHandle.standardError.write("water: \(summary) \(gpu.diagnostics.latest)\n".data(using: .utf8)!)
        }
    }

    private func clampSpeed(_ v: SIMD2<Float>) -> SIMD2<Float> {
        let l = simd_length(v)
        guard l.isFinite else { return .zero }
        return l > colliderSpeed ? v * (colliderSpeed / l) : v
    }

    // MARK: layouts (CPU, at Reset or a new canvas aspect)

    /// The pool with gravity: 2 x 2 per cell across, rows from the floor up, each packed as the water above compresses it
    /// (hydrostatic), so it starts at rest instead of settling.
    static func poolLayout(gridW w: Int, gridH h: Int, fill: Float, g: Float, K: Float, gamma: Float) -> [SIMD2<Float>] {
        let nx = (w - 5) * 2 + 1
        let ny = max(Int(fill * Float(h - 5) * 2), 2)
        var ratios = [Float](repeating: 1, count: ny)
        var depth: Float = 0
        for _ in 0..<3 {    // the depth of each row depends on the spacing of the rows above it: iterate
            var y: Float = 0
            for i in 0..<ny { ratios[i] = powf(1 + restDensity * g * (y + 0.25) / max(K, 1), 1 / max(gamma, 0.1)); y += 0.5 / ratios[i] }
            depth = y
        }
        var out: [SIMD2<Float>] = []
        out.reserveCapacity(nx * ny)
        var y = Float(h) - 2.5 - depth
        var rng = ParticleRNG(seed: 41)
        for i in 0..<ny {
            let step = 0.5 / ratios[i]
            for ix in 0..<nx {
                out.append([2.5 + (Float(ix) + 0.5) * 0.5 + Float(rng.next() - 0.5) * 0.24, y + step / 2 + Float(rng.next() - 0.5) * 0.24 * step / 0.5])
            }
            y += step
        }
        return out
    }

    /// The floating body: a jittered 2 x 2 lattice in a disc at the centre covering `fraction` of the canvas.
    static func blobLayout(gridW w: Int, gridH h: Int, fraction: Float) -> [SIMD2<Float>] {
        let vw = Float(w - 5), vh = Float(h - 5)
        let r = (fraction * vw * vh / .pi).squareRoot()
        let c = SIMD2<Float>(Float(w) / 2, Float(h) / 2)
        var out: [SIMD2<Float>] = []
        var rng = ParticleRNG(seed: 43)
        var y = c.y - r + 0.25
        while y < c.y + r {
            var x = c.x - r + 0.25
            while x < c.x + r {
                let p = SIMD2<Float>(x + Float(rng.next() - 0.5) * 0.24, y + Float(rng.next() - 0.5) * 0.24)
                if simd_length(p - c) < r { out.append(p) }
                x += 0.5
            }
            y += 0.5
        }
        return out
    }

    /// Landmarks of a pointer in canvas points (21 for a hand, 1 for the mouse). Same placement as the particle field.
    private func landmarks(_ p: Pointer, input: InputFrame, size: CGSize) -> [CGPoint] {
        guard let h = p.hand else { return [p.px(size)] }
        let m = mapping ?? ImageMapping()
        func px(_ q: CGPoint) -> CGPoint { CGPoint(x: q.x * size.width, y: q.y * size.height) }
        var pts = (0..<21).map { i in px(m.map(SIMD2(Double(h.landmarks[3 * i]), Double(h.landmarks[3 * i + 1])))) }
        if mapping == nil {
            let w = max(Int(input.imageSize.width), 1), hh = max(Int(input.imageSize.height), 1)
            let c = HandGeometry(h, imageWidth: w, imageHeight: hh).palmCentre
            let cm = px(m.map(SIMD2(Double(c.x) / Double(w), Double(c.y) / Double(hh))))
            let d = p.px(size) - cm
            pts = pts.map { $0 + d }
        }
        return pts
    }

    /// (from, to, isPalm): the finger bones, and a fan from the wrist to the knuckles that makes the palm solid. (The
    /// forearm is added separately.)
    static let handBones: [(Int, Int, Bool)] = [
        (1, 2, false), (2, 3, false), (3, 4, false),
        (5, 6, false), (6, 7, false), (7, 8, false), (9, 10, false), (10, 11, false), (11, 12, false),
        (13, 14, false), (14, 15, false), (15, 16, false), (17, 18, false), (18, 19, false), (19, 20, false),
        (0, 1, true), (0, 5, true), (0, 9, true), (0, 13, true), (0, 17, true), (1, 5, false), (5, 9, false), (9, 13, false), (13, 17, false),
    ]
    /// Thumb and index distal bones: left out while pinching, so the ball can sit between the fingertips.
    static let pinchBones: Set<Int> = [2 * 32 + 3, 3 * 32 + 4, 6 * 32 + 7, 7 * 32 + 8]

    var summary: [String: Any] {
        guard let gpu else { return ["metal": false, "warmingFrames": stats.warmingFrames, "unavailable": builder.failure ?? ""] }
        func r(_ x: Double) -> Double { (x * 1000).rounded() / 1000 }
        return ["metal": true, "particles": gpu.count, "capacity": gpu.capacity, "grid": "\(gpu.gridW)x\(gpu.gridH)", "frames": stats.frames,
                "steps": stats.steps, "skippedSteps": stats.skipped, "warmingFrames": stats.warmingFrames,
                "meanSubsteps": stats.steps > 0 ? r(Double(stats.substeps) / Double(stats.steps)) : 0,
                "substepCap": governor.cap, "lowestShareOfRealTime": governor.lowestScale, "timeScale": r(governor.timeScale),
                "governorBudgetMs": r(governor.budgetMs), "governorIntervalMs": r(governor.interval * 1000), "skippedGPUBusy": gpu.skippedGPUBusy,
                "maxSubsteps": stats.maxSubsteps, "worstStepGPUms": r(gpu.timing.worst), "meanStepGPUms": r(gpu.timing.mean),
                "meanSimGPUms": r(gpu.simTiming.mean), "worstSimGPUms": r(gpu.simTiming.worst),
                "meanRenderGPUms": r(gpu.renderTiming.mean), "worstRenderGPUms": r(gpu.renderTiming.worst),
                // frames: ticks; simulated (submitted); presented; not presented (no drawable ready); skipped (GPU busy)
                "framesSimulated": gpu.framesSimulated, "framesPresented": gpu.framesPresented,
                "framesNotPresented": gpu.notPresented,
                "drawableWaitOffFramePathMeanMs": r(gpu.drawables.wait.mean), "drawableWaitOffFramePathWorstMs": r(gpu.drawables.wait.worst),
                "pinches": stats.pinches, "throws": stats.thrown, "drops": stats.drops, "maxCapsules": stats.maxCapsules,
                "poured": stats.poured, "worstSubstepDisplacementOverLimit": r(Double(stats.worstSubstepDisplacementOverLimit)),
                "nanResets": gpu.nanResets, "gridNonFinite": gpu.gridNonFinite, "failedCommandBuffers": gpu.timing.failures,
                "gravity": gravityOn, "thick": thick, "palette": paletteName, "menuChoices": stats.menuChoices]
    }
}

/// Hint and state line: "warming up" until the GPU side exists, then a quiet hint while no hand has been seen.
@Observable final class WaterHint {
    enum Phase: Equatable { case warming, ready, unavailable(String) }
    private(set) var visible = true
    private(set) var zeroG = true
    private(set) var phase: Phase = .warming
    func update(visible v: Bool, zeroG z: Bool) {
        if v != visible { visible = v }
        if z != zeroG { zeroG = z }
    }
    func update(phase p: Phase) { if p != phase { phase = p } }
}

// MARK: - view

struct WaterView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        DemoContainer {
            ZStack {
                Color.black
                WaterMetalView(demo: model.water)
                WaterHintLine(hint: model.water.hint)
            }
        } chrome: {
            DemoHeader(screen: .water) {
                Button { model.water.perform(MenuItem(id: WaterDemo.colourItemID, title: "", symbol: "")) } label: { Label("Colour", systemImage: "paintpalette") }
                Button { model.water.perform(MenuItem(id: WaterDemo.gravityItemID, title: "", symbol: "")) } label: { Label("Gravity", systemImage: "arrow.down.to.line") }
                Button { model.water.perform(MenuItem(id: WaterDemo.thickItemID, title: "", symbol: "")) } label: { Label("Thick", systemImage: "drop.fill") }
                Button { model.water.reset() } label: { Label("Reset", systemImage: "arrow.counterclockwise") }
            }
        }
    }
}

private struct WaterHintLine: View {
    let hint: WaterHint
    var text: String {
        switch hint.phase {
        case .warming: return "Warming up the water…"
        case .unavailable(let why): return "Water needs Metal (\(why))"
        case .ready: return hint.zeroG ? "Run your fingers through the water  ·  pinch to hold a piece  ·  let go to throw"
                                       : "Dip your hands in  ·  pinch to scoop  ·  let go to throw"
        }
    }
    var body: some View {
        VStack {
            Spacer()
            Text(text)
                .font(.system(size: 14, weight: .medium, design: .rounded))
                .foregroundStyle(.white.opacity(0.42))
                .padding(.bottom, 34)
        }
        .opacity(hint.visible || hint.phase != .ready ? 1 : 0)
        .animation(.easeInOut(duration: 0.6), value: hint.visible)
        .allowsHitTesting(false)
    }
}

/// A layer-hosting view whose CAMetalLayer the demo draws into from `step` (no display link of its own).
final class WaterLayerView: NSView {
    let metalLayer = CAMetalLayer()
    override init(frame: NSRect) {
        super.init(frame: frame)
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.framebufferOnly = true
        metalLayer.isOpaque = true
        metalLayer.maximumDrawableCount = 3
        metalLayer.displaySyncEnabled = true
        metalLayer.allowsNextDrawableTimeout = true
        metalLayer.backgroundColor = NSColor.black.cgColor
        layer = metalLayer
        wantsLayer = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() { super.layout(); resize() }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); resize() }
    private func resize() {
        let s = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        CATransaction.begin(); CATransaction.setDisableActions(true)
        metalLayer.contentsScale = s
        metalLayer.drawableSize = CGSize(width: max(bounds.width * s, 1), height: max(bounds.height * s, 1))
        CATransaction.commit()
    }
}

struct WaterMetalView: NSViewRepresentable {
    let demo: WaterDemo
    func makeNSView(context: Context) -> WaterLayerView {
        let v = WaterLayerView(frame: .zero)
        demo.attach(v.metalLayer)
        return v
    }
    func updateNSView(_ v: WaterLayerView, context: Context) { demo.attach(v.metalLayer) }
}

/// Keeps each frame's GPU work (simulation + picture) inside the refresh interval, by the number of substeps a frame
/// may have. Fewer substeps than real time needs means the water moves slower than real time (and a fast hand's capsule
/// trails it); it never takes longer steps, so it cannot go unstable.
///
/// It steers on the deadline, not on a fixed share of the interval: an Apple GPU's clock follows its load, so with less
/// work it runs slower and the same work measures longer. A governor holding the GPU time at 60 % of the interval cut
/// the work, the clock dropped, the time stayed, and it cut again down to its floor (measured 2026-12-08: 4 substeps,
/// the water at 45 % of real time, on an idle machine where the full 10 fit). So the share of real time the water is
/// given goes down by 0.1 (every third measured frame) while the frame time, averaged over ~0.15 s, is over
/// `budgetFraction` of the interval or two frames within half a second were skipped because the previous one had not
/// finished (a single skip is a spike from another GPU client); up by 0.1 every 0.1 s otherwise, while no such pair of
/// skips happened in the last 0.3 s (from the floor back to real time in about a second). The share, not a substep count, is
/// what it keeps, so a change of display cadence changes the substeps per frame at once. Under load it settles where
/// frames just fit; when the GPU can do it, at real time.
struct WaterGovernor {
    let maxSubsteps: Int
    static let minSubsteps = 4
    /// Never less than this share of real time (at 60 Hz the old floor of 4 substeps was 21 %).
    static let minScale = 0.35
    /// Share of the refresh interval the frame's GPU work may take on average before the work is cut (the rest is the
    /// margin for a frame slowed by another GPU client). `AIRCONTROL_WATER_TUNE="budget=0.25"` makes it engage on a
    /// fast machine.
    var budgetFraction = 0.75
    /// The share of real time the water is given (1: real time), changed in steps of 0.1.
    private(set) var scale = 1.0
    private(set) var lowestScale = 1.0
    /// The display's refresh interval: the median of the last 31 tick intervals, so a sustained change of cadence
    /// (120 -> 60 Hz) is learnt within about a quarter second and single late or skipped ticks are not (review 09,
    /// finding 12: the old estimate could only move down and stayed at 120 Hz on a 60 Hz display).
    private(set) var interval = 1.0 / 120
    private var recentDt: [Double] = []
    private(set) var frameMs = 0.0
    private var skipsSeen = 0
    private var overFrames = 0
    private var lastChange = 0.0, lastSkip = -10.0, lastSingleSkip = -10.0
    private(set) var realTime = 0.0, simulatedTime = 0.0
    /// Longest substep.
    let substep: Double
    init(maxSubsteps: Int, substep: Double) { self.maxSubsteps = maxSubsteps; self.substep = substep }
    /// Substeps real time needs per frame at this cadence.
    var need: Int { max(Int((interval / substep).rounded(.up)), 1) }
    /// At most one more than real time needs (a frame after a skipped one does not try to catch up with twice the
    /// work, which made the next frame late as well).
    var ceiling: Int { min(need + 1, maxSubsteps) }
    /// Substeps one frame may have now.
    var cap: Int { scale >= 1 ? ceiling : min(max(Int((scale * Double(need)).rounded(.up)), Self.minSubsteps), ceiling) }

    var budgetMs: Double { budgetFraction * interval * 1000 }
    /// Simulated time over real time since the start (1 when the water keeps up).
    var timeScale: Double { realTime > 0 ? min(simulatedTime / realTime, 1) : 1 }

    mutating func submitted(simulated: Double) { simulatedTime += simulated }

    mutating func observe(gpu: WaterGPU, dt: Double, displayInterval: Double? = nil, log: Bool = false) {
        realTime += dt
        if let d = displayInterval, d > 1.0 / 250, d < 1.0 / 20 {
            interval = d
        } else if dt > 1.0 / 250, dt < 1.0 / 20 {
            recentDt.append(dt)
            if recentDt.count > 31 { recentDt.removeFirst() }
            if recentDt.count >= 7 { interval = recentDt.sorted()[recentDt.count / 2] }
        }
        // a frame skipped because the previous one had not finished: one alone is a spike (another GPU client); two
        // within half a second mean the frames do not fit
        if gpu.skippedGPUBusy > skipsSeen {
            skipsSeen = gpu.skippedGPUBusy
            if realTime - lastSingleSkip < 0.5 { lastSkip = realTime }
            lastSingleSkip = realTime
        }
        // each completed frame with its own simulation and picture times (a frame that drew nothing has picture 0)
        for r in gpu.completed.drain() {
            let ms = r.sim + r.picture
            if log, ms > 6 {
                FileHandle.standardError.write(String(format: "water: GPU frame %.2f ms (sim %.2f for %d substeps, picture %.2f) at %.2f s, cap %d\n",
                                                      ms, r.sim, r.substeps, r.picture, realTime, cap).data(using: .utf8)!)
            }
            frameMs += (ms - frameMs) * (frameMs == 0 ? 1 : 0.05)
            let over = frameMs > budgetMs || realTime - lastSkip < 0.05
            if over {
                overFrames += 1
                if overFrames >= 3, scale > Self.minScale { scale = max(scale - 0.1, Self.minScale); overFrames = 0; lastChange = realTime }
            } else {
                overFrames = 0
                if scale < 1, realTime - lastSkip > 0.3, realTime - lastChange > 0.1 { scale = min(scale + 0.1, 1); lastChange = realTime }
            }
            lowestScale = min(lowestScale, scale)
        }
    }
}
