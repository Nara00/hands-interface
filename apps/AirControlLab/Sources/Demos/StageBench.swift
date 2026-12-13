import ACWire
import Metal
import QuartzCore
import SceneKit
import simd

/// GPU cost of the 3D scenes, measured offscreen the way the app's host renders them (an `SCNRenderer` into a
/// 4x MSAA sRGB colour + depth32 target), at a fixed size: no resolution controller, no display, no other window.
/// One feature is switched off at a time. Run from the self-test when AIRCONTROL_STAGE_BENCH=1.
@MainActor enum StageBench {
    static let size = CGSize(width: 2200, height: 1374)

    struct Target {
        let pass: MTLRenderPassDescriptor
        init(device: MTLDevice, size: CGSize, samples: Int) {
            let w = Int(size.width), h = Int(size.height)
            let cd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb, width: w, height: h, mipmapped: false)
            cd.usage = [.renderTarget]; cd.storageMode = .private
            let resolve = device.makeTexture(descriptor: cd)!
            let md = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb, width: w, height: h, mipmapped: false)
            md.textureType = samples > 1 ? .type2DMultisample : .type2D; md.sampleCount = samples
            md.usage = [.renderTarget]; md.storageMode = .private
            let color = device.makeTexture(descriptor: md)!
            let dd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float, width: w, height: h, mipmapped: false)
            dd.textureType = samples > 1 ? .type2DMultisample : .type2D; dd.sampleCount = samples
            dd.usage = [.renderTarget]; dd.storageMode = .private
            let depth = device.makeTexture(descriptor: dd)!
            let p = MTLRenderPassDescriptor()
            p.colorAttachments[0].texture = color
            p.colorAttachments[0].loadAction = .clear
            p.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
            if samples > 1 {
                p.colorAttachments[0].resolveTexture = resolve
                p.colorAttachments[0].storeAction = .multisampleResolve
            } else {
                p.colorAttachments[0].storeAction = .store
            }
            p.depthAttachment.texture = depth
            p.depthAttachment.loadAction = .clear
            p.depthAttachment.storeAction = .dontCare
            p.depthAttachment.clearDepth = 1
            pass = p
        }
    }

    /// GPU milliseconds per frame of one scene, by THROUGHPUT: `frames` renders queued back to back (three in
    /// flight) keep the GPU busy at its working clock; the GPU span from the first frame's start to the last's end,
    /// divided by the frames, is the cost per frame. Also returns the CPU time per frame spent encoding (if that
    /// is the larger, the run was CPU-bound and the GPU figure is an upper bound).
    static func throughput(_ sc: (scene: SCNScene, camera: SCNNode, samples: Int, step: () -> Void), frames: Int = 240) -> (gpu: Double, cpu: Double) {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return (-1, -1) }
        let r = SCNRenderer(device: device, options: nil)
        r.scene = sc.scene; r.pointOfView = sc.camera; r.autoenablesDefaultLighting = false
        let target = Target(device: device, size: size, samples: sc.samples)
        let inFlight = DispatchSemaphore(value: 3)
        var t = 1000.0
        var first: MTLCommandBuffer?, last: MTLCommandBuffer?
        var cpu = 0.0
        let warm = 40
        for k in 0..<(frames + warm) {
            sc.step()
            inFlight.wait()
            let c0 = CACurrentMediaTime()
            guard let cb = queue.makeCommandBuffer() else { inFlight.signal(); continue }
            r.render(atTime: t, viewport: CGRect(origin: .zero, size: size), commandBuffer: cb, passDescriptor: target.pass)
            cb.addCompletedHandler { _ in inFlight.signal() }
            cb.commit()
            if k >= warm { cpu += CACurrentMediaTime() - c0 }
            if k == warm { first = cb }
            last = cb
            t += 1.0 / 120
        }
        last?.waitUntilCompleted()
        guard let f = first, let l = last else { return (-1, -1) }
        let gpu = (l.gpuEndTime - f.gpuStartTime) * 1000 / Double(frames)
        return ((gpu * 100).rounded() / 100, (cpu * 1000 / Double(frames) * 100).rounded() / 100)
    }

    /// Switches one feature off in a scene (by walking it): the experiments of the table.
    static func apply(_ feature: String, scene: SCNScene, camera: SCNNode) {
        let cam = camera.camera!
        var lights: [SCNLight] = []
        var floors: [SCNFloor] = []
        scene.rootNode.enumerateHierarchy { n, _ in
            if let l = n.light { lights.append(l) }
            if let f = n.geometry as? SCNFloor { floors.append(f) }
        }
        switch feature {
        case "reflection": for f in floors { f.reflectivity = 0 }
        case "shadows": for l in lights { l.castsShadow = false }
        case "bloom": cam.bloomIntensity = 0
        case "hdr": cam.wantsHDR = false
        case "ssao": cam.screenSpaceAmbientOcclusionIntensity = 0
        case "dof": cam.wantsDepthOfField = false
        case "vignette": cam.vignettingIntensity = 0
        case "pointLights": for l in lights where l.type != .directional && !(l.castsShadow) { l.intensity = 0 }
        case "ibl": scene.lightingEnvironment.contents = nil
        case "all":
            for f in ["reflection", "shadows", "hdr", "ssao", "dof", "pointLights", "ibl"] { apply(f, scene: scene, camera: camera) }
            scene.rootNode.enumerateHierarchy { n, _ in if n.light == nil { n.isHidden = true } }
        default: break
        }
    }

    static let handTemplate: WireHand = {
        let tpl: [Float] = [0.5, 0.8, 0.42, 0.75, 0.37, 0.7, 0.34, 0.65, 0.32, 0.6, 0.45, 0.6, 0.44, 0.52, 0.44, 0.47, 0.44, 0.43,
                            0.5, 0.58, 0.5, 0.5, 0.5, 0.45, 0.5, 0.4, 0.55, 0.6, 0.56, 0.52, 0.56, 0.47, 0.56, 0.43,
                            0.6, 0.63, 0.62, 0.57, 0.63, 0.53, 0.64, 0.5]
        var lm = SIMD64<Float>(repeating: 0)
        for i in 0..<21 { lm[3 * i] = tpl[2 * i]; lm[3 * i + 1] = tpl[2 * i + 1] }
        return WireHand(presence: 1, handednessRaw: 0.9, landmarks: lm)
    }()

    /// Two hands over the scene (one pinching), as in play.
    static func hands(_ on: Bool) -> [Pointer] {
        guard on else { return [] }
        var a = StageChecks.pointer(id: 1, space: SIMD3(0.06, 0.24, 0.03), pinching: false)
        a.hand = handTemplate
        a.pinchAmount = 0.6
        var b = StageChecks.pointer(id: 2, space: SIMD3(-0.08, 0.27, 0.0), pinching: false)
        b.hand = handTemplate
        b.isRight = false
        return [a, b]
    }

    static let features = ["none", "reflection", "shadows", "bloom", "hdr", "ssao", "dof", "vignette", "pointLights", "ibl", "hands", "msaa"]

    static func run() -> [String: Any] {
        var out: [String: Any] = [:]
        let sz = CGSize(width: 1280, height: 800)
        typealias Made = (scene: SCNScene, camera: SCNNode, samples: Int, step: () -> Void)
        func make(_ physics: Bool, _ feature: String, item: Int? = nil) -> Made {
            var t = 0.0
            let ptrs = hands(feature != "hands")
            let (scene, camera, step): (SCNScene, SCNNode, (InputFrame) -> Void)
            if physics {
                let d = PhysicsDemo(); (scene, camera, step) = (d.scene, d.camera, { d.step($0, dt: 1.0 / 120, size: sz) })
            } else {
                let d = ObjectDemo(); if let item { d.show(item) }
                (scene, camera, step) = (d.scene, d.camera, { d.step($0, dt: 1.0 / 120, size: sz) })
            }
            apply(feature, scene: scene, camera: camera)
            for _ in 0..<90 { step(StageChecks.frame(ptrs, t)); t += 1.0 / 120 }
            return (scene, camera, feature == "msaa" ? 1 : 4, { step(StageChecks.frame(ptrs, t)); t += 1.0 / 120 })
        }
        if ProcessInfo.processInfo.environment["AIRCONTROL_STAGE_BENCH"] == "sanity" {
            let a = make(true, "none"), b = make(true, "all")
            out["sanityThroughput"] = [throughput(a).gpu, throughput(b).gpu, throughput(a).gpu, throughput(b).gpu, throughput(a).gpu]
            return out
        }
        // A-B-A per feature (baseline, feature off, baseline), each by throughput: a drift of the machine's load or
        // clock in between cancels to first order; best of two repetitions
        for (name, physics) in [("physics", true), ("object", false)] {
            let base = make(physics, "none")
            var table: [String: [String: Double]] = [:]
            var cpuB = 0.0
            for f in features where f != "none" {
                let m = make(physics, f)
                var bestSave = -Double.infinity, withMs = 0.0, withoutMs = 0.0
                for _ in 0..<2 {
                    let a1 = throughput(base), b = throughput(m), a2 = throughput(base)
                    let w = (a1.gpu + a2.gpu) / 2
                    cpuB = a1.cpu
                    if w - b.gpu > bestSave { bestSave = w - b.gpu; withMs = w; withoutMs = b.gpu }
                }
                table[f] = ["with": (withMs * 100).rounded() / 100, "without": withoutMs, "saves": (bestSave * 100).rounded() / 100]
            }
            out[name] = table
            out[name + "CpuEncodeMs"] = cpuB
        }
        // every gallery object, everything on, measured together
        let n = Gallery.build().count
        let all = (0..<n).map { make(false, "none", item: $0) }
        var ms = Array(repeating: Double.infinity, count: n)
        for _ in 0..<3 { for i in 0..<n { ms[i] = min(ms[i], throughput(all[i]).gpu) } }
        let names = Gallery.build().map(\.name)
        out["objectItems"] = Dictionary(uniqueKeysWithValues: zip(names, ms))
        out["size"] = [Int(size.width), Int(size.height)]
        return out
    }
}
