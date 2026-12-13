// Replays a recorded hand-packet stream (.acrec) over UDP as if it came from the phone, to exercise the
// host without one.
//
//   acwire-send <file.acrec> [--host 127.0.0.1] [--port 47470] [--bonjour] [--loop] [--speed 1.0]
//               [--preview-dir <folder of .jpg>] [--preview-fps 15] [--summary-every 2]
//   acwire-send --selfcheck
//   acwire-send <session.acsrec> [--host 127.0.0.1] [--port 47470] [--loop] [--speed 1.0]
//       a recorded Surface session (a phone that looks at the desk: "ACS1" packets and its pictures), sent
//       again as the phone sent it: packets by their capture times, re-stamped on this machine's clock,
//       each picture right after the packet it followed in the file
//
// Timing: packets leave in real time by their recorded `captureTimeNs` (divided by --speed). Each one is
// re-stamped on this machine's `wireNowNs()` clock: captureTimeNs = the moment the frame "is captured"
// in the replay, sendTimeNs = when it is handed to the socket, which keeps the recorded capture->send
// latency (sendTimeNs - captureTimeNs of the file, when plausible). `seq` is rewritten to run on
// continuously across loops. Time-probe pings from the host are answered with pongs on the same flow.
//
// --selfcheck starts a UDP receiver in this process on the loopback, streams a synthetic track through
// the same `SensorLink` the phone app uses, and checks decoding, sequence continuity, pings/pongs, the
// clock offset estimate (same clock on both ends: must be ~0), previews, recovery after the host
// restarts, and Bonjour discovery (of a service this process advertises under a private type). It prints one JSON
// object and exits non-zero on failure.
import ACWire
import CoreGraphics
import Foundation
import ImageIO
import Network

setvbuf(stdout, nil, _IOLBF, 0)

func fail(_ s: String) -> Never {
    FileHandle.standardError.write(("acwire-send: " + s + "\n").data(using: .utf8)!)
    exit(2)
}

func usage() -> Never {
    print("""
    usage: acwire-send <file.acrec> [--host 127.0.0.1] [--port 47470] [--bonjour] [--loop] [--speed 1.0]
                       [--preview-dir <folder of .jpg>] [--preview-fps 15] [--summary-every 2]
           acwire-send --selfcheck
    """)
    exit(1)
}

private let machTimebase: mach_timebase_info_data_t = { var tb = mach_timebase_info_data_t(); mach_timebase_info(&tb); return tb }()

/// Sleeps until `wireNowNs()` reaches `t`: `mach_wait_until` (precise, unlike usleep, which macOS
/// coalesces by a millisecond or more) to within 100 us, then a short spin.
func wait(until t: UInt64) {
    while true {
        let now = wireNowNs()
        if now >= t { return }
        let left = t - now
        if left > 150_000 {
            let ticks = (left - 100_000) * UInt64(machTimebase.denom) / UInt64(machTimebase.numer)
            mach_wait_until(mach_absolute_time() + ticks)
        }
    }
}

@discardableResult
func setRealtime(periodNs: UInt64, computationNs: UInt64, constraintNs: UInt64) -> Bool {
    func ticks(_ ns: UInt64) -> UInt32 { UInt32(truncatingIfNeeded: ns * UInt64(machTimebase.denom) / UInt64(machTimebase.numer)) }
    var pol = thread_time_constraint_policy_data_t(period: ticks(periodNs), computation: ticks(computationNs),
                                                   constraint: ticks(constraintNs), preemptible: 1)
    let count = mach_msg_type_number_t(MemoryLayout<thread_time_constraint_policy_data_t>.size / MemoryLayout<integer_t>.size)
    let kr = withUnsafeMutablePointer(to: &pol) { p in
        p.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            thread_policy_set(pthread_mach_thread_np(pthread_self()), thread_policy_flavor_t(THREAD_TIME_CONSTRAINT_POLICY), $0, count)
        }
    }
    return kr == KERN_SUCCESS
}

struct Preview {
    let jpeg: Data
    let width: Int
    let height: Int
}

