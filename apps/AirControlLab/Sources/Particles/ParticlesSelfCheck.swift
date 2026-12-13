import ACWire
import Foundation
import QuartzCore
import simd

extension ParticlesDemo {
    /// Headless check of the field with a synthetic open hand: the fingers part it, a pinch gathers a knot and its
    /// release makes one burst, a pinch taken back dissolves, violent motion keeps it finite and bounded, a frame
    /// without a drawable does not wait, and the CPU fallback stays finite.
    static func selfCheck() -> [String: Any] {
        let demo = ParticlesDemo()
        demo.synchronousForChecks = true
        guard let gpu = demo.gpu else { return ["pass": false, "metal": false] }
        let size = CGSize(width: 1280, height: 800)
        let mapping = ImageMapping()
        demo.mapping = mapping
        let dt = 1.0 / 120
        var out: [String: Any] = ["metal": true, "device": gpu.device.name]
        var pass = true
        var clock = 1000.0
        func frame(_ ps: [Pointer]) -> InputFrame {
            clock += dt
            return InputFrame(time: clock, pointers: ps, imageSize: CGSize(width: 1920, height: 1080), engineTwoHand: nil)
        }
        func run(_ d: ParticlesDemo, _ seconds: Double, _ ps: (Int) -> [Pointer]) {
            for k in 0..<Int((seconds / dt).rounded()) { d.step(frame(ps(k)), dt: dt, size: size) }
        }
        // an open hand, fingers up, palm centre at `c` (canvas points), through the mapping to image space
        func pointer(_ c: CGPoint, pinch: Bool = false, began: Bool = false, ended: Bool = false, at pinchAt: CGPoint? = nil, id: Int = 1) -> Pointer {
            let rel: [(CGFloat, CGFloat)] = [(0, 95), (-48, 70), (-75, 42), (-95, 14), (-110, -12), (-36, -5), (-42, -45), (-45, -72), (-47, -95),
                                             (-8, -10), (-9, -55), (-10, -85), (-10, -110), (20, -7), (24, -48), (26, -76), (27, -98),
                                             (44, 4), (52, -28), (56, -50), (59, -68)]
            var l = SIMD64<Float>(repeating: 0)
            for (i, r) in rel.enumerated() {
                let ox = Double((c.x + r.0) / size.width) * (mapping.areaX1 - mapping.areaX0) + mapping.areaX0
                let oy = Double((c.y + r.1) / size.height) * (mapping.areaY1 - mapping.areaY0) + mapping.areaY0
                l[3 * i] = Float(mapping.flipX ? 1 - ox : ox); l[3 * i + 1] = Float(mapping.flipY ? 1 - oy : oy)
            }
            let pa = pinchAt ?? c
            var p = Pointer(id: id, pos: CGPoint(x: c.x / size.width, y: c.y / size.height), pinchPos: CGPoint(x: pa.x / size.width, y: pa.y / size.height),
                            isPinching: pinch, began: began, ended: ended, isRight: true, isFist: false, aperture: pinch ? 0.1 : 1, size: 0.2,
                            isMouse: false, hand: WireHand(presence: 1, handednessRaw: 1, landmarks: l))
            p.pinchAmount = pinch ? 1 : 0
            return p
        }
        func near(_ ps: [GPUParticle], _ c: CGPoint, _ r: Float) -> Int { ps.filter { simd_distance($0.pos, SIMD2(Float(c.x), Float(c.y))) < r }.count }
        func finite(_ v: [SIMD2<Float>]) -> Bool { v.allSatisfy { $0.x.isFinite && $0.y.isFinite } }

        // 1. a still hand parts the field: its middle finger empties, one capsule per bone plus the palm disc
        run(demo, 1.5) { _ in [] }
        let c = CGPoint(x: 640, y: 420), finger = c + CGPoint(x: -10, y: -85)
        let before = near(gpu.snapshot(), finger, 8)
        run(demo, 0.6) { _ in [pointer(c)] }
        let after = near(gpu.snapshot(), finger, 8)
        let partOK = before > 5 && after * 10 <= before && demo.stats.lastBones == ParticlesDemo.handBones.count + 1
        out["handParts"] = ["pass": partOK, "inFingerBefore": before, "after": after, "capsules": demo.stats.lastBones]

        // 2. a pinch gathers a knot; its release makes exactly one burst
        let pinchAt = c + CGPoint(x: -78, y: -54)
        let knotBefore = near(gpu.snapshot(), pinchAt, 40)
        run(demo, 1.2) { k in [pointer(c, pinch: true, began: k == 0, at: pinchAt)] }
        let knotAfter = near(gpu.snapshot(), pinchAt, 40)
        run(demo, 0.05) { k in [pointer(c, ended: k == 0, at: pinchAt)] }
        let knotOK = knotAfter > 8 * max(knotBefore, 1) && demo.stats.knots == 1 && demo.stats.bursts == 1
        out["knotAndBurst"] = ["pass": knotOK, "within40ptBefore": knotBefore, "after1_2s": knotAfter, "bursts": demo.stats.bursts]

        // 3. a pinch taken back as a fist: the knot dissolves, no burst
        let bursts3 = demo.stats.bursts, dissolved3 = demo.stats.dissolved
        run(demo, 0.3) { k in [pointer(c, pinch: true, began: k == 0, at: pinchAt, id: 2)] }
        run(demo, dt) { _ in var p = pointer(c, ended: true, at: pinchAt, id: 2); p.cancelled = true; p.cancelledAsFist = true; return [p] }
        run(demo, 0.1) { _ in [pointer(c, id: 2)] }
        let fistOK = demo.stats.bursts == bursts3 && demo.stats.dissolved == dissolved3 + 1
        out["fistDissolves"] = ["pass": fistOK, "burstsAdded": demo.stats.bursts - bursts3]

        // 4. violent motion (a hand jumping across the canvas, then shaking 180 pt every frame): finite, under the cap
        run(demo, 0.5) { k in [pointer(CGPoint(x: k % 2 == 0 ? 250 : 1050, y: 420), id: 3)] }
        run(demo, 0.5) { k in [pointer(CGPoint(x: 640 + (k % 2 == 0 ? -90 : 90), y: 420), id: 4)] }
        let ps = gpu.snapshot()
        let maxSpeed = ps.map { simd_length($0.vel) }.max() ?? 0
        let violentOK = finite(ps.map(\.pos)) && finite(ps.map(\.vel)) && maxSpeed <= 5000.5 && gpu.failedCommandBuffers == 0
        out["violentMotion"] = ["pass": violentOK, "maxSpeed": Double(maxSpeed).rounded()]

        // 5. with a display attached and no drawable available, the frame path neither waits nor presents
        let layer = CAMetalLayer()
        layer.pixelFormat = .bgra8Unorm; layer.drawableSize = CGSize(width: 640, height: 400)
        demo.attach(layer)
        demo.drawables.testRefusals = 30
        let np0 = demo.stats.framesNotPresented, t0 = CACurrentMediaTime()
        run(demo, 30 * dt) { _ in [pointer(c, id: 5)] }
        let msPerFrame = (CACurrentMediaTime() - t0) / 30 * 1000
        demo.detach(layer)
        let noWaitOK = demo.stats.framesNotPresented - np0 == 30 && msPerFrame < 50
        out["noDrawableNoWait"] = ["pass": noWaitOK, "framesNotPresented": demo.stats.framesNotPresented - np0, "msPerFrame": (msPerFrame * 10).rounded() / 10]

        // 6. the CPU fallback under the same violent motion stays finite and under the cap
        let cpuDemo = ParticlesDemo()
        cpuDemo.testForceCPU = true
        cpuDemo.mapping = mapping
        run(cpuDemo, 0.5) { k in [pointer(CGPoint(x: 640 + (k % 2 == 0 ? -90 : 90), y: 420), pinch: k % 20 < 10, began: k % 20 == 0, ended: k % 20 == 10)] }
        let cps = cpuDemo.cpu?.ps ?? []
        let cpuMax = cps.map { simd_length($0.vel) }.max() ?? 0
        let cpuOK = !cps.isEmpty && finite(cps.map(\.pos)) && finite(cps.map(\.vel)) && cpuMax <= 5000.5
        out["cpuFallback"] = ["pass": cpuOK, "particles": cps.count, "maxSpeed": Double(cpuMax).rounded()]

        pass = partOK && knotOK && fistOK && violentOK && noWaitOK && cpuOK
        out["pass"] = pass
        return out
    }

