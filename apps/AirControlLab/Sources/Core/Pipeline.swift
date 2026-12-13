import ACInteraction
import ACWire
import Foundation
import os

/// Seconds on the host's monotonic clock (same base as CACurrentMediaTime and the CoreMedia host clock).
@inline(__always) func hostNow() -> Double {
    Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) * 1e-9
}

/// Values in a time window, for rates and percentiles.
struct WindowedSamples {
    var span: Double
    private(set) var items: [(t: Double, v: Double)] = []
    private var head = 0

    init(span: Double) { self.span = span }

    mutating func add(_ v: Double, at t: Double) {
        items.append((t, v))
        trim(now: t)
    }

    mutating func trim(now: Double) {
        while head < items.count, items[head].t < now - span { head += 1 }
        if head > 512 { items.removeFirst(head); head = 0 }
    }

    var values: ArraySlice<(t: Double, v: Double)> { items[head...] }
    var count: Int { items.count - head }

    func percentile(_ p: Double) -> Double? {
        let s = values.map(\.v).sorted()
        guard !s.isEmpty else { return nil }
        let k = min(s.count - 1, max(0, Int((Double(s.count - 1) * p).rounded())))
        return s[k]
    }

    var mean: Double? { count == 0 ? nil : values.reduce(0) { $0 + $1.v } / Double(count) }
}

/// What the views show about the active source. Built under the pipeline lock, read on the main thread.
struct SourceStats: Codable {
    var packetsPerSecond = 0.0
    var hands = 0
    var totalPackets = 0
    var lostPackets = 0
    var lossPercent = 0.0
    var deliveryMs: Double?
    var cropMs: Double?
    var inferenceMs: Double?
    var processMs: Double?
    var detectorRate: Double?
    // network only
    var clockOffsetMs: Double?
    var roundTripMs: Double?
    var ageP50Ms: Double?
    var ageP99Ms: Double?
    var senders = 0
    var previewsPerSecond = 0.0
    /// Packets that repeated or arrived after a newer one: counted, not used.
    var latePackets = 0
    /// How far ahead of the newest sample the pointer is drawn (ms): mean and worst of the last 2 s.
    var leadMs: Double?
    var leadMaxMs: Double?
}

/// Something that happened to one pinch, exactly as the engine reported it (pose, press point, release
/// velocity, cancelled or not). It may have happened on a packet that is no longer the newest.
struct HandEvent {
    /// `committed`: the pinch can no longer be taken back as a fist (`HandState.pinchCommitted`).
    enum Kind { case began, committed, ended }
    var id: Int
    var kind: Kind
    /// Which pinch (`HandState.pinchSerial`): an end or a commit belongs to the begin with the same number.
    var serial: Int
    var state: HandState
    /// When the packet that carried it arrived (host clock): how old the event is when it is delivered.
    var at = 0.0
    /// How old the packet already was when it arrived (capture to arrival on the host clock), seconds, where
    /// the source knows (the network once its clock offset is measured, the Mac camera); 0 where it does not.
    var captureAge = 0.0
    /// How long before that packet was captured the hand did what the event reports, seconds. The engine says
    /// a pinch began only after a dwell, and dates it from the sample on which the fingers closed; it can date
    /// a release back to the sample on which they opened; and an end it reports for a hand it no longer sees
    /// is of when the hand was last seen. A commit decided while the pinch is held happens on its packet (0);
    /// one that comes with the release is as old as the release (review 10, finding 11).
    var edgeAge = 0.0
    /// When the hand did it, on the host clock.
    var happenedAt: Double { at - captureAge - edgeAge }
}

/// One display-rate read of the pipeline.
struct PipelineSnapshot {
    var frame: InteractionFrame?
    var packet: HandPacket?
    /// Every pinch event since the previous drain, in the order it happened. Each is handed out once.
    var events: [HandEvent] = []
    var stats: SourceStats
    var generation: Int
    var lastPacketHostTime: Double
    /// How far ahead of the newest sample the hands in `frame` were read, seconds (0: not at all).
    var lead = 0.0
    /// Counts the producers of hands: it changes when the hands start coming from somewhere else (another
    /// source, another sender on the network), not when the same one starts again (a seek, a loop).
    var producer = 0
    /// By identity the engine still follows: when (host clock, as `HandEvent.happenedAt`) it was last SEEN
    /// in a neutral pose, on any packet, read by the display or not: fingertips in view, not pinching, not a
    /// fist, fingers apart (`HandPipeline.isNeutral`). For whoever waits for a hand to have let go of what it
    /// was doing (`InputTracker`'s fence): an opening between two display frames counts.
    var neutralAt: [Int: Double] = [:]
}

