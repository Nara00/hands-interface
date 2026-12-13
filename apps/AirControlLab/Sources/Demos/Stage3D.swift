import AppKit
import SceneKit
import simd

// The shared 3D stage: desk-to-scene mapping, filters, the scene set-up (camera, light, environment) and the 3D
// hand cursor. Demos build on it. `step` creates no nodes, geometries or materials; it does touch small Swift
// collections (per-pointer dictionaries) and the cursor ring's colour when its warmth changes by more than 2%.

// MARK: - desk volume -> scene

/// Maps the desk volume (`Pointer.space`, metres: x right, y up, z towards the user) to scene units. Scene axes are
/// SceneKit's: x right, y up, z towards the camera, so a hand reaching towards the screen (-z) moves things into
/// the screen and a raised hand moves things up. Every constant here is a tuning knob (guessed from replays).
struct StageMapping {
    /// Centre of the comfortable working box over the phone, metres.
    var deskCentre = SIMD3<Double>(0, 0.25, 0.02)
    /// Half extents of that box. Past them the mapping compresses softly instead of clipping.
    var deskHalf = SIMD3<Double>(0.22, 0.14, 0.13)
    /// How far past the box (as a fraction of the half extent) the soft clamp still lets things go.
    var overshoot = 0.4
    /// Where the box centre lands in the scene.
    var sceneCentre = SIMD3<Float>(0, 0, 0)
    /// Scene units per metre of hand motion, per axis. Depth gets more: perspective shrinks motion along the view.
    var gain = SIMD3<Float>(11, 9, 16)
    /// Scene velocity per m/s of hand velocity for throws (isotropic-ish: a throw should not be faster in depth).
    var throwGain = SIMD3<Float>(9, 8, 12)

    func scene(_ p: SIMD3<Double>) -> SIMD3<Float> {
        var d = p - deskCentre
        for i in 0..<3 { d[i] = softClamp(d[i], deskHalf[i] * (1 + overshoot), deskHalf[i]) }
        return sceneCentre + gain * SIMD3<Float>(d)
    }

    /// Scene displacement for a hand displacement (relative drags), with the same per-axis gain.
    func sceneDelta(_ d: SIMD3<Double>) -> SIMD3<Float> { gain * SIMD3<Float>(d) }

    /// Gallery ("3D object"): the object floats at the origin, camera at z = 8.
    static let objects = StageMapping(sceneCentre: SIMD3(0, 0.1, 0.6), gain: SIMD3(12, 10, 18), throwGain: SIMD3(7, 6, 9))
    /// Physics room: hand box in front of the camera, over the ball rack.
    static let physics = StageMapping(sceneCentre: SIMD3(0, 1.55, 1.4), gain: SIMD3(12, 9, 20), throwGain: SIMD3(10, 9, 13))
}

/// Linear up to `knee`, then eases towards `limit` (never beyond).
@inline(__always) func softClamp(_ x: Double, _ limit: Double, _ knee: Double) -> Double {
    let a = abs(x)
    guard a > knee, limit > knee else { return x }
    let span = limit - knee
    return (knee + span * tanh((a - knee) / span)) * (x < 0 ? -1 : 1)
}

// MARK: - filters

/// One-euro filter (Casiez et al.): strong smoothing when still, little lag when moving fast.
struct OneEuro {
    var minCutoff: Double
    var beta: Double
    var dCutoff = 1.0
    private var x: Double?
    private var dx = 0.0

    init(minCutoff: Double, beta: Double) { self.minCutoff = minCutoff; self.beta = beta }

    private static func alpha(_ cutoff: Double, _ dt: Double) -> Double { 1 - exp(-dt * 2 * .pi * cutoff) }

    mutating func filter(_ v: Double, dt: Double) -> Double {
        guard let prev = x else { x = v; return v }
        let d = (v - prev) / max(dt, 1e-4)
        dx += (d - dx) * Self.alpha(dCutoff, dt)
        let cutoff = minCutoff + beta * abs(dx)
        let out = prev + (v - prev) * Self.alpha(cutoff, dt)
        x = out
        return out
    }
    mutating func reset() { x = nil; dx = 0 }
}

