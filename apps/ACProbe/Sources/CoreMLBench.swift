import CoreML
import CoreVideo
import Foundation

/// Times Core ML models on this device's CPU / GPU / Neural Engine.
///
/// Two regimes are measured because they are not the same thing:
///  * saturated — predictions back to back. This is the best case and is what
///    most published "N ms" figures are.
///  * paced     — `calls` predictions at the start of each tick of a fixed cadence
///    (e.g. 120 Hz), idle in between. This is how a camera-driven loop actually
///    uses the accelerator, and idle gaps can make each call slower.
enum CoreMLBench {
    static func unitsName(_ u: MLComputeUnits) -> String {
        switch u {
        case .cpuOnly: return "cpuOnly"
        case .cpuAndGPU: return "cpuAndGPU"
        case .cpuAndNeuralEngine: return "cpuAndNeuralEngine"
        case .all: return "all"
        @unknown default: return "unknown"
        }
    }

    static func makeInput(_ model: MLModel) throws -> MLFeatureProvider {
        var dict: [String: MLFeatureValue] = [:]
        for (name, desc) in model.modelDescription.inputDescriptionsByName {
            if let c = desc.multiArrayConstraint {
                let arr = try MLMultiArray(shape: c.shape, dataType: .float32)
                let n = arr.count
                arr.withUnsafeMutableBytes { raw, _ in
                    let p = raw.bindMemory(to: Float32.self)
                    var s: UInt32 = 12345
                    for i in 0..<n { s = s &* 1664525 &+ 1013904223; p[i] = Float32(s >> 8) / Float32(1 << 24) }
                }
                dict[name] = MLFeatureValue(multiArray: arr)
            } else if let c = desc.imageConstraint {
                var pb: CVPixelBuffer?
                let attrs = [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary
                CVPixelBufferCreate(nil, c.pixelsWide, c.pixelsHigh, c.pixelFormatType, attrs, &pb)
                guard let buffer = pb else { throw NSError(domain: "acprobe", code: 1) }
                CVPixelBufferLockBaseAddress(buffer, [])
                if let base = CVPixelBufferGetBaseAddress(buffer) {
                    let count = CVPixelBufferGetBytesPerRow(buffer) * CVPixelBufferGetHeight(buffer)
                    let p = base.bindMemory(to: UInt8.self, capacity: count)
                    var s: UInt32 = 999
                    for i in 0..<count { s = s &* 1664525 &+ 1013904223; p[i] = UInt8(truncatingIfNeeded: s >> 16) }
                }
                CVPixelBufferUnlockBaseAddress(buffer, [])
                dict[name] = MLFeatureValue(pixelBuffer: buffer)
            }
        }
        return try MLDictionaryFeatureProvider(dictionary: dict)
    }

    @inline(__always) static func touch(_ out: MLFeatureProvider) {
        // Read one value from every output so lazily materialised results are counted.
        for name in out.featureNames {
            if let a = out.featureValue(for: name)?.multiArrayValue, a.count > 0 { _ = a[0].floatValue }
        }
    }

    /// What to measure. Every list is a matrix axis; one result is emitted per (model, units, qos).
    struct Spec {
        var filter: String?
        var units: [MLComputeUnits] = [.cpuAndNeuralEngine, .all, .cpuAndGPU, .cpuOnly]
        var qos: [String] = ["ui"]            // ui | default | utility | rt
        var waits: [String] = ["sleep"]       // sleep | spin  (how the gap between ticks is spent)
        var hz: [Double] = [60, 120, 240]
        var calls: [Int] = [1, 2]
        var seconds: Double = 5
        var saturated: Int = 2000
        /// Busy CPU work (ms) done on the inference thread right after it wakes and before the timed
        /// predictions — stands in for crop / pre-processing, to see whether it warms the path.
        var prework: [Double] = [0]
        /// Helper threads that are busy 2 ms out of every tick, standing in for a capture pipeline
        /// that keeps the system from going idle.
        var load: Int = 0
        /// Deadline budget in ms for a work interval around each tick's predictions (0 = none). The thread
        /// joins an os_workgroup interval (created through the public AudioWorkInterval API) and reports
        /// start + deadline to the performance controller, the way real-time audio threads do.
        var workInterval: [Double] = [0]
        /// Core ML optimisation hint (iOS 18+): "fast" = specializationStrategy .fastPrediction.
        var hints: [String] = ["default"]

        /// `coreml`, `coreml:<name filter>` or
        /// `coreml:filter=lm,units=ne+cpu,qos=ui+rt,wait=sleep+spin,hz=120,calls=1+2,seconds=5,sat=2000,prework=0+1,load=1`
        static func parse(_ text: String?) -> Spec {
            var s = Spec()
            guard let text, !text.isEmpty else { return s }
            if !text.contains("=") { s.filter = text; return s }
            for kv in text.split(separator: ",") {
                let p = kv.split(separator: "=", maxSplits: 1).map(String.init)
                guard p.count == 2 else { continue }
                let vals = p[1].split(separator: "+").map(String.init)
                switch p[0] {
                case "filter": s.filter = p[1]
                case "units":
                    s.units = vals.compactMap { ["ne": .cpuAndNeuralEngine, "all": .all, "gpu": .cpuAndGPU, "cpu": .cpuOnly][$0] }
                case "qos": s.qos = vals
                case "wait": s.waits = vals
                case "hz": s.hz = vals.compactMap(Double.init)
                case "calls": s.calls = vals.compactMap(Int.init)
                case "seconds": s.seconds = Double(p[1]) ?? s.seconds
                case "sat": s.saturated = Int(p[1]) ?? s.saturated
                case "prework": s.prework = vals.compactMap(Double.init)
                case "load": s.load = Int(p[1]) ?? 0
                case "hints": s.hints = vals
                case "wi": s.workInterval = vals.compactMap(Double.init)
                default: Report.note("coreml: unknown key \(p[0])")
                }
            }
            return s
        }
    }

    /// Runs `body` on a fresh pthread configured with the requested scheduling class and waits for it.
    /// A new thread per class, so no measurement inherits the previous one's state.
    static func onThread(qos: String, periodNs: UInt64, _ body: @escaping () -> Void) -> [String: Any] {
        var info: [String: Any] = ["requested": qos]
        let done = DispatchSemaphore(value: 0)
        let t = Thread {
            switch qos {
            case "utility": pthread_set_qos_class_self_np(QOS_CLASS_UTILITY, 0)
            case "default": pthread_set_qos_class_self_np(QOS_CLASS_DEFAULT, 0)
            case "rt":
                pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0)
                info["rt_policy_set"] = setRealtime(periodNs: periodNs, computationNs: periodNs / 2, constraintNs: periodNs)
            default: pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0)
            }
            info["qos_class_self"] = Int(qos_class_self().rawValue)
            body()
            done.signal()
        }
        t.stackSize = 1 << 20
        t.start()
        done.wait()
        return info
    }

    /// Background activity: each helper is busy for 2 ms of every period (default QoS), then sleeps.
    /// Returns a closure that stops the helpers.
    static func startLoad(threads: Int, periodNs: UInt64) -> () -> Void {
        guard threads > 0 else { return {} }
        let flag = UnsafeMutablePointer<Int32>.allocate(capacity: 1)
        flag.pointee = 1
        let group = DispatchGroup()
        for i in 0..<threads {
            group.enter()
            let t = Thread {
                pthread_set_qos_class_self_np(QOS_CLASS_DEFAULT, 0)
                var next = nowNs() + periodNs * UInt64(i + 1) / UInt64(threads + 1)   // out of phase with each other
                while flag.pointee == 1 {
                    let end = nowNs() + 2_000_000
                    while nowNs() < end {}
                    next += periodNs
                    let now = nowNs()
                    if now < next { var ts = timespec(tv_sec: 0, tv_nsec: Int(next - now)); nanosleep(&ts, nil) } else { next = now }
                }
                group.leave()
            }
            t.start()
        }
        return { flag.pointee = 0; group.wait(); flag.deallocate() }
    }

    /// Mach time-constraint (real-time) scheduling, as audio and capture threads use.
    static func setRealtime(periodNs: UInt64, computationNs: UInt64, constraintNs: UInt64) -> Bool {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        func ticks(_ ns: UInt64) -> UInt32 { UInt32(truncatingIfNeeded: ns * UInt64(tb.denom) / UInt64(tb.numer)) }
        var policy = thread_time_constraint_policy_data_t(period: ticks(periodNs), computation: ticks(computationNs),
                                                          constraint: ticks(constraintNs), preemptible: 1)
        let count = mach_msg_type_number_t(MemoryLayout<thread_time_constraint_policy_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &policy) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                thread_policy_set(pthread_mach_thread_np(pthread_self()), thread_policy_flavor_t(THREAD_TIME_CONSTRAINT_POLICY), $0, count)
            }
        }
        return kr == KERN_SUCCESS
    }

    static func bench(url: URL, units: MLComputeUnits, qos: String, hint: String = "default", spec: Spec) -> [String: Any] {
        var result: [String: Any] = ["model": url.lastPathComponent, "units": unitsName(units), "qos": qos, "hint": hint]
        do {
            let cfg = MLModelConfiguration()
            cfg.computeUnits = units
            if hint == "fast" {
                if #available(iOS 18.0, *) {
                    cfg.optimizationHints.specializationStrategy = .fastPrediction
                    result["hint_applied"] = true
                } else { result["hint_applied"] = false }
            }
            let t0 = nowNs()
            let model = try MLModel(contentsOf: url, configuration: cfg)
            result["load_ms"] = Double(nowNs() - t0) / 1e6
            let input = try makeInput(model)
            result["inputs"] = model.modelDescription.inputDescriptionsByName.mapValues { d -> String in
                if let c = d.multiArrayConstraint { return "multiarray \(c.shape)" }
                if let c = d.imageConstraint { return "image \(c.pixelsWide)x\(c.pixelsHigh)" }
                return "other"
            }
            let t1 = nowNs()
            touch(try model.prediction(from: input))
            result["first_prediction_ms"] = Double(nowNs() - t1) / 1e6

            var sat: [Double] = []
            var paced: [[String: Any]] = []
            var failure: Error?
            var workgroupJoin = -1
            var wiErrors = 0
            let stopLoad = startLoad(threads: spec.load, periodNs: UInt64(1e9 / (spec.hz.first ?? 120)))
            defer { stopLoad() }
            result["load_threads"] = spec.load
            let thread = onThread(qos: qos, periodNs: UInt64(1e9 / (spec.hz.first ?? 120))) {
                do {
                    for _ in 0..<50 { touch(try model.prediction(from: input)) }
                    sat.reserveCapacity(spec.saturated)
                    for _ in 0..<spec.saturated {
                        let a = nowNs()
                        touch(try model.prediction(from: input))
                        sat.append(Double(nowNs() - a) / 1e6)
                    }
                    var tb = mach_timebase_info_data_t()
                    mach_timebase_info(&tb)
                    var joined: Int32 = -1
                    let workgroup = acp_wi_create_and_join(&joined)
                    workgroupJoin = Int(joined)
                    defer { acp_wi_leave(workgroup) }
                    for wait in spec.waits {
                     for wi in spec.workInterval {
                      let wiTicks = UInt64(wi * 1e6) * UInt64(tb.denom) / UInt64(tb.numer)
                      for pre in spec.prework {
                        for hz in spec.hz {
                            for calls in spec.calls {
                                let period = UInt64(1e9 / hz)
                                let preNs = UInt64(pre * 1e6)
                                let ticks = Int(spec.seconds * hz)
                                var per: [Double] = []   // whole tick: `calls` predictions
                                var firstCall: [Double] = []
                                var late = 0
                                per.reserveCapacity(ticks)
                                firstCall.reserveCapacity(ticks)
                                var next = nowNs() + period
                                for _ in 0..<ticks {
                                    let now = nowNs()
                                    if now < next {
                                        if wait == "spin" {
                                            while nowNs() < next {}
                                        } else {
                                            var ts = timespec(tv_sec: 0, tv_nsec: Int(next - now))
                                            nanosleep(&ts, nil)
                                        }
                                    } else if now > next + period { late += 1; next = now }
                                    let useWI = wiTicks > 0 && joined == 0
                                    if useWI {
                                        let t = mach_absolute_time()
                                        if acp_wi_start(workgroup, t, t + wiTicks) != 0 { wiErrors += 1 }
                                    }
                                    if preNs > 0 { let end = nowNs() + preNs; while nowNs() < end {} }
                                    let a = nowNs()
                                    touch(try model.prediction(from: input))
                                    let b = nowNs()
                                    for _ in 1..<max(calls, 1) { touch(try model.prediction(from: input)) }
                                    per.append(Double(nowNs() - a) / 1e6)
                                    if useWI { _ = acp_wi_finish(workgroup) }
                                    firstCall.append(Double(b - a) / 1e6)
                                    next += period
                                }
                                paced.append(["hz": hz, "calls_per_tick": calls, "wait": wait, "prework_ms": pre,
                                              "work_interval_ms": wi,
                                              "tick_ms": Stats.summarize(per), "first_call_ms": Stats.summarize(firstCall),
                                              "late_ticks": late])
                            }
                        }
                      }
                     }
                    }
                } catch { failure = error }
            }
            result["thread"] = thread
            result["workgroup_join_result"] = workgroupJoin   // 0 = joined
            result["work_interval_start_errors"] = wiErrors
            result["saturated_ms"] = Stats.summarize(sat)
            result["paced"] = paced
            if let failure { result["error"] = "\(failure)" }
        } catch {
            result["error"] = "\(error)"
        }
        result["thermal_after"] = thermalName(ProcessInfo.processInfo.thermalState)
        return result
    }

    static func modelURLs() -> [URL] {
        var urls = (Bundle.main.urls(forResourcesWithExtension: "mlmodelc", subdirectory: nil) ?? [])
            + (Bundle.main.urls(forResourcesWithExtension: "mlmodelc", subdirectory: "Models") ?? [])
        // Extra variants can be pushed to Documents/models without rebuilding the app.
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("models")
        if let items = try? FileManager.default.contentsOfDirectory(at: docs, includingPropertiesForKeys: nil) {
            for u in items {
                if u.pathExtension == "mlmodelc" { urls.append(u) }
                if u.pathExtension == "mlpackage", let compiled = try? MLModel.compileModel(at: u) { urls.append(compiled) }
            }
        }
        return urls.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    static func run(spec: Spec) {
        for url in modelURLs() where spec.filter == nil || url.lastPathComponent.contains(spec.filter!) {
            for u in spec.units {
                for q in spec.qos {
                    for h in spec.hints {
                        Report.note("bench \(url.lastPathComponent) on \(unitsName(u)) qos \(q) hint \(h)")
                        Report.emit("coreml-\(url.deletingPathExtension().lastPathComponent)-\(unitsName(u))-\(q)-\(h)",
                                    bench(url: url, units: u, qos: q, hint: h, spec: spec))
                    }
                }
            }
        }
    }
}