/// Source -> InteractionEngine -> latest state. Packets arrive on any thread at up to 240 Hz and are processed
/// immediately (engine filters see every packet); the display drains the latest state once per frame. Pinch
/// edges that happen between two display frames are kept as events so a quick click is never lost.
final class HandPipeline: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock()
    private let engine = InteractionEngine()
    private var latest: InteractionFrame?
    private var latestPacket: HandPacket?
    private var events: [HandEvent] = []
    private var generation = 0
    private var sourceEpoch = 0
    /// See `PipelineSnapshot.producer`.
    private var producer = 0
    private var late = 0
    private var lastHost = 0.0
    /// The source stopped delivering and what the engine held was ended (see `drain`); cleared by a packet.
    private var expired = false
    /// Sequence numbers skipped and not yet seen (a late packet is taken off the loss count once).
    private var missing = Set<UInt32>()
    private var statsVersion = 0
    /// A source that delivers nothing for this long (host clock) has stopped: what its hands held ends.
    /// Infinite for a replayed take: a paused or slowed player legitimately delivers nothing, and its picture
    /// stays on screen.
    var staleAfter: Double {
        get { lock.withLockUnchecked { stale } }
        set { lock.withLockUnchecked { stale = newValue } }
    }
    /// What a live source (camera, network) is given: both send a packet for every frame, hands or not.
    static let liveStaleAfter = 0.5
    private var stale = HandPipeline.liveStaleAfter
    static let eventLimit = 512
    /// Host time at which the camera saw the newest packet's frame (arrival minus the packet's age, when known).
    private var latestCaptureHost = 0.0
    /// See `PipelineSnapshot.neutralAt`.
    private var neutralAt: [Int: Double] = [:]

    // statistics
    private var arrivals = WindowedSamples(span: 2)
    private var delivery = WindowedSamples(span: 3)
    private var crop = WindowedSamples(span: 3)
    private var inference = WindowedSamples(span: 3)
    private var process = WindowedSamples(span: 3)
    private var detector = WindowedSamples(span: 3)
    private var ages = WindowedSamples(span: 4)
    private var previews = WindowedSamples(span: 2)
    private var leads = WindowedSamples(span: 2)
    private var lastSeq: UInt32?
    private var total = 0
    private var lost = 0
    private var clockOffsetMs: Double?
    private var roundTripMs: Double?
    private var senders = 0
    private var cachedStats = SourceStats()
    private var statsTime = 0.0

    /// The token a source reads when it starts and passes with every packet: packets from a source that has
    /// since been replaced (a callback still in flight after `stop`) are dropped.
    var epoch: Int { lock.withLockUnchecked { sourceEpoch } }

    /// Feeds one packet. `time` is the packet's capture time in seconds (any monotonic base); `ageMs`, when
    /// known, is host receive time minus capture time on the host clock.
    /// Returns whether the packet was used (false: from a replaced source, repeated, or late).
    @discardableResult
    func ingest(_ p: HandPacket, time: Double, ageMs: Double? = nil, countLoss: Bool = true, epoch: Int? = nil, now given: Double? = nil) -> Bool {
        lock.withLockUnchecked {
            // The arrival time is read with the lock held (review 10, finding 3): read before it, a packet that
            // then waited for a display read to finish was published after that read with a time from before
            // it, so what the reader had just been told was everything up to a moment was not.
            let now = given ?? hostNow()
            if let epoch, epoch != sourceEpoch { return false }
            // The source was silent for too long and nobody has read since: what was held ended with that
            // silence, before this packet, whatever its capture time says.
            expireIfStale(now)
            let f = engine.update(p, time: time)
            // The engine does not use a packet that repeats the newest one or is older than it (it answers
            // with the frame it already had). Such a packet is neither the newest state nor a sign that the
            // source is alive: it changes nothing here but two counts.
            guard engine.lastDisposition == .accepted else {
                late += 1
                if countLoss, missing.remove(p.seq) != nil, lost > 0 { lost -= 1 }     // it was counted as lost when it was skipped
                return false
            }
            // an overflow starts the stream again: this frame belongs to what was forgotten
            if append(f.hands, frameTime: f.time, at: now, captureAge: min(max(ageMs ?? 0, 0) / 1000, 60)) { return true }
            latest = f
            latestPacket = p
            let seenAt = now - min(max(ageMs ?? 0, 0) / 1000, 60)
            for h in f.hands where h.observedAt == f.time && Self.isNeutral(h) { neutralAt[h.id] = seenAt }
            if !neutralAt.isEmpty {
                let followed = Set(f.hands.filter { $0.observedAt == f.time }.map(\.id)).union(f.unseen.map(\.id))
                neutralAt = neutralAt.filter { followed.contains($0.key) }
            }
            lastHost = now
            expired = false
            latestCaptureHost = now - max(ageMs ?? 0, 0) / 1000
            total += 1
            // The sender started numbering again (the same connection, a restarted app): the gaps remembered
            // are the old numbering's. Review 07, finding 12: they stayed, and the pruning below subtracted
            // them from a smaller number, which is a trap in unsigned arithmetic, a crash.
            if let s = lastSeq, s > p.seq, s - p.seq > 10_000 { missing.removeAll(keepingCapacity: true) }
            if countLoss, let s = lastSeq, p.seq > s, p.seq - s > 1, p.seq - s < 10_000 {
                lost += Int(p.seq - s - 1)
                // the numbers skipped are remembered (the newest 512 of them) so that one arriving late is
                // taken off the count, once; older ones stay counted as lost even if they turn up
                for q in max(s + 1, p.seq > 512 ? p.seq - 512 : 0)..<p.seq { missing.insert(q) }
                if missing.count > 1024 { missing = missing.filter { $0 <= p.seq && p.seq - $0 <= 512 } }
            }
            if lastSeq.map({ p.seq > $0 || $0 - p.seq > 10_000 }) ?? true { lastSeq = p.seq }
            arrivals.add(1, at: now)
            if p.deliveryMicros > 0 { delivery.add(Double(p.deliveryMicros) / 1000, at: now) }
            if p.cropMicros > 0 { crop.add(Double(p.cropMicros) / 1000, at: now) }
            if p.inferenceMicros > 0 { inference.add(Double(p.inferenceMicros) / 1000, at: now) }
            if p.processMicros > 0 { process.add(Double(p.processMicros) / 1000, at: now) }
            detector.add(p.ranDetector ? 1 : 0, at: now)
            if let a = ageMs { ages.add(a, at: now) }
            return true
        }
    }

    /// Called with the lock held. See `drain`.
    private func expireIfStale(_ now: Double) {
        guard !expired, lastHost > 0, now - lastHost > stale else { return }
        expired = true
        // each hold ends the way a packet arriving this late would have ended it (review 10, finding 10), and
        // what ends is as old as the silence
        append(engine.cancelAll(after: stale), frameTime: 0, at: lastHost + stale, edgeAge: stale)
        latest = nil
        neutralAt.removeAll()
    }

    /// A hand seen doing nothing: fingertips in view, not pinching, not a fist, fingers apart.
    static let neutralAperture: Float = 0.5
    static func isNeutral(_ h: HandState) -> Bool {
        h.pinchInView && !h.isPinching && !h.isFist && h.aperture > neutralAperture
    }

    /// The engine's events of one frame, in order: a pinch begins, commits, ends (one state can say all three).
    /// Called with the lock held.
    /// Returns true when the queue overflowed and the stream was started again.
    @discardableResult
    private func append(_ hands: [HandState], frameTime: Double, at now: Double, captureAge: Double = 0, edgeAge given: Double? = nil) -> Bool {
        for h in hands {
            // An edge is older than the packet that decided it (see `HandEvent.edgeAge`). Review 09, finding 10:
            // a target that appeared during the dwell was credited with a press made on the one before. Review
            // 10, finding 11: a quick click's release, dated 71 ms back in take air-v1-a, was aged from the
            // packet that reported it.
            let back = given ?? h.pinchTime.map { min(max(frameTime - $0, 0), 1) }
            let lastSeen = given ?? h.observedAt.map { min(max(frameTime - $0, 0), 1) } ?? 0
            func event(_ kind: HandEvent.Kind, _ edgeAge: Double) -> HandEvent {
                HandEvent(id: h.id, kind: kind, serial: h.pinchSerial, state: h, at: now, captureAge: captureAge, edgeAge: edgeAge)
            }
            if h.pinch == .began { events.append(event(.began, back ?? 0)) }
            if h.pinchCommitted { events.append(event(.committed, h.pinch == .ended ? back ?? 0 : 0)) }
            if h.pinch == .ended { events.append(event(.ended, back ?? lastSeen)) }
        }
        // The display has not read for a very long time (minutes of clicks). Nothing is delivered in part: the
        // stream starts again for the reader (whatever it holds ends, cancelled) and the engine's hands too,
        // so a pinch needs to be seen to begin again.
        guard events.count > Self.eventLimit else { return false }
        restart()
        return true
    }

    /// Forget identities and events and tell the reader, by the generation, that the stream started again.
    /// The new generation starts with no frame, no packet and no clock: nothing of the old one can be read
    /// under its number, and it cannot be taken for a stopped source before its first packet.
    /// Called with the lock held.
    private func restart() {
        engine.reset()
        latest = nil; latestPacket = nil
        events.removeAll()
        lastSeq = nil; missing.removeAll()
        expired = false; lastHost = 0; latestCaptureHost = 0
        neutralAt.removeAll()
        generation += 1
    }

    /// Changes the engine's settings and forgets identities and filters, so every hand starts again with them.
    func configure(_ change: (inout InteractionEngine.Config) -> Void) {
        lock.withLockUnchecked {
            change(&engine.config)
            restart()
        }
    }

    func notePreview() { let now = hostNow(); lock.withLockUnchecked { previews.add(1, at: now) } }

    func setClock(offsetMs: Double?, roundTripMs: Double?, senders: Int) {
        lock.withLockUnchecked { clockOffsetMs = offsetMs; self.roundTripMs = roundTripMs; self.senders = senders }
    }

    /// Forget identities and filters (seek, loop, source change). Statistics are kept unless `stats` is set.
    /// `newSource`: the source is being replaced; packets still arriving from the old one are dropped, and
    /// the new token is returned. `epoch`: the caller's token; a caller that has itself been replaced (an old
    /// replay's seek still in flight) resets nothing. `warmUp`: packets from just before the place the
    /// stream starts again at, with their times: the engine sees them so that its filters and identities
    /// are settled, and nothing they contain is reported (a click from before a seek is not a click now).
    /// `newProducer`: the same source now takes its hands from somebody else (another phone on the network).
    @discardableResult
    func reset(stats: Bool = false, newSource: Bool = false, epoch: Int? = nil, newProducer: Bool = false,
               warmUp: [(packet: HandPacket, time: Double)] = []) -> Int {
        lock.withLockUnchecked {
            if let epoch, epoch != sourceEpoch { return sourceEpoch }
            restart()
            // the place the stream starts again at is shown (a paused player shows its hands), without
            // anything that happened on the way there: no begin, commit or end is ever reported for it
            for w in warmUp {
                let f = engine.update(w.packet, time: w.time)
                if engine.lastDisposition == .accepted { latest = f; latestPacket = w.packet }
            }
            if latest != nil {
                latest!.hands = latest!.hands.filter { $0.pinch != .ended }.map {
                    var h = $0
                    if h.pinch == .began { h.pinch = .held }
                    h.pinchCommitted = false; h.pinchTime = nil
                    return h
                }
            }
            if newSource { sourceEpoch += 1 }
            if newSource || newProducer { producer += 1 }
            if stats {
                arrivals = WindowedSamples(span: 2); delivery = WindowedSamples(span: 3); crop = WindowedSamples(span: 3)
                inference = WindowedSamples(span: 3); process = WindowedSamples(span: 3); detector = WindowedSamples(span: 3)
                ages = WindowedSamples(span: 4); previews = WindowedSamples(span: 2); leads = WindowedSamples(span: 2)
                total = 0; lost = 0; late = 0; clockOffsetMs = nil; roundTripMs = nil; senders = 0
                cachedStats = SourceStats(); statsTime = 0; statsVersion += 1
            }
            return sourceEpoch
        }
    }

    /// Latest state plus pinch edges since the previous drain. With `target` (host time at which the frame
    /// being prepared will be seen), every hand is read that far past its newest sample along its filtered
    /// velocity, at most `maxLead` seconds: when the stream stalls the pointer stops instead of flying on.
    ///
    /// A source that has delivered nothing for `staleAfter` seconds of `now` has stopped: every pinch the
    /// engine still holds ends here, cancelled, as an event after the ones already recorded (so a click that
    /// was complete before the source stopped is still a click), and there is no frame until packets come
    /// again. The engine's hands are forgotten, so a pinch has to be seen to begin again.
    func drain(target: Double? = nil, maxLead: Double = 0.05, now: Double = hostNow()) -> PipelineSnapshot {
        var figures: Figures?
        var version = 0
        var s = lock.withLockUnchecked { () -> PipelineSnapshot in
            expireIfStale(now)
            var frame = latest
            var lead = 0.0
            if let target, latestCaptureHost > 0, frame != nil {
                lead = min(max(target - latestCaptureHost, 0), maxLead)
                frame!.hands = frame!.hands.map { $0.advanced(by: lead) }
                // the two-hand gesture of the hands as they are shown, not as they were at the sample
                if let p = latestPacket {
                    frame!.twoHand = InteractionEngine.twoHand(of: frame!.hands, imageWidth: Int(p.imageWidth), imageHeight: Int(p.imageHeight))
                }
            }
            leads.add(lead * 1000, at: now)
            if now - statsTime > 0.25 {
                statsTime = now; version = statsVersion
                for w in [\HandPipeline.arrivals, \.delivery, \.crop, \.inference, \.process, \.detector, \.ages, \.previews, \.leads] {
                    self[keyPath: w].trim(now: now)
                }
                figures = Figures(arrivals: arrivals, delivery: delivery, crop: crop, inference: inference, process: process,
                                  detector: detector, ages: ages, previews: previews, leads: leads,
                                  hands: expired ? 0 : (latestPacket?.handCount ?? 0), total: total, lost: lost, late: late,
                                  clockOffsetMs: clockOffsetMs, roundTripMs: roundTripMs, senders: senders)
            }
            var s = PipelineSnapshot(frame: frame, packet: latestPacket, events: events, stats: cachedStats,
                                     generation: generation, lastPacketHostTime: lastHost)
            s.lead = lead
            s.producer = producer
            s.neutralAt = neutralAt
            events.removeAll(keepingCapacity: true)
            return s
        }
        // The percentiles sort a few seconds of samples: done here, with the packets free to come in.
        if let figures {
            let built = figures.stats
            // not if the statistics were reset meanwhile: these figures are the previous source's
            let current = lock.withLockUnchecked { () -> Bool in
                guard statsVersion == version else { return false }
                cachedStats = built
                return true
            }
            if current { s.stats = built }
        }
        return s
    }

    /// The samples a statistics read is built from, copied out under the lock.
    private struct Figures {
        var arrivals, delivery, crop, inference, process, detector, ages, previews, leads: WindowedSamples
        var hands: Int, total: Int, lost: Int, late: Int
        var clockOffsetMs: Double?, roundTripMs: Double?
        var senders: Int

        var stats: SourceStats {
            var s = SourceStats()
            s.packetsPerSecond = Double(arrivals.count) / arrivals.span
            s.hands = hands
            s.totalPackets = total
            s.lostPackets = lost
            s.latePackets = late
            s.lossPercent = total + lost > 0 ? 100 * Double(lost) / Double(total + lost) : 0
            s.deliveryMs = delivery.mean; s.cropMs = crop.mean; s.inferenceMs = inference.mean; s.processMs = process.mean
            s.detectorRate = detector.mean
            s.clockOffsetMs = clockOffsetMs; s.roundTripMs = roundTripMs
            s.ageP50Ms = ages.percentile(0.5); s.ageP99Ms = ages.percentile(0.99)
            s.senders = senders
            s.previewsPerSecond = Double(previews.count) / previews.span
            s.leadMs = leads.mean; s.leadMaxMs = leads.percentile(1)
            return s
        }
    }
}