func loadPreviews(_ dir: String) -> [Preview] {
    let url = URL(fileURLWithPath: dir)
    guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { fail("cannot read \(dir)") }
    var out: [Preview] = []
    for n in names.sorted() where ["jpg", "jpeg"].contains((n as NSString).pathExtension.lowercased()) {
        guard let d = try? Data(contentsOf: url.appendingPathComponent(n)) else { continue }
        if d.count + PreviewPacket.headerBytes > 32 * 1024 {
            print("[acwire-send] skipping preview \(n): \(d.count) bytes is over the 32 kB datagram budget")
            continue
        }
        var w = 0, h = 0
        if let src = CGImageSourceCreateWithData(d as CFData, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
            w = props[kCGImagePropertyPixelWidth] as? Int ?? 0
            h = props[kCGImagePropertyPixelHeight] as? Int ?? 0
        }
        out.append(Preview(jpeg: d, width: w, height: h))
    }
    if out.isEmpty { fail("no usable .jpg files in \(dir)") }
    return out
}

/// Real-time replay of a packet list through a `SensorLink`.
final class Replayer {
    let link: SensorLink
    let packets: [HandPacket]
    let speed: Double
    let previews: [Preview]
    let previewIntervalNs: UInt64
    let summaryEveryNs: UInt64
    var log: (String) -> Void = { print($0) }
    private(set) var sent: UInt32 = 0

    init(link: SensorLink, packets: [HandPacket], speed: Double, previews: [Preview] = [], previewFps: Double = 15,
         summaryEvery: Double = 2) {
        self.link = link
        self.packets = packets.sorted { $0.captureTimeNs < $1.captureTimeNs }
        self.speed = speed
        self.previews = previews
        previewIntervalNs = previewFps > 0 ? UInt64(1e9 / previewFps) : .max
        summaryEveryNs = UInt64(max(0.2, summaryEvery) * 1e9)
    }

    /// Duration of one pass on the recording's own timeline: first to last frame plus one median interval.
    var loopSpanNs: UInt64 {
        guard packets.count > 1 else { return 4_166_667 }
        var d: [UInt64] = []
        for i in 1..<packets.count { d.append(packets[i].captureTimeNs - packets[i - 1].captureTimeNs) }
        d.sort()
        return packets.last!.captureTimeNs - packets[0].captureTimeNs + max(d[d.count / 2], 1)
    }

    /// Plays `loops` passes (nil = forever).
    func run(loops: Int?) {
        guard !packets.isEmpty else { return }
        // Ordinary threads get timer slack of a millisecond or more (measured: mach_wait_until 1.3 ms late
        // at p50 even at user-interactive QoS); a time-constraint thread wakes within microseconds.
        pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0)
        setRealtime(periodNs: 4_166_667, computationNs: 500_000, constraintNs: 2_000_000)
        let buf = UnsafeMutableRawBufferPointer.allocate(byteCount: HandPacket.maxBytes, alignment: 8)
        defer { buf.deallocate() }
        let cap0 = packets[0].captureTimeNs
        let span = loopSpanNs
        let start = wireNowNs() + 20_000_000
        var nextPreview = start, previewIndex = 0, previewSeq: UInt32 = 0
        var nextSummary = start + summaryEveryNs
        var pass = 0
        while loops == nil || pass < loops! {
            for p in packets {
                let rel = Double(p.captureTimeNs - cap0) + Double(pass) * Double(span)
                let capture = start + UInt64(rel / speed)
                let recorded = p.sendTimeNs &- p.captureTimeNs
                let latency = p.sendTimeNs > p.captureTimeNs && recorded < 1_000_000_000 ? recorded : 0
                wait(until: capture + latency)
                var q = p
                q.seq = sent
                q.captureTimeNs = capture
                q.sendTimeNs = wireNowNs()
                let n = q.encode(into: buf)
                link.sendHand(UnsafeRawBufferPointer(rebasing: buf[0..<n]))
                sent &+= 1
                let now = wireNowNs()
                if !previews.isEmpty, now >= nextPreview {
                    let pv = previews[previewIndex % previews.count]
                    link.sendPreview(PreviewPacket(seq: previewSeq, captureTimeNs: capture, width: pv.width, height: pv.height,
                                                   jpeg: pv.jpeg).encoded())
                    previewIndex += 1; previewSeq &+= 1
                    nextPreview = max(nextPreview + previewIntervalNs, now)
                }
                if now >= nextSummary {
                    summary(elapsed: Double(now - start) / 1e9, pass: pass)
                    nextSummary += summaryEveryNs
                }
            }
            pass += 1
        }
    }

    private var lastSummary: (t: Double, n: Int) = (0, 0)

    func summary(elapsed: Double, pass: Int) {
        let s = link.snapshot
        let rate = elapsed > lastSummary.t ? Double(s.handPackets - lastSummary.n) / (elapsed - lastSummary.t) : 0
        lastSummary = (elapsed, s.handPackets)
        log(String(format: "[acwire-send] t=%.1fs sent %d (%.1f/s) loop %d pings answered %d previews %d not-ready drops %d %@ %@",
                   elapsed, s.handPackets, rate, pass, s.pingsAnswered, s.previews, s.droppedNotReady,
                   s.connected ? "connected" : "NOT CONNECTED", s.endpoint))
    }
}

