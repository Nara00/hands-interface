import ACTracking
import ACTrackingCore
import ACWire
import AVFoundation
import CoreImage
import CoreML
import ImageIO
import UIKit

/// Live hand tracking on the phone, streamed to the Mac.
///
/// spec: comma-separated key=value, e.g.  stream:seconds=60,torch=0.3
/// keys: seconds (0 = until the app is terminated; default 0), host + port (skip Bonjour and send to this
///       name or address; port defaults to 47470), units (ne | cpu | all | gpu; default ne), hands (1 | 2;
///       default 2), wi (work-interval deadline in ms for the inference thread; default 0.5, 0 = none),
///       preview (JPEG previews per second; default 15, 0 = off), preview_w (default 320), preview_q
///       (JPEG quality, default 0.5), torch (0..1), ev (exposure bias, stops), fill / search (detector
///       policy intervals; default MediaPipe's: every frame), det / lm / lm2 (compiled model names in the
///       bundle; defaults det_fp16_b1, lm_fp16_b1, lm_fp16_b2), type / w / h / fps / binned (camera; default
///       the recording probe's working mode: ultrawide, 1920x1080, 240 fps, binned), permission_wait_s.
///
/// Pipeline (threads):
///   capture queue   — stamps the frame (presentation time -> wire clock), posts the pixel buffer into a
///                     one-slot newest-frame mailbox (an untaken older frame is released and counted as
///                     dropped), and now and then hands the same buffer to the preview queue.
///   inference thread — real-time policy + optional work-interval deadline (as `capture:...,thread=1`):
///                     takes the newest frame, locks the buffer read-only, crops straight from the NV12
///                     planes, runs the tracker, encodes the packet into a preallocated buffer and sends it.
///                     Each iteration runs inside an autoreleasepool.
///   preview queue   — Core Image downscale + JPEG of the same buffer, sent if it fits 32 kB.
///   link queue      — `SensorLink` (Sources/acwire-send/SensorLink.swift in the package): Bonjour or
///                     host:port, reconnects, answers the host's time-probe pings with wireNowNs() stamps.
///   probe thread    — one JSON line per second (`ACPROBE_STREAM {...}`) and the final summary.
///
/// Clocks: packets carry times on `wireNowNs()` (CLOCK_MONOTONIC_RAW). The camera's presentation time is
/// on the host-time clock (mach_absolute_time), converted with CMClockConvertHostTimeToSystemUnits. The two
/// clocks tick at the same rate and differ by a constant while the device is awake (CLOCK_MONOTONIC_RAW
/// also counts time asleep), so the offset is measured once at start (tightest of a few bracketing reads)
/// and re-measured every second by the capture queue; the drift is reported (expected: well under 10 us).
///
/// Never run on a phone yet (written while the phone was busy); see the stream section of probe.sh.
enum StreamProbe {
    static func run(spec: String) {
        var cfg: [String: String] = [:]
        for kv in spec.split(separator: ",") {
            let p = kv.split(separator: "=", maxSplits: 1).map(String.init)
            if p.count == 2 { cfg[p[0]] = p[1] }
        }
        let status = CaptureProbe.cameraPermission(waitSeconds: Double(cfg["permission_wait_s"] ?? "") ?? 120)
        guard status == .authorized else {
            Report.emit("stream", ["error": "camera permission not granted (status \(status.rawValue))", "spec": spec])
            return
        }
        StreamRunner(cfg: cfg, spec: spec).run()
    }
}

// MARK: - clocks

enum StreamClock {
    static let timebase: mach_timebase_info_data_t = { var tb = mach_timebase_info_data_t(); mach_timebase_info(&tb); return tb }()

    @inline(__always) static func machToNs(_ t: UInt64) -> UInt64 {
        t / UInt64(timebase.denom) * UInt64(timebase.numer) + (t % UInt64(timebase.denom)) * UInt64(timebase.numer) / UInt64(timebase.denom)
    }

    /// wireNowNs() - machToNs(mach_absolute_time()), from the tightest of a few bracketing reads.
    static func hostToWireOffset() -> (offsetNs: Int64, bracketNs: UInt64) {
        var best: (Int64, UInt64) = (0, .max)
        for _ in 0..<7 {
            let a = wireNowNs()
            let m = mach_absolute_time()
            let b = wireNowNs()
            if b - a < best.1 { best = (Int64(bitPattern: a / 2 + b / 2) - Int64(machToNs(m)), b - a) }
        }
        return best
    }
}

// MARK: - statistics

/// Latency histogram with 10 us bins up to 200 ms: constant memory for runs of any length.
struct LatencyHistogram {
    static let binUs = 10.0
    static let bins = 20_000
    private var counts = [UInt32](repeating: 0, count: bins + 1)
    private(set) var n = 0
    private var sum = 0.0
    private var maxMs = 0.0