/// Critically damped spring towards a moving target (exact step for a target held constant over dt).
/// `omega` (rad/s) sets the response: settles in about 4/omega seconds. Starting at rest it does not overshoot a
/// fixed target; with enough initial velocity towards the target it can pass it once.
struct Spring3 {
    var position: SIMD3<Float>
    var velocity = SIMD3<Float>(repeating: 0)
    var omega: Float

    init(_ p: SIMD3<Float>, omega: Float) { position = p; self.omega = omega }

    mutating func step(to target: SIMD3<Float>, dt: Float) {
        let x0 = position - target
        let e = exp(-omega * dt)
        let k = velocity + omega * x0
        position = target + (x0 + k * dt) * e
        velocity = (velocity - omega * k * dt) * e
    }
}

/// Per-pointer smoothing of the contract-v2 estimates. The provisional depth (y) is the noisiest and can jump:
/// it gets a lower cutoff and a speed limit so one bad frame cannot fling the cursor.
struct HandFilter {
    private var fx = OneEuro(minCutoff: 1.4, beta: 4)
    private var fy = OneEuro(minCutoff: 0.9, beta: 2)
    private var fz = OneEuro(minCutoff: 1.4, beta: 4)
    private var fh = OneEuro(minCutoff: 1.2, beta: 0.4)
    private var fp = OneEuro(minCutoff: 3, beta: 2)
    private(set) var space = SIMD3<Double>(0, 0.285, 0)
    private(set) var heading = 0.0
    private(set) var pinch = 0.0
    private var started = false
    private var heightTarget = 0.0
    /// Largest believable change of height per second (m/s); faster changes are estimator jumps.
    static var maxHeightSpeed = 1.2

    mutating func update(_ p: Pointer, dt: Double) {
        // the rate limit applies to a separate target, which is then filtered: the filter's own lag does not
        // shrink the allowed step, and the limit is the same at any refresh rate
        if started {
            let lim = Self.maxHeightSpeed * dt
            heightTarget += min(max(p.space.y - heightTarget, -lim), lim)
        } else {
            heightTarget = p.space.y
        }
        space = SIMD3(fx.filter(p.space.x, dt: dt), fy.filter(heightTarget, dt: dt), fz.filter(p.space.z, dt: dt))
        heading = fh.filter(p.heading, dt: dt)
        pinch = min(max(fp.filter(p.isPinching ? max(p.pinchAmount, 1) : p.pinchAmount, dt: dt), 0), 1)
        started = true
    }
}

/// The per-pointer filters for one demo, created when a pointer appears and dropped when it leaves.
struct HandFilters {
    private(set) var byID: [Int: HandFilter] = [:]
    mutating func update(_ input: InputFrame, dt: Double) {
        for p in input.pointers { byID[p.id, default: HandFilter()].update(p, dt: dt) }
        if byID.count > input.pointers.count {
            let live = Set(input.pointers.map(\.id))
            byID = byID.filter { live.contains($0.key) }
        }
    }
    subscript(id: Int) -> HandFilter? { byID[id] }
    mutating func removeAll() { byID.removeAll() }
}

// MARK: - textures and materials

enum StageArt {
    static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

    static func context(_ w: Int, _ h: Int) -> CGContext {
        CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: sRGB,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    }

    /// Soft round blob, white with alpha falling off like a contact shadow (multiplied by the material colour).
    static let softDisc: CGImage = {
        let n = 128
        let ctx = context(n, n)
        let g = CGGradient(colorsSpace: sRGB, colors: [CGColor(gray: 1, alpha: 1), CGColor(gray: 1, alpha: 0.55),
                                                        CGColor(gray: 1, alpha: 0)] as CFArray, locations: [0, 0.35, 1])!
        ctx.drawRadialGradient(g, startCenter: CGPoint(x: n / 2, y: n / 2), startRadius: 0, endCenter: CGPoint(x: n / 2, y: n / 2),
                               endRadius: CGFloat(n) / 2, options: [])
        return ctx.makeImage()!
    }()