// MARK: - self-check

/// In-process stand-in for the host: a UDP listener that decodes everything and pings every 20 ms.
final class LoopbackHost: @unchecked Sendable {
    struct Arrival { let seq: UInt32; let captureNs: UInt64; let sendNs: UInt64; let recvNs: UInt64; let packet: HandPacket }

    let queue = DispatchQueue(label: "selfcheck.host")
    private var listener: NWListener?
    private var flows: [NWConnection] = []
    private var timer: DispatchSourceTimer?
    private(set) var arrivals: [Arrival] = []
    private(set) var previews: [PreviewPacket] = []
    private(set) var undecodable = 0
    private(set) var pings = 0
    private(set) var probes: [(offsetNs: Int64, rttNs: Int64)] = []
    private(set) var port: UInt16 = 0

    func start(port requested: UInt16?, bonjourType: String? = nil) -> Bool {
        let params = NWParameters.udp
        // A Bonjour service resolves to this machine's network addresses, not 127.0.0.1, so that phase
        // listens on every interface (for a few seconds, under a private service type).
        if bonjourType == nil { params.requiredInterfaceType = .loopback }
        params.allowLocalEndpointReuse = true
        guard let l = try? NWListener(using: params, on: requested.flatMap { NWEndpoint.Port(rawValue: $0) } ?? .any) else { return false }
        if let t = bonjourType { l.service = NWListener.Service(name: "acwire-selfcheck-\(getpid())", type: t) }
        let ready = DispatchSemaphore(value: 0)
        l.stateUpdateHandler = { s in if case .ready = s { ready.signal() }; if case .failed = s { ready.signal() } }
        l.newConnectionHandler = { [weak self] c in
            guard let self else { return }
            self.flows.append(c)
            c.start(queue: self.queue)
            self.receive(c)
        }
        l.start(queue: queue)
        guard ready.wait(timeout: .now() + 5) == .success, let p = l.port else { l.cancel(); return false }
        queue.sync {
            listener = l
            port = p.rawValue
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now() + 0.02, repeating: 0.02)
            t.setEventHandler { [weak self] in
                guard let self else { return }
                for c in self.flows where c.state == .ready {
                    c.send(content: TimeProbe(ping: wireNowNs()).encoded(), completion: .idempotent)
                    self.pings += 1
                }
            }
            t.resume()
            timer = t
        }
        return true
    }

    /// Like the host app quitting: listener and every flow closed.
    func stop() {
        queue.sync {
            timer?.cancel(); timer = nil
            listener?.cancel(); listener = nil
            for c in flows { c.cancel() }
            flows.removeAll()
        }
    }

    func reset() { queue.sync { arrivals.removeAll(); previews.removeAll(); probes.removeAll(); undecodable = 0; pings = 0 } }

    func read<T>(_ f: (LoopbackHost) -> T) -> T { queue.sync { f(self) } }

    private func receive(_ c: NWConnection) {
        c.receiveMessage { [weak self, weak c] data, _, _, error in
            let t = wireNowNs()
            guard let self, let c else { return }
            if let d = data, d.count >= 4 {
                let magic = d.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self)) }
                switch magic {
                case WireMagic.hand:
                    if let p = HandPacket(d) {
                        self.arrivals.append(Arrival(seq: p.seq, captureNs: p.captureTimeNs, sendNs: p.sendTimeNs, recvNs: t, packet: p))
                    } else { self.undecodable += 1 }
                case WireMagic.preview:
                    if let p = PreviewPacket(d) { self.previews.append(p) } else { self.undecodable += 1 }
                case WireMagic.time:
                    if let p = TimeProbe(d), p.isPong { let r = p.offsetAndRoundTrip(receivedAt: t); self.probes.append((r.offsetNs, r.roundTripNs)) } else { self.undecodable += 1 }
                default:
                    self.undecodable += 1
                }
            }
            if error == nil, c.state != .cancelled { self.receive(c) }
        }
    }
}

