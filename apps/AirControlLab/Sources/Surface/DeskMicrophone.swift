// The microphone as a desk sensor: knocks and taps on the desk, with the host time they began.
//
// The audio goes through `KnockDetector` (the `ACSurface` package: pure, tested on synthetic sounds only, NOT yet
// tuned on a real desk). This file only gets the samples there, on the right clock, and the onsets back to the
// main thread. Nothing here runs at launch or in an automated run: the microphone is opened by `start()` alone,
// and `start()` is only ever called from something the person did.
import ACSurface
import AVFoundation
import Foundation

/// Listens to the desk through the Mac's default input and reports `SoundOnset`s.
///
/// * Time: every onset is in seconds on the `mach_absolute_time` clock (the clock of
///   `ProcessInfo.processInfo.systemUptime` and `CACurrentMediaTime()`), taken from the tap buffer's
///   `AVAudioTime.hostTime` minus the input latency the device reports (`inputLatency`). So an onset can be laid
///   next to a camera frame's time directly.
/// * Delay: an onset is reported `Tuning.analysisMs` (50 ms) after it began, plus however long the tap buffer is
///   (AVAudioEngine on macOS often delivers about 100 ms at a time, whatever is asked). Its `time` is not delayed.
/// * Own sounds: pass the host times at which the app's feedback sounds will be in the air to `expectOwnSound`.
/// * `recordTo`: also writes the raw mono audio (32-bit float CAF at the input's rate) and, next to it, a JSON
///   file with the host time of the first sample, so real knocks can be replayed through the detector to tune it.
///   Pass a path under the git-ignored `data/captures/`.
@MainActor final class DeskMicrophone {
    enum State: Equatable {
        case idle
        /// Waiting for the person to answer the microphone prompt.
        case askingPermission
        case listening
        /// It will not listen, and why (in words the person can act on).
        case unavailable(String)
    }

    enum Failure: Error, Equatable, CustomStringConvertible {
        case automatedRun, notAllowed, noInput, engine(String), recording(String)
        var description: String {
            switch self {
            case .automatedRun: return "The desk microphone does not start in an automated run."
            case .notAllowed: return "The microphone is not allowed for Air Control Lab (System Settings › Privacy & Security › Microphone)."
            case .noInput: return "There is no microphone input."
            case .engine(let s): return "The microphone did not start: \(s)"
            case .recording(let s): return "The recording could not be written: \(s)"
            }
        }
    }

    /// Onsets as they are finished, in order, on the main actor.
    var onOnsets: (([SoundOnset]) -> Void)?
    /// The measurements behind every onset (for a tuning view or a log), on the main actor.
    var onFeatures: (([KnockDetector.Features]) -> Void)?
    /// Where to write the raw audio, or nil. Read by `start()`.
    var recordTo: URL?
    let tuning: KnockDetector.Tuning
    private(set) var state: State = .idle
    /// Seconds subtracted from the buffers' host times: the input device's latency as AVAudioEngine reports it.
    private(set) var inputLatency: Double = 0
    private(set) var sampleRate: Double = 0

    /// How many audio engines this class ever made in this process (the self-test expects 0).
    private(set) static var enginesMade = 0

    private var engine: AVAudioEngine?
    private var pipe: KnockPipe?
    private var observer: NSObjectProtocol?
    /// Bumped by every start and stop: what an earlier session delivers late is dropped.
    private var session = 0

    /// Makes nothing and asks for nothing: the microphone is opened by `start()` only.
    init(tuning: KnockDetector.Tuning = .init()) { self.tuning = tuning }

