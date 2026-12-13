import AppKit
import AVFoundation
import Observation
import SceneKit
import SwiftUI
import simd

// "Screen as a window": the 3D demos are drawn from where the viewer's head is, through an off-axis frustum
// whose window is the app's 3D view on the physical screen. `HeadCoupling` owns the switch and the head source
// (camera or simulated); `HeadProjection` (one per scene view) turns the head into the camera of each frame.

/// The switch, the head source, and the head relative to the 3D view. Main thread only (the frame clock draws there).
@Observable final class HeadCoupling {
    static let shared = HeadCoupling()

    /// The viewing distance at which the demos' own cameras are "right": a head this far in front of the view's
    /// centre sees exactly the demo's usual picture. Head motion is scaled into the scene by
    /// `windowDistance / nominalDistance`, so a head movement subtends the same angle at the window in the scene
    /// as it does at the screen in the room. ASSUMED (a typical laptop distance), not measured. A true-to-scale
    /// window would instead use the view's physical size, which with these fields of view means a nominal distance
    /// of ~0.2 m and three times stronger parallax at a normal seat.
    static var nominalDistance = 0.6
    /// From the display link's target to the light reaching the eye. NOT MEASURED; the same one-refresh guess as
    /// `AppModel.displayLatency`.
    static var displayLatency = 0.008
    /// The camera sits this far above the top edge of the display's active area. ASSUMED (MacBook bezels).
    static var cameraAboveScreen = 0.006

    /// The switch as the UI shows it.
    var isOn: Bool {
        get { enabled }
        set { setEnabled(newValue) }
    }
    private(set) var enabled = false
    /// The line under the switch: what the mode is doing, or why it went off.
    private(set) var note = HeadCoupling.offNote
    /// Measured numbers while the camera runs, refreshed once a second.
    private(set) var statsLine = ""
    static let offNote = "Uses the Mac camera to follow your head."

    /// Does the hand source ("Mac camera") hold the camera? Set by the model (`CameraSource.holdsDevice`). Head
    /// tracking and the Mac camera as hand source are mutually exclusive: the hand sensor of this product is the
    /// iPhone, the Mac camera is the head's. While this says yes the switch refuses to turn on.
    @ObservationIgnored var handCameraInUse: () -> Bool = { false }
    static let handNote = "Off: the Mac camera is tracking hands."
    /// The tracker of the current enable request, if it got as far as the camera. At most one exists: a new one is
    /// only made for the current generation, after the previous one was told to stop.
    @ObservationIgnored private(set) var tracker: HeadTracker?
    @ObservationIgnored private var statsTimer: Timer?
    @ObservationIgnored let simulation: Simulation?
    @ObservationIgnored private var displaySizes: [CGDirectDisplayID: CGSize] = [:]
    /// Every change of the switch starts a new generation; permission answers and tracker reports from an older one
    /// are ignored (a late answer to an old prompt does nothing).
    @ObservationIgnored private(set) var generation = 0
    /// Trackers told to stop whose session has not yet reported stopped, and why the mode went off.
    @ObservationIgnored private var stopping: Set<Int> = []
    @ObservationIgnored private var offReason: String?
    @ObservationIgnored private let env: Environment

    /// What the switch needs from the system, replaceable for the lifecycle checks.
    struct Environment {
        var authorization: () -> AVAuthorizationStatus
        var requestAccess: (@escaping (Bool) -> Void) -> Void
        var makeSession: () -> HeadCaptureSession
        /// Runs a closure on the main thread, later.
        var deliver: (@escaping () -> Void) -> Void
        /// The app's one serial queue for capture-session work (shared with the hand source).
        var sessionQueue: DispatchQueue

        static let live = Environment(
            authorization: { AVCaptureDevice.authorizationStatus(for: .video) },
            requestAccess: { done in AVCaptureDevice.requestAccess(for: .video, completionHandler: done) },
            makeSession: { AVHeadSession() },
            deliver: { work in DispatchQueue.main.async(execute: work) },
            sessionQueue: CameraSessions.queue)
    }

    /// `--head-sim`: a head position fed instead of the camera, metres relative to the centred default (x right,
    /// y up, z farther from the screen), or a 4 s left-right sweep of ±0.15 m.
    enum Simulation {
        case fixed(SIMD3<Double>)
        case sweep(start: Double)

        init?(_ arg: String?) {
            guard let arg else { return nil }
            if arg == "sweep" { self = .sweep(start: hostNow()); return }
            let v = arg.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            guard v.count == 3 else { return nil }
            self = .fixed(SIMD3(v[0], v[1], v[2]))
        }

        func offset(at t: Double) -> SIMD3<Double> {
            switch self {
            case .fixed(let p): return p
            case .sweep(let t0): return SIMD3(0.15 * sin(2 * .pi * (t - t0) / 4), 0, 0)
            }
        }
    }

