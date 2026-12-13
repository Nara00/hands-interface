import AVFoundation
import os
import CoreImage
import CoreML
import CoreMotion
import UIKit

/// Sustained capture measurement on a real camera configuration.
///
/// spec: comma-separated key=value, e.g.
///   capture:type=wide,w=1920,h=1080,fps=120,seconds=30,max_exposure_ms=4,infer=hand_landmarks_detector,calls=2
/// keys: type (wide|ultrawide|tele|front), w, h, fps, format (explicit format index, overrides w/h),
///       seconds, max_exposure_ms, lens (0..1 locked lens position), infer (model name substring),
///       calls (predictions per frame), record (1 = also write a movie + timestamps to Documents/recordings/<name>),
///       name (recording name), script (air / gate0 / short = spoken, timed interaction script; sets the
///       duration), torch (0..1, LED next to the rear cameras),
///       imu (1 = log device motion at up to 200 Hz next to the recording), permission_wait_s,
///       snapshot (1 = save one frame as Documents/recordings/<name>/snapshot.jpg, to check framing),
///       ev (exposure bias in stops, e.g. 1.5, for hands seen against bright ceilings),
///       thread (1 = run the predictions on a dedicated real-time thread fed by a newest-frame mailbox,
///       instead of inside the capture callback), wi (work-interval deadline in ms for that thread)
///
/// What is measured per delivered frame:
///   interval      — difference between consecutive presentation timestamps (sensor cadence)
///   delivery      — host clock at the delegate callback minus the frame's presentation timestamp.
///                   This is exposure/readout/ISP/buffer hand-off as seen by the app. Whether the
///                   timestamp marks the start or the middle of exposure is not documented, so this
///                   is a lower bound on true sensor-to-app delay by up to one exposure duration.
///   age_after_inference — the same, taken after `calls` predictions, i.e. how old the frame is when
///                   a tracking result for it could first exist (excludes crop/pre-processing).
enum CaptureProbe {
    static func run(spec: String) {
        var cfg: [String: String] = [:]
        for kv in spec.split(separator: ",") {
            let p = kv.split(separator: "=", maxSplits: 1).map(String.init)
            if p.count == 2 { cfg[p[0]] = p[1] }
        }
        let status = cameraPermission(waitSeconds: Double(cfg["permission_wait_s"] ?? "") ?? 120)
        guard status == .authorized else {
            Report.emit("capture", ["error": "camera permission not granted (status \(status.rawValue))", "spec": spec])
            return
        }
        let runner = CaptureRunner(cfg: cfg, spec: spec)
        runner.run()
    }

    /// Asks for camera access if it was never asked, waiting at most `waitSeconds` for a person to answer.
    static func cameraPermission(waitSeconds: Double) -> AVAuthorizationStatus {
        var status = AVCaptureDevice.authorizationStatus(for: .video)
        if status == .notDetermined {
            Report.note("waiting for camera permission (tap Allow on the phone)")
            let sem = DispatchSemaphore(value: 0)
            AVCaptureDevice.requestAccess(for: .video) { _ in sem.signal() }
            // Nobody may be at the phone: give up after a while instead of blocking the whole probe run.
            _ = sem.wait(timeout: .now() + waitSeconds)
            status = AVCaptureDevice.authorizationStatus(for: .video)
        }
        return status
    }
}

