import ACInteraction
import AVFoundation
import Foundation
import Vision

// Where the viewer's eyes are, from the Mac's built-in camera.
//
// Coordinates ("camera space"), metres: origin at the camera, x to the right as the viewer sees the screen, y up,
// z out of the screen towards the viewer. The camera's optical axis is taken to be perpendicular to the screen
// (it sits in the display's bezel).
//
// NEVER RUN WITH A PERSON IN FRONT OF THE CAMERA (as of 2026-12-08): the capture, the Vision results, the sign
// conventions of the image axes and every constant below are unverified on a live face.

// MARK: - filter

/// Turns noisy, irregular head samples into a position that can be read at any host time: a constant-velocity
/// Kalman filter per axis group (`PointerFilter`: x/y together, depth on its own because it is far noisier), a
/// `PrecisionGain` that freezes the output while the head is still (a swaying head would make the whole scene swim),
/// a bounded read-ahead, and fades when the face is lost or found again. Pure value type; not thread-safe.
struct HeadFilter {
    // Tuning knobs. NOT MEASURED on a face: the noise is guessed from the geometry (one pixel of landmark jitter
    // at 640 px across a ~64° field of view is ~1.3 mm sideways and ~12 mm in depth at 0.6 m); accelerations and
    // speeds were chosen on synthetic samples with that noise (see `selfCheck`) so a still head gives a still
    // picture. A first try with 4 m/s² and a 1 cm/s still speed left 8-14 mm of swim at rest. Retune on a live face.
    static var xyNoise = 0.002, xyAcceleration = 0.5
    static var zNoise = 0.012, zAcceleration = 1.0
    /// Speeds (m/s) under which the output does not move, and over which it follows one to one.
    static var xyStill = 0.03, xyMoving = 0.07
    static var zStill = 0.05, zMoving = 0.15
    /// Read ahead of the newest sample by at most this (s); past it the read-ahead shrinks back to the newest
    /// sample over `leadFade` (an old velocity must not carry the scene away).
    static let maxLead = 0.06, leadFade = 0.2
    /// No face for `hold` seconds: ease to the rest position over `fadeOut`. A face after a gap: ease from
    /// wherever the output was over `fadeIn`.
    static let hold = 0.3, fadeOut = 1.0, fadeIn = 0.4
    /// A gap longer than this between samples restarts the filters (as `PointerFilter` does).
    static let gap = 0.25

    private var kxy = PointerFilter(acceleration: Self.xyAcceleration, noise: Self.xyNoise)
    private var kz = PointerFilter(acceleration: Self.zAcceleration, noise: Self.zNoise)
    private var gxy = PrecisionGain(stillSpeed: Self.xyStill, movingSpeed: Self.xyMoving)
    private var gz = PrecisionGain(stillSpeed: Self.zStill, movingSpeed: Self.zMoving)
    private var shown: SIMD3<Double>?
    /// Capture time of the newest sample (host clock, s).
    private(set) var newest: Double?
    private var foundAt = -Double.infinity
    private var foundFrom: SIMD3<Double>?

    /// One measured head position, stamped with the time the camera captured it. `rest` is where the output goes
    /// when there is no face (needed here to start the fade-in from the right place). `newFace`: the sample is
    /// from a different face than the previous one; handled like a face found after a gap (filters restart, the
    /// output eases over from where it was), so switching people never jumps the scene.
    mutating func add(_ p: SIMD3<Double>, at t: Double, rest: SIMD3<Double>, newFace: Bool = false) {
        if let n = newest, t <= n { return }
        if newest == nil || t - newest! > Self.gap || newFace {
            foundFrom = eye(at: t, rest: rest) ?? rest
            foundAt = t
            kxy.reset(); kz.reset(); gxy.reset(); gz.reset()
        }
        let dt = newest.map { t - $0 } ?? 0
        let fxy = kxy.update(SIMD2(p.x, p.y), at: t)
        let fz = kz.update(SIMD2(p.z, 0), at: t)
        let sxy = gxy.update(position: fxy, velocity: kxy.velocity, dt: dt)
        let sz = gz.update(position: fz, velocity: kz.velocity, dt: dt)
        shown = SIMD3(sxy.x, sxy.y, sz.x)
        newest = t
    }

