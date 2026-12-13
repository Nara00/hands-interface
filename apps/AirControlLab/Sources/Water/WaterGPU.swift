import Metal
import QuartzCore
import simd

// Layouts mirror the structs in WaterShaders.source.

struct WaterParticle {
    var pos: SIMD2<Float>
    var vel: SIMD2<Float>
    var C: SIMD4<Float>
    var owner: UInt32
    var pad: UInt32
    var pad2: SIMD2<Float>
}

struct WaterSimParams {
    var grid = SIMD4<Float>()     // GW, GH, substep dt, count
    var phys = SIMD4<Float>()     // gravity x, gravity y, stiffness, rest density
    var phys2 = SIMD4<Float>()    // viscosity, tension limit, max speed, capsule count
    var sub = SIMD4<Float>()      // t0, t1, frame dt, gamma
    var att0 = SIMD4<Float>(), att1 = SIMD4<Float>()     // x, y, active, capture radius
    var attv0 = SIMD4<Float>(), attv1 = SIMD4<Float>()   // vx, vy, generation of the slot's pinch, drop older holdings
    var misc = SIMD4<Float>()     // spring k, damping, max captured, unused
    var extra = SIMD4<Float>()    // bulk viscosity, drag (1/s), unused x2
    var box = SIMD4<Float>()      // bounding box of every capsule over the frame, padded (grid units)
    var pull = SIMD4<Float>()     // zero-g: centre x, y, strength (1/s^2), largest acceleration
}

struct WaterCapsule {
    var p0: SIMD4<Float>
    var p1: SIMD4<Float>
    var vel: SIMD4<Float>
    var shape: SIMD4<Float>
}

struct WaterLook {
    var view = SIMD4<Float>()
    var field = SIMD4<Float>()
    var shallow = SIMD4<Float>()
    var deep = SIMD4<Float>()
    var light = SIMD4<Float>()
    var shade = SIMD4<Float>()
    var misc = SIMD4<Float>()     // capsule count (set by `encode` from the upload), ghost strength, caustics, opacity
    var box = SIMD4<Float>()      // set by `encode` from the upload
    var frame = SIMD4<Float>()
}

/// Owns the water's Metal objects. Built off the main thread (`Builder`): the shader library and every pipeline state
/// exist before the first frame uses them. Encoding is main thread only; completion handlers only record.
final class WaterGPU: @unchecked Sendable {
    /// Builds the GPU side on a background queue. The demo polls `take()` each frame and shows "warming up" until then.
    final class Builder: @unchecked Sendable {
        private let lock = NSLock()
        private var result: WaterGPU?
        private var done = false
        private(set) var failure: String?
        private let finished = DispatchSemaphore(value: 0)

        static func start() -> Builder {
            let b = Builder()
            DispatchQueue.global(qos: .userInitiated).async {
                var err: String?
                let g = WaterGPU.make(&err)
                b.lock.lock(); b.result = g; b.failure = g == nil ? (err ?? "no Metal device") : nil; b.done = true; b.lock.unlock()
                b.finished.signal()
            }
            return b
        }
        /// The finished GPU side, if ready (never waits).
        func take() -> WaterGPU? { lock.lock(); defer { lock.unlock() }; return result }
        var isDone: Bool { lock.lock(); defer { lock.unlock() }; return done }
        var failed: Bool { lock.lock(); defer { lock.unlock() }; return done && result == nil }
        /// Checks only: waits for the build.
        func wait() -> WaterGPU? { if !isDone { finished.wait(); finished.signal() }; return take() }
    }

    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let seedK, spawnK, prepK, clearK, p2gMassK, p2gStressK, updateK, g2pK, columnsK: MTLComputePipelineState
    private let splat, blur, composite: MTLRenderPipelineState

