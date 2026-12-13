import ACTracking
import ACTrackingCore
import ACWire
import AVFoundation
import CoreML
import Foundation
import Observation
import os

/// The app's one serial queue for everything done to a capture session: the hand source's and the head camera's
/// (`Head/`). Both use the same physical camera, so what one does to it is ordered against what the other does
/// (review 07: each on its own queue, a stop of one could act in the middle of a start of the other).
enum CameraSessions {
    static let queue = DispatchQueue(label: "lab.camera.sessions", qos: .userInitiated)
}

/// The Mac's own camera, tracked on the Mac with `HandTracker`. The picture is mirrored for display and the
/// landmarks are mirrored to match (x -> 1 - x, handedness swapped), so the hand moves like in a mirror.
/// UNTESTED with a real person in front of it (needs the camera permission prompt answered by a human).
@MainActor @Observable final class CameraSource: HandSource {
    let kind = SourceKind.camera
    private(set) var status = "Camera off"
    private(set) var isActive = false
    private(set) var failed = false
    @ObservationIgnored let session = AVCaptureSession()
    @ObservationIgnored private var worker: CameraWorker?
    /// Everything done to the capture session (configure, start, stop) runs on this one queue, in the order it
    /// was asked for, so a stop asked for after a start always acts after it (review 06, finding 1: on two
    /// independent queues the stop could look first, see nothing running and return, and the start then
    /// turned the camera on with the source switched off). It is the queue the head camera uses too.
    @ObservationIgnored private let sessionQueue = CameraSessions.queue
    /// Counts starts and stops. A start that is no longer the latest request does not turn the camera on,
    /// whatever it was waiting for (the permission dialog, the models).
    @ObservationIgnored private let request = OSAllocatedUnfairLock(initialState: 0)
    /// True from the moment a start has written the device's format until the stop that follows (written on
    /// the session queue only). The head camera shares the device and is told about exactly that interval:
    /// "in use" when the format has been written, whether or not the session then starts (review 09, finding
    /// 8: a start cancelled or failed after the write had changed the format under the head session and told
    /// nobody), and "let go" by the stop after it. An input left in the session by a start that never got as
    /// far as the format is not a device that was touched (review 08, finding 11).
    @ObservationIgnored private let ran = OSAllocatedUnfairLock(initialState: false)