    /// The head at host time `t` (normally when the frame being drawn will be seen). Nil before the first sample.
    func eye(at t: Double, rest: SIMD3<Double>) -> SIMD3<Double>? {
        guard let s = shown, let n = newest else { return nil }
        let age = t - n
        let h = age <= Self.maxLead ? max(age, 0) : Self.maxLead * max(0, 1 - (age - Self.maxLead) / Self.leadFade)
        var p = s + SIMD3(kxy.lead(h, fadeSpeed: Self.xyMoving), kz.lead(h, fadeSpeed: Self.zMoving).x)
        p = rest + (p - rest) * (1 - smooth((age - Self.hold) / Self.fadeOut))
        if let from = foundFrom { p = from + (p - from) * smooth((t - foundAt) / Self.fadeIn) }
        return p
    }

    private func smooth(_ x: Double) -> Double { let u = min(max(x, 0), 1); return u * u * (3 - 2 * u) }
}

// MARK: - which face

/// Chooses the face to follow among those Vision found in a frame. The face being followed keeps the role while it
/// is still detected (the box nearest to where it was), so a bystander, even one nearer the camera, cannot take
/// over. Only after the followed face has been missing for `HeadFilter.gap` does the widest face become the new
/// one, and that change is reported so the filter treats it as a reacquisition (eases over, never jumps).
struct FaceFollower {
    private var centre: CGPoint?
    private var width: CGFloat = 0
    private var seen = -Double.infinity

    /// `boxes`: Vision bounding boxes (normalised). Nil: follow nothing this frame (no face, or only other faces
    /// while the followed one is briefly missing).
    mutating func pick(_ boxes: [CGRect], at t: Double) -> (index: Int, newFace: Bool)? {
        guard !boxes.isEmpty else { return nil }
        func mid(_ r: CGRect) -> CGPoint { CGPoint(x: r.midX, y: r.midY) }
        if let c = centre, t - seen <= HeadFilter.gap {
            let d = boxes.map { hypot(mid($0).x - c.x, mid($0).y - c.y) }
            if let i = d.indices.min(by: { d[$0] < d[$1] }), d[i] < max(width, 0.05) * 0.75 {
                centre = mid(boxes[i]); width = boxes[i].width; seen = t
                return (i, false)
            }
            return nil
        }
        let i = boxes.indices.max(by: { boxes[$0].width < boxes[$1].width })!
        let isNew = centre != nil
        centre = mid(boxes[i]); width = boxes[i].width; seen = t
        return (i, isNew)
    }
}

// MARK: - capture session

/// What the tracker needs from a capture session: the real one (`AVHeadSession`) and a recorded fake for the
/// lifecycle checks. Every call is made on the serial camera-session queue, never concurrently.
protocol HeadCaptureSession: AnyObject {
    /// Sets the session up (camera input, frames to `delegate` on `queue`); returns a description of the format.
    func configure(delegate: AVCaptureVideoDataOutputSampleBufferDelegate, queue: DispatchQueue) throws -> String
    func startRunning()
    var isRunning: Bool { get }
    func stopRunning()
    /// Removes inputs and outputs (and the output's delegate). Safe to call more than once.
    func teardown()
}

enum HeadSessionError: LocalizedError {
    case noCamera, cannotAdd
    var errorDescription: String? {
        switch self {
        case .noCamera: return "no built-in camera found"
        case .cannotAdd: return "the capture session refused the camera"
        }
    }
}

/// The built-in camera at the smallest 16:9 format from 640 wide, at the highest frame rate any of them offers.
final class AVHeadSession: HeadCaptureSession {
    private let session = AVCaptureSession()
    private var output: AVCaptureVideoDataOutput?