    /// The tank: every buffer for one grid size and particle capacity, made together or not at all.
    struct Tank {
        let particles: MTLBuffer, grid: MTLBuffer, gridVel: MTLBuffer, columnTex: MTLTexture, layout: MTLBuffer
        let capacity: Int, gridW: Int, gridH: Int, seeded: Int, stride: Int
    }
    private var tank: Tank?
    private var seedPending = false
    var particles: MTLBuffer? { tank?.particles }
    /// Particles simulated now (grows while pouring), and the most the tank holds.
    private(set) var count = 0
    var capacity: Int { tank?.capacity ?? 0 }
    var gridW: Int { tank?.gridW ?? 0 }
    var gridH: Int { tank?.gridH ?? 0 }
    let counters: MTLBuffer
    private var fieldA: MTLTexture?, fieldB: MTLTexture?

    static let maxCapsules = 60
    /// GPU time of the last synchronous frame (checks only), ms.
    private(set) var lastSyncMs = 0.0
    /// One frame on the GPU at a time: a frame whose predecessor has not finished is skipped (its time is stepped by
    /// the next one), so the GPU never queues work behind a late frame and the tick never waits for it.
    private let inFlight = DispatchSemaphore(value: 1)
    /// Frames skipped because the previous frame (its picture included, so also a wait for a drawable) had not finished.
    private(set) var skippedGPUBusy = 0
    /// GPU time per submitted frame: simulation + picture, and each on its own.
    let timing = WaterTiming()
    let simTiming = WaterTiming()
    let renderTiming = WaterTiming()
    /// Development diagnostics, computed in a completion handler from a completed, bounded copy of the particles.
    let diagnostics = WaterDiagnostics()
    private var diagBuffer: MTLBuffer?
    static let diagSample = 16_384

    private static func make(_ err: inout String?) -> WaterGPU? {
        guard let d = MTLCreateSystemDefaultDevice(), let q = d.makeCommandQueue(),
              let counters = d.makeBuffer(length: 16, options: .storageModeShared) else { err = "no Metal device"; return nil }
        let lib: MTLLibrary
        do { lib = try d.makeLibrary(source: WaterShaders.source, options: nil) } catch {
            err = "shader compile failed: \(error)"
            FileHandle.standardError.write("water: \(err!)\n".data(using: .utf8)!)
            return nil
        }
        func k(_ name: String) -> MTLComputePipelineState? {
            guard let f = lib.makeFunction(name: name) else { return nil }
            return try? d.makeComputePipelineState(function: f)
        }
        func pipe(_ v: String, _ f: String, _ format: MTLPixelFormat, additive: Bool) -> MTLRenderPipelineState? {
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = lib.makeFunction(name: v)
            desc.fragmentFunction = lib.makeFunction(name: f)
            let c = desc.colorAttachments[0]!
            c.pixelFormat = format
            if additive {
                c.isBlendingEnabled = true
                c.sourceRGBBlendFactor = .one; c.destinationRGBBlendFactor = .one
                c.sourceAlphaBlendFactor = .one; c.destinationAlphaBlendFactor = .one
            }
            return try? d.makeRenderPipelineState(descriptor: desc)
        }
        guard let seed = k("seedParticles"), let spawn = k("spawnParticles"), let prep = k("prepCounters"), let clear = k("clearGrid"),
              let pmass = k("p2gMass"), let pstress = k("p2gStress"), let up = k("updateGrid"), let gp = k("g2p"), let co = k("columns"),
              let sp = pipe("splatVertex", "splatFragment", .rgba16Float, additive: true),
              let bl = pipe("waterFullscreen", "blurFragment", .rgba16Float, additive: false),
              let cm = pipe("waterFullscreen", "compositeFragment", .bgra8Unorm, additive: false) else {
            err = "pipeline creation failed"; return nil
        }
        return WaterGPU(device: d, queue: q, counters: counters, kernels: [seed, spawn, prep, clear, pmass, pstress, up, gp, co], render: [sp, bl, cm])
    }

    private init(device: MTLDevice, queue: MTLCommandQueue, counters: MTLBuffer, kernels k: [MTLComputePipelineState], render r: [MTLRenderPipelineState]) {
        self.device = device; self.queue = queue; self.counters = counters
        seedK = k[0]; spawnK = k[1]; prepK = k[2]; clearK = k[3]; p2gMassK = k[4]; p2gStressK = k[5]; updateK = k[6]; g2pK = k[7]; columnsK = k[8]
        splat = r[0]; blur = r[1]; composite = r[2]
        memset(counters.contents(), 0, 16)
    }

