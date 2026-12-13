import ACWire
import AVFoundation
import Foundation
import Observation
import os

/// Plays a take (`track.acrec` + optional `video.mp4`) in real time by `captureTimeNs`.
///
/// One master clock on the host timeline (`anchorMedia + (now - anchorHost) * rate`) drives the packet feeder
/// (a 2 ms timer on its own queue, every packet goes through the engine). The video is a slave: it is started
/// with `setRate(_:time:atHostTime:)` on the same host clock, and a 4 Hz check moves the master onto the video's
/// own time when they drift apart, so the skeleton always matches the frame on screen.
@MainActor @Observable final class ReplaySource: HandSource {
    let kind = SourceKind.replay
    private(set) var status = "No take loaded"
    private(set) var isActive = false
    private(set) var folder: URL?
    private(set) var duration = 0.0
    private(set) var isPlaying = true
    private(set) var rate = 1.0
    private(set) var packetCount = 0
    @ObservationIgnored let player = AVPlayer()
    private(set) var hasVideo = false

    @ObservationIgnored private var packets: [HandPacket] = []
    @ObservationIgnored private var times: [Double] = []
    @ObservationIgnored private let clock = MasterClock()
    @ObservationIgnored private var feeder: ReplayFeeder?
    @ObservationIgnored private var driftTimer: Timer?
    @ObservationIgnored private weak var pipeline: HandPipeline?
    @ObservationIgnored private var seekInFlight = false
    @ObservationIgnored private var pendingSeek: Double?
    @ObservationIgnored private var loadToken = 0
    /// Between asking for a take and having it there is no take to play: the transport (play, pause, speed,
    /// scrubbing) then changes what the take will do once it is there, and starts no clock (review 08, finding
    /// 18: play pressed while loading ran the clock of an empty take, and a scrub was thrown away).
    @ObservationIgnored private var installed = false
    /// Where a seek asked for while loading wants that take to start. It belongs to that load and goes with it.
    @ObservationIgnored private var requestedStart: Double?
    /// A take was asked for and has not arrived yet (false once it is installed or could not be read).
    @ObservationIgnored private var loading = false
    @ObservationIgnored private var statusObservation: NSKeyValueObservation?

    init(folder: URL?) {
        self.folder = folder
        player.automaticallyWaitsToMinimizeStalling = false
        player.actionAtItemEnd = .pause
        player.isMuted = true
    }

    /// Current position on the take's timeline, seconds. Safe from any thread.
    nonisolated func currentTime() -> Double { clock.playhead(at: hostNow()) }

    func start(pipeline: HandPipeline) {
        self.pipeline = pipeline
        isActive = true
        // a paused or slowed player, or a take with a hole in it, legitimately delivers nothing for a while
        pipeline.staleAfter = .infinity
        load(folder)
    }

    func stop() {
        isActive = false
        loadToken += 1              // whatever the player or the feeder still has to say is about a take no longer played
        installed = false; requestedStart = nil; loading = false
        feeder?.stop(); feeder = nil
        driftTimer?.invalidate(); driftTimer = nil
        statusObservation = nil
        seekInFlight = false; pendingSeek = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        pipeline?.staleAfter = HandPipeline.liveStaleAfter
    }