    func configure(delegate: AVCaptureVideoDataOutputSampleBufferDelegate, queue: DispatchQueue) throws -> String {
        let discovery = AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera], mediaType: .video, position: .unspecified)
        guard let device = discovery.devices.first else { throw HeadSessionError.noCamera }
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        // the session keeps its default preset; on macOS an explicit activeFormat (below) takes precedence
        for i in session.inputs { session.removeInput(i) }
        for o in session.outputs { session.removeOutput(o) }
        let input = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(input) else { throw HeadSessionError.cannotAdd }
        session.addInput(input)
        let out = AVCaptureVideoDataOutput()
        out.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
        out.alwaysDiscardsLateVideoFrames = true
        out.setSampleBufferDelegate(delegate, queue: queue)
        guard session.canAddOutput(out) else { throw HeadSessionError.cannotAdd }
        session.addOutput(out)
        output = out
        if let c = out.connection(with: .video), c.isVideoMirroringSupported {
            c.automaticallyAdjustsVideoMirroring = false
            c.isVideoMirrored = false              // the maths assumes the raw, unmirrored image
        }
        let small = device.formats.filter {
            let d = CMVideoFormatDescriptionGetDimensions($0.formatDescription)
            return d.width >= 640 && d.width <= 1280 && d.width * 9 == d.height * 16
        }
        func maxRate(_ f: AVCaptureDevice.Format) -> Double { f.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0 }
        if let best = small.min(by: { (-maxRate($0), CMVideoFormatDescriptionGetDimensions($0.formatDescription).width)
            < (-maxRate($1), CMVideoFormatDescriptionGetDimensions($1.formatDescription).width) }),
           let range = best.videoSupportedFrameRateRanges.max(by: { $0.maxFrameRate < $1.maxFrameRate }) {
            try device.lockForConfiguration()
            device.activeFormat = best
            device.activeVideoMinFrameDuration = range.minFrameDuration
            device.unlockForConfiguration()
        }
        let d = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
        let fps = device.activeFormat.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0
        return "\(d.width)x\(d.height) up to \(Int(fps)) fps"
    }

    func startRunning() { session.startRunning() }
    var isRunning: Bool { session.isRunning }
    func stopRunning() { if session.isRunning { session.stopRunning() } }

    func teardown() {
        output?.setSampleBufferDelegate(nil, queue: nil)
        output = nil
        session.beginConfiguration()
        for i in session.inputs { session.removeInput(i) }
        for o in session.outputs { session.removeOutput(o) }
        session.commitConfiguration()
    }
}

// MARK: - tracker