    /// Vertical gradient for drop lines: opaque at the top (the hand), clear at the floor.
    static let fadeDown: CGImage = {
        let ctx = context(4, 64)
        let g = CGGradient(colorsSpace: sRGB, colors: [CGColor(gray: 1, alpha: 0), CGColor(gray: 1, alpha: 1)] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(g, start: .zero, end: CGPoint(x: 0, y: 64), options: [])
        return ctx.makeImage()!
    }()

    /// Unlit, additive, always on top: for cursor glows.
    static func glow(_ c: NSColor, intensity: CGFloat = 1) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.diffuse.contents = NSColor.black
        m.emission.contents = c
        m.emission.intensity = intensity
        m.blendMode = .add
        m.writesToDepthBuffer = false
        m.readsFromDepthBuffer = false
        m.isDoubleSided = true
        return m
    }

    static func pbr(_ c: NSColor, metal: CGFloat = 0, rough: CGFloat = 0.5) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = c
        m.metalness.contents = metal
        m.roughness.contents = rough
        return m
    }

    /// Fine streak noise (brushed metal roughness / normal detail), tiled.
    static func brushed(width: Int = 512, height: Int = 64, seed: UInt64 = 1) -> CGImage {
        let ctx = context(width, height)
        var rng = SplitMix(seed: seed)
        ctx.setFillColor(CGColor(gray: 0.5, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        for _ in 0..<1400 {
            let y = CGFloat(rng.next() * Double(height))
            let x = CGFloat(rng.next() * Double(width))
            let l = CGFloat(40 + rng.next() * 260)
            ctx.setFillColor(CGColor(gray: CGFloat(0.4 + rng.next() * 0.2), alpha: 0.3))
            ctx.fill(CGRect(x: x, y: y, width: l, height: 1))
        }
        return ctx.makeImage()!
    }
}

// MARK: - stage

/// Camera, lighting and environment shared by the 3D demos: procedural image-based lighting, a key light with
/// soft shadows, a cool rim, HDR with a restrained bloom.
final class Stage {
    let scene = SCNScene()
    let cameraNode = SCNNode()
    let keyNode = SCNNode()
    let rimNode = SCNNode()
    let key = SCNLight()
    let rim = SCNLight()
    /// Height of the floor in scene units (contact shadows land here).
    let floorY: Float

    init(floorY: Float, environmentIntensity: CGFloat = 1.3, fov: CGFloat = 40) {
        self.floorY = floorY
        scene.lightingEnvironment.contents = Procedural.environment()
        scene.lightingEnvironment.intensity = environmentIntensity
        scene.background.contents = NSColor(calibratedRed: 0.012, green: 0.014, blue: 0.026, alpha: 1)

        key.type = .spot
        key.intensity = 1400
        key.color = NSColor(calibratedRed: 1, green: 0.96, blue: 0.9, alpha: 1)
        key.spotInnerAngle = 25
        key.spotOuterAngle = 75
        key.castsShadow = true
        key.shadowMode = .deferred
        key.shadowColor = NSColor(white: 0, alpha: 0.6)
        // GPU budget (measured offscreen at 2200x1374, see StageBench): a 1024 map with 8 samples and a wider
        // radius reads the same soft at arm's length as 2048 with 16, for a fraction of the cost
        key.shadowRadius = 12
        key.shadowSampleCount = 8
        key.shadowMapSize = CGSize(width: 1024, height: 1024)
        key.zNear = 1
        key.zFar = 60
        key.attenuationStartDistance = 0
        key.attenuationEndDistance = 0
        keyNode.light = key
        scene.rootNode.addChildNode(keyNode)

        rim.type = .omni
        rim.intensity = 350
        rim.color = NSColor(calibratedRed: 0.45, green: 0.62, blue: 1, alpha: 1)
        rimNode.light = rim
        scene.rootNode.addChildNode(rimNode)

        let cam = SCNCamera()
        cam.fieldOfView = fov
        cam.zNear = 0.1
        cam.zFar = 200
        cam.wantsHDR = true
        cam.wantsExposureAdaptation = false
        cam.exposureOffset = 0
        cam.bloomIntensity = 0.45
        cam.bloomThreshold = 1.1
        cam.bloomBlurRadius = 14
        cam.vignettingIntensity = 0.55
        cam.vignettingPower = 0.7
        // no screen-space AO: it was the single largest GPU cost (about 1 ms of a 2.3 ms room); contact comes
        // from the shadow maps and the hands' and cursors' contact shadows
        cam.screenSpaceAmbientOcclusionIntensity = 0
        cam.screenSpaceAmbientOcclusionRadius = 0.6
        cam.screenSpaceAmbientOcclusionNormalThreshold = 0.3
        cam.screenSpaceAmbientOcclusionDepthThreshold = 0.2
        cameraNode.camera = cam
        scene.rootNode.addChildNode(cameraNode)
    }

    /// Pays for the 3D screens' first frame at launch, away from the display. SceneKit builds a material's
    /// shaders and pipelines the first time it is drawn, on the thread that draws: half a second to a second
    /// and a half for a whole scene when the system's shader cache has not seen this build (0.8 s with nothing
    /// moving, in the middle of a live session, 2026-12-08). So everything in each scene, what is hidden at
    /// start included (`show(true)` puts it in view, tiny; `show(false)` hides it again), is drawn twice by a
    /// renderer of its own, on a queue of its own, into a small target of the view's formats. What that builds
    /// belongs to the device: the view's own renderer finds it there (its first frame: 20 ms, measured with a
    /// cold cache). The scenes are put back together, after the last one: SceneKit lets nobody change any
    /// scene while one is being drawn (hiding the first one's things during the second one's drawing held the
    /// main thread for 0.6 s). A 3D screen opened before this is done waits for it. `done` runs on the main
    /// thread once the scenes are put back (or at once, when there is nothing to draw with).
    @MainActor static func warmUp(_ scenes: [(name: String, scene: SCNScene, camera: SCNNode, show: @MainActor (Bool) -> Void)],
                                  done: @escaping @MainActor () -> Void) {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { done(); return }
        let size = (width: 256, height: 160)
        func texture(_ format: MTLPixelFormat, samples: Int) -> MTLTexture? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: size.width, height: size.height, mipmapped: false)
            if samples > 1 { d.textureType = .type2DMultisample; d.sampleCount = samples }
            d.usage = .renderTarget; d.storageMode = .private
            return device.makeTexture(descriptor: d)
        }
        // the formats of `SceneHostView`: 4x MSAA sRGB colour resolved into the drawable's format, 32-bit depth
        guard let color = texture(.bgra8Unorm_srgb, samples: 4), let resolve = texture(.bgra8Unorm_srgb, samples: 1),
              let depth = texture(.depth32Float, samples: 4) else { done(); return }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = color
        pass.colorAttachments[0].resolveTexture = resolve
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .multisampleResolve
        pass.depthAttachment.texture = depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.storeAction = .dontCare
        pass.depthAttachment.clearDepth = 1
        for s in scenes { s.show(true) }
        SCNTransaction.flush()
        let time = FrameClock.shared.sceneTime
        let drawn = scenes.map { (name: $0.name, scene: $0.scene, camera: $0.camera) }
        warmQueue.async {
            var took: [String] = []
            for s in drawn {
                let t0 = CACurrentMediaTime()
                let r = SCNRenderer(device: device, options: nil)
                r.scene = s.scene; r.pointOfView = s.camera; r.autoenablesDefaultLighting = false
                for k in 0..<2 {
                    guard let commands = queue.makeCommandBuffer() else { break }
                    r.render(atTime: time + Double(k) / 120, viewport: CGRect(x: 0, y: 0, width: size.width, height: size.height),
                             commandBuffer: commands, passDescriptor: pass)
                    commands.commit()
                    commands.waitUntilCompleted()
                }
                took.append(String(format: "%@ %.0f ms", s.name, (CACurrentMediaTime() - t0) * 1000))
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { for s in scenes { s.show(false) }; done() }
                if ProcessInfo.processInfo.environment["AIRCONTROL_DEBUG"] != nil {
                    FileHandle.standardError.write("WARM first frames drawn off screen: \(took.joined(separator: ", "))\n".data(using: .utf8)!)
                }
            }
        }
    }
    private static let warmQueue = DispatchQueue(label: "lab.scene.warm", qos: .userInitiated)

    func placeKey(at p: SIMD3<Float>, lookAt t: SIMD3<Float>) {
        keyNode.simdPosition = p
        keyNode.simdLook(at: t)
    }
}