    private convenience init() {
        self.init(simulation: Simulation(LaunchOptions.current.headSim), environment: .live)
    }

    init(simulation: Simulation?, environment: Environment) {
        self.simulation = simulation
        env = environment
        if simulation != nil {
            enabled = true
            note = "Simulated head (--head-sim): the camera is not used."
        }
    }

    func setEnabled(_ on: Bool) {
        guard on != enabled else { return }
        if !on { turnOff(reason: nil); return }
        if simulation == nil, handCameraInUse() { note = Self.handNote; return }
        generation += 1
        enabled = true
        offReason = nil
        if simulation != nil { return }
        let g = generation
        switch env.authorization() {
        case .authorized: startCamera(g)
        case .notDetermined:
            note = "Asking for camera permission…"
            let deliver = env.deliver
            env.requestAccess { ok in
                deliver { [weak self] in
                    guard let self, self.generation == g, self.enabled else { return }   // an old prompt's answer
                    if ok { self.startCamera(g) } else { self.turnOff(reason: Self.deniedNote) }
                }
            }
        default: turnOff(reason: Self.deniedNote)
        }
    }

    static let deniedNote = "Off: camera access is denied for this app. Allow it in System Settings › Privacy & Security › Camera."

    /// Switch off: a new generation (so pending answers and reports are ignored), the tracker told to stop, the
    /// timer retired. The note says "off" only once the session has reported stopped.
    private func turnOff(reason: String?) {
        generation += 1
        enabled = false
        offReason = reason
        if let t = tracker {
            stopping.insert(t.generation)
            t.stop()
        }
        tracker = nil
        statsTimer?.invalidate()
        statsTimer = nil
        statsLine = ""
        note = stopping.isEmpty ? (reason ?? Self.offNote) : "Turning the camera off…"
    }

    private func startCamera(_ g: Int) {
        if let old = tracker { stopping.insert(old.generation); old.stop() }      // defensive: never two sessions
        let t = HeadTracker(generation: g, session: env.makeSession(), control: env.sessionQueue)
        let deliver = env.deliver
        t.onState = { gen, state in deliver { [weak self] in self?.trackerReported(gen, state) } }
        tracker = t
        note = "Starting the camera…"
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            DispatchQueue.main.async { self?.refreshStats() }
        }
        RunLoop.main.add(timer, forMode: .common)
        statsTimer = timer
        t.start()
    }

    /// HOOK for the hand source ("Mac camera"), any thread: `true` when it takes the camera. Head tracking then
    /// switches off and says why (the two never share the camera). `false` needs nothing.
    func handCameraChanged(inUse: Bool) {
        guard inUse else { return }
        env.deliver { [weak self] in
            guard let self, self.enabled, self.simulation == nil else { return }
            self.turnOff(reason: Self.handNote)
        }
    }

    private func trackerReported(_ gen: Int, _ state: HeadTracker.State) {
        switch state {
        case .stopped:
            stopping.remove(gen)
            if stopping.isEmpty && !enabled { note = offReason ?? Self.offNote }
        case .starting:
            break
        case .running(let format):
            if gen == generation, enabled { note = "Camera running (\(format))" }
        case .failed(let message):
            // the session never reached running: the switch goes off and says why
            if gen == generation, enabled { turnOff(reason: "Off: \(message).") }
        }
    }

    private func refreshStats() {
        guard let s = tracker?.stats else { return }
        let age = s.newestAgeMs.map { $0 < 2000 ? String(format: "%.0f ms", $0) : "no face" } ?? "no face yet"
        statsLine = String(format: "%@ · %.0f fps · Vision %.1f ms · face in %.0f%% · newest %@",
                           s.format, s.cameraFPS, s.visionMs, s.faceFraction * 100, age)
    }

    /// The eye for a frame shown at host time `t`, metres, relative to the centre of `view` on the physical screen
    /// (x right, y up, z towards the viewer). Nil: draw the demo's own camera.
    func eyeRelativeToView(at t: Double, view: NSView) -> SIMD3<Double>? {
        guard enabled else { return nil }
        let centred = SIMD3<Double>(0, 0, Self.nominalDistance)
        if let simulation { return centred + simulation.offset(at: t) }
        guard let tracker, let c = viewCentreFromCamera(view) else { return nil }
        tracker.setRest(c + centred)
        return tracker.eye(at: t).map { $0 - c }
    }

    /// The centre of `view` in camera space (see `HeadTracker`): the camera is taken to be at the top centre of the
    /// display the window is on, `cameraAboveScreen` over its active area. Right for a MacBook's built-in display;
    /// on an external display the built-in camera is somewhere else and the result is wrong (not handled).
    private func viewCentreFromCamera(_ view: NSView) -> SIMD3<Double>? {
        guard let window = view.window, let screen = window.screen,
              let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return nil }
        let mm: CGSize
        if let s = displaySizes[id] { mm = s } else { mm = CGDisplayScreenSize(id); displaySizes[id] = mm }
        guard mm.width > 0, screen.frame.width > 0 else { return nil }
        let metresPerPoint = Double(mm.width) / 1000 / Double(screen.frame.width)
        let r = window.convertToScreen(view.convert(view.bounds, to: nil))
        let s = screen.frame
        let fromScreenCentre = SIMD2(Double(r.midX - s.midX), Double(r.midY - s.midY)) * metresPerPoint
        let cameraY = Double(s.height) * metresPerPoint / 2 + Self.cameraAboveScreen
        return SIMD3(fromScreenCentre.x, fromScreenCentre.y - cameraY, 0)
    }
}