    /// A new tank: a `w` x `h` grid, room for `capacity` particles, the first `layout.count` laid out at these positions on
    /// the GPU at the start of the next submitted frame. All buffers are made first; nothing changes unless all succeed.
    func configure(gridW w: Int, gridH h: Int, capacity: Int, layout: [SIMD2<Float>]) -> Bool {
        let n = min(layout.count, capacity)
        guard n > 0, capacity > 0,
              let p = device.makeBuffer(length: capacity * MemoryLayout<WaterParticle>.stride, options: .storageModeShared),
              let g = device.makeBuffer(length: w * h * 16, options: .storageModePrivate),
              let gv = device.makeBuffer(length: w * h * 8, options: .storageModePrivate),
              let lay = device.makeBuffer(bytes: layout, length: n * MemoryLayout<SIMD2<Float>>.stride, options: .storageModeShared) else { return false }
        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
        td.usage = [.shaderRead, .shaderWrite]
        td.storageMode = .private
        guard let ct = device.makeTexture(descriptor: td) else { return false }
        // a stride coprime with n near n x 0.618: consecutive buffer entries land far apart in the layout
        var stride = max(Int(Double(n) * 0.618), 1)
        func gcd(_ a: Int, _ b: Int) -> Int { b == 0 ? a : gcd(b, a % b) }
        while gcd(stride, n) != 1 { stride += 1 }
        tank = Tank(particles: p, grid: g, gridVel: gv, columnTex: ct, layout: lay, capacity: capacity, gridW: w, gridH: h, seeded: n, stride: stride)
        count = n
        seedPending = true
        return true
    }

    enum Submit { case skipped, submitted(drew: Bool) }

    struct Frame {
        var params: WaterSimParams
        var substeps: Int
        var capsules: [WaterCapsule]
        var resetCounters: SIMD2<Float>
        var look: WaterLook
        /// Pour: this many new particles at the spout (x, y, width, speed) this frame.
        var pour = 0
        var spout = SIMD4<Float>()
        var wantDiagnostics = false
    }

    /// What the shaders will see for this frame's capsules: at most `maxCapsules`, and the count and bounding boxes of
    /// exactly that list (both passes use these; the composite loop can never index past the upload).
    struct Upload { var capsules: [WaterCapsule]; var simBox: SIMD4<Float>; var drawBox: SIMD4<Float> }
    static func upload(_ caps: [WaterCapsule]) -> Upload {
        let u = Array(caps.prefix(maxCapsules))
        var sim = SIMD4<Float>(1e9, 1e9, -1e9, -1e9), draw = sim
        for c in u {
            let r = c.shape.x + 2
            for p in [SIMD2(c.p0.x, c.p0.y), SIMD2(c.p0.z, c.p0.w), SIMD2(c.p1.x, c.p1.y), SIMD2(c.p1.z, c.p1.w)] {
                sim = SIMD4(min(sim.x, p.x - r), min(sim.y, p.y - r), max(sim.z, p.x + r), max(sim.w, p.y + r))
            }
            for p in [SIMD2(c.p1.x, c.p1.y), SIMD2(c.p1.z, c.p1.w)] {
                draw = SIMD4(min(draw.x, p.x - r - 1), min(draw.y, p.y - r - 1), max(draw.z, p.x + r + 1), max(draw.w, p.y + r + 1))
            }
        }
        return Upload(capsules: u, simBox: sim, drawBox: draw)
    }