    /// Every callback of the player and the feeder carries the number of the load it belongs to and does
    /// nothing once another take has been loaded (review 06, finding 16: the end of take A, arriving after
    /// take B was installed, used to seek B to its start).
    ///
    /// The take being replaced goes at the request, whole, not when the next one is ready (review 07, finding
    /// 11): the pipeline takes nothing more from its feeder (one already inside a tick included) and shows none
    /// of its hands, its picture leaves the player, its drift check stops, its clock is parked. A take that
    /// then cannot be read leaves an empty player and its error, not the old take under a new name.
    func load(_ url: URL?, startAt: Double = 0) {
        loadToken += 1
        let token = loadToken
        folder = url
        installed = false; requestedStart = nil; loading = url != nil
        feeder?.stop(); feeder = nil
        statusObservation = nil
        seekInFlight = false; pendingSeek = nil
        driftTimer?.invalidate(); driftTimer = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        packets = []; times = []; packetCount = 0; duration = 0; hasVideo = false
        clock.set(media: 0, host: hostNow(), rate: rate, playing: false)
        if isActive { _ = pipeline?.reset(newSource: true) }
        guard let url else { status = "No take found: choose a folder with track.acrec"; return }
        status = "Loading \(url.lastPathComponent)…"
        let acrec = url.appendingPathComponent("track.acrec"), video = url.appendingPathComponent("video.mp4")
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try TrackRecording.read(acrec) }
            DispatchQueue.main.async { [weak self] in
                guard let self, token == self.loadToken, self.isActive else { return }
                switch result {
                case .failure(let e):
                    // nothing will be installed: a seek asked for meanwhile has nothing to apply to
                    self.loading = false; self.requestedStart = nil
                    self.status = "Cannot read \(acrec.lastPathComponent): \(e.localizedDescription)"
                case .success(let ps):
                    self.install(ps, video: FileManager.default.fileExists(atPath: video.path) ? video : nil, name: url.lastPathComponent, startAt: startAt)
                }
            }
        }
    }

    private func install(_ ps: [HandPacket], video: URL?, name: String, startAt: Double) {
        let token = loadToken
        let sorted = ps.sorted { $0.captureTimeNs < $1.captureTimeNs }
        packets = sorted
        times = sorted.map { Double($0.captureTimeNs) * 1e-9 }
        packetCount = sorted.count
        duration = (times.last ?? 0) + 0.05
        feeder?.end = duration
        hasVideo = video != nil
        if let video {
            let item = AVPlayerItem(url: video)
            player.replaceCurrentItem(with: item)
            statusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
                guard item.status == .readyToPlay else { return }
                DispatchQueue.main.async {
                    guard let self, self.isActive, self.loadToken == token else { return }
                    self.seek(to: self.clock.playhead(at: hostNow()))
                }
            }
            let asset = item.asset
            asset.loadValuesAsynchronously(forKeys: ["duration"]) { [weak self] in
                let d = asset.duration
                guard d.isNumeric else { return }
                DispatchQueue.main.async {
                    guard let self, self.loadToken == token else { return }
                    self.duration = max(self.duration, d.seconds)
                    self.feeder?.setEnd(self.duration)
                }
            }
        } else {
            player.replaceCurrentItem(with: nil)
        }
        status = "\(name) · \(sorted.count) packets\(video == nil ? " · no video" : "")"
        if let pipeline {
            let f = ReplayFeeder(packets: packets, times: times, clock: clock, pipeline: pipeline, end: duration)
            f.onEnd = { [weak self, weak f] in
                DispatchQueue.main.async { if let self, self.loadToken == token, self.feeder === f { self.loopToStart() } }
            }
            feeder = f
        }
        driftTimer?.invalidate()
        driftTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            DispatchQueue.main.async { if let self, self.loadToken == token { self.checkDrift() } }
        }
        // the place to start at is set (the clock, and the feeder's position, which it takes on its own queue)
        // before the feeder's timer is started: its first tick is then already there, not at the take's start
        installed = true; loading = false
        seek(to: requestedStart ?? startAt)
        requestedStart = nil
        feeder?.start()
    }

    // MARK: transport (main thread)

    func togglePlay() { isPlaying ? pause() : play() }

    func play() {
        guard !isPlaying else { return }
        isPlaying = true
        guard installed else { return }         // the take plays when it is there
        startPlayback(at: clock.playhead(at: hostNow()))
    }

    func pause() {
        guard isPlaying else { return }
        isPlaying = false
        guard installed else { return }
        let t = clock.playhead(at: hostNow())
        clock.set(media: t, host: hostNow(), rate: rate, playing: false)
        player.pause()
        if hasVideo { player.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) }
    }

    func setRate(_ r: Double) {
        rate = r
        if isPlaying, installed { startPlayback(at: clock.playhead(at: hostNow())) } else { clock.setRate(r) }
    }

    /// Seek (scrubbing calls this continuously; seeks are coalesced while the video is busy).
    func seek(to t: Double) {
        dlog("seek \(t) inflight=\(seekInFlight) playing=\(isPlaying) installed=\(installed)")
        guard installed else {
            // loading: the place is kept for this take (its length is not known yet); no take asked for: nothing to seek
            if loading, isActive { requestedStart = max(0, t) }
            return
        }
        let t = min(max(0, t), max(duration - 0.05, 0))
        clock.set(media: t, host: hostNow(), rate: rate, playing: false)
        feeder?.reposition(to: t)
        guard hasVideo else { if isPlaying { startPlayback(at: t) }; return }
        if seekInFlight { pendingSeek = t; return }
        seekInFlight = true
        player.pause()
        let token = loadToken
        player.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.loadToken == token else { return }
                self.seekInFlight = false
                if let p = self.pendingSeek { self.pendingSeek = nil; self.seek(to: p); return }
                if self.isPlaying { self.startPlayback(at: t) }
            }
        }
    }

    private func loopToStart() {
        guard isActive else { return }
        seek(to: 0)
    }

    private func startPlayback(at t: Double) {
        dlog("startPlayback \(t) status=\(player.currentItem?.status.rawValue ?? -1)")
        let lead = hasVideo ? 0.08 : 0
        let start = hostNow() + lead
        clock.set(media: t, host: start, rate: rate, playing: true)
        if hasVideo {
            guard player.currentItem?.status == .readyToPlay else {
                // not decodable yet: run the packets on the host clock now, sync the video once it is ready
                clock.set(media: t, host: hostNow(), rate: rate, playing: true)
                return
            }
            player.setRate(Float(rate), time: CMTime(seconds: t, preferredTimescale: 240_000),
                           atHostTime: CMTime(seconds: start, preferredTimescale: 1_000_000_000))
        }
    }

    /// Keep the master on the video's clock (the picture is what the eye checks the skeleton against).
    private func checkDrift() {
        guard isActive, hasVideo, isPlaying, !seekInFlight, player.currentItem?.status == .readyToPlay else { return }
        if player.rate == 0 { seek(to: clock.playhead(at: hostNow())); return }
        let now = hostNow()
        let v = player.currentTime().seconds
        let m = clock.playhead(at: now)
        guard v.isFinite else { return }
        dlog(String(format: "drift video %.3f master %.3f rate %.2f", v, m, player.rate))
        if abs(v - m) > 0.025, abs(v - m) < 2 { clock.set(media: v, host: now, rate: rate, playing: true) }
    }

}

