import ACTracking
import ACTrackingCore
import ACWire
import ARKit
import CoreImage
import ImageIO
import UIKit

/// Surface Mode's sensor: a phone on a stand that looks at the desk, streamed to the Mac.
///
/// spec: comma-separated key=value, e.g.  surface:seconds=0,host=<mac>.local
/// keys: seconds (0 = until the app is terminated; default 0), host + port (skip Bonjour), units (ne | cpu |
///       all | gpu; default ne), hands (1 | 2; default 2), depth (1 | 0; default 1: use the depth sensor
///       when the phone has one), w (the capture's width; default 1920: the 60 fps format nearest to it),
///       preview (JPEG previews per second; default 4, 0 = off), preview_w (default 960), preview_q
///       (default 0.6), torch (0..1), det / lm / lm2 (compiled model names), permission_wait_s.
///
/// What it does, per picture: the phone's world tracking (ARKit) knows where the camera is and finds the
/// desk as a horizontal plane; the hand tracker finds the hands in the same picture; where the phone has a
/// depth sensor, the depth map is read at each landmark. All of it goes to the Mac in one "ACS1" datagram
/// (`SurfacePacket`), and the Mac does the geometry: nothing is decided here about touching, regions or
/// gestures, so a recording of these packets can be worked through again with better rules.
///
/// The desk: the horizontal plane the camera looks at (the highest one its axis meets within its extent),
/// kept while ARKit keeps it. Until a plane is found, a level plane through what the depth sensor sees in the
/// middle of the picture stands in, and the packet says so.
///
/// Threads: ARKit's delegate queue stamps the picture and posts it into a one-slot newest-frame mailbox; the
/// inference thread tracks, reads the depths and sends; a preview queue makes a small JPEG now and then.
///
/// NEVER RUN ON A PHONE. Written on 2026-12-09 with no phone to try it on: it compiles, and that is all that
/// is known. In particular not known: whether the hand tracker (trained and tuned on palms seen from below
/// at 30 cm) finds the backs of hands from above at 60 cm; what ARKit's 60 fps wide camera and its depth map
/// give on a fingertip; how hot the phone runs.
enum SurfaceProbe {
    static var showStatus: (String) -> Void = { _ in }

    /// Keep just the latest line, outside the numbered results pulled by probe.sh. A monitor
    /// identifies its own launch by run ID and can also see a later stop or replacement.
    static func publish(_ state: String, _ message: String, _ fields: [String: Any] = [:]) {
        var row = fields
        row["run"] = Report.runID
        row["state"] = state
        row["status"] = message
        do {
            let data = try JSONSerialization.data(withJSONObject: row, options: [.sortedKeys])
            print("ACPROBE_SURFACE \(String(decoding: data, as: UTF8.self))")
            fflush(stdout)
            let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            try data.write(to: documents.appendingPathComponent("surface-live.json"), options: .atomic)
            showStatus(message)
        } catch {
            showStatus("\(message) · status write failed: \(error.localizedDescription)")
        }
    }

    static func finish(_ result: [String: Any]) {
        if let error = result["error"] as? String {
            publish("error", error)
        } else {
            publish("finished", "Desk finished", result)
        }
        Report.emit("surface", result)
    }

    static func run(spec: String) {
        publish("starting", "Starting Desk · check camera permission")
        var cfg: [String: String] = [:]
        for kv in spec.split(separator: ",") {
            let p = kv.split(separator: "=", maxSplits: 1).map(String.init)
            if p.count == 2 { cfg[p[0]] = p[1] }
        }
        guard ARWorldTrackingConfiguration.isSupported else {
            finish(["error": "world tracking is not supported on this device", "spec": spec])
            return
        }
        let status = CaptureProbe.cameraPermission(waitSeconds: Double(cfg["permission_wait_s"] ?? "") ?? 120)
        guard status == .authorized else {
            finish(["error": "camera permission not granted (status \(status.rawValue))", "spec": spec])
            return
        }
        SurfaceRunner(cfg: cfg, spec: spec).run()
    }
}