    /// One frame: `substeps` simulation substeps, then (when there is somewhere to draw) the picture.
    ///
    /// Never waits on the frame path (review 07, finding 6). One frame is on the GPU at a time: if the previous frame
    /// has not finished (its picture included), this frame is skipped whole (`skippedGPUBusy`) and the next one steps
    /// the elapsed time. The frame path never asks for a drawable: `drawables` asks for the next one on its own queue
    /// as soon as the previous one was taken, and here a drawable is taken only if one is ready and has the layer's
    /// size. Without one the frame still simulates (the water must not freeze while the window is covered) and is not
    /// presented (`notPresented`). `synchronous` (checks only) waits for admission and completion.
    func encode(_ f: Frame, target: CAMetalLayer?, synchronous: Bool = false) -> Submit {
        let r = encodeFrame(f, target: target, synchronous: synchronous)
        if case .submitted(let drew) = r { framesSimulated += 1; if drew { framesPresented += 1 } else if target != nil { notPresented += 1 } }
        return r
    }
    /// Frames whose simulation was submitted; of those, presented on the layer, and (layer target) not presented
    /// because no drawable was ready. Frames not submitted at all: `skippedGPUBusy`.
    private(set) var framesSimulated = 0, framesPresented = 0, notPresented = 0
    /// Each completed frame's own timings (substeps, simulation ms, picture ms or 0 when it drew nothing), in order;
    /// the governor drains them (review 09, finding 12: no reuse of another frame's picture time).
    let completed = WaterCompleted()
    let drawables = WaterDrawables()