/// The replay's master clock; shared between the main thread and the feeder queue.
final class MasterClock: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock()
    private var media = 0.0, host = 0.0, rate = 1.0, playing = false

    func playhead(at now: Double) -> Double {
        lock.withLockUnchecked { playing ? media + max(0, now - host) * rate : media }
    }

    func set(media m: Double, host h: Double, rate r: Double, playing p: Bool) {
        lock.withLockUnchecked { media = m; host = h; rate = r; playing = p }
    }

    func setRate(_ r: Double) { lock.withLockUnchecked { rate = r } }
}

/// Emits the packets whose capture time the master clock has passed. Owns its queue; every packet goes through
/// the pipeline (the engine's filters and pinch trigger must see the full stream).
final class ReplayFeeder: @unchecked Sendable {
    private let queue = DispatchQueue(label: "lab.replay.feeder", qos: .userInteractive)
    private let packets: [HandPacket]
    private let times: [Double]
    private let clock: MasterClock
    private weak var pipeline: HandPipeline?
    private let epoch: Int
    private var timer: DispatchSourceTimer?
    /// Stopped: nothing it still has queued (a tick, a jump) reaches the pipeline.
    private let stopped = OSAllocatedUnfairLock(initialState: false)
    private var cursor = 0
    private var loopPending = false
    private var ticks = 0
    var end: Double
    var onEnd: (() -> Void)?

    init(packets: [HandPacket], times: [Double], clock: MasterClock, pipeline: HandPipeline, end: Double) {
        self.packets = packets; self.times = times; self.clock = clock; self.pipeline = pipeline; self.end = end
        // a token of its own: whatever an earlier feeder (another take, or this take loaded again) still has
        // queued, packets or resets, no longer reaches the pipeline
        epoch = pipeline.reset(newSource: true)
    }

    func start() {
        let t = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        t.schedule(deadline: .now(), repeating: .milliseconds(2), leeway: .microseconds(500))
        t.setEventHandler { [weak self] in self?.tick() }
        timer = t
        t.resume()
    }

    func stop() { stopped.withLock { $0 = true }; timer?.cancel(); timer = nil }

    func setEnd(_ e: Double) { queue.async { self.end = e } }

    /// Jump: reset identities and filters, then warm them up on the quarter second before `t`. What happened
    /// in that quarter second is not reported (see `HandPipeline.reset`): a click just before the place
    /// jumped to is not a click made now, however often the place is scrubbed across.
    func reposition(to t: Double) {
        queue.async { [self] in
            guard !stopped.withLock({ $0 }) else { return }
            loopPending = false
            restart(at: t)
        }
    }

    private func restart(at t: Double) {
        let first = firstIndex(atOrAfter: t - 0.25)
        var last = first
        while last < packets.count, times[last] <= t { last += 1 }
        pipeline?.reset(epoch: epoch, warmUp: (first..<last).map { (packets[$0], times[$0]) })
        cursor = last
    }

    private func firstIndex(atOrAfter t: Double) -> Int {
        var lo = 0, hi = times.count
        while lo < hi { let m = (lo + hi) / 2; if times[m] < t { lo = m + 1 } else { hi = m } }
        return lo
    }

    private func emit(upTo t: Double) {
        guard let pipeline else { return }
        while cursor < packets.count, times[cursor] <= t {
            pipeline.ingest(packets[cursor], time: times[cursor], epoch: epoch)
            cursor += 1
        }
    }

    private func tick() {
        guard !packets.isEmpty, !stopped.withLock({ $0 }) else { return }
        let t = clock.playhead(at: hostNow())
        ticks += 1
        if ticks % 500 == 0 { dlog("feeder t=\(t) cursor=\(cursor) next=\(cursor < times.count ? times[cursor] : -1) end=\(end)") }
        if t >= end - 0.03 {
            if !loopPending { loopPending = true; onEnd?() }
            return
        }
        // the master moved back noticeably (drift correction onto the video): rewind
        if cursor > 0, t < times[cursor - 1] - 0.15 { restart(at: t) }
        emit(upTo: t)
    }
}

let debugReplay = ProcessInfo.processInfo.environment["AIRCONTROL_DEBUG"] != nil
func dlog(_ s: @autoclosure () -> String) {
    if debugReplay { FileHandle.standardError.write(String(format: "%.3f ", hostNow()).appending(s() + "\n").data(using: .utf8)!) }
}