func syntheticTrack(count: Int, fps: Double) -> [HandPacket] {
    (0..<count).map { i in
        var lm = SIMD64<Float>(repeating: 0)
        for k in 0..<63 { lm[k] = Float(k) * 0.01 + Float(i) * 0.001 }
        let hands = (0..<(i % 3)).map { h -> WireHand in
            var l = lm + Float(h)
            l[63] = 0                       // lane 63 is not on the wire
            return WireHand(presence: 0.9, handednessRaw: h == 0 ? 0.95 : 0.05, landmarks: l)
        }
        let cap = UInt64(Double(i) * 1e9 / fps) + 5_000_000_000
        return HandPacket(seq: UInt32(1000 + i), captureTimeNs: cap, sendTimeNs: cap + 2_500_000, imageWidth: 1920, imageHeight: 1080,
                          ranDetector: i % 10 == 0, deliveryMicros: 3000, cropMicros: 400, inferenceMicros: 1100, processMicros: 2500,
                          hands: hands)
    }
}

func syntheticJPEG() -> Data {
    let w = 320, h = 180
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
    ctx.setFillColor(CGColor(red: 0.9, green: 0.7, blue: 0.5, alpha: 1)); ctx.fillEllipse(in: CGRect(x: 100, y: 40, width: 120, height: 100))
    let out = NSMutableData()
    let dst = CGImageDestinationCreateWithData(out, "public.jpeg" as CFString, 1, nil)!
    CGImageDestinationAddImage(dst, ctx.makeImage()!, [kCGImageDestinationLossyCompressionQuality: 0.5] as CFDictionary)
    CGImageDestinationFinalize(dst)
    return out as Data
}

func percentile(_ xs: [Double], _ p: Double) -> Double {
    guard !xs.isEmpty else { return .nan }
    let s = xs.sorted()
    return s[min(s.count - 1, Int(p * Double(s.count - 1) + 0.5))]
}