// MARK: - 3D hand cursor

/// The hand in the scene: a small bright core where the hand is, a ring around it that closes as the fingers
/// close (`pinchAmount`) and flashes when the pinch registers, a soft contact shadow and a faint drop line to the
/// floor for depth. While grabbing, the core goes away and the ring becomes a quiet halo around the held object.
final class HandCursor3D {
    let root = SCNNode()             // at the hand
    private let face = SCNNode()     // billboard: faces the camera
    private let core = SCNNode()
    private let ring = SCNNode()
    private let guide = SCNNode()
    private let shadow = SCNNode()
    private let line = SCNNode()
    private let ringMat: SCNMaterial
    private let coreMat: SCNMaterial
    private let guideMat: SCNMaterial
    private let shadowMat: SCNMaterial
    private let lineMat: SCNMaterial
    private let floorY: Float
    private let baseColor: NSColor
    /// Scene-size of the cursor (the ring's open radius).
    let size: Float

    private var opacity: Float = 0
    private var pinchShown: Float = 0
    private var flash: Float = 0
    private var grabShown: Float = 0
    private var haloRadius: Float = 0
    private var wasPinching = false
    private var warmShown: Float = 0
    /// A glass hand is drawn for this pointer: the cursor keeps only its ring (at the pinch point), the hand's own
    /// shadow replaces the round one and the drop line. Set before `update`.
    var handShown = false
    private var handBlend: Float = 0
    private(set) var position = SIMD3<Float>(repeating: 0)

