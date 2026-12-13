import AppKit
import CoreAudio
import CoreMotion
import Foundation

/// A measurement tool for AirPods head motion (`CMHeadphoneMotionManager`), and nothing else: no pointer, sound or
/// window effect reads it. It answers what desk research could only report: the rate, the spacing of samples, how
/// late they arrive, how far yaw drifts, whether nods and shakes can be told from ordinary movement, and whether
/// choosing the AirPods as the microphone stops the stream.
///
/// * It starts only from the owner's switch (Feel panel), never by itself, and never in an automated run
///   (`--selftest`, `--snapshot`, `--quit`): the system's motion prompt appears only on the owner's own action.
/// * While on, every sample and event goes to `data/airpods/<UTC time>.jsonl` under the repository root, and a
///   summary beside it when switched off. `data/**` is git-ignored: head motion is personal and stays on this Mac.
@MainActor @Observable final class HeadphoneMotion {
    private(set) var isOn = false
    /// What the panel shows, rebuilt four times a second (not per sample, so the popover does not redraw at 50 Hz).
    private(set) var lines: [String] = []
    /// Shown in orange when set: why it did not start, or why no samples may be arriving.
    private(set) var warning = ""

    @ObservationIgnored private var manager: CMHeadphoneMotionManager?
    @ObservationIgnored private var bridge: DelegateBridge?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var quitObserver: NSObjectProtocol?
    @ObservationIgnored private var log: FileHandle?
    @ObservationIgnored private var logURL: URL?
    @ObservationIgnored private var started = Date()
    @ObservationIgnored private var startUptime = 0.0
    @ObservationIgnored private var available = false
    @ObservationIgnored private var authorization = ""
    @ObservationIgnored private var input: AudioInputDevice?
    @ObservationIgnored private var connection = "no connect event yet"
    @ObservationIgnored private var connects = 0
    @ObservationIgnored private var disconnects = 0
    @ObservationIgnored private var lastError = ""
    @ObservationIgnored private var samples = 0
    @ObservationIgnored private var locations: [String: Int] = [:]
    @ObservationIgnored private var lastLocation = ""
    @ObservationIgnored private var lastStamp: Double?
    @ObservationIgnored private var lastArrival: Double?
    @ObservationIgnored private var arrivals: [Double] = []          // host uptime of the last 2 s of samples
    @ObservationIgnored private var intervals: [Double] = []         // between sample timestamps, s
    @ObservationIgnored private var arrivalIntervals: [Double] = []  // between arrivals on this Mac, s
    @ObservationIgnored private var ages: [Double] = []              // arrival uptime minus sample timestamp, s
    @ObservationIgnored private var yaw = 0.0    // degrees, as are pitch and roll
    @ObservationIgnored private var pitch = 0.0
    @ObservationIgnored private var roll = 0.0
    @ObservationIgnored private var rate = SIMD3<Double>(0, 0, 0)               // degrees per second
    @ObservationIgnored private var marks: [(uptime: Double, yaw: Double)] = []
    @ObservationIgnored private var detector = NodShakeDetector()
    @ObservationIgnored private var nods = 0
    @ObservationIgnored private var shakes = 0
    @ObservationIgnored private var lastGesture = ""

    /// Seconds without a sample after which the microphone trap is named.
    static let stallSeconds = 3.0
    /// Kept for the statistics; 2 hours at 50 Hz. Older values are dropped beyond it.
    private static let keep = 360_000

    static var isAutomatedRun: Bool { Dictation.isAutomatedRun }

    /// Start measuring. Returns false, and says why, in an automated run. Nothing in CoreMotion or CoreAudio is
    /// touched before the automated-run test passes.
    @discardableResult func start() -> Bool {
        guard !isOn else { return true }
        guard !Self.isAutomatedRun else { warning = "Does not start in an automated run."; return false }
        reset()
        let m = CMHeadphoneMotionManager()
        manager = m
        available = m.isDeviceMotionAvailable
        authorization = Self.words(CMHeadphoneMotionManager.authorizationStatus())
        input = AudioInputDevice.current()
        openLog()
        let b = DelegateBridge(self)
        bridge = b
        m.delegate = b
        m.startConnectionStatusUpdates()
        // The handler and the delegate run on the main queue, so everything here stays on the main thread.
        m.startDeviceMotionUpdates(to: .main) { [weak self] motion, error in
            MainActor.assumeIsolated { self?.receive(motion, error) }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        quitObserver = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        }
        isOn = true
        refresh()
        return true
    }