    func start(pipeline: HandPipeline) {
        isActive = true
        failed = false
        let mine = request.withLock { $0 += 1; return $0 }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            configure(pipeline, request: mine)
        case .notDetermined:
            status = "Asking for camera permission…"
            AVCaptureDevice.requestAccess(for: .video) { [weak self] ok in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.isActive, self.request.withLock({ $0 }) == mine else { return }
                    if ok { self.configure(pipeline, request: mine) } else { self.fail("Camera permission denied. Allow it in System Settings › Privacy & Security › Camera.") }
                }
            }
        default:
            fail("Camera permission denied. Allow it in System Settings › Privacy & Security › Camera.")
        }
    }

    func stop() {
        isActive = false
        let mine = request.withLock { $0 += 1; return $0 }
        let s = session
        worker?.stop()
        worker = nil
        let request = self.request, ran = self.ran
        // not "off" until it is: the session is stopped on its queue, behind whatever was asked of it before
        status = "Turning the camera off…"
        sessionQueue.async { [weak self] in
            let wasRunning = ran.withLock { let was = $0; $0 = false; return was }
            if s.isRunning { s.stopRunning() }
            // the camera is let go of, not only paused
            s.beginConfiguration()
            for i in s.inputs { s.removeInput(i) }
            for o in s.outputs {
                (o as? AVCaptureVideoDataOutput)?.setSampleBufferDelegate(nil, queue: nil)
                s.removeOutput(o)
            }
            s.commitConfiguration()
            // the head camera, if it is on, takes the device back in its own format (ordered right after this)
            if wasRunning { HeadCoupling.shared.handCameraChanged(inUse: false) }
            DispatchQueue.main.async { [weak self] in
                // a start (or a failure reported) since then has its own words
                if let self, request.withLock({ $0 }) == mine, !self.failed { self.status = "Camera off" }
            }
        }
    }

    /// A start that fails, at whatever point, ends the way every use of the camera ends: through `stop`, which
    /// voids the request, takes the session down and, if this start got as far as writing the device's
    /// format, tells the head camera that the device is its own again. Then it says why. (Review 10, finding
    /// 16: the early failures, a permission refused, no camera, no models, only set the words, and left the
    /// source "active" with nothing started.)
    private func fail(_ s: String) {
        if isActive { stop() }
        failed = true
        status = s
    }

    /// The hand camera has written the device's format and not let it go (see `ran`): the device is shared.
    /// That, and not which source is selected, is what the head camera goes by before any hook has told it:
    /// a selected source that failed, or has not started, holds nothing.
    var holdsDevice: Bool { ran.withLock { $0 } }

    private func configure(_ pipeline: HandPipeline, request mine: Int) {
        let discovery = AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
                                                         mediaType: .video, position: .unspecified)
        guard let device = discovery.devices.first(where: { $0.deviceType == .builtInWideAngleCamera }) ?? discovery.devices.first else {
            fail("No camera found on this Mac.")
            return
        }
        guard let models = RepoLocator.models,
              FileManager.default.fileExists(atPath: models.appendingPathComponent("det_fp16_b1.mlpackage").path) else {
            fail("Hand models not found (models/coreml in the repository). Pass --repo <dir> or set AIRCONTROL_REPO.")
            return
        }
        status = "Loading hand models…"
        let session = self.session
        let worker = CameraWorker(pipeline: pipeline, models: HandModelURLs(
            detector: models.appendingPathComponent("det_fp16_b1.mlpackage"),
            landmark: models.appendingPathComponent("lm_fp16_b1.mlpackage"),
            landmarkBatch2: models.appendingPathComponent("lm_fp16_b2.mlpackage")))
        self.worker = worker
        let request = self.request, ran = self.ran
        worker.onStatus = { [weak self] s in
            DispatchQueue.main.async { [weak self] in if let self, self.isActive, request.withLock({ $0 }) == mine { self.status = s } }
        }
        // the networks could not be loaded: a camera that is on and tracks nothing is switched off, and says why
        worker.onFailure = { [weak self] text in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isActive, request.withLock({ $0 }) == mine else { return }
                self.fail(text)
            }
        }
        sessionQueue.async { [weak self] in
            // switched off (or off and on again) while this was waiting its turn: that request is not served
            guard request.withLock({ $0 }) == mine else { return }
            do {
                session.beginConfiguration()
                session.sessionPreset = .high
                for i in session.inputs { session.removeInput(i) }
                for o in session.outputs { session.removeOutput(o) }
                let input = try AVCaptureDeviceInput(device: device)
                guard session.canAddInput(input) else { throw CameraError.cannotAdd }
                session.addInput(input)
                let out = AVCaptureVideoDataOutput()
                out.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
                out.alwaysDiscardsLateVideoFrames = true      // latest frame wins
                out.setSampleBufferDelegate(worker, queue: worker.queue)
                guard session.canAddOutput(out) else { throw CameraError.cannotAdd }
                session.addOutput(out)
                // best frame rate the active format allows, at 720p or 1080p
                try device.lockForConfiguration()
                let candidates = device.formats.filter {
                    let d = CMVideoFormatDescriptionGetDimensions($0.formatDescription)
                    return (d.width == 1280 && d.height == 720) || (d.width == 1920 && d.height == 1080)
                }
                if let best = candidates.max(by: {
                    ($0.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0, CMVideoFormatDescriptionGetDimensions($0.formatDescription).width)
                        < ($1.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0, CMVideoFormatDescriptionGetDimensions($1.formatDescription).width)
                }), let range = best.videoSupportedFrameRateRanges.max(by: { $0.maxFrameRate < $1.maxFrameRate }) {
                    device.activeFormat = best
                    device.activeVideoMinFrameDuration = range.minFrameDuration
                    // the device is no longer in the format the head session set: it is told now, not when (and
                    // if) the session starts
                    ran.withLock { $0 = true }
                    HeadCoupling.shared.handCameraChanged(inUse: true)
                }
                device.unlockForConfiguration()
                session.commitConfiguration()
                worker.loadModels()
                // the last look before the camera comes on; a stop asked for after it runs on this queue after
                // this block, finds the session running and stops it
                guard request.withLock({ $0 }) == mine else { return }
                session.startRunning()
                guard session.isRunning else {
                    // the models may finish loading and say "Camera running" over a camera that is not:
                    // the source is switched off (which also silences this request's status) and says why
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.isActive, request.withLock({ $0 }) == mine else { return }
                        self.fail("The camera did not start.")
                    }
                    return
                }
                // (a device left in its own format was not touched until now: the session uses it from here)
                if !ran.withLock({ let was = $0; $0 = true; return was }) { HeadCoupling.shared.handCameraChanged(inUse: true) }
            } catch {
                session.commitConfiguration()
                let text = "Camera error: \(error.localizedDescription)"
                DispatchQueue.main.async { [weak self] in
                    // switched off as well: the stop is what gives the device back to the head camera if this
                    // start got as far as writing its format
                    guard let self, self.isActive, request.withLock({ $0 }) == mine else { return }
                    self.fail(text)
                }
            }
        }
    }
}