    init(color: NSColor, size: Float, floorY: Float, parent: SCNNode) {
        self.size = size
        self.floorY = floorY
        baseColor = color
        root.name = "cursor"
        let torus = SCNTorus(ringRadius: 1, pipeRadius: 0.045)
        torus.ringSegmentCount = 72
        torus.pipeSegmentCount = 8
        ringMat = StageArt.glow(color, intensity: 1.6)
        torus.materials = [ringMat]
        ring.geometry = torus
        ring.eulerAngles.x = .pi / 2          // torus lies in xz; stand it up to face the camera

        let g = SCNTorus(ringRadius: 1, pipeRadius: 0.02)
        g.ringSegmentCount = 72
        g.pipeSegmentCount = 6
        guideMat = StageArt.glow(color, intensity: 0.35)
        g.materials = [guideMat]
        guide.geometry = g
        guide.eulerAngles.x = .pi / 2

        let s = SCNSphere(radius: 1)
        s.segmentCount = 24
        coreMat = StageArt.glow(NSColor.white, intensity: 2.2)
        s.materials = [coreMat]
        core.geometry = s

        face.constraints = [SCNBillboardConstraint()]
        face.addChildNode(guide)
        face.addChildNode(ring)
        face.addChildNode(core)
        root.addChildNode(face)
        root.renderingOrder = 100
        for n in [face, guide, ring, core] { n.renderingOrder = 100 }
        parent.addChildNode(root)

        let plane = SCNPlane(width: 1, height: 1)
        shadowMat = SCNMaterial()
        shadowMat.lightingModel = .constant
        shadowMat.diffuse.contents = NSColor.black
        shadowMat.transparent.contents = StageArt.softDisc
        shadowMat.transparencyMode = .aOne
        shadowMat.writesToDepthBuffer = false
        plane.materials = [shadowMat]
        shadow.geometry = plane
        shadow.eulerAngles.x = -.pi / 2
        shadow.renderingOrder = 50
        shadow.castsShadow = false
        parent.addChildNode(shadow)

        let cyl = SCNCylinder(radius: 1, height: 1)
        cyl.radialSegmentCount = 8
        lineMat = StageArt.glow(color, intensity: 0.5)
        lineMat.transparent.contents = StageArt.fadeDown
        lineMat.blendMode = .add
        cyl.materials = [lineMat]
        line.geometry = cyl
        line.renderingOrder = 60
        line.castsShadow = false
        parent.addChildNode(line)
        for n in [root, face, guide, ring, core] { n.castsShadow = false }
        setVisible(false)
    }