    /// Stop measuring and write the summary beside the log.
    func stop() {
        guard isOn else { return }
        manager?.stopDeviceMotionUpdates()
        manager?.stopConnectionStatusUpdates()
        manager?.delegate = nil
        manager = nil; bridge = nil
        timer?.invalidate(); timer = nil
        if let q = quitObserver { NotificationCenter.default.removeObserver(q) }
        quitObserver = nil
        isOn = false
        warning = ""
        writeSummary()
        try? log?.close(); log = nil
        refresh()
    }

    /// "I am looking at the middle of the screen": stores the yaw now. Later marks are compared with the first; when
    /// the head is really back in the same place, the difference is the drift.
    func mark() {
        guard isOn, samples > 0 else { return }
        let now = ProcessInfo.processInfo.systemUptime
        marks.append((now, yaw))
        var e: [String: Any] = ["type": "mark", "host": now, "yaw_deg": yaw, "index": marks.count]
        if let first = marks.first, marks.count > 1 {
            e["diff_from_first_deg"] = Self.yawDifference(yaw, from: first.yaw)
            e["minutes_after_first"] = (now - first.uptime) / 60
        }
        write(e)
        refresh()
    }

    // MARK: - Samples and events

    fileprivate func connected(_ yes: Bool) {
        let t = ProcessInfo.processInfo.systemUptime
        if yes { connects += 1 } else { disconnects += 1 }
        connection = (yes ? "connected" : "disconnected") + String(format: " at %.1f s", t - startUptime)
        write(["type": yes ? "connect" : "disconnect", "host": t])
        refresh()
    }

    private func receive(_ motion: CMDeviceMotion?, _ error: Error?) {
        if let error { lastError = error.localizedDescription }
        guard isOn, let motion else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let stamp = motion.timestamp
        samples += 1
        if let s = lastStamp { append(&intervals, stamp - s) }
        if let a = lastArrival { append(&arrivalIntervals, now - a) }
        append(&ages, now - stamp)
        lastStamp = stamp; lastArrival = now
        arrivals.append(now)
        arrivals.removeAll { now - $0 > 2 }
        let a = motion.attitude, r = motion.rotationRate
        yaw = a.yaw * 180 / .pi; pitch = a.pitch * 180 / .pi; roll = a.roll * 180 / .pi
        rate = SIMD3(r.x, r.y, r.z) * (180 / .pi)
        lastLocation = Self.words(motion.sensorLocation)
        locations[lastLocation, default: 0] += 1
        let q = a.quaternion, u = motion.userAcceleration, g = motion.gravity
        write(["type": "sample", "host": now, "t": stamp, "q": [q.x, q.y, q.z, q.w], "rot": [r.x, r.y, r.z],
               "acc": [u.x, u.y, u.z], "grav": [g.x, g.y, g.z], "loc": lastLocation])
        // ASSUMED axes: rotationRate.x is the nod (pitch) axis and .z the turn (yaw) axis, as for attitude pitch and
        // yaw. Not verified with AirPods; the log keeps all three axes so it can be re-run offline if wrong.
        if let g = detector.step(t: stamp, pitchRate: r.x, yawRate: r.z) {
            if g == .nod { nods += 1 } else { shakes += 1 }
            lastGesture = g.rawValue + String(format: " at %.1f s", now - startUptime)
            write(["type": g.rawValue, "host": now, "t": stamp])
        }
    }

    private func append(_ xs: inout [Double], _ x: Double) {
        xs.append(x)
        if xs.count > Self.keep { xs.removeFirst(xs.count - Self.keep) }
    }

    // MARK: - What the panel shows