func selfcheck() -> Int32 {
    var result: [String: Any] = [:]
    var failures: [String] = []
    func check(_ ok: Bool, _ what: String) { if !ok { failures.append(what) } }
    let fps = 240.0
    let track = syntheticTrack(count: 120, fps: fps)
    let jpeg = syntheticJPEG()

    // Capture two passes in memory. A receiver must accept the same picture on both passes.
    let surface = SurfacePacket(seq: 0, captureTimeNs: 10_000_000, sendTimeNs: 10_000_000, flags: [], imageWidth: 320, imageHeight: 180,
                                focal: .zero, centre: .zero, camera: Array(repeating: .zero, count: 4), plane: .zero, hands: [])
    let picture = PreviewPacket(seq: 0, captureTimeNs: 12_000_000, width: 320, height: 180, jpeg: jpeg)
    var oversized = picture
    oversized.jpeg = Data(repeating: 0, count: 9001)
    var receiver = PreviewReassembler(), captures: [UInt64] = [], pictures: [UInt64] = []
    let sent = replaySurface([(0, surface.encoded()), (1, picture.encoded()), (2, oversized.encoded())], speed: 2, loops: 2) { data in
        if let p = SurfacePacket(data) { captures.append(p.captureTimeNs) }
        else if let p = receiver.receive(data, at: wireNowNs()) { pictures.append(p.captureTimeNs) }
        return true
    }
    check(captures.count == 2 && pictures == captures.map { $0 + 1_000_000 }, "surface previews lost the replay clock")
    check(fitLoopback(picture, budget: 32) == nil && sent.pictures == 2 && sent.dropped == 2, "oversized previews were not dropped")

    // Phase 1: stream, loop, pings, previews.
    let host = LoopbackHost()
    guard host.start(port: nil) else {
        print("{\"ok\":false,\"failures\":[\"could not start the loopback listener\"]}")
        return 1
    }
    let port = host.port
    let link = SensorLink(target: .hostPort("127.0.0.1", port))
    link.requiredInterface = .loopback
    var events: [String] = []
    let eventLock = NSLock()
    link.onEvent = { e in eventLock.lock(); events.append(e); eventLock.unlock() }
    link.start()
    Thread.sleep(forTimeInterval: 0.2)
    let replay = Replayer(link: link, packets: track, speed: 1, previews: [Preview(jpeg: jpeg, width: 320, height: 180)],
                          previewFps: 15, summaryEvery: 100)
    replay.log = { _ in }
    // Measure what one hand-packet send costs the caller (the phone's inference thread pays the same).
    let probeBuf = UnsafeMutableRawBufferPointer.allocate(byteCount: HandPacket.maxBytes, alignment: 8)
    let n2 = track[2].encode(into: probeBuf)
    var sendUs: [Double] = []
    let t0 = wireNowNs()
    replay.run(loops: 3)
    let streamSeconds = Double(wireNowNs() - t0) / 1e9
    for _ in 0..<200 {
        let a = wireNowNs()
        link.sendHand(UnsafeRawBufferPointer(rebasing: probeBuf[0..<n2]))
        sendUs.append(Double(wireNowNs() - a) / 1000)
    }
    probeBuf.deallocate()
    Thread.sleep(forTimeInterval: 0.3)
    let sentPhase1 = Int(replay.sent)
    let (arr, pv, bad, probes, pings) = host.read { ($0.arrivals, $0.previews, $0.undecodable, $0.probes, $0.pings) }
    let replayArrivals = arr.filter { $0.packet.imageWidth == 1920 && $0.seq < UInt32(sentPhase1) && $0.captureNs > 0 }
    let seqs = replayArrivals.map { Int($0.seq) }
    let inOrder = zip(seqs, seqs.dropFirst()).allSatisfy { $0 < $1 }
    let contentOK = replayArrivals.allSatisfy { a in
        let src = track[Int(a.seq) % track.count]
        return a.packet.handCount == src.handCount && a.packet.hand0 == src.hand0 && a.packet.hand1 == src.hand1
            && a.packet.ranDetector == src.ranDetector && a.packet.inferenceMicros == src.inferenceMicros
    }
    let caps = replayArrivals.map { $0.captureNs }
    let capMonotonic = zip(caps, caps.dropFirst()).allSatisfy { $0 < $1 }
    let latencyMs = replayArrivals.map { Double(Int64(bitPattern: $0.recvNs &- $0.captureNs)) / 1e6 }
    let sendLagMs = replayArrivals.map { Double(Int64(bitPattern: $0.sendNs &- $0.captureNs)) / 1e6 }
    let best = probes.min { $0.rttNs < $1.rttNs }
    result["stream"] = [
        "sent": sentPhase1, "received": replayArrivals.count, "undecodable": bad, "seq_first": seqs.first ?? -1, "seq_last": seqs.last ?? -1,
        "seq_continuous": seqs == Array(0..<sentPhase1), "in_order": inOrder, "content_matches": contentOK,
        "capture_monotonic": capMonotonic, "seconds": streamSeconds, "rate_hz": Double(sentPhase1) / streamSeconds,
        "capture_to_receive_ms_p50": percentile(latencyMs, 0.5), "capture_to_receive_ms_p99": percentile(latencyMs, 0.99),
        "recorded_capture_to_send_ms_p50": percentile(sendLagMs, 0.5), "recorded_capture_to_send_ms_p99": percentile(sendLagMs, 0.99), "recorded_capture_to_send_ms_max": percentile(sendLagMs, 1),
        "previews_received": pv.count, "preview_jpeg_intact": pv.allSatisfy { $0.jpeg == jpeg }, "preview_bytes": jpeg.count + PreviewPacket.headerBytes,
        "pings_sent": pings, "pongs_received": probes.count, "pings_answered_by_sensor": link.snapshot.pingsAnswered,
        "offset_us_at_min_rtt": best.map { Double($0.offsetNs) / 1000 } ?? .nan, "min_rtt_us": best.map { Double($0.rttNs) / 1000 } ?? .nan,
        "offset_us_p50": percentile(probes.map { Double($0.offsetNs) / 1000 }, 0.5),
        "send_call_us_p50": percentile(sendUs, 0.5), "send_call_us_p99": percentile(sendUs, 0.99),
    ] as [String: Any]
    check(bad == 0, "undecodable datagrams")
    check(replayArrivals.count == sentPhase1, "lost packets on the loopback (\(replayArrivals.count) of \(sentPhase1))")
    check(seqs == Array(0..<sentPhase1), "seq not continuous across loops")
    check(contentOK, "packet content changed in transit")
    check(capMonotonic, "captureTimeNs not increasing across loops")
    check(abs(Double(sentPhase1) / streamSeconds - fps) < 0.05 * fps, "replay rate off")
    check(percentile(sendLagMs, 0.5) > 2.4 && percentile(sendLagMs, 0.5) < 3.5, "recorded capture->send latency not preserved")
    // The receive side is this process's own listener queue, scheduled like any app thread on a busy Mac:
    // its tail is reported, not asserted. The sender's own timing is asserted just above.
    check(percentile(latencyMs, 0.5) < 20, "loopback latency implausibly high")
    check(percentile(sendLagMs, 0.99) < 4.5, "replay sends late (p99 of capture->send over 4.5 ms for a recorded 2.5 ms)")
    check(pv.count >= 15 && pv.allSatisfy { $0.jpeg == jpeg }, "previews missing or damaged")
    check(probes.count >= 30, "too few pongs (\(probes.count))")
    check(best.map { abs($0.offsetNs) < 200_000 } ?? false, "clock offset estimate not near zero")

    // Phase 2: the host goes away and comes back on the same port; the sensor must recover.
    host.stop()
    host.reset()
    let downSender = Thread {
        let r = Replayer(link: link, packets: track, speed: 1, summaryEvery: 100)
        r.log = { _ in }
        r.run(loops: 4)      // 2 s of traffic: ~0.7 s into a closed port, then into the new listener
    }
    downSender.start()
    Thread.sleep(forTimeInterval: 0.7)
    let restarted = host.start(port: port)
    Thread.sleep(forTimeInterval: 2.0)
    let (arr2, probes2) = host.read { ($0.arrivals, $0.probes) }
    result["host_restart"] = ["listener_restarted": restarted, "received_after_restart": arr2.count, "pongs_after_restart": probes2.count,
                              "connections_made": link.snapshot.connections] as [String: Any]
    check(restarted, "could not restart the listener on the same port")
    check(arr2.count > 100, "no packets after the host restarted")
    check(probes2.count > 10, "no pongs after the host restarted")
    link.stop()
    host.stop()

    // Phase 3: Bonjour discovery with a private service type (never the real host's), this machine only.
    let type = "_acselfcheck._udp"
    let bhost = LoopbackHost()
    var bonjour: [String: Any] = ["service_type": type]
    if bhost.start(port: nil, bonjourType: type) {
        let blink = SensorLink(target: .bonjour(type: type))
        blink.start()
        let deadline = Date().addingTimeInterval(8)
        let buf = UnsafeMutableRawBufferPointer.allocate(byteCount: HandPacket.maxBytes, alignment: 8)
        var found = false
        var seq: UInt32 = 0
        while Date() < deadline {
            var p = track[1]; p.seq = seq; seq &+= 1
            p.captureTimeNs = wireNowNs(); p.sendTimeNs = p.captureTimeNs
            let n = p.encode(into: buf)
            blink.sendHand(UnsafeRawBufferPointer(rebasing: buf[0..<n]))
            if bhost.read({ $0.arrivals.count }) > 20 && bhost.read({ $0.probes.count }) > 5 { found = true; break }
            usleep(4167)
        }
        buf.deallocate()
        bonjour["discovered_and_streamed"] = found
        bonjour["received"] = bhost.read { $0.arrivals.count }
        bonjour["endpoint"] = blink.snapshot.endpoint
        check(found, "Bonjour discovery on the loopback did not deliver packets")
        blink.stop()
        bhost.stop()
    } else {
        bonjour["error"] = "could not advertise"
        failures.append("Bonjour listener did not start")
    }
    result["bonjour"] = bonjour
    eventLock.lock(); result["link_events"] = Array(events.prefix(12)); eventLock.unlock()
    result["ok"] = failures.isEmpty
    result["failures"] = failures
    if let d = try? JSONSerialization.data(withJSONObject: result, options: [.sortedKeys, .prettyPrinted]), let s = String(data: d, encoding: .utf8) {
        print(s)
    }
    return failures.isEmpty ? 0 : 1
}