    private func encodeFrame(_ f: Frame, target: CAMetalLayer?, synchronous: Bool) -> Submit {
        guard let tank, count > 0 else { return .skipped }
        guard inFlight.wait(timeout: synchronous ? .distantFuture : .now()) == .success else { skippedGPUBusy += 1; return .skipped }
        guard let cb = queue.makeCommandBuffer(), let ce = cb.makeComputeCommandEncoder() else { inFlight.signal(); return .skipped }
        func dispatch(_ k: MTLComputePipelineState, _ n: Int) {
            ce.setComputePipelineState(k)
            let tg = min(k.maxTotalThreadsPerThreadgroup, 256)
            ce.dispatchThreads(MTLSize(width: max(n, 1), height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: tg, height: 1, depth: 1))
        }
        if seedPending {
            var s = SIMD4<Float>(Float(tank.seeded), Float(tank.stride), 0, 0)
            ce.setBuffer(tank.particles, offset: 0, index: 0)
            ce.setBytes(&s, length: 16, index: 1)
            ce.setBuffer(counters, offset: 0, index: 2)
            ce.setBuffer(tank.layout, offset: 0, index: 3)
            dispatch(seedK, tank.seeded)
            seedPending = false
        }
        let pour = min(max(f.pour, 0), tank.capacity - count)
        if pour > 0 {
            var s = SIMD4<Float>(Float(count), Float(pour), f.spout.x, f.spout.y)
            var t = SIMD4<Float>(f.spout.z, f.spout.w, 0, 0)
            ce.setBuffer(tank.particles, offset: 0, index: 0)
            ce.setBytes(&s, length: 16, index: 1)
            ce.setBytes(&t, length: 16, index: 2)
            dispatch(spawnK, pour)
            count += pour
        }
        var r = SIMD4<Float>(f.resetCounters.x, f.resetCounters.y, 0, 0)
        if r.x > 0 || r.y > 0 {
            ce.setBuffer(counters, offset: 0, index: 0)
            ce.setBytes(&r, length: 16, index: 1)
            dispatch(prepK, 2)
        }
        let up = Self.upload(f.capsules)
        var caps = up.capsules
        var P = f.params
        P.grid.w = Float(count)
        P.phys2.w = Float(caps.count)
        P.box = up.simBox
        if caps.isEmpty { caps = [WaterCapsule(p0: .zero, p1: .zero, vel: .zero, shape: .zero)] }
        let capsBytes = caps.count * MemoryLayout<WaterCapsule>.stride
        let nodes = tank.gridW * tank.gridH
        let n = max(f.substeps, 1)
        for s in 0..<n {
            P.sub.x = Float(s) / Float(n); P.sub.y = Float(s + 1) / Float(n)
            ce.setBuffer(tank.grid, offset: 0, index: 0)
            ce.setBytes(&P, length: MemoryLayout<WaterSimParams>.stride, index: 1)
            dispatch(clearK, nodes * 4)
            ce.setBuffer(tank.particles, offset: 0, index: 0)
            ce.setBuffer(tank.grid, offset: 0, index: 1)
            ce.setBytes(&P, length: MemoryLayout<WaterSimParams>.stride, index: 2)
            dispatch(p2gMassK, count)
            dispatch(p2gStressK, count)
            ce.setBuffer(tank.grid, offset: 0, index: 0)
            ce.setBuffer(tank.gridVel, offset: 0, index: 1)
            ce.setBytes(&caps, length: capsBytes, index: 3)
            ce.setBuffer(counters, offset: 0, index: 4)
            dispatch(updateK, nodes)
            ce.setBuffer(tank.particles, offset: 0, index: 0)
            ce.setBuffer(tank.gridVel, offset: 0, index: 1)
            ce.setBuffer(counters, offset: 0, index: 4)
            ce.setBuffer(tank.grid, offset: 0, index: 5)
            dispatch(g2pK, count)
        }
        // where the picture goes: a layer with a usable size, or nowhere
        var drawable: CAMetalDrawable?, texture: MTLTexture?
        if let l = target, l.drawableSize.width >= 2, l.drawableSize.height >= 2 {
            drawable = drawables.take(l)
            texture = drawable?.texture
        }
        let draws = texture != nil
        if draws {
            ce.setBuffer(tank.grid, offset: 0, index: 0)
            ce.setBytes(&P, length: MemoryLayout<WaterSimParams>.stride, index: 1)
            ce.setTexture(tank.columnTex, index: 0)
            dispatch(columnsK, tank.gridW)
        }
        ce.endEncoding()
        // diagnostics (development logging only): a bounded copy of the particles, read once this buffer completed
        var diagCount = 0
        if f.wantDiagnostics, diagnostics.begin() {
            diagCount = min(count, Self.diagSample)
            if diagBuffer == nil { diagBuffer = device.makeBuffer(length: Self.diagSample * MemoryLayout<WaterParticle>.stride, options: .storageModeShared) }
            if let diagBuffer, let blit = cb.makeBlitCommandEncoder() {
                blit.copy(from: tank.particles, sourceOffset: 0, to: diagBuffer, destinationOffset: 0, size: diagCount * MemoryLayout<WaterParticle>.stride)
                blit.endEncoding()
            } else { diagCount = 0; diagnostics.cancel() }
        }
        // the simulation and the picture are two command buffers (same queue, in order) so each is timed on its own
        let simCB = cb
        let simTiming = self.simTiming, diagnostics = self.diagnostics, diagBuf = diagBuffer
        let sem = inFlight, timing = timing, renderTiming = self.renderTiming
        // the picture's command buffer is made BEFORE the simulation is committed (review 09, finding 13a): if it cannot
        // be made, this frame draws nothing and the simulation's own completion ends the frame
        var rcb: MTLCommandBuffer?
        if draws {
            rcb = queue.makeCommandBuffer()
        }
        let pictured = rcb != nil
        let completed = self.completed, subs = n
        simCB.addCompletedHandler { b in
            if b.status != .error { simTiming.add((b.gpuEndTime - b.gpuStartTime) * 1000) }
            if diagCount > 0, let diagBuf { diagnostics.compute(diagBuf, count: diagCount) }
            if !pictured {
                if b.status == .error { timing.fail() } else {
                    let ms = (b.gpuEndTime - b.gpuStartTime) * 1000
                    timing.add(ms)
                    completed.add(substeps: subs, sim: ms, picture: 0)
                }
                sem.signal()
            }
        }
        simCB.commit()
        guard pictured, let rcb, let texture else {
            if synchronous { simCB.waitUntilCompleted(); lastSyncMs = (simCB.gpuEndTime - simCB.gpuStartTime) * 1000 }
            return .submitted(drew: false)
        }
        // the picture: closes the frame (its completion lets the next frame in)
        let job = PictureJob(frame: f, caps: caps, drawBox: up.drawBox, capsCount: up.capsules.count, count: count,
                             gridW: tank.gridW, gridH: tank.gridH, particles: tank.particles, columnTex: tank.columnTex)
        func finish(_ rcb: MTLCommandBuffer) {
            rcb.addCompletedHandler { b in
                if b.status == .error || simCB.status == .error { timing.fail() } else {
                    let simMs = (simCB.gpuEndTime - simCB.gpuStartTime) * 1000
                    let renderMs = (b.gpuEndTime - b.gpuStartTime) * 1000
                    renderTiming.add(renderMs)
                    timing.add(simMs + renderMs)
                    completed.add(substeps: subs, sim: simMs, picture: renderMs)
                }
                sem.signal()
            }
            rcb.commit()
        }
        let drew = drawPicture(job, rcb, texture)
        if let drawable, drew { rcb.present(drawable) }
        finish(rcb)
        if synchronous { rcb.waitUntilCompleted(); lastSyncMs = (simCB.gpuEndTime - simCB.gpuStartTime) * 1000 }
        return .submitted(drew: drew)
    }