    /// The field over a recorded take (simulation only): how often knots, bursts and gusts fired on real hands.
    static func replayCheck(_ url: URL) -> [String: Any] {
        guard let packets = try? TrackRecording.read(url).sorted(by: { $0.captureTimeNs < $1.captureTimeNs }), let first = packets.first else {
            return ["error": "cannot read \(url.path)"]
        }
        let pipeline = HandPipeline(), tracker = InputTracker()
        var mouse = MouseState()
        let demo = ParticlesDemo()
        demo.synchronousForChecks = true
        demo.mapping = ImageMapping()
        let dt = 1.0 / 60
        var next = Double(first.captureTimeNs) * 1e-9
        for p in packets {
            let t = Double(p.captureTimeNs) * 1e-9
            while t >= next {
                let input = tracker.update(snapshot: pipeline.drain(), mouse: &mouse, mouseEnabled: false, mapping: ImageMapping(), time: next)
                demo.step(input, dt: dt, size: CGSize(width: 1280, height: 800))
                next += dt
            }
            pipeline.ingest(p, time: t)
        }
        demo.gpu?.waitIdle()
        return ["knots": demo.stats.knots, "bursts": demo.stats.bursts, "gustSeconds": (Double(demo.stats.blowFrames) * dt * 100).rounded() / 100,
                "maxCapsules": demo.stats.maxBones]
    }
}