// MARK: - a Surface session

/// macOS drops a loopback UDP datagram over `net.inet.udp.maxdgram` (9216 bytes by default) without a word,
/// so a recorded desk picture (often 20 to 30 kB) never reaches the app when replayed to 127.0.0.1: re-encode it
/// at lower quality, and smaller if needed. Count a drop if even the smallest version won't fit.
func fitLoopback(_ pv: PreviewPacket, budget: Int = 9000) -> Data? {
    let whole = pv.encoded()
    if whole.count <= budget { return whole }
    guard let src = CGImageSourceCreateWithData(pv.jpeg as CFData, nil),
          let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
    for (scale, quality) in [(1.0, 0.5), (1.0, 0.35), (0.75, 0.4), (0.6, 0.4), (0.5, 0.35)] {
        var picture = image
        if scale < 1 {
            let w = Int(Double(image.width) * scale), h = Int(Double(image.height) * scale)
            guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { continue }
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            guard let small = ctx.makeImage() else { continue }
            picture = small
        }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, "public.jpeg" as CFString, 1, nil) else { continue }
        CGImageDestinationAddImage(dest, picture, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { continue }
        // (the packet keeps the picture's size as sent: the app scales by the picture it decodes)
        let packet = PreviewPacket(seq: pv.seq, captureTimeNs: pv.captureTimeNs, width: picture.width, height: picture.height, jpeg: out as Data).encoded()
        if packet.count <= budget { return packet }
    }
    return nil
}