    /// Starts listening. ONLY EVER CALL THIS FROM A USER ACTION (a button, a menu item, a gesture the person made to
    /// turn desk sounds on): it may raise the system's microphone prompt and it lights the microphone indicator.
    /// Never at launch, never from a self-test or a snapshot (it refuses in an automated run).
    /// Throws when it cannot start now; when the prompt is still to be answered, it returns with
    /// `state == .askingPermission` and starts (or becomes `.unavailable`) once the person answers.
    func start() throws {
        if state == .listening || state == .askingPermission { return }
        guard !Dictation.isAutomatedRun else { state = .unavailable(Failure.automatedRun.description); throw Failure.automatedRun }
        session += 1
        let s = session
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            try begin()
        case .notDetermined:
            state = .askingPermission
            AVCaptureDevice.requestAccess(for: .audio) { ok in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { [weak self] in
                        guard let self, self.session == s, self.state == .askingPermission else { return }
                        guard ok else { self.state = .unavailable(Failure.notAllowed.description); return }
                        do { try self.begin() } catch { self.state = .unavailable("\(error)") }
                    }
                }
            }
        default:
            state = .unavailable(Failure.notAllowed.description)
            throw Failure.notAllowed
        }
    }

    /// Stops listening now and closes the recording. No callback after this.
    func stop() {
        session += 1
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        if let engine {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
        }
        engine = nil
        pipe?.close()
        pipe = nil
        if state != .idle { state = .idle }
    }

    /// Host times (`CACurrentMediaTime()` seconds) between which the app's own sound will be in the air: onsets
    /// heard then get confidence 0. Pass the time the sound is scheduled plus the output latency, to its end.
    func expectOwnSound(from: Double, to: Double) {
        pipe?.expectOwnSound(from: from, to: to)
    }

    // MARK: -

    private func begin() throws {
        let engine = AVAudioEngine()
        Self.enginesMade += 1
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { state = .unavailable(Failure.noInput.description); throw Failure.noInput }
        let latency = max(0, input.presentationLatency)
        var file: AVAudioFile?
        if let url = recordTo {
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                guard let mono = AVAudioFormat(standardFormatWithSampleRate: format.sampleRate, channels: 1) else { throw Failure.recording("no mono format") }
                file = try AVAudioFile(forWriting: url, settings: mono.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            } catch {
                let f = Failure.recording(error.localizedDescription)
                state = .unavailable(f.description)
                throw f
            }
        }
        let s = session
        let pipe = KnockPipe(sampleRate: format.sampleRate, tuning: tuning, latency: latency, file: file, sidecar: recordTo.map { $0.appendingPathExtension("json") },
                        deliver: { [weak self] onsets, features in
                            guard let self, self.session == s else { return }
                            if !features.isEmpty { self.onFeatures?(features) }
                            if !onsets.isEmpty { self.onOnsets?(onsets) }
                        })
        input.installTap(onBus: 0, bufferSize: 512, format: format, block: Self.tap(pipe))
        engine.prepare()
        do { try engine.start() } catch {
            input.removeTap(onBus: 0)
            pipe.close()
            let f = Failure.engine(error.localizedDescription)
            state = .unavailable(f.description)
            throw f
        }
        // another input chosen, a headset plugged in: the format and the latency are stale; stop and say so
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.session == s else { return }
                self.stop()
                self.state = .unavailable("The microphone changed. Turn desk sounds on again.")
            }
        }
        self.engine = engine
        self.pipe = pipe
        inputLatency = latency
        sampleRate = format.sampleRate
        state = .listening
    }

    /// Off the main thread: the audio tap.
    nonisolated private static func tap(_ pipe: KnockPipe) -> AVAudioNodeTapBlock {
        { buffer, when in pipe.handle(buffer, when) }
    }

    // MARK: pure helpers (the self-check exercises these, and only these)

    /// Seconds on the `mach_absolute_time` clock for a host time in ticks, given the timebase.
    nonisolated static func seconds(hostTime: UInt64, numer: UInt32, denom: UInt32) -> Double {
        Double(hostTime) * Double(numer) / Double(denom) / 1e9
    }

    nonisolated static func seconds(hostTime: UInt64) -> Double {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return seconds(hostTime: hostTime, numer: info.numer, denom: info.denom)
    }

    /// Host time (seconds) at which the first sample of a buffer reached the microphone: the buffer's host time
    /// when it has one, else `now` minus the buffer's length; minus the input latency either way.
    nonisolated static func firstSampleTime(hostSeconds: Double?, now: Double, frames: Int, sampleRate: Double, latency: Double) -> Double {
        (hostSeconds ?? (now - Double(frames) / sampleRate)) - latency
    }

    /// The mean of the channels, sample by sample, into `out` (which must hold `frames`).
    nonisolated static func downmix(_ channels: [UnsafePointer<Float>], frames: Int, into out: UnsafeMutablePointer<Float>) {
        guard let first = channels.first else { out.update(repeating: 0, count: frames); return }
        out.update(from: first, count: frames)
        guard channels.count > 1 else { return }
        for c in channels.dropFirst() { for i in 0..<frames { out[i] += c[i] } }
        let g = 1 / Float(channels.count)
        for i in 0..<frames { out[i] *= g }
    }

    /// Pure checks: time conversion and downmix. Starts no audio engine and asks for no permission.
    static func selfCheck() -> [String: Any] {
        var out: [String: Any] = [:]
        var ok = true
        func check(_ name: String, _ pass: Bool, _ seen: Any = "") { out[name] = ["pass": pass, "seen": "\(seen)"]; ok = ok && pass }
        // Apple silicon's timebase is 125/3 (24 MHz ticks); Intel's is 1/1 (nanoseconds)
        let a = seconds(hostTime: 24_000_000, numer: 125, denom: 3), b = seconds(hostTime: 1_500_000_000, numer: 1, denom: 1)
        check("hostTicksToSeconds", abs(a - 1) < 1e-12 && abs(b - 1.5) < 1e-12, "\(a) \(b)")
        let uptime = ProcessInfo.processInfo.systemUptime, mach = seconds(hostTime: mach_absolute_time())
        check("sameClockAsUptime", abs(mach - uptime) < 0.05, String(format: "mach %.4f uptime %.4f", mach, uptime))
        let withHost = firstSampleTime(hostSeconds: 10, now: 99, frames: 4800, sampleRate: 48_000, latency: 0.012)
        let without = firstSampleTime(hostSeconds: nil, now: 10.1, frames: 4800, sampleRate: 48_000, latency: 0.012)
        check("latencySubtracted", abs(withHost - 9.988) < 1e-12 && abs(without - 9.988) < 1e-12, "\(withHost) \(without)")
        let left: [Float] = [1, 1, 1, -1], right: [Float] = [0, 0.5, 1, 1]
        var mixed = [Float](repeating: 9, count: 4), mono = [Float](repeating: 9, count: 4)
        left.withUnsafeBufferPointer { l in
            right.withUnsafeBufferPointer { r in
                mixed.withUnsafeMutableBufferPointer { downmix([l.baseAddress!, r.baseAddress!], frames: 4, into: $0.baseAddress!) }
                mono.withUnsafeMutableBufferPointer { downmix([l.baseAddress!], frames: 4, into: $0.baseAddress!) }
            }
        }
        check("downmixStereo", mixed == [0.5, 0.75, 1, 0], mixed)
        check("downmixMono", mono == left, mono)
        check("noEngineMade", enginesMade == 0, enginesMade)
        out["pass"] = ok
        return out
    }
}