final class SurfaceRunner: NSObject, ARSessionDelegate {
    private let cfg: [String: String]
    private let spec: String
    private let session = ARSession()
    private let frameQueue = DispatchQueue(label: "acprobe.surface.frames", qos: .userInteractive)
    private let previewQueue = DispatchQueue(label: "acprobe.surface.preview", qos: .utility)
    private lazy var ciContext = CIContext(options: [.cacheIntermediates: false])
    private var tracker: HandTracker!
    private var link: SensorLink!
    private var linkStartedNs: UInt64 = 0
    private var linkRestarts = 0
    private var previousSendErrors = 0

    private let lock = NSLock()
    @inline(__always) private func locked<T>(_ f: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return f() }

    /// One picture and everything that belongs to it (guarded by `lock`).
    private struct Pending {
        var buffer: CVPixelBuffer?
        var depth: CVPixelBuffer?
        var captureNs: UInt64 = 0
        var callbackNs: UInt64 = 0
        var matrix: YCbCrMatrix = .bt601
        var focal = SIMD2<Float>.zero
        var centre = SIMD2<Float>.zero
        var camera: [SIMD3<Float>] = []
        var plane = SIMD4<Float>(0, 1, 0, 0)
        var flags: SurfacePacket.Flags = []
    }
    private var mailbox = Pending()
    private let mailboxSignal = DispatchSemaphore(value: 0)
    private var running = false
    private let inferenceDone = DispatchSemaphore(value: 0)

    // Counters (guarded by `lock`).
    private var framesDelivered = 0
    private var framesDropped = 0
    private var framesProcessed = 0
    private var framesWithoutDesk = 0
    private var trackerFailures = 0
    private var firstTrackerError: String?
    private var packetsSent = 0
    private var packetsNotSent = 0
    private var previewsSent = 0
    private var previewsTooBig = 0
    private var previewsFailed = 0
    private var previewsSkippedBusy = 0
    private var previewCounts: [String: Int] {
        ["previews": previewsSent, "previews_too_big": previewsTooBig,
         "previews_failed": previewsFailed, "previews_skipped_busy": previewsSkippedBusy]
    }
    private var previewBusy = false
    private var handFrames = [0, 0, 0]
    private var ageMsSum = 0.0
    private var inferMsSum = 0.0
    private var latest: [String: Any] = [:]

    // ARKit's queue only.
    private var clockOffsetNs: Int64 = 0
    private var framesSinceOffset = 0
    private var nextPreviewNs: UInt64 = 0
    private var planeID: UUID?
    // the desk as the depth sensor sees it: its height in the world, and a level that would replace it
    private var deskY: Float?
    private var otherY: Float?
    private var otherFrames = 0
    private var deskSource = "none"
    private var deskBelow: Float = 0
    private var lookingDown: Float = 0
    private var matrix: YCbCrMatrix?

    init(cfg: [String: String], spec: String) {
        self.cfg = cfg
        self.spec = spec
    }

    private func error(_ s: String, _ extra: [String: Any] = [:]) {
        var r = extra
        r["error"] = s; r["spec"] = spec
        SurfaceProbe.finish(r)
    }

    // Only the probe thread replaces the link. Never wait for its queue while holding the
    // frame lock. A concurrent send can finish on the old link or lose that one datagram.
    private func startLink(_ target: SensorLink.Target) {
        link?.stop()
        let next = SensorLink(target: target)
        next.cableOnly = cfg["cable"] == "1"
        // Desk expects Mac pings even on the first connection. Use one timeout for both
        // missing and lost pings so two watchdogs never race to rebuild the same flow.
        next.staleAfter = .infinity
        next.onEvent = { e in Report.note("link: \(e)") }
        locked { link = next }
        linkStartedNs = wireNowNs()
        next.start()
    }

    private func send(_ data: Data) -> Bool {
        let current: SensorLink = locked { link }
        return current.sendPreview(data)   // plain datagram send for both ACS1 and JPEG
    }

    func run() {
        let duration = Double(cfg["seconds"] ?? "0") ?? 0
        let config = ARWorldTrackingConfiguration()
        config.planeDetection = [.horizontal]
        config.worldAlignment = .gravity
        config.isLightEstimationEnabled = false
        config.environmentTexturing = .none
        // the 60 fps format nearest the width asked for (the hand tracker wants pixels on the fingers, and a
        // finger on a desk 60 cm away is small)
        let wanted = Double(cfg["w"] ?? "1920") ?? 1920
        let formats = ARWorldTrackingConfiguration.supportedVideoFormats.filter { $0.framesPerSecond >= 60 }
        if let f = formats.min(by: { abs(Double($0.imageResolution.width) - wanted) < abs(Double($1.imageResolution.width) - wanted) }) {
            config.videoFormat = f
        }
        let wantsDepth = (cfg["depth"] ?? "1") != "0"
        let hasDepth = wantsDepth && ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth)
        if hasDepth { config.frameSemantics.insert(.sceneDepth) }
        let size = config.videoFormat.imageResolution