    /// Everything the picture needs from the frame that simulated it.
    private struct PictureJob {
        var frame: Frame
        var caps: [WaterCapsule]
        var drawBox: SIMD4<Float>
        var capsCount: Int
        var count: Int
        var gridW: Int, gridH: Int
        var particles: MTLBuffer, columnTex: MTLTexture
    }

    /// Splat, two blur passes, composite. True only if the composite pass was encoded (the picture exists).
    private func drawPicture(_ j: PictureJob, _ cb: MTLCommandBuffer, _ surface: MTLTexture) -> Bool {
        let f = j.frame
        let W = surface.width, H = surface.height
        let fw = max(W / 2, 1), fh = max(H / 2, 1)
        if fieldA?.width != fw || fieldA?.height != fh {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: fw, height: fh, mipmapped: false)
            d.usage = [.renderTarget, .shaderRead]
            d.storageMode = .private
            fieldA = device.makeTexture(descriptor: d); fieldB = device.makeTexture(descriptor: d)
        }
        guard let fieldA, let fieldB else { return false }
        var caps = j.caps
        let capsBytes = caps.count * MemoryLayout<WaterCapsule>.stride
        let margin = f.look.frame.x
        let cellPx = Float(fw) / (Float(j.gridW) - 2 * margin)
        var S = [SIMD4<Float>(Float(j.gridW), Float(j.gridH), max(cellPx * 2.6, 3), 0.01), SIMD4<Float>(margin, 0, 0, 0)]
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = fieldA
        rp.colorAttachments[0].loadAction = .clear
        rp.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        rp.colorAttachments[0].storeAction = .store
        if let re = cb.makeRenderCommandEncoder(descriptor: rp) {
            re.setRenderPipelineState(splat)
            re.setVertexBuffer(j.particles, offset: 0, index: 0)
            re.setVertexBytes(&S, length: 32, index: 1)
            re.drawPrimitives(type: .point, vertexStart: 0, vertexCount: j.count)
            re.endEncoding()
        }
        let spread = max(cellPx * 0.5, 1)
        for (src, dst, dir) in [(fieldA, fieldB, SIMD2<Float>(spread / Float(fw), 0)), (fieldB, fieldA, SIMD2<Float>(0, spread / Float(fh)))] {
            let bp = MTLRenderPassDescriptor()
            bp.colorAttachments[0].texture = dst
            bp.colorAttachments[0].loadAction = .dontCare
            bp.colorAttachments[0].storeAction = .store
            if let re = cb.makeRenderCommandEncoder(descriptor: bp) {
                var d = dir
                re.setRenderPipelineState(blur)
                re.setFragmentTexture(src, index: 0)
                re.setFragmentBytes(&d, length: 8, index: 0)
                re.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                re.endEncoding()
            }
        }
        var L = f.look
        L.field.x = 1 / Float(fw); L.field.y = 1 / Float(fh)
        // splat sum in the bulk: particles per cell x the kernel's integral / pixels per cell
        // (kernel (exp(-3 r^2) - exp(-3)) x 1.0524 on the unit disc: integral pi R^2 x 1.0524 x (0.3167 - 0.0498))
        let R = S[0].z / 2
        let kernelIntegral = Float.pi * R * R * 1.0524 * (0.3167 - 0.0498)
        L.field.z = (cellPx * cellPx) / max(f.params.phys.w * kernelIntegral, 1e-3)
        L.misc.x = Float(j.capsCount)       // exactly what is uploaded below
        L.box = j.drawBox
        let fp = MTLRenderPassDescriptor()
        fp.colorAttachments[0].texture = surface
        fp.colorAttachments[0].loadAction = .dontCare
        fp.colorAttachments[0].storeAction = .store
        if let re = cb.makeRenderCommandEncoder(descriptor: fp) {
            re.setRenderPipelineState(composite)
            re.setFragmentTexture(fieldA, index: 0)
            re.setFragmentTexture(j.columnTex, index: 1)
            re.setFragmentBytes(&L, length: MemoryLayout<WaterLook>.stride, index: 0)
            re.setFragmentBytes(&caps, length: capsBytes, index: 1)
            re.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            re.endEncoding()
            return true
        }
        return false
    }

    /// Waits for everything submitted so far. Checks only.
    func waitIdle() {
        guard let cb = queue.makeCommandBuffer() else { return }
        cb.commit()
        cb.waitUntilCompleted()
    }

    /// Copy of the simulated particles (waits for the GPU). Checks only.
    func snapshot() -> [WaterParticle] {
        waitIdle()
        guard let particles, count > 0 else { return [] }
        let p = particles.contents().bindMemory(to: WaterParticle.self, capacity: count)
        return Array(UnsafeBufferPointer(start: p, count: count))
    }

    /// Particles that came back non-finite and were put back, and grid cells whose sums were not finite (both counted on
    /// the GPU; 32-bit reads of a shared buffer, no wait).
    var nanResets: Int { Int(counters.contents().load(fromByteOffset: 8, as: UInt32.self)) }
    var gridNonFinite: Int { Int(counters.contents().load(fromByteOffset: 12, as: UInt32.self)) }
}

