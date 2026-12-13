import AVFoundation
import SceneKit

/// A capture session that records what is done to it (no camera involved).
private final class FakeHeadSession: HeadCaptureSession {
    var log: [String] = []
    var failConfigure = false
    private(set) var isRunning = false
    func configure(delegate: AVCaptureVideoDataOutputSampleBufferDelegate, queue: DispatchQueue) throws -> String {
        log.append("configure")
        if failConfigure { throw HeadSessionError.noCamera }
        return "fake"
    }
    func startRunning() { log.append("start"); isRunning = true }
    func stopRunning() { log.append("stop"); isRunning = false }
    func teardown() { log.append("teardown") }
}

extension OffAxis {
    /// `--selftest` checks of the head mode (house style: `pass` is the conjunction of the named checks).
    static func selfCheck() -> [String: Any] {
        var out: [String: Any] = [:]
        var ok = true
        func check(_ name: String, _ pass: Bool) { out[name] = pass; ok = ok && pass }

        // 1. SceneKit draws through the head node exactly as the maths says (x, y and depth: a matrix set on an
        //    SCNCamera is used verbatim with Metal's 0...1 depth), and a centred head equals the mode off.
        let W = 1600, H = 1000
        let device = MTLCreateSystemDefaultDevice()!
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: W, height: H, mipmapped: false)
        desc.usage = [.renderTarget]
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = device.makeTexture(descriptor: desc)
        let queue = device.makeCommandQueue()!
        let scene = SCNScene(), demo = SCNNode(), cam = SCNCamera()
        cam.fieldOfView = 50; cam.zNear = 0.1; cam.zFar = 200
        demo.camera = cam
        demo.position = SCNVector3(0, 2.7, 8.6)
        scene.rootNode.addChildNode(demo)
        demo.look(at: SCNVector3(0, 1.05, -3))                   // the Physics camera; window at the room's front face
        let renderer = SCNRenderer(device: device, options: nil)
        renderer.scene = scene
        func project(_ p: SIMD3<Double>, through pov: SCNNode) -> SIMD3<Double> {
            renderer.pointOfView = pov
            SCNTransaction.flush()                               // headless: nothing is committed otherwise
            let cb = queue.makeCommandBuffer()!
            renderer.render(atTime: 0, viewport: CGRect(x: 0, y: 0, width: W, height: H), commandBuffer: cb, passDescriptor: pass)
            cb.commit(); cb.waitUntilCompleted()
            let q = renderer.projectPoint(SCNVector3(demo.simdConvertPosition(SIMD3<Float>(p), to: nil)))
            return SIMD3(Double(q.x), Double(q.y), Double(q.z))
        }
        let d = 2.02, n = HeadCoupling.nominalDistance, aspect = Double(W) / Double(H)
        let pts: [SIMD3<Double>] = [SIMD3(0.4, -0.3, -d), SIMD3(1.5, -0.5, -9), SIMD3(-0.2, 0.1, -1.2)]
        var err = 0.0, offVsCentred = 0.0
        for head in [SIMD3(0, 0, n), SIMD3(-0.15, 0, n), SIMD3(0.1, -0.05, n + 0.2)] {
            let f = HeadProjection.frustum(camera: cam, head: head, windowDistance: d, aspect: aspect)!
            let eye = SCNNode()
            eye.camera = cam.copy() as? SCNCamera
            eye.camera?.projectionTransform = SCNMatrix4(OffAxis.float(f.projection))
            eye.simdPosition = SIMD3<Float>(f.translation)
            demo.addChildNode(eye)
            for p in pts {
                let got = project(p, through: eye), e = OffAxis.ndc(p, f)
                err = max(err, abs(got.x - (e.x + 1) / 2 * Double(W)), abs(got.y - (e.y + 1) / 2 * Double(H)), abs(got.z - e.z) * 1e4)
                if head == SIMD3(0, 0, n) { offVsCentred = max(offVsCentred, simd_length(got - project(p, through: demo))) }
            }
            eye.removeFromParentNode()
        }
        out["projectionMaxErr"] = err                            // pixels, or depth x 1e4
        out["centredVsOffMaxDiff"] = offVsCentred
        check("projectionMatchesMaths", err < 0.05)
        check("centredHeadEqualsModeOff", offVsCentred < 1e-3)

        // 2. a bystander's face (wider, nearer the camera) does not take over the one being followed
        var follower = FaceFollower()
        let viewer = CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.25), bystander = CGRect(x: 0.05, y: 0.3, width: 0.3, height: 0.35)
        _ = follower.pick([viewer], at: 0)
        check("bystanderDoesNotTakeOver", follower.pick([bystander, viewer.offsetBy(dx: 0.02, dy: 0)], at: 1.0 / 30).map { $0.index == 1 } ?? false)

        // 3. the switch, with fake sessions, a scripted permission and a main queue pumped by hand
        final class Rig {
            var status = AVAuthorizationStatus.authorized
            var sessions: [FakeHeadSession] = []
            var failConfigure = false
            let sessionQueue = DispatchQueue(label: "lab.head.check")
            var main: [() -> Void] = []
            let lock = NSLock()
            lazy var coupling = HeadCoupling(simulation: nil, environment: HeadCoupling.Environment(
                authorization: { [unowned self] in self.status },
                requestAccess: { done in done(false) },
                makeSession: { [unowned self] in let s = FakeHeadSession(); s.failConfigure = self.failConfigure; self.sessions.append(s); return s },
                deliver: { [unowned self] w in self.lock.lock(); self.main.append(w); self.lock.unlock() },
                sessionQueue: sessionQueue))
            func settle() {
                for _ in 0..<20 {
                    sessionQueue.sync {}
                    lock.lock(); let work = main; main = []; lock.unlock()
                    if work.isEmpty { return }
                    work.forEach { $0() }
                }
            }
        }
        do {   // on then off: running, then stopped and torn down, "off" said after that, tracker released
            let rig = Rig()
            rig.coupling.isOn = true
            rig.settle()
            let ran = rig.sessions.first?.isRunning == true
            weak var tracker = rig.coupling.tracker
            rig.coupling.isOn = false
            rig.settle()
            check("onThenOffStopsAndTearsDown", ran && rig.sessions[0].log == ["configure", "start", "stop", "teardown"]
                  && rig.coupling.note == HeadCoupling.offNote && tracker == nil)
        }
        do {   // denied permission, failed configuration: off, with the reason
            let denied = Rig()
            denied.status = .denied
            denied.coupling.isOn = true
            check("deniedTurnsOff", !denied.coupling.enabled && denied.coupling.note == HeadCoupling.deniedNote && denied.sessions.isEmpty)
            let failed = Rig()
            failed.failConfigure = true
            failed.coupling.isOn = true
            failed.settle()
            check("failedTurnsOff", !failed.coupling.enabled && failed.coupling.note.hasPrefix("Off:") && !failed.sessions[0].isRunning)
        }
        do {   // the Mac camera tracking hands and head tracking never run together
            let held = Rig()
            held.coupling.handCameraInUse = { true }
            held.coupling.isOn = true
            check("handHoldsCameraRefusesOn", !held.coupling.enabled && held.coupling.note == HeadCoupling.handNote && held.sessions.isEmpty)
            let taken = Rig()
            taken.coupling.isOn = true
            taken.settle()
            taken.coupling.handCameraChanged(inUse: true)
            taken.settle()
            check("handTakesCameraTurnsOff", !taken.coupling.enabled && taken.coupling.note == HeadCoupling.handNote
                  && taken.sessions[0].log.suffix(2) == ["stop", "teardown"])
        }
        out["pass"] = ok
        return out
    }
}