final class CaptureRunner: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVSpeechSynthesizerDelegate {
    private let cfg: [String: String]
    private let spec: String
    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "acprobe.capture", qos: .userInteractive)
    private var device: AVCaptureDevice!
    private var hostClock = CMClockGetHostTimeClock()
    private var syncClock: CMClock?

    private var pts: [Double] = []
    private var delivery: [Double] = []
    private var inferMs: [Double] = []
    private var ageAfter: [Double] = []
    private var exposureMs: [Double] = []
    private var iso: [Double] = []
    private var exposureT: [Double] = []
    private var inferFailures = 0
    private var drops: [String: Int] = [:]
    private var thermal: [[String: Any]] = []
    private var model: MLModel?
    private var modelInput: MLFeatureProvider?
    private var calls = 0
    private var t0: Double = -1

    private let motion = CMMotionManager()
    private let motionQueue = OperationQueue()
    private var motionRows: [[Double]] = []   // t_host_s, gravity xyz, user acceleration xyz (g), rotation rate xyz (rad/s)
    private let speech = AVSpeechSynthesizer()
    private let speechDone = DispatchSemaphore(value: 0)
    private let awaitedUtterance = OSAllocatedUnfairLock<ObjectIdentifier?>(initialState: nil)
    private var luma: [Double] = []          // mean of a sparse grid of the Y plane, one value per frame
    private var torchInfo: [String: Any] = [:]
    private var inferPts: [Double] = []      // capture timestamp of the frame each inference ran for
    private var torchDevice: AVCaptureDevice?
    private var segments: [[String: Any]] = []

    // Dedicated inference thread (thread=1): the callback only posts the newest frame's timestamp.
    private var mailboxLock = os_unfair_lock()
    private var mailboxPts: Double = -1
    private var mailboxSeq = 0
    private let mailboxSignal = DispatchSemaphore(value: 0)
    private var inferRunning = false
    private let inferDone = DispatchSemaphore(value: 0)
    private var framesSkippedByInference = 0
    private var wakeMs: [Double] = []
    private var workgroupJoin: Int32 = -1

    private var writtenFrames: [Int] = []
    private var snapshotAtFrame = -1
    private var writer: AVAssetWriter?
    private var writerInput: AVAssetWriterInput?
    private var recordDir: URL?

    init(cfg: [String: String], spec: String) {
        self.cfg = cfg
        self.spec = spec
    }

    private func pickDevice() -> AVCaptureDevice? { Self.pickDevice(type: cfg["type"]) }

    /// Rear Wide (default), Ultra Wide, Telephoto, or the front camera. Shared with the stream probe.
    static func pickDevice(type: String?) -> AVCaptureDevice? {
        switch type ?? "wide" {
        case "ultrawide": return AVCaptureDevice.default(.builtInUltraWideCamera, for: .video, position: .back)
        case "tele": return AVCaptureDevice.default(.builtInTelephotoCamera, for: .video, position: .back)
        case "front": return AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front)
        default: return AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
        }
    }

    private func pickFormat(_ d: AVCaptureDevice, fps: Double) -> AVCaptureDevice.Format? { Self.pickFormat(d, cfg: cfg, fps: fps) }

    /// Format selection from the probe keys (format, w, h, binned) at `fps`. Shared with the stream probe.
    static func pickFormat(_ d: AVCaptureDevice, cfg: [String: String], fps: Double) -> AVCaptureDevice.Format? {
        if let s = cfg["format"], let i = Int(s), i < d.formats.count {
            let f = d.formats[i]   // an explicit index must still support the requested rate
            return f.videoSupportedFrameRateRanges.contains { $0.minFrameRate <= fps + 0.01 && $0.maxFrameRate >= fps - 0.01 } ? f : nil
        }
        let w = Int32(cfg["w"] ?? "1920") ?? 1920, h = Int32(cfg["h"] ?? "1080") ?? 1080
        var ok = d.formats.filter { f in
            let dim = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            return dim.width == w && dim.height == h
                && f.videoSupportedFrameRateRanges.contains { $0.minFrameRate <= fps + 0.01 && $0.maxFrameRate >= fps - 0.01 }
        }
        // Binning is an experimental variable, never an accident: `binned=0|1` forces it; otherwise the
        // un-binned format is used whenever one supports the requested rate.
        if let b = cfg["binned"] {
            ok = ok.filter { $0.isVideoBinned == (b == "1") }
        } else if ok.contains(where: { !$0.isVideoBinned }) {
            ok = ok.filter { !$0.isVideoBinned }
        }
        // Prefer 8-bit full-range NV12 ('420f'), the cheapest thing to hand to a model.
        return ok.first { CMFormatDescriptionGetMediaSubType($0.formatDescription) == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange } ?? ok.first
    }

    func run() {
        let fps = Double(cfg["fps"] ?? "60") ?? 60
        let seconds = Double(cfg["seconds"] ?? "10") ?? 10
        guard let d = pickDevice() else { Report.emit("capture", ["error": "no such camera", "spec": spec]); return }
        device = d
        guard let format = pickFormat(d, fps: fps) else {
            Report.emit("capture", ["error": "no format matches the request on \(d.localizedName)", "spec": spec]); return
        }
        do {
            session.beginConfiguration()
            session.sessionPreset = .inputPriority
            session.automaticallyConfiguresCaptureDeviceForWideColor = false
            let input = try AVCaptureDeviceInput(device: d)
            guard session.canAddInput(input) else { throw NSError(domain: "acprobe", code: 2) }
            session.addInput(input)
            let out = AVCaptureVideoDataOutput()
            out.alwaysDiscardsLateVideoFrames = true
            out.setSampleBufferDelegate(self, queue: queue)
            guard session.canAddOutput(out) else { throw NSError(domain: "acprobe", code: 3) }
            session.addOutput(out)
            if let c = out.connection(with: .video), c.isVideoStabilizationSupported { c.preferredVideoStabilizationMode = .off }
            try d.lockForConfiguration()
            d.activeFormat = format
            let dur = CMTime(value: 1, timescale: CMTimeScale(fps.rounded()))
            d.activeVideoMinFrameDuration = dur
            d.activeVideoMaxFrameDuration = dur
            if let s = cfg["max_exposure_ms"], let ms = Double(s) {
                d.activeMaxExposureDuration = CMTime(seconds: ms / 1000, preferredTimescale: 1_000_000)
            }
            if let s = cfg["ev"], let ev = Float(s) {
                // Exposure bias in stops: a hand seen against ceiling lights needs the scene over-exposed.
                d.setExposureTargetBias(max(d.minExposureTargetBias, min(d.maxExposureTargetBias, ev)), completionHandler: nil)
            }
            if let s = cfg["lens"], let p = Float(s), d.isLockingFocusWithCustomLensPositionSupported {
                d.setFocusModeLocked(lensPosition: p, completionHandler: nil)
            }
            d.unlockForConfiguration()
            session.commitConfiguration()
        } catch {
            Report.emit("capture", ["error": "configuration failed: \(error)", "spec": spec]); return
        }
        syncClock = session.synchronizationClock

        if let name = cfg["infer"] {
            calls = Int(cfg["calls"] ?? "1") ?? 1
            if let url = CoreMLBench.modelURLs().first(where: { $0.lastPathComponent.contains(name) }) {
                let mc = MLModelConfiguration()
                mc.computeUnits = .cpuAndNeuralEngine
                model = try? MLModel(contentsOf: url, configuration: mc)
                if let m = model { modelInput = try? CoreMLBench.makeInput(m); for _ in 0..<30 { _ = try? m.prediction(from: modelInput!) } }
            }
        }
        if cfg["record"] == "1" { setUpWriter(format: format, fps: fps) }
        if cfg["snapshot"] == "1" {
            snapshotAtFrame = Int(fps)   // about one second in, after exposure has settled
            if recordDir == nil {
                let name = cfg["name"] ?? "snap-\(Int(Date().timeIntervalSince1970))"
                let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("recordings/\(name)")
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                recordDir = dir
            }
        }

        let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        Report.note("capture \(d.localizedName) \(dims.width)x\(dims.height)@\(fps) for \(seconds)s")
        DispatchQueue.main.sync { UIDevice.current.isBatteryMonitoringEnabled = true }
        startMotion()
        if cfg["thread"] == "1" { startInferenceThread(fps: fps) }
        session.startRunning()
        startTorch(d)
        let start = Date()
        func sampleThermal() {
            thermal.append(["t": Date().timeIntervalSince(start), "state": thermalName(ProcessInfo.processInfo.thermalState),
                            "pressure": device.systemPressureState.level.rawValue,
                            "battery": UIDevice.current.batteryLevel, "battery_state": UIDevice.current.batteryState.rawValue,
                            "low_power_mode": ProcessInfo.processInfo.isLowPowerModeEnabled])
        }
        if let script = CaptureScript.named(cfg["script"]) {
            try? AVAudioSession.sharedInstance().setCategory(.playback, options: [.duckOthers])
            try? AVAudioSession.sharedInstance().setActive(true)
            speech.delegate = self
            for seg in script {
                // The prompt is spoken first; the action window of `seg.seconds` starts when it ends, so
                // every segment gets the same amount of usable footage whatever the length of its prompt.
                let t = CMClockGetTime(hostClock).seconds
                let voice = AVSpeechSynthesisVoice(language: cfg["lang"] ?? "es-AR") ?? AVSpeechSynthesisVoice(language: "es-MX")
                /// Speaks and waits for THIS utterance to finish (a late callback of an earlier one is ignored).
                func say(_ text: String, wait: Bool = true) -> Bool {
                    let u = AVSpeechUtterance(string: text)
                    u.voice = voice
                    u.rate = 0.5
                    awaitedUtterance.withLock { $0 = wait ? ObjectIdentifier(u) : nil }
                    speech.speak(u)
                    guard wait else { return true }
                    let ok = speechDone.wait(timeout: .now() + 14) == .success
                    awaitedUtterance.withLock { $0 = nil }
                    return ok
                }
                var spoken = say(seg.prompt)
                var tGo: Double?
                if seg.cue {
                    Thread.sleep(forTimeInterval: 0.6)
                    tGo = CMClockGetTime(hostClock).seconds      // onset of the cue: when the person hears "ya" begin
                    spoken = say("Ya.") && spoken
                }
                let ta = CMClockGetTime(hostClock).seconds
                sampleThermal()
                Thread.sleep(forTimeInterval: seg.seconds)
                var tStop: Double?
                if seg.cue {
                    tStop = CMClockGetTime(hostClock).seconds
                    _ = say("Alto.")
                    Thread.sleep(forTimeInterval: 0.8)             // a late last repetition stays inside this segment
                }
                let te = CMClockGetTime(hostClock).seconds
                var row: [String: Any] = ["label": seg.label, "t_start_host_s": t, "t_action_host_s": ta, "duration_s": te - t,
                                          "action_s": seg.seconds, "prompt": seg.prompt, "prompt_finished": spoken]
                if let c = seg.count { row["expected_count"] = c }
                if let g = tGo { row["t_go_host_s"] = g }
                if let x = tStop { row["t_stop_host_s"] = x }
                segments.append(row)
            }
        } else {
            while Date().timeIntervalSince(start) < seconds {
                sampleThermal()
                Thread.sleep(forTimeInterval: min(5, max(0.5, seconds / 12)))
            }
        }
        sampleThermal()
        stopTorch()
        session.stopRunning()
        motion.stopDeviceMotionUpdates()
        queue.sync {}
        stopInferenceThread()
        motionQueue.waitUntilAllOperationsAreFinished()
        finishWriter()

        var intervals: [Double] = []
        for i in 1..<max(pts.count, 1) { intervals.append((pts[i] - pts[i - 1]) * 1000) }
        let span = (pts.last ?? 0) - (pts.first ?? 0)
        let nominal = 1000.0 / fps
        var result: [String: Any] = [
            "spec": spec, "camera": d.localizedName, "camera_type": d.deviceType.rawValue,
            "format": ["width": Int(dims.width), "height": Int(dims.height), "binned": format.isVideoBinned,
                       "fov_deg": format.videoFieldOfView, "fourcc": FormatProbe.fourcc(CMFormatDescriptionGetMediaSubType(format.formatDescription)),
                       "index": d.formats.firstIndex(of: format) ?? -1],
            "requested_fps": fps, "frames_delivered": pts.count, "span_s": span,
            "delivered_fps": span > 0 ? Double(pts.count - 1) / span : 0,
            "interval_ms": Stats.summarize(intervals),
            "intervals_over_1p5x_nominal": intervals.filter { $0 > 1.5 * nominal }.count,
            "delivery_ms": Stats.summarize(delivery),
            "exposure_ms": Stats.summarize(exposureMs), "iso": Stats.summarize(iso),
            "dropped": drops, "thermal_timeline": thermal,
            "min_focus_distance_mm": d.minimumFocusDistance, "lens_position": d.lensPosition,
        ]
        if model != nil {
            result["inference_ms"] = Stats.summarize(inferMs)
            result["age_after_inference_ms"] = Stats.summarize(ageAfter)
            result["inference_calls_per_frame"] = calls
            result["inference_failures"] = inferFailures
            if cfg["thread"] == "1" {
                result["inference_thread"] = ["dedicated": true, "work_interval_ms": Double(cfg["wi"] ?? "") ?? 0,
                                              "workgroup_join_result": Int(workgroupJoin),
                                              "frames_skipped": framesSkippedByInference,
                                              "frame_age_at_start_ms": Stats.summarize(wakeMs)]
            }
            result["inference_input"] = "fixed synthetic tensor (control); not the camera frame"
        } else if cfg["infer"] != nil {
            result["error"] = "requested model '\(cfg["infer"]!)' not found or failed to load; this is a capture-only run"
        }
        result["exposure_timeline"] = ["t_host_s": exposureT, "exposure_ms": exposureMs, "iso": iso]
        if !torchInfo.isEmpty { result["torch"] = torchInfo }
        if span >= 60, let t0w = pts.first {
            // Drift over a long run: the same statistics per 30 s window, so a slow degradation is visible.
            let win = 30.0
            func windows(_ t: [Double], _ v: [Double]) -> [[String: Any]] {
                var out: [[String: Any]] = []
                var k = 0, i = 0
                let n = min(t.count, v.count)
                while i < n {
                    let end = t0w + Double(k + 1) * win
                    var bucket: [Double] = []
                    while i < n && t[i] < end { bucket.append(v[i]); i += 1 }
                    if !bucket.isEmpty {
                        bucket.sort()
                        func q(_ p: Double) -> Double { bucket[min(bucket.count - 1, Int(p * Double(bucket.count)))] }
                        out.append(["t_s": Double(k) * win, "n": bucket.count, "p50": q(0.5), "p95": q(0.95), "p99": q(0.99), "max": bucket[bucket.count - 1]])
                    }
                    k += 1
                }
                return out
            }
            var tl: [String: Any] = ["window_s": win, "delivery_ms": windows(pts, delivery)]
            if !inferMs.isEmpty {
                tl["inference_ms"] = windows(inferPts, inferMs)
                tl["age_after_inference_ms"] = windows(inferPts, ageAfter)
            }
            result["timeline"] = tl
        }
        if !luma.isEmpty { result["luma_mean_0_255"] = Stats.summarize(luma) }
        let pose = motionSummary()
        if !pose.isEmpty { result["device_pose"] = pose }
        if !segments.isEmpty { result["segments"] = segments }
        if let dir = recordDir {
            let ts = try? JSONSerialization.data(withJSONObject: ["pts_s": pts, "delivery_ms": delivery, "luma": luma, "spec": spec,
                                                                  "written_frames": writtenFrames])
            try? ts?.write(to: dir.appendingPathComponent("timestamps.json"))
            if !motionRows.isEmpty, let m = try? JSONSerialization.data(withJSONObject: [
                "columns": ["t_host_s", "gx", "gy", "gz", "ax", "ay", "az", "rx", "ry", "rz"], "rows": motionRows]) {
                try? m.write(to: dir.appendingPathComponent("motion.json"))
            }
            // Everything the Mac needs to turn this into a benchmark recording, in one file.
            if let meta = try? JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]) {
                try? meta.write(to: dir.appendingPathComponent("capture.json"))
            }
            result["recording"] = dir.lastPathComponent
        }
        Report.emit("capture", result)
    }

    /// Inference on its own thread: real-time policy, optional work-interval deadline, newest frame only.
    private func startInferenceThread(fps: Double) {
        guard let m = model, let inp = modelInput else { return }
        let wiMs = Double(cfg["wi"] ?? "") ?? 0
        inferRunning = true
        let t = Thread { [self] in
            pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0)
            let period = UInt64(1e9 / fps)
            _ = CoreMLBench.setRealtime(periodNs: period, computationNs: period / 2, constraintNs: period)
            var tb = mach_timebase_info_data_t()
            mach_timebase_info(&tb)
            let wiTicks = UInt64(wiMs * 1e6) * UInt64(tb.denom) / UInt64(tb.numer)
            var joined: Int32 = -1
            let wg = wiTicks > 0 ? acp_wi_create_and_join(&joined) : nil
            workgroupJoin = joined
            var lastSeq = 0
            while true {
                mailboxSignal.wait()
                if !inferRunning { break }
                os_unfair_lock_lock(&mailboxLock)
                let ps = mailboxPts, seq = mailboxSeq
                os_unfair_lock_unlock(&mailboxLock)
                if seq == lastSeq { continue }               // a stale signal: that frame was already taken
                framesSkippedByInference += seq - lastSeq - 1
                lastSeq = seq
                wakeMs.append((CMClockGetTime(hostClock).seconds - ps) * 1000)   // frame age when the thread starts on it
                if let wg, joined == 0 { let now = mach_absolute_time(); _ = acp_wi_start(wg, now, now + wiTicks) }
                let a = nowNs()
                for _ in 0..<calls {
                    if let o = try? m.prediction(from: inp) { CoreMLBench.touch(o) } else { inferFailures += 1 }
                }
                inferMs.append(Double(nowNs() - a) / 1e6)
                inferPts.append(ps)
                if let wg, joined == 0 { _ = acp_wi_finish(wg) }
                ageAfter.append((CMClockGetTime(hostClock).seconds - ps) * 1000)
            }
            if let wg { acp_wi_leave(wg) }
            inferDone.signal()
        }
        t.stackSize = 1 << 20
        t.start()
    }

    private func stopInferenceThread() {
        guard inferRunning else { return }
        inferRunning = false
        mailboxSignal.signal()
        inferDone.wait()
    }

    /// Device motion: gravity gives the true elevation of the optical axis (no ruler, no guessing which
    /// angle is meant), user acceleration gives an independent time for desk taps.
    private func startMotion() {
        guard motion.isDeviceMotionAvailable else { return }
        let keepAll = cfg["imu"] == "1"
        motion.deviceMotionUpdateInterval = 1.0 / 200.0
        motionQueue.maxConcurrentOperationCount = 1
        motion.startDeviceMotionUpdates(to: motionQueue) { [weak self] m, _ in
            guard let self, let m else { return }
            // Keep every sample when asked to; otherwise a sparse trace is enough for the pose.
            if keepAll || self.motionRows.count < 400 {
                self.motionRows.append([m.timestamp, m.gravity.x, m.gravity.y, m.gravity.z,
                                        m.userAcceleration.x, m.userAcceleration.y, m.userAcceleration.z,
                                        m.rotationRate.x, m.rotationRate.y, m.rotationRate.z])
            }
        }
    }

    private func motionSummary() -> [String: Any] {
        guard motionRows.count > 10 else { return [:] }
        let n = Double(motionRows.count)
        let g = (1...3).map { i in motionRows.reduce(0.0) { $0 + $1[i] } / n }
        let span = motionRows.last![0] - motionRows.first![0]
        // Rear camera looks along device -Z. Gravity (unit, pointing down) in the device frame:
        // lying screen-down, lens up -> g = (0,0,+1) -> elevation +90 deg; standing upright -> 0 deg.
        // Computed per sample: the mean of unit vectors is not a unit vector once the phone has moved
        // (it is turned over and put down at the start of a take), and asin of its z component then
        // under-reads. The first two seconds are left out of the summary; the spread says whether the
        // phone stayed where it was put.
        func elev(_ r: [Double]) -> Double { atan2(r[3], (r[1] * r[1] + r[2] * r[2]).squareRoot()) * 180 / .pi }
        let t0 = motionRows.first![0]
        var settled = motionRows.filter { $0[0] - t0 >= 2.0 }.map(elev).sorted()
        if settled.isEmpty { settled = motionRows.map(elev).sorted() }
        let elevation = settled[settled.count / 2]
        let roll = atan2(g[0], -g[1]) * 180 / .pi   // 0 = portrait upright, +/-90 = landscape
        return ["gravity_mean": g, "optical_axis_elevation_deg": elevation,
                "optical_axis_elevation_min_deg": settled.first!, "optical_axis_elevation_max_deg": settled.last!,
                "elevation_summary": "median, min and max of per-sample elevation after the first 2 s",
                "roll_deg": roll,
                "samples": motionRows.count, "rate_hz": span > 0 ? (n - 1) / span : 0,
                "note": "elevation of the REAR camera optical axis above horizontal; front camera is the negative"]
    }

    private func setUpWriter(format: AVCaptureDevice.Format, fps: Double) {
        let name = cfg["name"] ?? "rec-\(Int(Date().timeIntervalSince1970))"
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("recordings/\(name)")
        // An earlier recording under this name may be the only copy (a pull that failed): move it aside,
        // never erase it. Old copies are removed by hand, on purpose.
        if FileManager.default.fileExists(atPath: dir.path) {
            let aside = dir.deletingLastPathComponent().appendingPathComponent("\(name).before-\(Int(Date().timeIntervalSince1970))")
            try? FileManager.default.moveItem(at: dir, to: aside)
        }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        let bitrate = Int(Double(dims.width) * Double(dims.height) * fps * 0.12)  // generous: tracking must not see codec artefacts
        guard let w = try? AVAssetWriter(outputURL: dir.appendingPathComponent("video.mp4"), fileType: .mp4) else { return }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: Int(dims.width), AVVideoHeightKey: Int(dims.height),
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: bitrate, AVVideoExpectedSourceFrameRateKey: fps,
                                              AVVideoAllowFrameReorderingKey: false, AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel],
        ])
        input.expectsMediaDataInRealTime = true
        guard w.canAdd(input) else { return }
        w.add(input)
        writer = w; writerInput = input; recordDir = dir
    }

    private func finishWriter() {
        guard let w = writer, w.status == .writing else { return }
        writerInput?.markAsFinished()
        let sem = DispatchSemaphore(value: 0)
        w.finishWriting { sem.signal() }
        sem.wait()
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let nowHost = CMClockGetTime(hostClock)
        var p = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        if let sc = syncClock { p = CMSyncConvertTime(p, from: sc, to: hostClock) }
        let ps = p.seconds
        if t0 < 0 { t0 = ps }
        pts.append(ps)
        delivery.append((nowHost.seconds - ps) * 1000)
        if let pb = CMSampleBufferGetImageBuffer(sampleBuffer) { luma.append(Self.sparseLuma(pb)) }
        if pts.count % 30 == 0 {
            exposureMs.append(device.exposureDuration.seconds * 1000)
            iso.append(Double(device.iso))
            exposureT.append(ps)
        }
        if pts.count == snapshotAtFrame, let pb = CMSampleBufferGetImageBuffer(sampleBuffer), let dir = recordDir {
            let ctx = CIContext()
            if let cs = CGColorSpace(name: CGColorSpace.sRGB),
               let jpg = ctx.jpegRepresentation(of: CIImage(cvPixelBuffer: pb), colorSpace: cs) {
                try? jpg.write(to: dir.appendingPathComponent("snapshot.jpg"))
            }
        }
        if model != nil, inferRunning {
            os_unfair_lock_lock(&mailboxLock)
            mailboxPts = ps
            mailboxSeq += 1
            os_unfair_lock_unlock(&mailboxLock)
            mailboxSignal.signal()
        } else if let m = model, let inp = modelInput {
            let a = nowNs()
            for _ in 0..<calls {
                if let o = try? m.prediction(from: inp) { CoreMLBench.touch(o) } else { inferFailures += 1 }
            }
            inferMs.append(Double(nowNs() - a) / 1e6)
            inferPts.append(ps)
            ageAfter.append((CMClockGetTime(hostClock).seconds - ps) * 1000)
        }
        if let w = writer, let wi = writerInput {
            if w.status == .unknown { w.startWriting(); w.startSession(atSourceTime: CMSampleBufferGetPresentationTimeStamp(sampleBuffer)) }
            if w.status == .writing, wi.isReadyForMoreMediaData, wi.append(sampleBuffer) {
                writtenFrames.append(pts.count - 1)   // index into pts of every frame that is in the movie
            } else { drops["writer_not_ready", default: 0] += 1 }
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didDrop sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        var reason = "unknown"
        if let r = CMGetAttachment(sampleBuffer, key: kCMSampleBufferAttachmentKey_DroppedFrameReason, attachmentModeOut: nil) as? String { reason = r }
        drops[reason, default: 0] += 1
    }

    // MARK: torch, luma, speech

    /// `torch=<0..1>` turns on the LED next to the rear cameras for the length of the capture. If the
    /// capture device itself has no torch, the Wide camera's is tried (same LED). What happened is reported.
    private func startTorch(_ d: AVCaptureDevice) {
        guard let s = cfg["torch"], let level = Float(s), level > 0 else { return }
        (torchDevice, torchInfo) = Self.torchOn(d, level: level)
    }

    /// Turns on the rear LED at `level` via `d` or, failing that, the rear Wide camera. Returns the device
    /// whose torch is on (nil if none) and what happened. Shared with the stream probe.
    static func torchOn(_ d: AVCaptureDevice, level: Float) -> (AVCaptureDevice?, [String: Any]) {
        var torchInfo: [String: Any] = [:]
        var torchDevice: AVCaptureDevice?
        torchInfo["requested_level"] = level
        torchInfo["capture_device_has_torch"] = d.hasTorch
        var candidates = [d]
        if let w = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back), w.uniqueID != d.uniqueID { candidates.append(w) }
        for c in candidates where c.hasTorch && c.isTorchAvailable {
            do {
                try c.lockForConfiguration()
                defer { c.unlockForConfiguration() }          // also when setting the level throws
                try c.setTorchModeOn(level: min(max(level, 0.01), AVCaptureDevice.maxAvailableTorchLevel))
                torchDevice = c
                torchInfo["device"] = c.localizedName
                torchInfo["level_set"] = c.torchLevel
                torchInfo["active"] = c.isTorchActive
                return (torchDevice, torchInfo)
            } catch { torchInfo["error"] = "\(c.localizedName): \(error)" }
        }
        if torchDevice == nil && torchInfo["error"] == nil { torchInfo["error"] = "no rear camera reports an available torch" }
        return (torchDevice, torchInfo)
    }

    private func stopTorch() {
        guard let c = torchDevice else { return }
        Self.torchOff(c, info: &torchInfo)
    }

    static func torchOff(_ c: AVCaptureDevice, info torchInfo: inout [String: Any]) {
        torchInfo["active_at_end"] = c.isTorchActive
        torchInfo["level_at_end"] = c.torchLevel
        if (try? c.lockForConfiguration()) != nil { c.torchMode = .off; c.unlockForConfiguration() }
    }

    /// Mean of the luma plane on a 32-pixel grid (about 2000 samples at 1080p). Cheap enough for every
    /// frame; used offline to look for flicker (torch PWM, mains-driven lamps) and exposure hunting.
    private static func sparseLuma(_ pb: CVPixelBuffer) -> Double {
        guard CVPixelBufferGetPlaneCount(pb) >= 1 else { return -1 }
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(pb, 0) else { return -1 }
        let w = CVPixelBufferGetWidthOfPlane(pb, 0), h = CVPixelBufferGetHeightOfPlane(pb, 0)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
        let p = base.assumingMemoryBound(to: UInt8.self)
        var sum = 0, n = 0
        var y = 16
        while y < h {
            var x = 16
            while x < w { sum += Int(p[y * stride + x]); n += 1; x += 32 }
            y += 32
        }
        return n > 0 ? Double(sum) / Double(n) : -1
    }

    // Only the utterance the script is waiting for releases the wait: an utterance that timed out earlier,
    // or one spoken without waiting, must not cut the next wait short.
    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) { utteranceEnded(utterance) }
    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) { utteranceEnded(utterance) }
    private func utteranceEnded(_ u: AVSpeechUtterance) {
        if awaitedUtterance.withLock({ $0 == ObjectIdentifier(u) }) { speechDone.signal() }
    }
}