    private func refresh() {
        guard isOn else {
            lines = logURL.map { ["Last log: data/airpods/\($0.lastPathComponent) (and -summary.json)"] } ?? []
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        let quiet = now - (lastArrival ?? startUptime)
        warning = quiet > Self.stallSeconds
            ? "No head motion for \(Int(quiet)) s. If the AirPods are the Mac's microphone, macOS sends no head motion: choose another microphone in System Settings › Sound › Input (a reported behaviour, not verified here)."
            : ""
        var hz = 0.0
        if arrivals.count > 1, let f = arrivals.first, let l = arrivals.last, l > f { hz = Double(arrivals.count - 1) / (l - f) }
        let iv = SampleStats(intervals), age = SampleStats(ages)
        var out = [
            "Available: \(available ? "yes" : "no") · permission: \(authorization) · \(connection)",
            "Input: " + (input.map { "\($0.name) (\($0.transport))" + ($0.looksLikeAirPods ? " — looks like the AirPods" : "") } ?? "unknown"),
            String(format: "Samples %d · %.1f Hz (last 2 s) · bud: %@", samples, hz, lastLocation.isEmpty ? "–" : lastLocation),
            String(format: "Interval ms: median %.1f · 95%% %.1f · worst %.1f", iv.median * 1000, iv.p95 * 1000, iv.worst * 1000),
            String(format: "Age on arrival ms, if the clocks agree: median %.1f · 95%% %.1f", age.median * 1000, age.p95 * 1000),
            String(format: "Yaw %.1f° · pitch %.1f° · roll %.1f° · rate %.0f/%.0f/%.0f °/s", yaw, pitch, roll, rate.x, rate.y, rate.z),
        ]
        if let first = marks.first {
            let last = marks[marks.count - 1]
            out.append(marks.count == 1 ? "Mark 1 at yaw \(String(format: "%.1f°", first.yaw)): mark again later to see the drift"
                       : String(format: "Drift since mark 1: %+.1f° over %.1f min (%d marks)", Self.yawDifference(last.yaw, from: first.yaw), (last.uptime - first.uptime) / 60, marks.count))
        }
        out.append("Nods \(nods) · shakes \(shakes)" + (lastGesture.isEmpty ? "" : " · last: \(lastGesture)"))
        if !lastError.isEmpty { out.append("Error: \(lastError)") }
        out.append(logURL.map { "Log: data/airpods/\($0.lastPathComponent)" } ?? "Log: not written (no repository root found; pass --repo)")
        lines = out
    }

    private func reset() {
        started = Date(); startUptime = ProcessInfo.processInfo.systemUptime
        connection = "no connect event yet"; connects = 0; disconnects = 0; lastError = ""; warning = ""
        samples = 0; locations = [:]; lastLocation = ""; lastStamp = nil; lastArrival = nil
        arrivals = []; intervals = []; arrivalIntervals = []; ages = []
        yaw = 0; pitch = 0; roll = 0; rate = .zero; marks = []
        detector = NodShakeDetector(); nods = 0; shakes = 0; lastGesture = ""
    }

    // MARK: - Files

    private func openLog() {
        logURL = nil; log = nil
        guard let root = RepoLocator.root() else { return }
        let dir = root.appendingPathComponent("data/airpods")
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withFullDate, .withTime, .withColonSeparatorInTime]
        let name = f.string(from: started).replacingOccurrences(of: ":", with: "-") + "Z.jsonl"
        let url = dir.appendingPathComponent(name)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            guard FileManager.default.createFile(atPath: url.path, contents: nil) else { return }
            log = try FileHandle(forWritingTo: url)
            logURL = url
        } catch { lastError = "log: \(error.localizedDescription)" }
        write(["type": "start", "host": startUptime, "utc": ISO8601DateFormatter().string(from: started),
               "available": available, "authorization": authorization, "input": input?.json ?? NSNull()])
    }

    private func write(_ object: [String: Any]) {
        guard let log, var data = try? JSONSerialization.data(withJSONObject: object) else { return }
        data.append(0x0A)
        try? log.write(contentsOf: data)
    }

    private func writeSummary() {
        guard let logURL else { return }
        let now = ProcessInfo.processInfo.systemUptime
        func ms(_ s: SampleStats) -> [String: Any] { ["count": s.count, "median": s.median * 1000, "p95": s.p95 * 1000, "worst": s.worst * 1000] }
        let span = intervals.reduce(0, +)
        let first = marks.first
        let summary: [String: Any] = [
            "log": logURL.lastPathComponent,
            "started_utc": ISO8601DateFormatter().string(from: started),
            "duration_s": now - startUptime,
            "available": available, "authorization": authorization,
            "connects": connects, "disconnects": disconnects, "last_error": lastError,
            "samples": samples, "sensor_locations": locations,
            "rate_hz": span > 0 ? Double(intervals.count) / span : 0,
            "interval_ms": ms(SampleStats(intervals)),
            "arrival_interval_ms": ms(SampleStats(arrivalIntervals)),
            "arrival_age_ms_if_clocks_agree": ms(SampleStats(ages)),
            "marks": marks.enumerated().map { i, m -> [String: Any] in
                ["index": i + 1, "yaw_deg": m.yaw, "minutes_after_first": (m.uptime - (first?.uptime ?? m.uptime)) / 60,
                 "diff_from_first_deg": Self.yawDifference(m.yaw, from: first?.yaw ?? m.yaw)]
            },
            "nods": nods, "shakes": shakes,
            "detector_thresholds_guessed": NodShakeDetector.Thresholds.json,
            "input_at_start": input?.json ?? NSNull(),
            "input_looked_like_airpods": input?.looksLikeAirPods ?? NSNull(),
        ]
        let out = URL(fileURLWithPath: logURL.deletingPathExtension().path + "-summary.json")
        if let data = try? JSONSerialization.data(withJSONObject: summary, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: out)
        }
    }

    // MARK: - Pure helpers

    /// `later - first` in degrees, wrapped into (-180, 180]: 179° then -179° is +2°, not -358°.
    nonisolated static func yawDifference(_ later: Double, from first: Double) -> Double {
        var d = (later - first).truncatingRemainder(dividingBy: 360)
        if d > 180 { d -= 360 } else if d <= -180 { d += 360 }
        return d
    }

    private static func words(_ s: CMAuthorizationStatus) -> String {
        switch s {
        case .notDetermined: return "not asked yet"
        case .restricted: return "restricted"
        case .denied: return "denied (System Settings › Privacy & Security › Motion & Fitness)"
        case .authorized: return "allowed"
        @unknown default: return "unknown (\(s.rawValue))"
        }
    }

    private static func words(_ l: CMDeviceMotion.SensorLocation) -> String {
        switch l {
        case .default: return "default"
        case .headphoneLeft: return "left"
        case .headphoneRight: return "right"
        @unknown default: return "unknown (\(l.rawValue))"
        }
    }
}