final class WaterTiming: @unchecked Sendable {
    private let lock = NSLock()
    private var _last = 0.0, sum = 0.0, n = 0, _failures = 0, _worst = 0.0
    /// The first frames include pipeline warm-up; the worst is taken after them.
    private let skipFirst = 10
    func add(_ ms: Double) {
        lock.lock()
        _last = ms; sum += ms; n += 1
        if n > skipFirst { _worst = max(_worst, ms) }
        lock.unlock()
    }
    func fail() { lock.lock(); _failures += 1; lock.unlock() }
    func resetStats() { lock.lock(); sum = 0; n = 0; _worst = 0; lock.unlock() }
    var failures: Int { lock.lock(); defer { lock.unlock() }; return _failures }
    var last: Double { lock.lock(); defer { lock.unlock() }; return _last }
    var mean: Double { lock.lock(); defer { lock.unlock() }; return n > 0 ? sum / Double(n) : 0 }
    var worst: Double { lock.lock(); defer { lock.unlock() }; return _worst }
    var samples: Int { lock.lock(); defer { lock.unlock() }; return n }
}

/// Packing figures from a completed copy of (at most `diagSample`) particles; computed off the main thread.
final class WaterDiagnostics: @unchecked Sendable {
    private let lock = NSLock()
    private var pending = false
    private(set) var text = ""
    func begin() -> Bool { lock.lock(); defer { lock.unlock() }; if pending { return false }; pending = true; return true }
    func cancel() { lock.lock(); pending = false; lock.unlock() }
    func compute(_ buf: MTLBuffer, count: Int) {
        let p = buf.contents().bindMemory(to: WaterParticle.self, capacity: count)
        var cells: [Int: Int] = [:]
        var bad = 0
        for i in 0..<count {
            let q = p[i]
            // guard every conversion: a non-finite or absurd position is counted, never converted
            guard q.pos.x.isFinite, q.pos.y.isFinite, abs(q.pos.x) < 1e5, abs(q.pos.y) < 1e5 else { bad += 1; continue }
            cells[Int(q.pos.y) * 100_000 + Int(q.pos.x), default: 0] += 1
        }
        let mx = cells.values.max() ?? 0
        let s = "packing (\(count) sampled): \(String(format: "%.2f", Double(count - bad) / Double(max(cells.count, 1)))) per occupied cell, max \(mx), non-finite \(bad)"
        lock.lock(); text = s; pending = false; lock.unlock()
    }
    var latest: String { lock.lock(); defer { lock.unlock() }; return text }
}