/// Draws one scene view from the head: a child node of the demo's camera node at the eye, carrying a copy of the
/// demo's SCNCamera with an off-axis projection, becomes the renderer's point of view for the frame. The demo's
/// camera and node are never modified, so turning the mode off (pointing the renderer back at them) restores the
/// demo's picture exactly. `projectPoint`, `unprojectPoint` and `hitTest` go through the renderer's point of view,
/// so they follow what is drawn (as of the last drawn frame).
final class HeadProjection {
    /// The plane of the window, i.e. what stays put on screen when the head moves.
    enum Plane {
        /// Perpendicular to the camera's view axis through this world point (the camera's look-at target).
        case through(SIMD3<Float>)
        /// Where the view axis crosses the world plane z = const (e.g. a room's open front face); the window is
        /// perpendicular to the view axis there, which matches the face exactly only for a camera looking along -z.
        case worldZ(Float)
    }
    var plane = Plane.through(.zero)
    private let node: SCNNode = { let n = SCNNode(); n.name = "head-coupled eye"; return n }()
    private weak var copiedFrom: SCNCamera?

    /// Call right before `renderer.render`, on the main thread.
    func apply(renderer: SCNRenderer, view: NSView, drawableSize: CGSize, presentation t: Double) {
        let pov = renderer.pointOfView
        guard let demo = pov === node ? node.parent : pov else { return }
        guard let cam = demo.camera, !cam.usesOrthographicProjection, drawableSize.height > 0,
              let head = HeadCoupling.shared.eyeRelativeToView(at: t, view: view),
              let d = distance(from: demo), d > 1e-3 else { restore(renderer, demo); return }
        if node.parent !== demo || copiedFrom !== cam {
            node.removeFromParentNode()
            node.camera = cam.copy() as? SCNCamera
            copiedFrom = cam
            demo.addChildNode(node)
        }
        guard let eyeCam = node.camera,
              let f = Self.frustum(camera: cam, head: head, windowDistance: d, aspect: Double(drawableSize.width / drawableSize.height)) else {
            restore(renderer, demo); return
        }
        eyeCam.projectionTransform = SCNMatrix4(OffAxis.float(f.projection))
        node.simdPosition = SIMD3<Float>(f.translation)
        renderer.pointOfView = node
    }

    private func restore(_ renderer: SCNRenderer, _ demo: SCNNode) {
        if renderer.pointOfView === node { renderer.pointOfView = demo }
        if node.parent != nil { node.removeFromParentNode() }
    }

    /// Distance from the demo camera to the window plane along its view axis, scene units.
    private func distance(from camera: SCNNode) -> Double? {
        let o = camera.simdWorldPosition, front = camera.simdWorldFront
        switch plane {
        case .through(let p): return Double(simd_dot(p - o, front))
        case .worldZ(let z): return abs(front.z) < 1e-4 ? nil : Double((z - o.z) / front.z)
        }
    }

    /// The frustum for a head at `head` (metres, relative to the view centre on the screen) looking through a
    /// window `windowDistance` scene units in front of the demo camera, sized to what the demo camera sees there.
    static func frustum(camera cam: SCNCamera, head: SIMD3<Double>, windowDistance d: Double, aspect: Double) -> OffAxis.Frustum? {
        let n = HeadCoupling.nominalDistance
        // keep the eye in a sane box in front of the screen (a tracking glitch must not turn the room inside out)
        let h = SIMD3(min(max(head.x, -n), n), min(max(head.y, -n), n), min(max(head.z, 0.3 * n), 3 * n))
        let eyeFromWindow = h * (d / n)
        let window = OffAxis.window(fovDegrees: Double(cam.fieldOfView), aspect: aspect, distance: d,
                                    vertical: cam.projectionDirection == .vertical)
        return OffAxis.frustum(eye: eyeFromWindow + window.centre, window: window, near: Double(cam.zNear), far: Double(cam.zFar))
    }
}

/// The Feel panel's "Screen as a window" switch, its note and, while the camera runs, its measured numbers.
struct HeadSwitch: View {
    @Bindable var head: HeadCoupling

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Toggle("Screen as a window", isOn: $head.isOn)
            Text(head.note).font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !head.statsLine.isEmpty {
                Text(head.statsLine).font(.caption2.monospaced()).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