/// The delegate must be an NSObject; this one hands connect and disconnect to the model. It is called on the
/// motion queue, which is the main queue here.
private final class DelegateBridge: NSObject, CMHeadphoneMotionManagerDelegate {
    weak var owner: HeadphoneMotion?
    init(_ owner: HeadphoneMotion) { self.owner = owner }
    func headphoneMotionManagerDidConnect(_ manager: CMHeadphoneMotionManager) {
        MainActor.assumeIsolated { owner?.connected(true) }
    }
    func headphoneMotionManagerDidDisconnect(_ manager: CMHeadphoneMotionManager) {
        MainActor.assumeIsolated { owner?.connected(false) }
    }
}

/// Median, 95th percentile (nearest rank) and worst of a list; zeros when empty.
struct SampleStats {
    var count = 0, median = 0.0, p95 = 0.0, worst = 0.0
    init(_ xs: [Double]) {
        guard !xs.isEmpty else { return }
        let s = xs.sorted()
        func rank(_ p: Double) -> Double { s[max(0, Int((p * Double(s.count)).rounded(.up)) - 1)] }
        count = s.count; median = rank(0.5); p95 = rank(0.95); worst = s[s.count - 1]
    }
}

/// The Mac's default input device, read from CoreAudio's device properties. This needs no permission and does not
/// open the microphone.
struct AudioInputDevice {
    var name: String
    var transport: String
    var bluetooth: Bool
    var looksLikeAirPods: Bool { bluetooth || name.localizedCaseInsensitiveContains("airpods") }
    var json: [String: Any] { ["name": name, "transport": transport, "bluetooth": bluetooth, "looks_like_airpods": looksLikeAirPods] }

    static func current() -> AudioInputDevice? {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var id = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id) == noErr, id != 0 else { return nil }
        var kind: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        addr.mSelector = kAudioDevicePropertyTransportType
        _ = AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &kind)
        var cfName: Unmanaged<CFString>?
        size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        addr.mSelector = kAudioObjectPropertyName
        _ = AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &cfName)
        let name = cfName?.takeRetainedValue() as String? ?? "unnamed"
        let bt = kind == kAudioDeviceTransportTypeBluetooth || kind == kAudioDeviceTransportTypeBluetoothLE
        let words: String
        switch kind {
        case kAudioDeviceTransportTypeBuiltIn: words = "built-in"
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: words = "Bluetooth"
        case kAudioDeviceTransportTypeUSB: words = "USB"
        case kAudioDeviceTransportTypeVirtual: words = "virtual"
        case kAudioDeviceTransportTypeAggregate: words = "aggregate"
        default: words = "transport \(kind)"
        }
        return AudioInputDevice(name: name, transport: words, bluetooth: bt)
    }
}

