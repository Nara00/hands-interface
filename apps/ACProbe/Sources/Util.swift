import Foundation

/// Monotonic nanoseconds (mach_continuous_time based; keeps counting while asleep).
@inline(__always) func nowNs() -> UInt64 { clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) }

struct Stats {
    static func summarize(_ xs: [Double]) -> [String: Any] {
        guard !xs.isEmpty else { return ["n": 0] }
        let s = xs.sorted()
        func q(_ p: Double) -> Double {
            let pos = p * Double(s.count - 1)
            let lo = Int(pos.rounded(.down)), hi = Int(pos.rounded(.up))
            return s[lo] + (s[hi] - s[lo]) * (pos - Double(lo))
        }
        return ["n": s.count, "mean": xs.reduce(0, +) / Double(xs.count), "min": s.first!,
                "p50": q(0.50), "p90": q(0.90), "p95": q(0.95), "p99": q(0.99), "max": s.last!]
    }
}

func thermalName(_ t: ProcessInfo.ThermalState) -> String {
    switch t {
    case .nominal: return "nominal"
    case .fair: return "fair"
    case .serious: return "serious"
    case .critical: return "critical"
    @unknown default: return "unknown"
    }
}

func deviceModelIdentifier() -> String {
    var size = 0
    sysctlbyname("hw.machine", nil, &size, nil, 0)
    var buf = [CChar](repeating: 0, count: size)
    sysctlbyname("hw.machine", &buf, &size, nil, 0)
    return String(cString: buf)
}

/// Every probe result is one JSON object: printed on a single line prefixed with
/// `ACPROBE_JSON ` (so the host can grep it out of the console stream) and also
/// written to Documents/results/<name>.json.
enum Report {
    static var log: (String) -> Void = { _ in }
    /// Results of one launch are grouped under Documents/results/<runID>/ so the host can pull exactly
    /// that run, even when the console connection dropped while the probe kept running.
    static var runID: String = "run-\(Int(Date().timeIntervalSince1970))"
    static var runDir: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("results").appendingPathComponent(runID)
    }
    private static var counter = 0

    static func emit(_ name: String, _ payload: [String: Any]) {
        var obj = payload
        obj["probe"] = name
        obj["device_model"] = deviceModelIdentifier()
        obj["os"] = ProcessInfo.processInfo.operatingSystemVersionString
        obj["thermal_state"] = thermalName(ProcessInfo.processInfo.thermalState)
        obj["low_power_mode"] = ProcessInfo.processInfo.isLowPowerModeEnabled
        obj["date"] = ISO8601DateFormatter().string(from: Date())
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]),
              let line = String(data: data, encoding: .utf8) else {
            print("ACPROBE_ERROR could not serialise \(name)")
            return
        }
        print("ACPROBE_JSON \(line)")
        fflush(stdout)
        try? FileManager.default.createDirectory(at: runDir, withIntermediateDirectories: true)
        counter += 1
        try? data.write(to: runDir.appendingPathComponent(String(format: "%03d-%@.json", counter, name)))
        log("wrote \(name) (\(data.count) bytes)")
    }

    /// Marks the run finished; the host polls for this file.
    static func done() {
        try? FileManager.default.createDirectory(at: runDir, withIntermediateDirectories: true)
        try? Data("done\n".utf8).write(to: runDir.appendingPathComponent("DONE"))
    }

    static func note(_ s: String) {
        print("ACPROBE_NOTE \(s)")
        fflush(stdout)
        log(s)
    }
}