    private func setVisible(_ v: Bool) {
        root.isHidden = !v; shadow.isHidden = !v; line.isHidden = !v
    }

    /// - Parameters:
    ///   - present: the pointer exists this frame (the cursor fades in and out).
    ///   - pinch: 0...1 closure (filtered pinchAmount), `pinching` the registered state.
    ///   - grabbing: radius of the held object, or nil.
    ///   - hover: 0...1 something grabbable is in reach (the ring warms up).
    func update(present: Bool, at p: SIMD3<Float>, pinch: Float, pinching: Bool, grabbing: Float?, hover: Float, dt: Float) {
        let k = 1 - exp(-dt * 14)
        opacity += ((present ? 1 : 0) - opacity) * (1 - exp(-dt * (present ? 10 : 6)))
        if opacity < 0.01 && !present { setVisible(false); wasPinching = false; return }
        setVisible(true)
        if present { position = p }
        if pinching && !wasPinching { flash = 1 }
        wasPinching = pinching
        flash = max(0, flash - dt * 3.2)
        pinchShown += (pinch - pinchShown) * (1 - exp(-dt * 22))
        grabShown += ((grabbing != nil ? 1 : 0) - grabShown) * k
        if let r = grabbing { haloRadius += (r * 1.18 - haloRadius) * k }

        root.simdPosition = position
        // ring closes from the open radius to just around the core; when grabbing it opens into a halo
        handBlend += ((handShown ? 1 : 0) - handBlend) * k
        let noHand = 1 - handBlend
        let closed = size * 0.34
        let open = size
        var r = open + (closed - open) * pinchShown
        r = r + (max(haloRadius, open) - r) * grabShown
        let pulse = 1 + 0.25 * flash * (1 - flash) * 4
        ring.simdScale = SIMD3(repeating: r * pulse)
        guide.simdScale = SIMD3(repeating: open)
        let coreR = size * 0.16 * (1 + 0.35 * pinchShown) * (1 - grabShown) * noHand
        core.simdScale = SIMD3(repeating: max(coreR, 1e-4))

        let warm = max(pinchShown, hover * 0.6)
        if abs(warm - warmShown) > 0.02 {
            warmShown = warm
            ringMat.emission.contents = blend(baseColor, NSColor(calibratedRed: 0.55, green: 1, blue: 0.65, alpha: 1), CGFloat(warm))
        }
        // intensities never reach exactly 0 (SceneKit compiles a different shader for 0)
        ringMat.emission.intensity = CGFloat(max((0.9 + 1.4 * warm + 3 * flash) * (1 - 0.55 * grabShown) * opacity, 0.001))
        guideMat.emission.intensity = CGFloat(max(0.28 * (1 - pinchShown) * (1 - grabShown) * opacity * noHand, 0.001))
        coreMat.emission.intensity = CGFloat(max((1.8 + 2 * flash) * opacity, 0.001))

        // depth cues: contact shadow (tighter and darker near the floor) and a drop line
        let h = max(position.y - floorY, 0)
        shadow.simdPosition = SIMD3(position.x, floorY + 0.004, position.z)
        let ss = size * (1.1 + 0.35 * h)
        shadow.simdScale = SIMD3(ss, ss, 1)
        // with a hand drawn, the round shadow stays only for a held object (it is that object's contact shadow)
        shadowMat.transparency = CGFloat(max(opacity * min(0.55, 0.9 / (1 + 0.45 * h)) * (1 - 0.5 * grabShown) * max(noHand, grabShown), 0.001))
        line.simdPosition = SIMD3(position.x, floorY + h / 2, position.z)
        line.simdScale = SIMD3(size * 0.012, max(h - size * 0.4, 0.001), size * 0.012)
        lineMat.emission.intensity = CGFloat(max(0.55 * opacity * (1 - grabShown) * noHand, 0.001))
    }