/// Sends a recorded Surface session again (see the head of this file). Returns what went out.
func replaySurface(_ entries: [(arrivedNs: UInt64, datagram: Data)], speed: Double, loops: Int?, send: (Data) -> Bool) -> (packets: Int, pictures: Int, dropped: Int) {
    let firstCapture = entries.lazy.compactMap { SurfacePacket($0.datagram)?.captureTimeNs }.first
    guard let cap0 = firstCapture else { return (0, 0, 0) }
    let lastCapture = entries.reversed().lazy.compactMap { SurfacePacket($0.datagram)?.captureTimeNs }.first ?? cap0
    let span = lastCapture - cap0 + 16_666_667
    let start = wireNowNs() + 20_000_000
    var seq: UInt32 = 0, packets = 0, pictures = 0, dropped = 0, pass = 0
    func replayTime(_ ns: UInt64) -> UInt64 {
        // A picture delivered after the first surface packet may have been captured earlier.
        let delta = ns >= cap0 ? Double(ns - cap0) : -Double(cap0 - ns)
        let offset = (delta + Double(pass) * Double(span)) / speed
        return offset < 0 ? start - UInt64(min(Double(start), -offset)) : start + UInt64(offset)
    }
    while loops == nil || pass < loops! {
        for e in entries {
            if var p = SurfacePacket(e.datagram) {
                let capture = replayTime(p.captureTimeNs)
                let recorded = p.sendTimeNs &- p.captureTimeNs
                wait(until: capture + (p.sendTimeNs > p.captureTimeNs && recorded < 1_000_000_000 ? recorded : 0))
                p.seq = seq; seq &+= 1
                p.captureTimeNs = capture
                p.sendTimeNs = wireNowNs()
                if send(p.encoded()) { packets += 1 } else { dropped += 1 }
            } else if var pv = PreviewPacket(e.datagram) {
                pv.captureTimeNs = replayTime(pv.captureTimeNs)
                if let data = fitLoopback(pv), send(data) { pictures += 1 } else { dropped += 1 }
            }
        }
        pass += 1
    }
    return (packets, pictures, dropped)
}