/// What lives on the audio tap's thread: the detector, a scratch buffer, the recording. The tap's thread is not
/// Core Audio's real-time thread, so a short lock with the main thread (`expectOwnSound`) is acceptable here.
private final class KnockPipe: @unchecked Sendable {
    private let lock = NSLock()
    private var detector: KnockDetector
    private let collector = Collector()
    private var mono: [Float] = []
    private var file: AVAudioFile?
    private var fileBuffer: AVAudioPCMBuffer?
    private let sidecar: URL?
    private var wroteSidecar = false
    private let latency: Double
    private let sampleRate: Double
    private let deliver: @MainActor ([SoundOnset], [KnockDetector.Features]) -> Void

    private final class Collector { var features: [KnockDetector.Features] = [] }

    init(sampleRate: Double, tuning: KnockDetector.Tuning, latency: Double, file: AVAudioFile?, sidecar: URL?,
         deliver: @escaping @MainActor ([SoundOnset], [KnockDetector.Features]) -> Void) {
        self.sampleRate = sampleRate
        self.latency = latency
        self.file = file
        self.sidecar = sidecar
        self.deliver = deliver
        detector = KnockDetector(sampleRate: sampleRate, tuning: tuning)
        let c = collector
        detector.onFeatures = { c.features.append($0) }
        mono.reserveCapacity(8192)
    }

    func expectOwnSound(from: Double, to: Double) {
        lock.lock(); defer { lock.unlock() }
        detector.expectOwnSound(from: from, to: to)
    }

    func close() {
        lock.lock(); defer { lock.unlock() }
        file = nil      // AVAudioFile closes when released
    }

    func handle(_ buffer: AVAudioPCMBuffer, _ when: AVAudioTime) {
        let frames = Int(buffer.frameLength)
        guard frames > 0, let data = buffer.floatChannelData else { return }
        let channels = (0..<Int(buffer.format.channelCount)).map { UnsafePointer(data[$0]) }
        if mono.count < frames { mono = [Float](repeating: 0, count: frames) }
        mono.withUnsafeMutableBufferPointer { DeskMicrophone.downmix(channels, frames: frames, into: $0.baseAddress!) }
        let host = when.isHostTimeValid ? DeskMicrophone.seconds(hostTime: when.hostTime) : nil
        let first = DeskMicrophone.firstSampleTime(hostSeconds: host, now: DeskMicrophone.seconds(hostTime: mach_absolute_time()),
                                                   frames: frames, sampleRate: sampleRate, latency: latency)
        lock.lock()
        let onsets = mono.withUnsafeBufferPointer { detector.process(UnsafeBufferPointer(rebasing: $0[0..<frames]), hostTime: first) }
        let features = collector.features
        collector.features.removeAll(keepingCapacity: true)
        record(frames: frames, firstSampleTime: first)
        lock.unlock()
        guard !onsets.isEmpty || !features.isEmpty else { return }
        let deliver = self.deliver
        DispatchQueue.main.async { MainActor.assumeIsolated { deliver(onsets, features) } }
    }

    /// Under the lock.
    private func record(frames: Int, firstSampleTime: Double) {
        guard let file else { return }
        if fileBuffer == nil || Int(fileBuffer!.frameCapacity) < frames {
            fileBuffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(max(frames, 4096)))
        }
        guard let fb = fileBuffer, let out = fb.floatChannelData else { return }
        mono.withUnsafeBufferPointer { out[0].update(from: $0.baseAddress!, count: frames) }
        fb.frameLength = AVAudioFrameCount(frames)
        do { try file.write(from: fb) } catch { self.file = nil }
        if !wroteSidecar, let sidecar {
            wroteSidecar = true
            let info: [String: Any] = ["sampleRate": sampleRate, "firstSampleHostTime": firstSampleTime, "inputLatency": latency,
                                       "clock": "mach_absolute_time seconds (CACurrentMediaTime), input latency already subtracted",
                                       "channels": "mean of the input's channels", "tuning": "KnockDetector.Tuning() defaults unless noted"]
            if let data = try? JSONSerialization.data(withJSONObject: info, options: [.prettyPrinted, .sortedKeys]) { try? data.write(to: sidecar) }
        }
    }
}