        // The tracker first: a model that fails to load ends the run before the camera starts.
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
        do {
            tracker = try HandTracker(models: HandModelURLs(detector: det, landmark: lm, landmarkBatch2: lm2), computeUnits: units,
                                      imageWidth: Int(size.width), imageHeight: Int(size.height), maxHands: maxHands, policy: .mediaPipe)
            try? tracker.warmUp()
        } catch {
            return self.error("tracker failed to load: \(error)")
        }

        clockOffsetNs = StreamClock.hostToWireOffset().offsetNs
        let target: SensorLink.Target
        if let h = cfg["host"] {
            target = .hostPort(h, UInt16(cfg["port"] ?? "") ?? WireService.defaultPort)
        } else {
            target = .bonjour(type: WireService.type)
        }
        startLink(target)

        DispatchQueue.main.sync {
            UIApplication.shared.isIdleTimerDisabled = true
            UIDevice.current.isBatteryMonitoringEnabled = true
        }
        Report.note("surface \(Int(size.width))x\(Int(size.height))@\(config.videoFormat.framesPerSecond) depth \(hasDepth) -> \(target) for \(duration > 0 ? "\(duration) s" : "ever")")
        startInferenceThread()
        session.delegate = self
        session.delegateQueue = frameQueue
        session.run(config)
        var torch: AVCaptureDevice?
        var torchInfo: [String: Any] = [:]
        if let s = cfg["torch"], let level = Float(s), level > 0, let d = AVCaptureDevice.default(for: .video) {
            (torch, torchInfo) = CaptureRunner.torchOn(d, level: level)
        }

        let start = wireNowNs()
        var nextTick = start + 1_000_000_000
        while duration <= 0 || Double(wireNowNs() - start) / 1e9 < duration {
            let now = wireNowNs()
            if now < nextTick { Thread.sleep(forTimeInterval: Double(nextTick - now) / 1e9); continue }
            nextTick += 1_000_000_000
            tick(elapsed: Double(wireNowNs() - start) / 1e9)
        }