/// One camera session for one enable request (`generation`), its Vision work and its `HeadFilter`. Single use:
/// `start` once, `stop` once.
///
/// Configure, start, stop and teardown run on the app's one queue for capture-session work (`CameraSessions.queue`,
/// shared with the hand tracker's "Mac camera" source), so a previous session's teardown has finished before the
/// next one configures. `stop()` marks the tracker cancelled at once: a start still waiting does nothing, a start
/// caught configuring tears down instead of running. States go out through `onState` from that queue once the
/// session really is in them; `onState` must not capture the tracker (nothing keeps it alive after its stop).
/// Head tracking and the hand source on the Mac camera never run together (see `HeadCoupling`).
///
/// Frames: Vision face landmarks on `queue`; `eye(at:)` and `stats` are read from the main thread under a lock and
/// never wait on Vision.
final class HeadTracker: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    /// Distance between the pupils. ASSUMED (adult average); a wrong value scales the depth (and so the strength of
    /// the effect), it does not tilt it.
    static let assumedIPD = 0.063
    /// Horizontal field of view of the built-in camera, degrees. macOS does not report it (`videoFieldOfView` and
    /// camera intrinsics are unavailable on macOS): DEFAULT, roughly a MacBook FaceTime HD camera at 16:9, not
    /// measured on this Mac.
    static let defaultHorizontalFOV = 64.0

    enum State: Equatable {
        case starting, running(format: String), failed(String), stopped
    }

    struct Stats {
        var cameraFPS = 0.0
        var visionMs = 0.0
        var faceFraction = 0.0
        var newestAgeMs: Double?
        var format = "–"
    }

    let generation: Int
    let queue = DispatchQueue(label: "lab.head.vision", qos: .userInteractive)
    private let control: DispatchQueue
    private let session: HeadCaptureSession
    /// Called on the control queue. Must not capture the tracker.
    var onState: ((_ generation: Int, _ state: State) -> Void)?

    private let lock = NSLock()
    // under `lock`
    private var cancelled = false
    private var active = false
    private var filter = HeadFilter()
    private var rest = SIMD3<Double>(0, -0.1, 0.6)
    private var current = Stats()
    // on `queue`
    private var follower = FaceFollower()
    private var frames = 0, faces = 0
    private var windowStart = 0.0
    private var visionMean = 0.0
    private let request: VNDetectFaceLandmarksRequest = {
        let r = VNDetectFaceLandmarksRequest()
        r.revision = VNDetectFaceLandmarksRequestRevision3       // has pupils
        return r
    }()

    init(generation: Int, session: HeadCaptureSession, control: DispatchQueue) {
        self.generation = generation
        self.session = session
        self.control = control
    }

    private var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    private func report(_ s: State) { onState?(generation, s) }

    func start() {
        control.async { [self] in
            guard !isCancelled else { return }                    // stopped before it began: the stop reports
            report(.starting)
            do {
                let format = try session.configure(delegate: self, queue: queue)
                guard !isCancelled else { session.teardown(); return }
                session.startRunning()
                guard session.isRunning else {
                    session.teardown()
                    report(.failed("the camera did not start"))
                    return
                }
                lock.lock(); active = !cancelled; current.format = format; lock.unlock()
                report(.running(format: format))
            } catch {
                session.teardown()
                report(.failed(error.localizedDescription))
            }
        }
    }

    func stop() {
        lock.lock(); cancelled = true; active = false; filter = HeadFilter(); lock.unlock()
        control.async { [self] in
            session.stopRunning()
            session.teardown()
            report(.stopped)
        }
    }

    /// Where the output goes without a face: in front of the view at the nominal distance (camera space).
    func setRest(_ p: SIMD3<Double>) { lock.lock(); rest = p; lock.unlock() }

    func eye(at hostTime: Double) -> SIMD3<Double>? {
        lock.lock(); defer { lock.unlock() }
        return filter.eye(at: hostTime, rest: rest)
    }

    var stats: Stats {
        lock.lock(); defer { lock.unlock() }
        var s = current
        s.newestAgeMs = filter.newest.map { (hostNow() - $0) * 1000 }
        return s
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        lock.lock(); let on = active; lock.unlock()
        guard on, let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds   // host clock on macOS capture
        let t = pts.isFinite ? pts : hostNow()
        let w = Double(CVPixelBufferGetWidth(pb)), h = Double(CVPixelBufferGetHeight(pb))
        let t0 = hostNow()
        let handler = VNImageRequestHandler(cvPixelBuffer: pb, orientation: .up, options: [:])
        try? handler.perform([request])
        let ms = (hostNow() - t0) * 1000
        visionMean += (ms - visionMean) * (frames == 0 ? 1 : 0.1)
        frames += 1
        let found = request.results ?? []
        if let pick = follower.pick(found.map(\.boundingBox), at: t), let p = Self.head(found[pick.index], width: w, height: h) {
            faces += 1
            lock.lock(); if active { filter.add(p, at: t, rest: rest, newFace: pick.newFace) }; lock.unlock()
        }
        let now = hostNow()
        if windowStart == 0 { windowStart = t0 }
        if now - windowStart >= 1 {
            let span = now - windowStart
            lock.lock()
            current.cameraFPS = Double(frames) / span
            current.faceFraction = frames > 0 ? Double(faces) / Double(frames) : 0
            current.visionMs = visionMean
            lock.unlock()
            frames = 0; faces = 0; windowStart = now
        }
    }

    /// Head position (midpoint between the pupils) in camera space from one face, or nil without eyes.
    /// Pinhole camera with the default field of view; depth from the assumed interpupillary distance, corrected for
    /// head yaw (a turned head shows a shorter pupil distance).
    static func head(_ face: VNFaceObservation, width w: Double, height h: Double) -> SIMD3<Double>? {
        guard let lm = face.landmarks else { return nil }
        let size = CGSize(width: w, height: h)
        func centre(_ r: VNFaceLandmarkRegion2D?) -> CGPoint? {
            guard let r, r.pointCount > 0 else { return nil }
            let ps = r.pointsInImage(imageSize: size)
            return CGPoint(x: ps.map(\.x).reduce(0, +) / CGFloat(ps.count), y: ps.map(\.y).reduce(0, +) / CGFloat(ps.count))
        }
        guard let a = centre(lm.leftPupil) ?? centre(lm.leftEye), let b = centre(lm.rightPupil) ?? centre(lm.rightEye) else { return nil }
        let fpx = (w / 2) / tan(defaultHorizontalFOV * .pi / 360)
        var ipdPx = hypot(Double(a.x - b.x), Double(a.y - b.y))
        if let yaw = face.yaw?.doubleValue { ipdPx /= max(cos(yaw), 0.5) }
        guard ipdPx > 4 else { return nil }
        let z = fpx * assumedIPD / ipdPx
        // Vision's image points have the origin at the bottom left, y up. The camera faces the viewer: the viewer's
        // right is the image's left.
        let mx = Double(a.x + b.x) / 2, my = Double(a.y + b.y) / 2
        return SIMD3(-(mx - w / 2) / fpx * z, (my - h / 2) / fpx * z, z)
    }
}