enum CameraError: LocalizedError {
    case cannotAdd
    var errorDescription: String? { "the capture session refused the camera" }
}

/// Runs on its own serial queue: frames arrive there, the tracker is confined there.
final class CameraWorker: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "lab.camera.tracker", qos: .userInteractive)
    private weak var pipeline: HandPipeline?
    /// The pipeline's source token when this worker started: its packets are dropped once another source has taken over.
    private let epoch: Int
    private let models: HandModelURLs
    private var tracker: HandTracker?
    private var seq: UInt32 = 0
    private var stopped = false
    private var frames = 0
    private var lastReport = 0.0
    var onStatus: ((String) -> Void)?
    var onFailure: ((String) -> Void)?

    init(pipeline: HandPipeline, models: HandModelURLs) {
        self.pipeline = pipeline
        self.epoch = pipeline.epoch
        self.models = models
    }

    func stop() { queue.async { self.stopped = true; self.tracker = nil } }

    /// Compiles and loads the networks on the tracker queue (several seconds the first time).
    func loadModels() {
        queue.async { [self] in
            do {
                let t = try autoreleasepool {
                    try HandTracker(models: models, computeUnits: .all, imageWidth: 1280, imageHeight: 720)
                }
                // the first prediction of each network is slow (it is where the system finishes preparing it):
                // pay for it here, not on the first frames with a hand in them
                onStatus?("Warming up the hand models…")
                autoreleasepool { try? t.warmUp() }
                tracker = t
                onStatus?("Camera running")
            } catch {
                onFailure?("Could not load hand models: \(error.localizedDescription)")
            }
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard !stopped, let tracker, let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let callbackNs = wireNowNs()
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
        let captureNs = pts.isFinite ? UInt64(max(0, pts) * 1e9) : callbackNs
        let callbackHost = hostNow()
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb), bpr = CVPixelBufferGetBytesPerRow(pb)
        let summary: FrameSummary
        do {
            summary = try autoreleasepool {
                try tracker.process(.bgra8(base: base.assumingMemoryBound(to: UInt8.self), width: w, height: h, bytesPerRow: bpr))
            }
        } catch {
            onStatus?("Tracking error: \(error.localizedDescription)")
            return
        }
        seq &+= 1
        let deliveryUs = pts.isFinite ? UInt16(clamping: Int(max(0, callbackHost - pts) * 1e6)) : 0
        var p = tracker.packet(seq: seq, captureTimeNs: captureNs, sendTimeNs: wireNowNs(), ranDetector: summary.ranDetector,
                               deliveryMicros: deliveryUs, processMicros: UInt16(clamping: Int((wireNowNs() &- callbackNs) / 1000)))
        p.hand0 = Self.mirrored(p.hand0)
        p.hand1 = Self.mirrored(p.hand1)
        let age = pts.isFinite ? (hostNow() - pts) * 1000 : nil
        pipeline?.ingest(p, time: pts.isFinite ? pts : callbackHost, ageMs: age, epoch: epoch)
        frames += 1
        if callbackHost - lastReport > 2 {
            onStatus?(String(format: "Camera %dx%d · %.0f fps tracked", w, h, Double(frames) / max(callbackHost - lastReport, 0.001)))
            frames = 0; lastReport = callbackHost
        }
    }

    /// Mirror image: x -> 1 - x; a mirrored right hand looks like a left hand.
    static func mirrored(_ h: WireHand) -> WireHand {
        var lm = h.landmarks
        for i in 0..<21 { lm[3 * i] = 1 - lm[3 * i] }
        return WireHand(presence: h.presence, handednessRaw: 1 - h.handednessRaw, landmarks: lm)
    }
}