/// Spoken, timed interaction scripts. Segment start times are logged on the same host clock as the frame
/// timestamps, so a recording arrives already segmented by what the hands were asked to do.
enum CaptureScript {
    /// `seconds` is the action window that follows the spoken prompt. `count` is how many repetitions the
    /// prompt asks for: cheap ground truth for event detection (pinches, re-entries).
    /// `cue`: after the instruction a separate spoken "ya" opens the action window and "alto" closes it
    /// (review 02: on the first takes the person started while the instruction was still being spoken).
    struct Segment {
        let label: String; let seconds: Double; let prompt: String; let count: Int?; let cue: Bool
        init(label: String, seconds: Double, prompt: String, count: Int? = nil, cue: Bool = false) {
            self.label = label; self.seconds = seconds; self.prompt = prompt; self.count = count; self.cue = cue
        }
    }

    static func named(_ name: String?) -> [Segment]? {
        switch name {
        case "air": return air
        case "air2": return air2
        case "desk": return desk
        case "demo3d": return demo3d
        case "gate0": return gate0
        case "short": return Array(air.prefix(4)) + [air[air.count - 1]]
        default: return nil
        }
    }

    /// Hands in the air above a phone lying flat, lens up: the product's primary geometry.
    /// Windows of counted segments were lengthened after the first take (`air-flash`): at a natural
    /// slow pace a pinch takes 1.6 s, so eight did not fit in 11 s and the count stopped being ground truth.
    /// Labels are stable identifiers used by the analysis; prompts are what the phone says.
    static let air: [Segment] = [
        .init(label: "countdown", seconds: 2, prompt: "Preparate. Mano derecha abierta sobre la cámara, a unos veinte centímetros."),
        .init(label: "hover_still", seconds: 5, prompt: "Dejá la mano quieta en el aire."),
        .init(label: "hover_braced", seconds: 5, prompt: "Apoyá el codo en el escritorio y dejá la mano quieta."),
        .init(label: "slow_move", seconds: 6, prompt: "Movela despacio, en círculos."),
        .init(label: "fast_move", seconds: 5, prompt: "Ahora rápido, de lado a lado."),
        .init(label: "height", seconds: 7, prompt: "Subí y bajá la mano, despacio. Bien cerca de la cámara, y lejos."),
        .init(label: "pinch_slow", seconds: 16, prompt: "Pellizcá con pulgar e índice, despacio. Ocho veces.", count: 8),
        .init(label: "pinch_fast", seconds: 7, prompt: "Pellizcá rápido. Diez veces.", count: 10),
        .init(label: "pinch_drag", seconds: 12, prompt: "Pellizcá, arrastrá hacia un costado, y soltá. Cuatro veces.", count: 4),
        .init(label: "fist", seconds: 8, prompt: "Cerrá el puño y abrí la mano, despacio. Tres veces.", count: 3),
        .init(label: "rotate_palm", seconds: 8, prompt: "Girá la mano despacio. Palma hacia abajo, de costado, y hacia arriba."),
        .init(label: "exit_reenter", seconds: 9, prompt: "Sacá la mano de arriba del teléfono y volvé a entrar. Tres veces.", count: 3),
        .init(label: "two_hands", seconds: 6, prompt: "Las dos manos sobre la cámara, abiertas. Movelas despacio."),
        .init(label: "two_pinch", seconds: 10, prompt: "Pellizcá con las dos manos a la vez. Cinco veces.", count: 5),
        .init(label: "cross", seconds: 6, prompt: "Cruzá una mano sobre la otra, despacio."),
        .init(label: "natural", seconds: 10, prompt: "Ahora libre. Mové la mano derecha como si manejaras el cursor, y hacé clic pellizcando."),
        .init(label: "end", seconds: 0.5, prompt: "Listo."),
    ]