        if let c = torch { CaptureRunner.torchOff(c, info: &torchInfo) }
        session.pause()
        frameQueue.sync {}
        running = false
        mailboxSignal.signal()
        inferenceDone.wait()
        locked { mailbox = Pending() }
        previewQueue.sync {}
        link.stop()
        var summary = locked { latest.merging(previewCounts) { _, final in final } }
        summary["spec"] = spec
        summary["seconds"] = Double(wireNowNs() - start) / 1e9
        summary["width"] = Int(size.width); summary["height"] = Int(size.height)
        summary["fps_nominal"] = config.videoFormat.framesPerSecond
        summary["depth"] = hasDepth
        summary["never_validated"] = "first written without a phone; see SurfaceProbe.swift"
        SurfaceProbe.finish(summary)
    }

    // MARK: ARKit's queue

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        let callbackNs = wireNowNs()
        let pb = frame.capturedImage
        // an ARFrame's time is seconds on the host clock (the one mach_absolute_time counts)
        framesSinceOffset += 1
        if framesSinceOffset >= 60 { framesSinceOffset = 0; clockOffsetNs = StreamClock.hostToWireOffset().offsetNs }
        let captureNs = UInt64(bitPattern: Int64(frame.timestamp * 1e9) &+ clockOffsetNs)
        if matrix == nil {
            let m = CVBufferCopyAttachment(pb, kCVImageBufferYCbCrMatrixKey, nil) as? String
            matrix = m == (kCVImageBufferYCbCrMatrix_ITU_R_709_2 as String) ? .bt709 : .bt601
        }

        let cam = frame.camera
        let k = cam.intrinsics, t = cam.transform
        var p = Pending(buffer: pb, depth: frame.sceneDepth?.depthMap, captureNs: captureNs, callbackNs: callbackNs, matrix: matrix ?? .bt601)
        p.focal = SIMD2(k.columns.0.x, k.columns.1.y)
        p.centre = SIMD2(k.columns.2.x, k.columns.2.y)
        p.camera = [SIMD3(t.columns.0.x, t.columns.0.y, t.columns.0.z), SIMD3(t.columns.1.x, t.columns.1.y, t.columns.1.z),
                    SIMD3(t.columns.2.x, t.columns.2.y, t.columns.2.z), SIMD3(t.columns.3.x, t.columns.3.y, t.columns.3.z)]
        if case .normal = cam.trackingState { p.flags.insert(.tracking) }
        if p.depth != nil { p.flags.insert(.hasDepth) }
        let desk = self.desk(frame)
        if let desk {
            p.plane = desk.plane
            p.flags.insert(desk.tracked ? .planeTracked : .planeFromDepth)
        }

        var previewDue = false
        let previewFps = Double(cfg["preview"] ?? "4") ?? 4
        if previewFps > 0, callbackNs >= nextPreviewNs {
            nextPreviewNs = callbackNs + UInt64(1e9 / previewFps)
            previewDue = true
        }

        lock.lock()
        framesDelivered += 1
        if desk == nil { framesWithoutDesk += 1 }
        let replaced = mailbox.buffer, replacedDepth = mailbox.depth
        if replaced != nil { framesDropped += 1 }
        // (with no desk yet the packet still goes, saying so: the Mac can then tell the person what is missing)
        mailbox = p
        deskSource = desk == nil ? "none" : (desk!.tracked ? "arkit" : "depth")
        deskBelow = desk.map { t.columns.3.y + $0.plane.w } ?? 0
        lookingDown = asin(max(-1, min(1, t.columns.2.y))) * 180 / .pi      // (the camera looks along -z)
        if previewDue {
            if previewBusy { previewsSkippedBusy += 1; previewDue = false } else { previewBusy = true }
        }
        lock.unlock()
        mailboxSignal.signal()
        withExtendedLifetime((replaced, replacedDepth)) {}

        if previewDue {
            previewQueue.async { [self] in
                autoreleasepool { sendPreview(pb, captureNs: captureNs) }
                locked { previewBusy = false }
            }
        }
    }

    /// The desk as a plane in the world (`n · X + d = 0`, n up): the horizontal plane the camera looks at.
    private func desk(_ frame: ARFrame) -> (plane: SIMD4<Float>, tracked: Bool)? {
        let t = frame.camera.transform
        let at = SIMD3(t.columns.3.x, t.columns.3.y, t.columns.3.z)
        let ahead = -SIMD3(t.columns.2.x, t.columns.2.y, t.columns.2.z)
        // First the depth sensor's own word: the level most of what it sees lies at. It is there in the first
        // second (ARKit had no plane in half a minute of a phone looking 19 degrees down, and found one once
        // the phone was tilted to the desk, 2026-12-09), it does not care where in the picture the desk is,
        // and a fingertip's height is then measured against the same sensor's desk.
        if let d = frame.sceneDepth {
            if let y = Self.level(depth: d.depthMap, confidence: d.confidenceMap, intrinsics: frame.camera.intrinsics,
                                  imageSize: frame.camera.imageResolution, camera: t) {
                if let known = deskY, abs(y - known) > 0.025 {
                    // another level (an arm over the desk, the phone turned to the floor): taken only if it stays
                    if let o = otherY, abs(y - o) < 0.025 { otherFrames += 1; otherY = o + (y - o) * 0.2 } else { otherY = y; otherFrames = 1 }
                    if otherFrames >= 45 { deskY = otherY; otherY = nil; otherFrames = 0 }
                } else {
                    deskY = deskY.map { $0 + (y - $0) * 0.05 } ?? y
                    otherY = nil; otherFrames = 0
                }
            }
            if let y = deskY { return (SIMD4(0, 1, 0, -y), false) }
        }
        var best: (id: UUID, y: Float, score: Float)?
        for case let a as ARPlaneAnchor in frame.anchors where a.alignment == .horizontal {
            let middle = a.transform * SIMD4(a.center, 1)
            let below = at.y - middle.y
            guard below > 0.10, below < 1.6 else { continue }           // a desk under the phone, not the floor of the room below
            let extent = a.planeExtent
            var score = extent.width * extent.height
            if ahead.y < -0.05 {
                let hit = at + ahead * (-below / ahead.y)
                let off = simd_distance(SIMD2(hit.x, hit.z), SIMD2(middle.x, middle.z))
                // looked at: and of those, the nearer (the desk, not the floor seen past its edge)
                if off < max(extent.width, extent.height) / 2 + 0.15 { score += 100 - below * 10 }
            }
            if a.identifier == planeID { score += 5 }
            if best == nil || score > best!.score { best = (a.identifier, middle.y, score) }
        }
        if let best {
            planeID = best.id
            return (SIMD4(0, 1, 0, -best.y), true)
        }
        return nil
    }

    /// The height in the world of the level surface the depth sensor sees most of, or nil when it sees none.
    /// Every depth pixel is a point of the room; a level surface is many points at one height. Of the levels
    /// up to 6 cm below the strongest, the lowest that still has a third of its points is taken: things lie
    /// ON a desk, and a keyboard's top is a level too.
    static func level(depth: CVPixelBuffer, confidence: CVPixelBuffer?, intrinsics k: simd_float3x3, imageSize: CGSize, camera t: simd_float4x4) -> Float? {
        guard CVPixelBufferGetPixelFormatType(depth) == kCVPixelFormatType_DepthFloat32 else { return nil }
        CVPixelBufferLockBaseAddress(depth, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(depth, .readOnly) }
        if let c = confidence { CVPixelBufferLockBaseAddress(c, .readOnly) }
        defer { if let c = confidence { CVPixelBufferUnlockBaseAddress(c, .readOnly) } }
        guard let base = CVPixelBufferGetBaseAddress(depth), imageSize.width > 0, imageSize.height > 0 else { return nil }
        let w = CVPixelBufferGetWidth(depth), h = CVPixelBufferGetHeight(depth), row = CVPixelBufferGetBytesPerRow(depth)
        let sure: (base: UnsafeMutableRawPointer, row: Int)? = confidence.flatMap { c in
            guard CVPixelBufferGetWidth(c) == w, CVPixelBufferGetHeight(c) == h, let b = CVPixelBufferGetBaseAddress(c) else { return nil }
            return (b, CVPixelBufferGetBytesPerRow(c))
        }
        let sx = Float(w) / Float(imageSize.width), sy = Float(h) / Float(imageSize.height)
        let fx = k.columns.0.x * sx, fy = k.columns.1.y * sy, cx = k.columns.2.x * sx, cy = k.columns.2.y * sy
        guard fx > 1, fy > 1 else { return nil }
        // the world height of a point in the camera's space: the second row of the camera's transform
        let up = SIMD3(t.columns.0.y, t.columns.1.y, t.columns.2.y), cameraY = t.columns.3.y
        let bins = 160                                   // a centimetre each: from 8 cm to 1.68 m below the camera
        var count = [Int](repeating: 0, count: bins), sum = [Float](repeating: 0, count: bins)
        var valid = 0
        var y = 1
        while y < h {
            var x = 1
            while x < w {
                let z = base.load(fromByteOffset: y * row + x * 4, as: Float32.self)
                if z.isFinite, z > 0.1, z < 3, sure.map({ $0.base.load(fromByteOffset: y * $0.row + x, as: UInt8.self) >= 1 }) ?? true {
                    let below = -simd_dot(up, SIMD3((Float(x) - cx) * z / fx, -(Float(y) - cy) * z / fy, -z))
                    valid += 1
                    let b = Int((below - 0.08) * 100)
                    if below >= 0.08, b < bins { count[b] += 1; sum[b] += cameraY - below }
                }
                x += 3
            }
            y += 3
        }
        guard valid >= 200 else { return nil }
        func support(_ b: Int) -> Int { (max(b - 1, 0)...min(b + 1, bins - 1)).reduce(0) { $0 + count[$1] } }
        guard let top = (0..<bins).max(by: { support($0) < support($1) }), support(top) >= max(valid / 25, 40) else { return nil }
        var pick = top
        if top + 3 < bins {
            for b in (top + 3)...min(top + 6, bins - 1) where support(b) * 3 >= support(top) && support(b) >= support(b - 1) && (b + 1 >= bins || support(b) >= support(b + 1)) { pick = b }
        }
        let range = max(pick - 1, 0)...min(pick + 1, bins - 1)
        let n = range.reduce(0) { $0 + count[$1] }
        return n > 0 ? range.reduce(Float(0)) { $0 + sum[$1] } / Float(n) : nil
    }

    /// The depth map (metres, 32-bit floats) around a place of the picture (0...1): the nearest valid value in
    /// the small window (a finger is nearer the camera than the desk seen past its edge), or their median.
    static func depth(in map: CVPixelBuffer, at p: SIMD2<Float>, reach: Int = 1, nearest: Bool = true) -> Float? {
        guard CVPixelBufferGetPixelFormatType(map) == kCVPixelFormatType_DepthFloat32, let base = CVPixelBufferGetBaseAddress(map) else { return nil }
        let w = CVPixelBufferGetWidth(map), h = CVPixelBufferGetHeight(map), row = CVPixelBufferGetBytesPerRow(map)
        let cx = Int((p.x * Float(w - 1)).rounded()), cy = Int((p.y * Float(h - 1)).rounded())
        var seen: [Float] = []
        for y in max(cy - reach, 0)...min(cy + reach, h - 1) where cy + reach >= 0 && cy - reach < h {
            for x in max(cx - reach, 0)...min(cx + reach, w - 1) where cx + reach >= 0 && cx - reach < w {
                let z = base.load(fromByteOffset: y * row + x * 4, as: Float32.self)
                if z.isFinite, z > 0.05, z < 10 { seen.append(z) }
            }
        }
        guard !seen.isEmpty else { return nil }
        seen.sort()
        return nearest ? seen[0] : seen[seen.count / 2]
    }

    // Preview queue only. A partial send still consumes its sequence number.
    private var previewSequence: UInt32 = 0

    private func sendPreview(_ pb: CVPixelBuffer, captureNs: UInt64) {
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        let scale = (Double(cfg["preview_w"] ?? "960") ?? 960) / Double(w)
        let image = CIImage(cvPixelBuffer: pb).applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: scale, kCIInputAspectRatioKey: 1.0])
        let q = Double(cfg["preview_q"] ?? "0.6") ?? 0.6
        let opts = [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): q]
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let jpeg = ciContext.jpegRepresentation(of: image, colorSpace: cs, options: opts), !jpeg.isEmpty else {
            locked { previewsFailed += 1 }
            return
        }
        let packet = PreviewPacket(seq: previewSequence, captureTimeNs: captureNs, width: Int((Double(w) * scale).rounded()),
                                   height: Int((Double(h) * scale).rounded()), jpeg: jpeg)
        guard let parts = packet.datagrams() else { locked { previewsTooBig += 1 }; return }
        previewSequence &+= 1
        // Keep every chunk on the same link even if the watchdog reconnects mid-picture.
        let current: SensorLink = locked { link }
        let queued = parts.allSatisfy { current.sendPreview($0) }
        locked { if queued { previewsSent += 1 } else { previewsFailed += 1 } }
    }

    // MARK: inference thread

    private func startInferenceThread() {
        running = true
        let t = Thread { [self] in
            pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0)
            var seq: UInt32 = 0
            while true {
                mailboxSignal.wait()
                if !running { break }
                autoreleasepool {
                    lock.lock()
                    let f = mailbox
                    mailbox.buffer = nil; mailbox.depth = nil
                    lock.unlock()
                    guard let pb = f.buffer else { return }
                    CVPixelBufferLockBaseAddress(pb, .readOnly)
                    var summary: FrameSummary?
                    if let src = StreamRunner.pixelSource(pb, matrix: f.matrix) {
                        do { summary = try tracker.process(src) } catch {
                            let text = "\(error)"
                            locked { if firstTrackerError == nil { firstTrackerError = text } }
                        }
                    }
                    CVPixelBufferUnlockBaseAddress(pb, .readOnly)
                    guard let s = summary else { locked { trackerFailures += 1 }; return }
                    let hp = tracker.packet(seq: seq, captureTimeNs: f.captureNs, sendTimeNs: 0, ranDetector: s.ranDetector, deliveryMicros: 0)
                    // how far each landmark is from the camera, where the depth sensor saw it
                    var hands: [SurfacePacket.Hand] = []
                    if let map = f.depth { CVPixelBufferLockBaseAddress(map, .readOnly) }
                    for h in hp.hands {
                        var depths = [UInt16](repeating: 0, count: 21)
                        if let map = f.depth {
                            for i in 0..<21 {
                                var q = h.point(i)
                                // A fingertip's landmark is at the very end of the finger, where the depth map
                                // mixes the finger with the desk past it: read a little way back along the finger.
                                if i >= 4, i % 4 == 0 { let back = h.point(i - 1); q += (back - q) * 0.3 }
                                guard q.x >= 0, q.x <= 1, q.y >= 0, q.y <= 1, let z = Self.depth(in: map, at: SIMD2(q.x, q.y)) else { continue }
                                depths[i] = UInt16(clamping: Int((z * 1000).rounded()))
                            }
                        }
                        hands.append(SurfacePacket.Hand(hand: h, depths: depths))
                    }
                    if let map = f.depth { CVPixelBufferUnlockBaseAddress(map, .readOnly) }
                    let sendNs = wireNowNs()
                    let packet = SurfacePacket(seq: seq, captureTimeNs: f.captureNs, sendTimeNs: sendNs, flags: f.flags,
                                               imageWidth: Int(hp.imageWidth), imageHeight: Int(hp.imageHeight), focal: f.focal, centre: f.centre,
                                               camera: f.camera, plane: f.plane, hands: hands)
                    let sent = send(packet.encoded())
                    seq &+= 1
                    let tm = tracker.timings
                    lock.lock()
                    framesProcessed += 1
                    if sent { packetsSent += 1 } else { packetsNotSent += 1 }
                    handFrames[min(hands.count, 2)] += 1
                    ageMsSum += Double(Int64(bitPattern: sendNs &- f.captureNs)) / 1e6
                    inferMsSum += tm.detectorInference + tm.landmarkInference
                    lock.unlock()
                }
            }
            inferenceDone.signal()
        }
        t.stackSize = 1 << 20
        t.start()
    }

    // MARK: once a second

    private var last = (delivered: 0, processed: 0, sent: 0, age: 0.0, infer: 0.0)

    private func tick(elapsed: Double) {
        let snap = link.snapshot
        // Air Control Lab pings active senders every 250 ms. A ready UDP socket alone
        // says nothing about the return path. Re-resolve even a stuck browser or .waiting
        // connection, keeping the camera, tracker and packet sequence running.
        let quiet = Double(wireNowNs() - max(linkStartedNs, snap.lastPingNs)) / 1e9
        let errors = previousSendErrors + snap.sendErrors
        let state: String
        if quiet >= 6 {
            state = "reconnecting"
            linkRestarts += 1
            previousSendErrors = errors
            startLink(link.target)
        } else if !snap.connected {
            state = "waiting for link"
        } else if snap.lastPingNs == 0 || quiet >= 2 {
            state = "no recent Mac ping"
        } else {
            state = "Mac ping OK"
        }

        lock.lock()
        let delivered = framesDelivered, processed = framesProcessed, sent = packetsSent
        let queued = sent - last.sent
        let age = ageMsSum, infer = inferMsSum
        let n = max(processed - last.processed, 1)
        var r: [String: Any] = [
            "t": (elapsed * 10).rounded() / 10,
            "camera_fps": delivered - last.delivered, "processed_fps": processed - last.processed, "sent_fps": queued,
            "dropped": framesDropped, "no_desk_frames": framesWithoutDesk, "desk": deskSource,
            "desk_below_cm": (Double(deskBelow) * 1000).rounded() / 10, "down_deg": Double(lookingDown).rounded(), "not_sent": packetsNotSent, "tracker_failures": trackerFailures,
            "hands_0_1_2": handFrames,
            "age_ms": ((age - last.age) / Double(n) * 10).rounded() / 10, "infer_ms": ((infer - last.infer) / Double(n) * 10).rounded() / 10,
            "thermal": ProcessInfo.processInfo.thermalState.rawValue, "connected": snap.connected && quiet < 6,
            "link": state, "link_restarts": linkRestarts, "send_errors": errors,
        ]
        r.merge(previewCounts) { _, count in count }
        if snap.lastPingNs > 0 { r["ping_age_s"] = (quiet * 10).rounded() / 10 }
        if let e = firstTrackerError { r["first_tracker_error"] = e }
        last = (delivered, processed, sent, age, infer)
        latest = r
        lock.unlock()
        SurfaceProbe.publish("running", "\(Int(elapsed))s · \(state) · \(queued) fps queued", r)
    }
}