    func hide() { opacity = 0; setVisible(false) }

    /// Drawn tiny at `p` (warm-up of its pipelines), or hidden again.
    func warm(at p: SIMD3<Float>, done: Bool) {
        if done { hide(); return }
        setVisible(true)
        root.simdPosition = p
        for n in [ring, guide, core] { n.simdScale = SIMD3(repeating: 0.002) }
        shadow.simdPosition = p; shadow.simdScale = SIMD3(0.002, 0.002, 1)
        line.simdPosition = p; line.simdScale = SIMD3(repeating: 0.002)
        shadowMat.transparency = 0.3
    }
}

private func blend(_ a: NSColor, _ b: NSColor, _ t: CGFloat) -> NSColor {
    let a = a.usingColorSpace(.deviceRGB) ?? a, b = b.usingColorSpace(.deviceRGB) ?? b
    let t = min(max(t, 0), 1)
    return NSColor(deviceRed: a.redComponent + (b.redComponent - a.redComponent) * t,
                   green: a.greenComponent + (b.greenComponent - a.greenComponent) * t,
                   blue: a.blueComponent + (b.blueComponent - a.blueComponent) * t, alpha: 1)
}

/// A small pool of cursors assigned to pointer ids (built once; at most four hands plus the mouse).
final class CursorPool {
    private var cursors: [HandCursor3D] = []
    private var owner: [Int?]

    init(floorY: Float, size: Float, parent: SCNNode) {
        let colours: [NSColor] = [
            NSColor(calibratedRed: 0.35, green: 0.88, blue: 1, alpha: 1), NSColor(calibratedRed: 1, green: 0.6, blue: 0.35, alpha: 1),
            NSColor(calibratedRed: 0.35, green: 0.88, blue: 1, alpha: 1), NSColor(calibratedRed: 1, green: 0.6, blue: 0.35, alpha: 1)]
        for c in colours { cursors.append(HandCursor3D(color: c, size: size, floorY: floorY, parent: parent)) }
        owner = Array(repeating: nil, count: cursors.count)
    }

    /// The cursor for this pointer (stable while the pointer lives). Right hands get the cool colour.
    func cursor(for p: Pointer) -> HandCursor3D? {
        if let i = owner.firstIndex(of: p.id) { return cursors[i] }
        let preferred = p.isRight || p.isMouse ? [0, 2, 1, 3] : [1, 3, 0, 2]
        guard let i = preferred.first(where: { owner[$0] == nil }) else { return nil }
        owner[i] = p.id
        return cursors[i]
    }

    /// Fades out the cursors whose pointer is gone; call after updating the live ones.
    func retire(live: [Pointer], dt: Float) {
        for i in owner.indices {
            if let id = owner[i], !live.contains(where: { $0.id == id }) { owner[i] = nil }
        }
        for i in owner.indices where owner[i] == nil {
            cursors[i].update(present: false, at: .zero, pinch: 0, pinching: false, grabbing: nil, hover: 0, dt: dt)
        }
    }

    func hideAll() { for c in cursors { c.hide() }; owner = owner.map { _ in nil } }

    func warm(at p: SIMD3<Float>, done: Bool) {
        for (i, c) in cursors.enumerated() where owner[i] == nil { c.warm(at: p, done: done) }
    }
}