    /// `air` with a go / stop cue on every counted segment and two gestures the click rules have not
    /// seen: a pinch made with the other fingers curled, and a pinch that stops short of touching.
    /// Everything else is `air` unchanged, so the uncounted segments stay comparable with earlier takes.
    static let air2: [Segment] = {
        var out: [Segment] = []
        for seg in air {
            out.append(seg.count == nil ? seg : .init(label: seg.label, seconds: seg.seconds, prompt: seg.prompt + " Empezá cuando diga ya.",
                                                      count: seg.count, cue: true))
            if seg.label == "fist" {
                out.append(.init(label: "pinch_curled", seconds: 12,
                                 prompt: "Con los otros tres dedos cerrados, pellizcá con pulgar e índice. Seis veces. Empezá cuando diga ya.",
                                 count: 6, cue: true))
                out.append(.init(label: "half_pinch", seconds: 10,
                                 prompt: "Acercá el pulgar y el índice sin que se toquen, y separalos. Cinco veces. Empezá cuando diga ya.",
                                 count: 5, cue: true))
            }
        }
        return out
    }()

    /// Ordinary desk activity with no click intended: what the click rules must stay silent through.
    static let desk: [Segment] = [
        .init(label: "countdown", seconds: 2, prompt: "Preparate. Trabajá normalmente, sin pellizcar a propósito."),
        .init(label: "desk_typing", seconds: 30, prompt: "Escribí en el teclado."),
        .init(label: "desk_mouse", seconds: 30, prompt: "Usá el mouse o el trackpad."),
        .init(label: "desk_reach", seconds: 30, prompt: "Agarrá cosas del escritorio y volvé a dejarlas. Pasá la mano por arriba del teléfono."),
        .init(label: "desk_rest", seconds: 20, prompt: "Dejá la mano relajada sobre el teléfono, sin hacer nada."),
        .init(label: "desk_point", seconds: 25, prompt: "Señalá cosas en la pantalla con el dedo índice."),
        .init(label: "desk_talk", seconds: 30, prompt: "Gesticulá con las manos como si hablaras en una videollamada."),
        .init(label: "end", seconds: 0.5, prompt: "Listo."),
    ]