    mutating func add(_ ms: Double) {
        let i = min(Self.bins, max(0, Int(ms * 1000 / Self.binUs)))
        counts[i] &+= 1; n += 1; sum += ms; maxMs = max(maxMs, ms)
    }

    func percentile(_ p: Double) -> Double {
        guard n > 0 else { return 0 }
        let target = Int((p * Double(n)).rounded(.up))
        var acc = 0
        for (i, c) in counts.enumerated() {
            acc += Int(c)
            if acc >= max(target, 1) { return (Double(i) + 0.5) * Self.binUs / 1000 }
        }
        return maxMs
    }

    var summary: [String: Any] {
        guard n > 0 else { return ["n": 0] }
        return ["n": n, "mean": sum / Double(n), "p50": percentile(0.5), "p90": percentile(0.9), "p99": percentile(0.99),
                "p999": percentile(0.999), "max": maxMs, "resolution_ms": Self.binUs / 1000]
    }
}

/// What the inference thread records per frame (plain values: copying it allocates nothing).
struct StreamFrameRecord {
    var deliveryMs: Float = 0       // presentation time -> capture callback
    var waitMs: Float = 0           // capture callback -> inference thread starts on the frame
    var cropMs: Float = 0
    var inferMs: Float = 0
    var totalMs: Float = 0          // capture callback -> packet handed to the socket
    var ageMs: Float = 0            // presentation time -> packet handed to the socket
    var sendCallUs: Float = 0       // cost of SensorLink.sendHand (Data + NWConnection.send)
    var hands: UInt8 = 0
    var ranDetector = false
    var sent = false
}

// MARK: - runner