/// The next drawable, asked for off the frame path (review 07, finding 6). As soon as one is taken, the next is asked
/// for on `queue`, where `nextDrawable()` may wait for the display to give one back; the frame path only takes one if
/// it is already there. A drawable is handed over only for the layer it came from and at that layer's current size
/// (review 09, finding 15): a new layer (even of the same size) starts a new generation; an answer to a request of an
/// older generation is dropped on arrival, and a new request does not wait for the old one to come back.
final class WaterDrawables: @unchecked Sendable {
    private let lock = NSLock()
    /// Concurrent: a request for a new layer does not queue behind an old layer's request that is still waiting.
    private let queue = DispatchQueue(label: "water.drawables", qos: .userInteractive, attributes: .concurrent)
    private var ready: CAMetalDrawable?
    private weak var target: CAMetalLayer?
    private var generation = 0
    private var askingGeneration = -1
    /// How long `nextDrawable()` took on `queue` (ms).
    let wait = WaterTiming()
    /// Checks only: while true, every request waits on `queue` before asking the layer (as `nextDrawable()` does when
    /// the display holds every drawable); the frame path must not notice.
    private let stallCondition = NSCondition()
    private var _stalled = false
    var stalled: Bool {
        get { stallCondition.lock(); defer { stallCondition.unlock() }; return _stalled }
        set { stallCondition.lock(); _stalled = newValue; stallCondition.broadcast(); stallCondition.unlock() }
    }

    func take(_ layer: CAMetalLayer) -> CAMetalDrawable? {
        lock.lock()
        if target !== layer { target = layer; generation += 1; ready = nil }
        var d = ready
        ready = nil
        if let x = d, x.layer !== layer { d = nil }
        if let t = d?.texture, t.width != Int(layer.drawableSize.width) || t.height != Int(layer.drawableSize.height) { d = nil }
        lock.unlock()
        ask(layer)
        return d
    }

    func ask(_ layer: CAMetalLayer) {
        lock.lock()
        if target !== layer { target = layer; generation += 1; ready = nil }
        if askingGeneration == generation || ready != nil { lock.unlock(); return }
        let gen = generation
        askingGeneration = gen
        lock.unlock()
        let wait = self.wait
        let stall = stallCondition
        queue.async { [weak self] in
            let t0 = CACurrentMediaTime()
            stall.lock()
            while self?._stalled == true { stall.wait() }
            stall.unlock()
            let d = layer.nextDrawable()
            wait.add((CACurrentMediaTime() - t0) * 1000)
            guard let self else { return }
            self.lock.lock()
            if gen == self.generation, let d, d.layer === self.target { self.ready = d }
            if self.askingGeneration == gen { self.askingGeneration = -1 }
            self.lock.unlock()
        }
    }
}

/// Completed frames' own timings, oldest first.
final class WaterCompleted: @unchecked Sendable {
    struct Record { let substeps: Int; let sim: Double; let picture: Double }
    private let lock = NSLock()
    private var records: [Record] = []
    func add(substeps: Int, sim: Double, picture: Double) {
        lock.lock(); records.append(Record(substeps: substeps, sim: sim, picture: picture)); if records.count > 64 { records.removeFirst() }; lock.unlock()
    }
    func drain() -> [Record] { lock.lock(); defer { records.removeAll(); lock.unlock() }; return records }
}