    /// What the demos ask of a hand and the earlier scripts never recorded: a pinch held still and dragged
    /// slowly (jitter under a held object), releases that open only a little, a fist against a pinch,
    /// the hand turned palm up (the menu gesture) and browsed, height and reach (the third axis), and throws.
    /// Every counted segment has a go / stop cue.
    static let demo3d: [Segment] = {
        func c(_ label: String, _ seconds: Double, _ prompt: String, _ count: Int) -> Segment {
            .init(label: label, seconds: seconds, prompt: prompt + " Empezá cuando diga ya.", count: count, cue: true)
        }
        return [
            .init(label: "countdown", seconds: 2, prompt: "Preparate. Mano derecha abierta sobre la cámara, a unos veinte centímetros."),
            .init(label: "hover_still", seconds: 5, prompt: "Dejá la mano abierta y quieta en el aire."),
            c("pinch_hold_still", 8, "Pellizcá una vez y mantené el pellizco, con la mano quieta, hasta que diga alto.", 1),
            c("pinch_drag_slow", 12, "Pellizcá una vez y, sin soltar, arrastrá muy despacio en círculos, hasta que diga alto.", 1),
            c("release_small", 13, "Pellizcá y soltá abriendo los dedos apenas un poquito. Seis veces.", 6),
            .init(label: "fist_hold", seconds: 7, prompt: "Cerrá el puño y dejalo cerrado. Movelo despacio."),
            c("fist_open_pinch", 14, "Alterná: puño cerrado, mano abierta, y un pellizco. Cuatro veces.", 4),
            c("flip", 15, "Girá la mano, palma hacia arriba, esperá un segundo, y volvé palma hacia abajo. Cinco veces.", 5),
            .init(label: "flip_browse", seconds: 10, prompt: "Dejá la palma hacia arriba y mové la mano despacio, de lado a lado."),
            c("flip_pinch", 11, "Con la palma hacia arriba, pellizcá. Cuatro veces.", 4),
            c("height_steps", 12, "Mano abierta. Subila bien alto y bajala cerca del teléfono, despacio. Cuatro veces.", 4),
            c("reach_steps", 12, "Llevá la mano hacia la pantalla y traela hacia vos, despacio. Cuatro veces.", 4),
            c("pinch_lift", 13, "Pellizcá, levantá la mano sin soltar, bajala, y soltá. Tres veces.", 3),
            // Throws with the direction named, so each release has a known answer on all three axes.
            c("throw_forward", 13, "Imaginá una pelotita. Pellizcala y tirala hacia la pantalla, soltando al final. Cuatro veces.", 4),
            c("throw_left", 10, "Ahora tirala hacia la izquierda. Tres veces.", 3),
            c("throw_right", 10, "Hacia la derecha. Tres veces.", 3),
            c("throw_up", 10, "Hacia arriba. Tres veces.", 3),
            c("throw_down", 10, "Hacia abajo, suave. Tres veces.", 3),
            c("throw_back", 10, "Y hacia vos. Tres veces.", 3),
            .init(label: "wrist_roll", seconds: 9, prompt: "Mano abierta. Girá la muñeca despacio, como moviendo una perilla, ida y vuelta."),
            .init(label: "natural", seconds: 12, prompt: "Ahora libre. Agarrá, mové y tirá cosas imaginarias."),
            .init(label: "end", seconds: 0.5, prompt: "Listo."),
        ]
    }()