/// Nods and shakes from rotation rates alone (rad/s), so it can be checked on scripted input.
///
/// A swing is a run of samples turning one way on one axis. It counts when its peak rate and the angle it covers
/// are both large enough. A nod is two opposite pitch swings (down-up or up-down), a shake three alternating yaw
/// swings (left-right-left or right-left-right), each within a time limit and with little turning on the other axis
/// meanwhile. A slow look, a single jolt and walking sway produce one swing, swings too small, or none.
struct NodShakeDetector {
    enum Gesture: String { case nod, shake }

    /// GUESSES, not measured: the AirPods session is what will set them. All thresholds live here.
    enum Thresholds {
        static let enterRate = 0.3        // rad/s: a swing begins above this
        static let peakRate = 0.8         // rad/s: a swing's peak must reach this (about 46 °/s)
        static let minAngle = 6 * Double.pi / 180   // a swing must cover at least 6°
        static let nodWindow = 0.6        // s: first nod swing's start to second's end
        static let shakeWindow = 1.0      // s: first shake swing's start to third's end
        static let crossRatio = 0.5       // the other axis may peak at most at half the gesture's smallest peak
        static let maxStep = 0.1          // s: a longer gap between samples counts as this, for the angle
        static var json: [String: Any] {
            ["enterRate": enterRate, "peakRate": peakRate, "minAngleDeg": minAngle * 180 / .pi, "nodWindow": nodWindow,
             "shakeWindow": shakeWindow, "crossRatio": crossRatio]
        }
    }

    private struct Swing { var sign: Double; var start: Double; var end: Double; var peak: Double; var angle: Double; var other: Double }

    private var open: [Swing?] = [nil, nil]       // the swing in progress on pitch (0) and yaw (1)
    private var done: [[Swing]] = [[], []]        // recent completed swings that counted
    private var lastT: Double?

    mutating func step(t: Double, pitchRate: Double, yawRate: Double) -> Gesture? {
        let dt = min(max(t - (lastT ?? t), 0), Thresholds.maxStep)
        lastT = t
        let rates = [pitchRate, yawRate]
        var found: Gesture?
        for axis in 0..<2 {
            let r = rates[axis], other = abs(rates[1 - axis])
            let sign: Double = abs(r) > Thresholds.enterRate ? (r > 0 ? 1 : -1) : 0
            if var s = open[axis], s.sign == sign {
                s.end = t; s.peak = max(s.peak, abs(r)); s.angle += abs(r) * dt; s.other = max(s.other, other)
                open[axis] = s
                continue
            }
            if let s = open[axis] { found = close(s, axis: axis, t: t) ?? found }
            open[axis] = sign == 0 ? nil : Swing(sign: sign, start: t, end: t, peak: abs(r), angle: abs(r) * dt, other: other)
        }
        return found
    }

    private mutating func close(_ s: Swing, axis: Int, t: Double) -> Gesture? {
        guard s.peak >= Thresholds.peakRate, s.angle >= Thresholds.minAngle else { return nil }
        let window = axis == 0 ? Thresholds.nodWindow : Thresholds.shakeWindow
        let need = axis == 0 ? 2 : 3
        done[axis].append(s)
        done[axis].removeAll { s.end - $0.start > window }
        let run = done[axis].suffix(need)
        guard run.count == need else { return nil }
        let r = Array(run)
        for i in 1..<r.count where r[i].sign == r[i - 1].sign { return nil }
        let smallest = r.map(\.peak).min()!, cross = r.map(\.other).max()!
        guard cross <= Thresholds.crossRatio * smallest else { return nil }
        done = [[], []]
        return axis == 0 ? .nod : .shake
    }
}

// MARK: - Self-check (pure parts only; CoreMotion is never touched)