final class StreamRunner: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    private let cfg: [String: String]
    private let spec: String
    private let session = AVCaptureSession()
    private let captureQueue = DispatchQueue(label: "acprobe.stream.capture", qos: .userInteractive)
    private let previewQueue = DispatchQueue(label: "acprobe.stream.preview", qos: .utility)
    private let hostClock = CMClockGetHostTimeClock()
    private var syncClock: CMClock?
    private var device: AVCaptureDevice!
    private var torchDevice: AVCaptureDevice?
    private var torchInfo: [String: Any] = [:]
    private var tracker: HandTracker!
    private var link: SensorLink!

    // One lock for everything shared between the capture queue, the inference thread, the preview queue
    // and the probe thread. Held only for a few loads and stores.
    private let lock: UnsafeMutablePointer<os_unfair_lock> = {
        let p = UnsafeMutablePointer<os_unfair_lock>.allocate(capacity: 1); p.initialize(to: os_unfair_lock()); return p
    }()
    @inline(__always) private func locked<T>(_ f: () -> T) -> T { os_unfair_lock_lock(lock); defer { os_unfair_lock_unlock(lock) }; return f() }

    // Mailbox (guarded by `lock`).
    private struct Pending {
        var buffer: CVPixelBuffer?
        var captureNs: UInt64 = 0
        var callbackNs: UInt64 = 0
        var matrix: YCbCrMatrix = .bt709
    }
    private var mailbox = Pending()
    private let mailboxSignal = DispatchSemaphore(value: 0)
    // Counters (guarded by `lock`).
    private var framesDelivered = 0
    private var framesDroppedInMailbox = 0
    private var framesDroppedByCamera: [String: Int] = [:]
    private var framesProcessed = 0
    private var trackerFailures = 0
    private var firstTrackerError: String?
    private var connectedBeforeStop: Bool?
    private var unsupportedFrames = 0
    private var previewsSent = 0
    private var previewsTooBig = 0
    private var previewsSkippedBusy = 0
    private var previewBusy = false
    private var previewBytesTotal = 0
    private var previewBytesMax = 0
    private var clockOffsetNs: Int64 = 0
    private var clockOffsetMin: Int64 = .max
    private var clockOffsetMax: Int64 = .min
    private let recordCapacity = 4096
    private let records: UnsafeMutablePointer<StreamFrameRecord>
    private var recordCount = 0
    private var recordsOverflowed = 0

    // Capture-queue confined.
    private var frameMatrix: YCbCrMatrix?
    private var frameInfo: [String: Any] = [:]
    private var nextPreviewNs: UInt64 = 0
    private var framesSinceOffset = 0

    // Inference thread.
    private var running = false
    private let inferenceDone = DispatchSemaphore(value: 0)
    private var workgroupJoin: Int32 = -1
    private var realtimePolicy = false

    // Probe thread: whole-run statistics.
    private var hDelivery = LatencyHistogram(), hWait = LatencyHistogram(), hCrop = LatencyHistogram()
    private var hInfer = LatencyHistogram(), hTotal = LatencyHistogram(), hAge = LatencyHistogram(), hSend = LatencyHistogram()
    private var handFrames = [0, 0, 0]
    private var detectorFrames = 0
    private var seconds: [[String: Any]] = []
    private var thermal: [[String: Any]] = []
    private var linkEvents: [String] = []

    init(cfg: [String: String], spec: String) {
        self.cfg = cfg
        self.spec = spec
        records = .allocate(capacity: recordCapacity)
        records.initialize(repeating: StreamFrameRecord(), count: recordCapacity)
    }

    deinit {
        records.deallocate()
        lock.deinitialize(count: 1); lock.deallocate()
    }

    private func error(_ s: String, _ extra: [String: Any] = [:]) {
        var r = extra
        r["error"] = s; r["spec"] = spec
        Report.emit("stream", r)
    }

    // MARK: run

    func run() {
        let fps = Double(cfg["fps"] ?? "240") ?? 240
        let duration = Double(cfg["seconds"] ?? "0") ?? 0
        var camCfg = cfg
        camCfg["w"] = cfg["w"] ?? "1920"; camCfg["h"] = cfg["h"] ?? "1080"; camCfg["binned"] = cfg["binned"] ?? "1"
        guard let d = CaptureRunner.pickDevice(type: cfg["type"] ?? "ultrawide") else { return error("no such camera") }
        device = d
        guard let format = CaptureRunner.pickFormat(d, cfg: camCfg, fps: fps) else {
            return error("no format matches the request on \(d.localizedName)")
        }

        // Tracker first: a model that fails to load should end the run before the camera starts.
        let units: MLComputeUnits
        switch cfg["units"] ?? "ne" {
        case "cpu": units = .cpuOnly
        case "all": units = .all
        case "gpu": units = .cpuAndGPU
        default: units = .cpuAndNeuralEngine
        }
        let maxHands = max(1, min(2, Int(cfg["hands"] ?? "2") ?? 2))
        let urls = CoreMLBench.modelURLs()
        func model(_ key: String, _ def: String) -> URL? {
            let name = cfg[key] ?? def
            return urls.first { $0.deletingPathExtension().lastPathComponent == name }
        }
        guard let det = model("det", "det_fp16_b1"), let lm = model("lm", "lm_fp16_b1") else {
            return error("models not in the bundle", ["available": urls.map { $0.lastPathComponent }])
        }
        let lm2 = maxHands >= 2 ? model("lm2", "lm_fp16_b2") : nil
        var policy = DetectorPolicy.mediaPipe
        if cfg["fill"] != nil || cfg["search"] != nil {
            guard let p = DetectorPolicy(fillInterval: Int(cfg["fill"] ?? "1") ?? 1, searchInterval: Int(cfg["search"] ?? "1") ?? 1) else {
                return error("invalid detector policy")
            }
            policy = p
        }
        let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        let loadStart = wireNowNs()
        do {
            tracker = try HandTracker(models: HandModelURLs(detector: det, landmark: lm, landmarkBatch2: lm2), computeUnits: units,
                                      imageWidth: Int(dims.width), imageHeight: Int(dims.height), maxHands: maxHands, policy: policy)
        } catch {
            return self.error("tracker failed to load: \(error)")
        }
        let loadMs = Double(wireNowNs() - loadStart) / 1e6
        let warmMs = warmUp(width: Int(dims.width), height: Int(dims.height))

        do {
            session.beginConfiguration()
            session.sessionPreset = .inputPriority
            session.automaticallyConfiguresCaptureDeviceForWideColor = false
            let input = try AVCaptureDeviceInput(device: d)
            guard session.canAddInput(input) else { throw NSError(domain: "acprobe", code: 2) }
            session.addInput(input)
            let out = AVCaptureVideoDataOutput()
            out.alwaysDiscardsLateVideoFrames = true
            // Full-range 8-bit NV12: what the cropper reads directly (pickFormat prefers a 420f format too).
            if out.availableVideoPixelFormatTypes.contains(kCVPixelFormatType_420YpCbCr8BiPlanarFullRange) {
                out.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
            }
            out.setSampleBufferDelegate(self, queue: captureQueue)
            guard session.canAddOutput(out) else { throw NSError(domain: "acprobe", code: 3) }
            session.addOutput(out)
            if let c = out.connection(with: .video), c.isVideoStabilizationSupported { c.preferredVideoStabilizationMode = .off }
            try d.lockForConfiguration()
            d.activeFormat = format
            let dur = CMTime(value: 1, timescale: CMTimeScale(fps.rounded()))
            d.activeVideoMinFrameDuration = dur
            d.activeVideoMaxFrameDuration = dur
            if let s = cfg["ev"], let ev = Float(s) {
                d.setExposureTargetBias(max(d.minExposureTargetBias, min(d.maxExposureTargetBias, ev)), completionHandler: nil)
            }
            d.unlockForConfiguration()
            session.commitConfiguration()
        } catch {
            return self.error("configuration failed: \(error)")
        }
        syncClock = session.synchronizationClock

        let offset0 = StreamClock.hostToWireOffset()
        locked { clockOffsetNs = offset0.offsetNs; clockOffsetMin = offset0.offsetNs; clockOffsetMax = offset0.offsetNs }

        let target: SensorLink.Target
        if let h = cfg["host"] {
            target = .hostPort(h, UInt16(cfg["port"] ?? "") ?? WireService.defaultPort)
        } else {
            target = .bonjour(type: WireService.type)
        }
        link = SensorLink(target: target)
        link.onEvent = { [weak self] e in
            Report.note("link: \(e)")
            guard let self else { return }
            self.locked { if self.linkEvents.count < 200 { self.linkEvents.append(String(format: "%.3f ", Double(wireNowNs()) / 1e9) + e) } }
        }
        link.start()

        DispatchQueue.main.sync {
            UIApplication.shared.isIdleTimerDisabled = true      // keep the screen (and the app) awake
            UIDevice.current.isBatteryMonitoringEnabled = true
        }
        let batteryStart = UIDevice.current.batteryLevel
        Report.note("stream \(d.localizedName) \(dims.width)x\(dims.height)@\(fps) -> \(target) for \(duration > 0 ? "\(duration) s" : "ever")")
        startInferenceThread(fps: fps)
        session.startRunning()
        if let s = cfg["torch"], let level = Float(s), level > 0 { (torchDevice, torchInfo) = CaptureRunner.torchOn(d, level: level) }

        let start = wireNowNs()
        var nextTick = start + 1_000_000_000
        var lastLive = start
        while duration <= 0 || Double(wireNowNs() - start) / 1e9 < duration {
            let now = wireNowNs()
            if now < nextTick { Thread.sleep(forTimeInterval: Double(nextTick - now) / 1e9); continue }
            nextTick += 1_000_000_000
            tick(elapsed: Double(wireNowNs() - start) / 1e9)
            if duration <= 0, wireNowNs() - lastLive > 10_000_000_000 {
                // An endless run is ended by killing the app: keep a current summary on disk.
                lastLive = wireNowNs()
                writeLive(summary(format: format, fps: fps, loadMs: loadMs, warmMs: warmMs, batteryStart: batteryStart, offset0: offset0))
            }
        }

        if let c = torchDevice { CaptureRunner.torchOff(c, info: &torchInfo) }
        session.stopRunning()
        captureQueue.sync {}
        stopInferenceThread()
        previewQueue.sync {}
        tick(elapsed: Double(wireNowNs() - start) / 1e9)
        connectedBeforeStop = link.snapshot.connected       // `stop()` clears it: read it first
        link.stop()
        Report.emit("stream", summary(format: format, fps: fps, loadMs: loadMs, warmMs: warmMs, batteryStart: batteryStart, offset0: offset0))
    }

    /// A few tracker calls on a synthetic grey NV12 frame so model compilation and first-call costs are
    /// paid before the camera starts. A hand-less frame only exercises the detector, so the landmark
    /// networks (one hand, and the batch of two) are run once explicitly first: otherwise the first hand
    /// to appear would pay for loading them.
    private func warmUp(width: Int, height: Int) -> Double {
        let y = [UInt8](repeating: 100, count: width * height), c = [UInt8](repeating: 128, count: width * height / 2)
        let t = wireNowNs()
        autoreleasepool { try? tracker.warmUp() }
        y.withUnsafeBufferPointer { yp in
            c.withUnsafeBufferPointer { cp in
                let src = PixelSource.nv12(y: yp.baseAddress!, yBytesPerRow: width, cbcr: cp.baseAddress!, cbcrBytesPerRow: width,
                                           width: width, height: height, fullRange: true, matrix: .bt709)
                for _ in 0..<30 { autoreleasepool { _ = try? tracker.process(src) } }
            }
        }
        tracker.reset()
        return Double(wireNowNs() - t) / 1e6
    }

    // MARK: capture queue

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let callbackNs = wireNowNs()
        guard let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        var pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        if let sc = syncClock { pts = CMSyncConvertTime(pts, from: sc, to: hostClock) }
        let ptsMach = CMClockConvertHostTimeToSystemUnits(pts)

        // Re-measure the host-clock -> wire-clock offset about once a second, here, so no other thread
        // writes it while frames are being stamped.
        framesSinceOffset += 1
        var newOffset: Int64?
        if framesSinceOffset >= 240 { framesSinceOffset = 0; newOffset = StreamClock.hostToWireOffset().offsetNs }

        if frameMatrix == nil { frameMatrix = describe(pb) }
        var previewDue = false
        let previewFps = Double(cfg["preview"] ?? "15") ?? 15
        if previewFps > 0, callbackNs >= nextPreviewNs {
            nextPreviewNs = callbackNs + UInt64(1e9 / previewFps)
            previewDue = true
        }

        os_unfair_lock_lock(lock)
        if let o = newOffset {
            clockOffsetNs = o; clockOffsetMin = min(clockOffsetMin, o); clockOffsetMax = max(clockOffsetMax, o)
        }
        let captureNs = UInt64(bitPattern: Int64(StreamClock.machToNs(ptsMach)) &+ clockOffsetNs)
        let replaced = mailbox.buffer          // released after the lock, by the end of this scope
        if replaced != nil { framesDroppedInMailbox += 1 }
        mailbox = Pending(buffer: pb, captureNs: captureNs, callbackNs: callbackNs, matrix: frameMatrix ?? .bt709)
        framesDelivered += 1
        if previewDue {
            if previewBusy { previewsSkippedBusy += 1; previewDue = false } else { previewBusy = true }
        }
        os_unfair_lock_unlock(lock)
        mailboxSignal.signal()
        withExtendedLifetime(replaced) {}      // the untaken older frame goes back to the camera's pool here

        if previewDue {
            previewQueue.async { [self] in
                autoreleasepool { sendPreview(pb, captureNs: captureNs) }
                locked { previewBusy = false }
            }
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didDrop sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        var reason = "unknown"
        if let r = CMGetAttachment(sampleBuffer, key: kCMSampleBufferAttachmentKey_DroppedFrameReason, attachmentModeOut: nil) as? String { reason = r }
        locked { framesDroppedByCamera[reason, default: 0] += 1 }
    }

    /// First frame only: pixel format, range, matrix and chroma siting as the buffer declares them.
    private func describe(_ pb: CVPixelBuffer) -> YCbCrMatrix {
        let fmt = CVPixelBufferGetPixelFormatType(pb)
        let m = CVBufferCopyAttachment(pb, kCVImageBufferYCbCrMatrixKey, nil) as? String
        let chroma = CVBufferCopyAttachment(pb, kCVImageBufferChromaLocationTopFieldKey, nil) as? String
        let transfer = CVBufferCopyAttachment(pb, kCVImageBufferTransferFunctionKey, nil) as? String
        let matrix: YCbCrMatrix = m == (kCVImageBufferYCbCrMatrix_ITU_R_601_4 as String) ? .bt601 : .bt709
        let info: [String: Any] = [
            "pixel_format": FormatProbe.fourcc(fmt), "full_range": fmt == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            "width": CVPixelBufferGetWidth(pb), "height": CVPixelBufferGetHeight(pb),
            "y_bytes_per_row": CVPixelBufferGetPlaneCount(pb) > 0 ? CVPixelBufferGetBytesPerRowOfPlane(pb, 0) : CVPixelBufferGetBytesPerRow(pb),
            "cbcr_bytes_per_row": CVPixelBufferGetPlaneCount(pb) > 1 ? CVPixelBufferGetBytesPerRowOfPlane(pb, 1) : 0,
            "matrix_attachment": m ?? "none (BT.709 assumed)", "matrix_used": matrix == .bt601 ? "BT.601" : "BT.709",
            "chroma_location_attachment": chroma ?? "none",
            "chroma_location_assumed_by_cropper": "Center (sample i at luma 2i + 0.5)",
            "transfer_function": transfer ?? "none",
        ]
        locked { frameInfo = info }
        return matrix
    }

    // MARK: preview queue

    private lazy var ciContext = CIContext(options: [.cacheIntermediates: false])

    private func sendPreview(_ pb: CVPixelBuffer, captureNs: UInt64) {
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        let outW = Double(cfg["preview_w"] ?? "320") ?? 320
        let scale = outW / Double(w)
        let image = CIImage(cvPixelBuffer: pb).applyingFilter("CILanczosScaleTransform",
                                                              parameters: [kCIInputScaleKey: scale, kCIInputAspectRatioKey: 1.0])
        let q = Double(cfg["preview_q"] ?? "0.5") ?? 0.5
        let opts = [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): q]
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let jpeg = ciContext.jpegRepresentation(of: image, colorSpace: cs, options: opts) else { return }
        // Must stay well inside one UDP datagram: 32 kB including the header, else this one is dropped.
        guard jpeg.count + PreviewPacket.headerBytes <= 32 * 1024 else { locked { previewsTooBig += 1 }; return }
        let seq: UInt32 = locked { UInt32(truncatingIfNeeded: previewsSent) }
        let packet = PreviewPacket(seq: seq, captureTimeNs: captureNs, width: Int((Double(w) * scale).rounded()),
                                   height: Int((Double(h) * scale).rounded()), jpeg: jpeg)
        if link.sendPreview(packet.encoded()) {
            locked { previewsSent += 1; previewBytesTotal += jpeg.count; previewBytesMax = max(previewBytesMax, jpeg.count) }
        }
    }

    // MARK: inference thread

    private func startInferenceThread(fps: Double) {
        let wiMs = Double(cfg["wi"] ?? "0.5") ?? 0.5
        running = true
        let t = Thread { [self] in
            pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0)
            let period = UInt64(1e9 / fps)
            realtimePolicy = CoreMLBench.setRealtime(periodNs: period, computationNs: period / 2, constraintNs: period)
            let tb = StreamClock.timebase
            let wiTicks = UInt64(wiMs * 1e6) * UInt64(tb.denom) / UInt64(tb.numer)
            var joined: Int32 = -1
            let wg = wiTicks > 0 ? acp_wi_create_and_join(&joined) : nil
            workgroupJoin = joined
            let packetBuffer = UnsafeMutableRawBufferPointer.allocate(byteCount: HandPacket.maxBytes, alignment: 8)
            var seq: UInt32 = 0
            while true {
                mailboxSignal.wait()
                if !running { break }
                autoreleasepool {
                    os_unfair_lock_lock(lock)
                    let f = mailbox
                    mailbox.buffer = nil
                    os_unfair_lock_unlock(lock)
                    guard let pb = f.buffer else { return }            // a stale signal: frame already taken
                    let startNs = wireNowNs()
                    if let wg, joined == 0 { let now = mach_absolute_time(); _ = acp_wi_start(wg, now, now + wiTicks) }
                    CVPixelBufferLockBaseAddress(pb, .readOnly)
                    var summary: FrameSummary?
                    var supported = true
                    if let src = Self.pixelSource(pb, matrix: f.matrix) {
                        do { summary = try tracker.process(src) } catch {
                            // the tracker has abandoned the frame and is ready for the next one
                            let text = "\(error)"
                            locked { if firstTrackerError == nil { firstTrackerError = text } }
                        }
                    } else {
                        supported = false
                    }
                    CVPixelBufferUnlockBaseAddress(pb, .readOnly)
                    if let wg, joined == 0 { _ = acp_wi_finish(wg) }
                    guard let s = summary else {
                        locked { if supported { trackerFailures += 1 } else { unsupportedFrames += 1 } }
                        return
                    }
                    var p = tracker.packet(seq: seq, captureTimeNs: f.captureNs, sendTimeNs: 0, ranDetector: s.ranDetector,
                                           deliveryMicros: UInt16(clamping: Int64(bitPattern: f.callbackNs &- f.captureNs) / 1000))
                    p.sendTimeNs = wireNowNs()
                    p.processMicros = UInt16(clamping: (p.sendTimeNs - f.callbackNs) / 1000)
                    let n = p.encode(into: packetBuffer)
                    let a = wireNowNs()
                    let sent = link.sendHand(UnsafeRawBufferPointer(rebasing: packetBuffer[0..<n]))
                    let b = wireNowNs()
                    seq &+= 1
                    let tm = tracker.timings
                    var r = StreamFrameRecord()
                    r.deliveryMs = Float(Double(Int64(bitPattern: f.callbackNs &- f.captureNs)) / 1e6)
                    r.waitMs = Float(Double(startNs - f.callbackNs) / 1e6)
                    r.cropMs = Float(tm.detectorCrop + tm.landmarkCrop)
                    r.inferMs = Float(tm.detectorInference + tm.landmarkInference)
                    r.totalMs = Float(Double(p.sendTimeNs - f.callbackNs) / 1e6)
                    r.ageMs = Float(Double(Int64(bitPattern: p.sendTimeNs &- f.captureNs)) / 1e6)
                    r.sendCallUs = Float(Double(b - a) / 1e3)
                    r.hands = UInt8(min(p.handCount, 2))
                    r.ranDetector = s.ranDetector
                    r.sent = sent
                    os_unfair_lock_lock(lock)
                    framesProcessed += 1
                    if recordCount < recordCapacity { records[recordCount] = r; recordCount += 1 } else { recordsOverflowed += 1 }
                    os_unfair_lock_unlock(lock)
                }
            }
            packetBuffer.deallocate()
            if let wg { acp_wi_leave(wg) }
            inferenceDone.signal()
        }
        t.stackSize = 1 << 20
        t.start()
    }

    private func stopInferenceThread() {
        guard running else { return }
        running = false
        mailboxSignal.signal()
        inferenceDone.wait()
        locked { mailbox.buffer = nil }
    }

    /// A borrowed view of a locked camera buffer: NV12 straight from its planes (no conversion), or BGRA.
    static func pixelSource(_ pb: CVPixelBuffer, matrix: YCbCrMatrix) -> PixelSource? {
        let fmt = CVPixelBufferGetPixelFormatType(pb)
        switch fmt {
        case kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange:
            guard CVPixelBufferGetPlaneCount(pb) == 2,
                  let y = CVPixelBufferGetBaseAddressOfPlane(pb, 0), let c = CVPixelBufferGetBaseAddressOfPlane(pb, 1) else { return nil }
            return .nv12(y: UnsafePointer(y.assumingMemoryBound(to: UInt8.self)), yBytesPerRow: CVPixelBufferGetBytesPerRowOfPlane(pb, 0),
                         cbcr: UnsafePointer(c.assumingMemoryBound(to: UInt8.self)), cbcrBytesPerRow: CVPixelBufferGetBytesPerRowOfPlane(pb, 1),
                         width: CVPixelBufferGetWidthOfPlane(pb, 0), height: CVPixelBufferGetHeightOfPlane(pb, 0),
                         fullRange: fmt == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, matrix: matrix)
        case kCVPixelFormatType_32BGRA:
            guard let b = CVPixelBufferGetBaseAddress(pb) else { return nil }
            return .bgra8(base: UnsafePointer(b.assumingMemoryBound(to: UInt8.self)), width: CVPixelBufferGetWidth(pb),
                          height: CVPixelBufferGetHeight(pb), bytesPerRow: CVPixelBufferGetBytesPerRow(pb))
        default:
            return nil
        }
    }

    // MARK: probe thread: once a second

    private var window = [StreamFrameRecord]()
    private var last = (delivered: 0, processed: 0, mailboxDrops: 0, packets: 0, notReady: 0, pings: 0, previews: 0)

    private func tick(elapsed: Double) {
        if window.capacity < recordCapacity { window.reserveCapacity(recordCapacity) }
        window.removeAll(keepingCapacity: true)
        os_unfair_lock_lock(lock)
        for i in 0..<recordCount { window.append(records[i]) }
        recordCount = 0
        let delivered = framesDelivered, processed = framesProcessed, mailboxDrops = framesDroppedInMailbox
        let previews = previewsSent, cameraDrops = framesDroppedByCamera.values.reduce(0, +)
        let offset = clockOffsetNs, offsetSpread = clockOffsetMax &- clockOffsetMin
        os_unfair_lock_unlock(lock)
        let link = self.link.snapshot

        var hands = [0, 0, 0], detector = 0
        for r in window {
            hDelivery.add(Double(r.deliveryMs)); hWait.add(Double(r.waitMs)); hCrop.add(Double(r.cropMs)); hInfer.add(Double(r.inferMs))
            hTotal.add(Double(r.totalMs)); hAge.add(Double(r.ageMs)); hSend.add(Double(r.sendCallUs))
            hands[Int(r.hands)] += 1
            if r.ranDetector { detector += 1 }
        }
        for i in 0..<3 { handFrames[i] += hands[i] }
        detectorFrames += detector
        func q(_ k: KeyPath<StreamFrameRecord, Float>) -> [String: Double] {
            let v = window.map { Double($0[keyPath: k]) }.sorted()
            guard !v.isEmpty else { return [:] }
            return ["p50": v[v.count / 2], "p99": v[min(v.count - 1, Int(Double(v.count) * 0.99))], "max": v[v.count - 1]]
        }
        let state = ProcessInfo.processInfo.thermalState
        let row: [String: Any] = [
            "t": (elapsed * 10).rounded() / 10, "frames": delivered - last.delivered, "processed": processed - last.processed,
            "packets_sent": link.handPackets - last.packets, "not_connected_drops": link.droppedNotReady - last.notReady,
            "hands": hands, "detector_frames": detector,
            "delivery_ms": q(\.deliveryMs), "wait_ms": q(\.waitMs), "crop_ms": q(\.cropMs), "inference_ms": q(\.inferMs),
            "callback_to_send_ms": q(\.totalMs), "capture_to_send_ms": q(\.ageMs), "send_call_us": q(\.sendCallUs),
            "mailbox_dropped": mailboxDrops - last.mailboxDrops, "camera_dropped_total": cameraDrops,
            "pings_answered": link.pingsAnswered - last.pings, "previews": previews - last.previews,
            "connected": link.connected, "thermal": thermalName(state), "battery": UIDevice.current.batteryLevel,
            "clock_offset_spread_us": Double(offsetSpread) / 1000, "clock_offset_ns": offset,
        ]
        let fpsNow = delivered - last.delivered
        last = (delivered, processed, mailboxDrops, link.handPackets, link.droppedNotReady, link.pingsAnswered, previews)
        if seconds.count < 3600 { seconds.append(row) }
        if Int(elapsed) % 10 == 0 || thermal.isEmpty {
            thermal.append(["t": elapsed, "state": thermalName(state), "pressure": device.systemPressureState.level.rawValue,
                            "battery": UIDevice.current.batteryLevel, "low_power_mode": ProcessInfo.processInfo.isLowPowerModeEnabled])
        }
        if let d = try? JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]), let s = String(data: d, encoding: .utf8) {
            print("ACPROBE_STREAM \(s)")
            fflush(stdout)
        }
        let tot = q(\.totalMs)
        Report.log(String(format: "%.0fs %d fps, %d pkts, hands %d/%d/%d, cb->send p50 %.2f p99 %.2f ms, %@",
                          elapsed, fpsNow, link.handPackets,
                          hands[0], hands[1], hands[2], tot["p50"] ?? 0, tot["p99"] ?? 0, link.connected ? "connected" : "no host"))
    }

    // MARK: summary

    private func summary(format: AVCaptureDevice.Format, fps: Double, loadMs: Double, warmMs: Double, batteryStart: Float,
                         offset0: (offsetNs: Int64, bracketNs: UInt64)) -> [String: Any] {
        let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        let snap = link.snapshot
        var r: [String: Any] = [
            "spec": spec, "camera": device.localizedName, "camera_type": device.deviceType.rawValue,
            "format": ["width": Int(dims.width), "height": Int(dims.height), "binned": format.isVideoBinned, "fov_deg": format.videoFieldOfView,
                       "fourcc": FormatProbe.fourcc(CMFormatDescriptionGetMediaSubType(format.formatDescription)),
                       "index": device.formats.firstIndex(of: format) ?? -1],
            "requested_fps": fps,
            "tracker": ["units": cfg["units"] ?? "ne", "hands": Int(cfg["hands"] ?? "2") ?? 2, "load_ms": loadMs, "warmup_30_frames_ms": warmMs,
                        "policy": ["fill": Int(cfg["fill"] ?? "1") ?? 1, "search": Int(cfg["search"] ?? "1") ?? 1]],
            "inference_thread": ["realtime_policy": realtimePolicy, "work_interval_ms": Double(cfg["wi"] ?? "0.5") ?? 0.5,
                                 "workgroup_join_result": Int(workgroupJoin)],
            "latency_ms": ["delivery": hDelivery.summary, "wait_for_thread": hWait.summary, "crop": hCrop.summary, "inference": hInfer.summary,
                           "callback_to_send": hTotal.summary, "capture_to_send": hAge.summary],
            // Same histogram fed with microseconds: values below are us (resolution 0.01 us).
            "send_call_us": hSend.summary.filter { $0.key != "resolution_ms" },
            "hand_frames": ["0": handFrames[0], "1": handFrames[1], "2": handFrames[2]], "detector_frames": detectorFrames,
            "link": ["target": "\(link.target)", "endpoint": snap.endpoint, "connected_at_end": connectedBeforeStop ?? snap.connected, "connections": snap.connections,
                     "hand_packets": snap.handPackets, "hand_bytes": snap.handBytes, "previews": snap.previews, "preview_bytes": snap.previewBytes,
                     "pings_answered": snap.pingsAnswered, "other_messages": snap.otherMessages, "not_connected_drops": snap.droppedNotReady,
                     "send_errors": snap.sendErrors],
            "clock": ["host_to_wire_offset_ns_at_start": offset0.offsetNs, "offset_bracket_ns": offset0.bracketNs,
                      "assumption": "presentation time (host clock, mach_absolute_time) + constant offset = wireNowNs (CLOCK_MONOTONIC_RAW); offset re-measured every 240 frames"],
            "per_second": seconds, "thermal_timeline": thermal,
            "battery_start": batteryStart, "battery_end": UIDevice.current.batteryLevel,
            "never_run_on_device_before": "first version of this probe; check every number",
        ]
        locked {
            r["frames"] = ["delivered": framesDelivered, "processed": framesProcessed, "dropped_in_mailbox": framesDroppedInMailbox,
                           "dropped_by_camera": framesDroppedByCamera, "tracker_failures": trackerFailures, "first_tracker_error": firstTrackerError ?? "", "unsupported": unsupportedFrames,
                           "records_overflowed": recordsOverflowed]
            r["preview"] = ["sent": previewsSent, "too_big": previewsTooBig, "skipped_busy": previewsSkippedBusy,
                            "jpeg_bytes_mean": previewsSent > 0 ? previewBytesTotal / previewsSent : 0, "jpeg_bytes_max": previewBytesMax,
                            "datagram_cap_bytes": 32 * 1024]
            r["frame_buffer"] = frameInfo
            r["clock_offset_spread_us"] = clockOffsetMax >= clockOffsetMin ? Double(clockOffsetMax - clockOffsetMin) / 1000 : 0
            r["link_events"] = linkEvents
        }
        if !torchInfo.isEmpty { r["torch"] = torchInfo }
        return r
    }

    private func writeLive(_ r: [String: Any]) {
        var obj = r
        obj["probe"] = "stream"; obj["live"] = true; obj["device_model"] = deviceModelIdentifier()
        guard let d = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]) else { return }
        try? FileManager.default.createDirectory(at: Report.runDir, withIntermediateDirectories: true)
        try? d.write(to: Report.runDir.appendingPathComponent("stream-live.json"), options: .atomic)
    }
}