    /// For the oblique placements, where hands on the desk are in view.
    static let gate0: [Segment] = [
        .init(label: "countdown", seconds: 2, prompt: "Preparate. Mano derecha sobre la cámara."),
        .init(label: "hover_still", seconds: 5, prompt: "Dejá la mano derecha abierta y quieta en el aire."),
        .init(label: "slow_move", seconds: 6, prompt: "Movela despacio, en círculos."),
        .init(label: "fast_move", seconds: 5, prompt: "Ahora rápido, de lado a lado."),
        .init(label: "pinch_slow", seconds: 16, prompt: "Pellizcá con pulgar e índice, despacio. Ocho veces.", count: 8),
        .init(label: "pinch_fast", seconds: 7, prompt: "Pellizcá rápido. Diez veces.", count: 10),
        .init(label: "pinch_drag", seconds: 12, prompt: "Pellizcá, arrastrá hacia un costado, y soltá. Cuatro veces.", count: 4),
        .init(label: "rotate_palm", seconds: 8, prompt: "Girá la palma despacio, hacia arriba y hacia abajo."),
        .init(label: "exit_reenter", seconds: 9, prompt: "Sacá la mano de la imagen y volvé a entrar. Tres veces.", count: 3),
        .init(label: "two_hands", seconds: 6, prompt: "Las dos manos. Abrilas y cerralas."),
        .init(label: "cross", seconds: 6, prompt: "Cruzá una mano sobre la otra, despacio."),
        .init(label: "desk_rest", seconds: 6, prompt: "Apoyá las dos manos en el escritorio. Quietas."),
        .init(label: "desk_tap", seconds: 9, prompt: "Golpeá el escritorio con el índice derecho. Ocho veces.", count: 8),
        .init(label: "natural", seconds: 9, prompt: "Usá el teclado o el trackpad normalmente."),
        .init(label: "end", seconds: 0.5, prompt: "Listo."),
    ]
}