// MARK: - main

var argv = Array(CommandLine.arguments.dropFirst())
if argv.contains("--selfcheck") { exit(selfcheck()) }
var file: String?
var host = "127.0.0.1", port = WireService.defaultPort, useBonjour = false, loop = false, speed = 1.0
var previewDir: String?, previewFps = 15.0, summaryEvery = 2.0
var i = 0
func value() -> String {
    i += 1
    guard i < argv.count else { usage() }
    return argv[i]
}
while i < argv.count {
    switch argv[i] {
    case "--host": host = value()
    case "--port": port = UInt16(value()) ?? { fail("bad --port") }()
    case "--bonjour": useBonjour = true
    case "--loop": loop = true
    case "--speed": speed = Double(value()) ?? 0; if speed <= 0 { fail("--speed must be > 0") }
    case "--preview-dir": previewDir = value()
    case "--preview-fps": previewFps = Double(value()) ?? 15
    case "--summary-every": summaryEvery = Double(value()) ?? 2
    case "-h", "--help": usage()
    default:
        if argv[i].hasPrefix("--") || file != nil { usage() }
        file = argv[i]
    }
    i += 1
}
guard let file else { usage() }
if file.hasSuffix(".acsrec") {
    let entries: [(arrivedNs: UInt64, datagram: Data)]
    do { entries = try SurfaceRecording.read(URL(fileURLWithPath: file)) } catch { fail("cannot read \(file): \(error)") }
    let link = SensorLink(target: useBonjour ? .bonjour(type: WireService.type) : .hostPort(host, port))
    link.onEvent = { print("[acwire-send] \($0)") }
    link.start()
    print("[acwire-send] a Surface session of \(entries.count) datagrams, \(loop ? "looping" : "once") -> \(link.target)")
    signal(SIGINT, SIG_IGN)
    let stop = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
    stop.setEventHandler { exit(0) }
    stop.resume()
    Thread.detachNewThread {
        // The link needs a moment before its first datagram can leave.
        let deadline = wireNowNs() + 2_000_000_000
        while !link.snapshot.connected, wireNowNs() < deadline { usleep(10_000) }
        pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0)
        let sent = replaySurface(entries, speed: speed, loops: loop ? nil : 1, send: link.sendPreview)
        Thread.sleep(forTimeInterval: 0.2)
        print("[acwire-send] done: sent \(sent.packets) surface packets and \(sent.pictures) pictures, \(sent.dropped) not sent, answered \(link.snapshot.pingsAnswered) pings")
        exit(0)
    }
    dispatchMain()
}
let packets: [HandPacket]
do { packets = try TrackRecording.read(URL(fileURLWithPath: file)) } catch { fail("cannot read \(file): \(error)") }
if packets.isEmpty { fail("\(file) holds no hand packets") }
let previews = previewDir.map(loadPreviews) ?? []
let link = SensorLink(target: useBonjour ? .bonjour(type: WireService.type) : .hostPort(host, port))
link.onEvent = { print("[acwire-send] \($0)") }
link.start()
let replayer = Replayer(link: link, packets: packets, speed: speed, previews: previews, previewFps: previewFps, summaryEvery: summaryEvery)
let spanS = Double(replayer.loopSpanNs) / 1e9
print(String(format: "[acwire-send] %d packets, %.1f s per pass at speed %.2f, %@ -> %@%@", packets.count, spanS / speed, speed,
             loop ? "looping" : "once", "\(link.target)", previews.isEmpty ? "" : ", \(previews.count) preview images"))
// SIGINT ends the run with a last summary line.
signal(SIGINT, SIG_IGN)
let sigint = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
sigint.setEventHandler {
    replayer.summary(elapsed: 0, pass: -1)
    exit(0)
}
sigint.resume()
Thread.detachNewThread {
    replayer.run(loops: loop ? nil : 1)
    Thread.sleep(forTimeInterval: 0.2)
    let s = link.snapshot
    print("[acwire-send] done: sent \(s.handPackets) hand packets, \(s.previews) previews, answered \(s.pingsAnswered) pings")
    exit(0)
}
dispatchMain()