extension HeadphoneMotion {
    static func selfCheck() -> [String: Any] {
        var out: [String: Any] = [:]
        var ok = true
        func check(_ name: String, _ pass: Bool) { out[name] = pass; ok = ok && pass }

        /// Runs the detector over `seconds` at `hz` and returns what it found.
        func run(_ seconds: Double, hz: Double = 50, _ rates: (Double) -> (pitch: Double, yaw: Double)) -> [NodShakeDetector.Gesture] {
            var d = NodShakeDetector(), found: [NodShakeDetector.Gesture] = []
            for i in 0...Int(seconds * hz) {
                let t = 100 + Double(i) / hz, r = rates(t - 100)
                if let g = d.step(t: t, pitchRate: r.pitch, yawRate: r.yaw) { found.append(g) }
            }
            return found
        }
        func bump(_ t: Double, from a: Double, length: Double, peak: Double) -> Double {
            t < a || t > a + length ? 0 : peak * sin(.pi * (t - a) / length)
        }
        // a nod: down then up in 0.5 s, 18° each way, a little yaw wobble
        let nod: (Double) -> (pitch: Double, yaw: Double) = { t in (t > 0.2 && t < 0.7 ? -2 * sin(2 * .pi * (t - 0.2) / 0.5) : 0, 0.1 * sin(9 * t)) }
        check("nodFound", run(1.5, nod) == [.nod])
        check("nodFoundAt25Hz", run(1.5, hz: 25, nod) == [.nod])
        check("threeNods", run(2.5) { t in (t < 1.5 ? -2 * sin(2 * .pi * t / 0.5) : 0, 0) } == [.nod, .nod, .nod])
        // a shake: left-right-left, 20° each side, in 0.7 s
        check("shakeFound", run(1.5) { t in (0.1 * sin(7 * t), t > 0.2 && t < 0.9 ? 3.1 * cos(2 * .pi * (t - 0.2) / 0.7) : 0) } == [.shake])
        // a smooth look 40° to one side in 0.8 s, a pause, and back: one swing at a time
        check("lookAsideIsNeither", run(4) { t in (0, bump(t, from: 0.5, length: 0.8, peak: 1.37) - bump(t, from: 2.3, length: 0.8, peak: 1.37)) }.isEmpty)
        // a single jolt: one sample at 3 rad/s and a small rebound (about 3° in all)
        check("joltIsNeither", run(1) { t in (abs(t - 0.5) < 0.01 ? 3 : (abs(t - 0.52) < 0.01 ? -1 : 0), 0) }.isEmpty)
        // walking: 2 Hz pitch bob and 1 Hz yaw sway with jitter, for 10 s
        check("walkingIsNeither", run(10) { t in
            let n = sin(t * 91.7) * 0.15
            return (0.4 * sin(2 * .pi * 2 * t) + n, 0.3 * sin(2 * .pi * t) - n)
        }.isEmpty)
        // a nod made while turning the head fast: not a nod
        check("nodWhileTurningIsNeither", run(1.5) { t in (nod(t).0, t > 0.2 && t < 0.7 ? 1.5 : 0) }.isEmpty)

        // interval statistics, nearest rank
        let s = SampleStats(Array(repeating: 0.02, count: 18) + [0.04, 0.1])
        check("intervalStats", s.count == 20 && s.median == 0.02 && s.p95 == 0.04 && s.worst == 0.1)
        check("emptyStats", SampleStats([]).count == 0 && SampleStats([]).worst == 0)

        // drift across the ±180° wrap
        func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-9 }
        check("driftAcrossWrap", near(yawDifference(-179, from: 179), 2) && near(yawDifference(179, from: -179), -2))
        check("driftPlain", near(yawDifference(12.5, from: 10), 2.5) && near(yawDifference(10, from: 10), 0) && near(yawDifference(-10, from: 30), -40))
        check("driftFarWrap", near(yawDifference(170, from: -170), -20) && near(yawDifference(540, from: 0), 180))

        // start() refuses in an automated run. It is only called when this is one, so the check itself can never
        // start CoreMotion.
        if isAutomatedRun {
            let m = HeadphoneMotion()
            check("refusesInAutomatedRun", m.start() == false && !m.isOn && m.manager == nil && !m.warning.isEmpty)
        } else {
            check("refusesInAutomatedRun", false)
        }
        out["thresholdsAreGuesses"] = NodShakeDetector.Thresholds.json
        out["pass"] = ok
        return out
    }
}
