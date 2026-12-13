import ACWire
import Darwin
import Foundation

// acwire-recv: a measuring host. Listens on a UDP port the way the Mac app does, sends the same clock
// probes, and logs when every packet arrived: once as stamped by the kernel when the datagram reached
// the network stack, once when this process woke up to read it. That separates the network (radio,
// access point) from the receiving program, which the app's single "age" number cannot do.
//
//   swift run -c release acwire-recv --seconds 60 --out arrivals.csv
//   then on the phone:  apps/ACProbe/stream.sh 70 host=<this Mac>,port=47471,preview=0
//
// The clock starts at the first packet and stops `--seconds` later. Nothing is written while measuring.
// Output: one JSON summary on stdout; with --out, one CSV row per packet and per probe.
//
// Times: packets carry CLOCK_MONOTONIC_RAW nanoseconds of the sender. The kernel stamps arrivals with
// mach_absolute_time (SO_TIMESTAMP_MONOTONIC); CLOCK_MONOTONIC_RAW is mach_continuous_time. The two
// differ by a constant while the Mac is awake; it is read at the start and at the end and reported.
// Sender time is moved to this clock with the lowest-round-trip probe within 5 s of each packet; the
// error of that estimate is at most half the round trip, so transit times carry that uncertainty.

struct Options {
    var port: UInt16 = 47471
    var seconds = 60.0
    var out: String?
    var pingMs = 250.0
    var waitSeconds = 180.0
}

func fail(_ s: String) -> Never {
    FileHandle.standardError.write((s + "\n").data(using: .utf8)!)
    exit(1)
}

var opt = Options()
do {
    let a = CommandLine.arguments
    var i = 1
    func next() -> String? { i += 1; return i < a.count ? a[i] : nil }
    while i < a.count {
        switch a[i] {
        case "--port": if let v = next(), let p = UInt16(v) { opt.port = p } else { fail("--port <number>") }
        case "--seconds": if let v = next(), let d = Double(v), d > 0 { opt.seconds = d } else { fail("--seconds <s>") }
        case "--out": opt.out = next()
        case "--ping-ms": if let v = next(), let d = Double(v), d >= 10 { opt.pingMs = d } else { fail("--ping-ms <ms, at least 10>") }
        case "--wait": if let v = next(), let d = Double(v), d > 0 { opt.waitSeconds = d } else { fail("--wait <s>") }
        default: fail("usage: acwire-recv [--port 47471] [--seconds 60] [--out file.csv] [--ping-ms 250] [--wait 180]")
        }
        i += 1
    }
}

// --- clocks ---------------------------------------------------------------------------------------

var timebase = mach_timebase_info_data_t()
mach_timebase_info(&timebase)
@inline(__always) func ticksToNs(_ t: UInt64) -> UInt64 { t &* UInt64(timebase.numer) / UInt64(timebase.denom) }
/// mach_continuous_time minus mach_absolute_time, in ticks (tightest of a few bracketing reads).
func continuousMinusAbsolute() -> UInt64 {
    var best: (width: UInt64, diff: UInt64) = (.max, 0)
    for _ in 0..<16 {
        let a = mach_absolute_time(), c = mach_continuous_time(), b = mach_absolute_time()
        if b &- a < best.width { best = (b &- a, c &- (a &+ (b &- a) / 2)) }
    }
    return best.diff
}
let clockDiffStart = continuousMinusAbsolute()
// CLOCK_MONOTONIC_RAW must be mach_continuous_time in nanoseconds for the kernel stamps to be usable.
let rawVsContinuousNs = Int64(bitPattern: wireNowNs()) - Int64(bitPattern: ticksToNs(mach_continuous_time()))

// --- socket ---------------------------------------------------------------------------------------

let fd = socket(AF_INET, SOCK_DGRAM, 0)
guard fd >= 0 else { fail("socket: \(String(cString: strerror(errno)))") }
var one: Int32 = 1
setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
var receiveBuffer: Int32 = 1 << 21
setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &receiveBuffer, socklen_t(MemoryLayout<Int32>.size))
let kernelStamps = setsockopt(fd, SOL_SOCKET, SO_TIMESTAMP_MONOTONIC, &one, socklen_t(MemoryLayout<Int32>.size)) == 0
    && abs(rawVsContinuousNs) < 1_000_000
var timeout = timeval(tv_sec: 0, tv_usec: 20_000)
setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
var local = sockaddr_in()
local.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
local.sin_family = sa_family_t(AF_INET)
local.sin_port = opt.port.bigEndian
local.sin_addr.s_addr = INADDR_ANY
let bound = withUnsafePointer(to: &local) {
    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
}
guard bound == 0 else { fail("bind to UDP \(opt.port): \(String(cString: strerror(errno)))") }

// --- records --------------------------------------------------------------------------------------

struct Arrival {
    var kind: UInt8          // 0 hand, 1 preview, 2 other
    var hands: UInt8
    var seq: UInt32
    var bytes: Int32
    var capture: UInt64      // sender clock
    var send: UInt64         // sender clock
    var kernel: UInt64       // this clock; 0 when the kernel gave no stamp
    var user: UInt64         // this clock
}
struct Probe { var t0, t1, t2, t3: UInt64 }

var arrivals: [Arrival] = []
arrivals.reserveCapacity(Int(opt.seconds * 300) + 1024)
var probes: [Probe] = []
probes.reserveCapacity(Int(opt.seconds * 1000 / opt.pingMs) + 64)

let bufferBytes = 65_536, controlBytes = 256
let buffer = UnsafeMutableRawPointer.allocate(byteCount: bufferBytes, alignment: 16)
let control = UnsafeMutableRawPointer.allocate(byteCount: controlBytes, alignment: 16)
let from = UnsafeMutablePointer<sockaddr_storage>.allocate(capacity: 1)
let peer = UnsafeMutablePointer<sockaddr_storage>.allocate(capacity: 1)
var peerLength: socklen_t = 0
let iov = UnsafeMutablePointer<iovec>.allocate(capacity: 1)
iov.pointee = iovec(iov_base: buffer, iov_len: bufferBytes)
var message = msghdr()
message.msg_name = UnsafeMutableRawPointer(from)
message.msg_iov = iov
message.msg_iovlen = 1
message.msg_control = control
let pingBytes = UnsafeMutableRawPointer.allocate(byteCount: TimeProbe.byteCount, alignment: 8)

FileHandle.standardError.write("listening on UDP \(opt.port); kernel stamps \(kernelStamps ? "on" : "OFF")\n".data(using: .utf8)!)

let launched = wireNowNs()
var firstPacket: UInt64 = 0
var lastPing: UInt64 = 0
var peerChanges = 0
let pingInterval = UInt64(opt.pingMs * 1e6)
let measure = UInt64(opt.seconds * 1e9)

while true {
    let now = wireNowNs()
    if firstPacket == 0 {
        if now &- launched > UInt64(opt.waitSeconds * 1e9) { fail("no packet arrived in \(Int(opt.waitSeconds)) s") }
    } else if now &- firstPacket >= measure { break }
    if peerLength > 0, now &- lastPing >= pingInterval {
        let ping = TimeProbe(ping: wireNowNs()).encoded()
        ping.copyBytes(to: pingBytes.assumingMemoryBound(to: UInt8.self), count: TimeProbe.byteCount)
        _ = peer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(fd, pingBytes, TimeProbe.byteCount, 0, $0, peerLength) }
        lastPing = now
    }
    message.msg_namelen = socklen_t(MemoryLayout<sockaddr_storage>.size)
    message.msg_controllen = socklen_t(controlBytes)
    message.msg_flags = 0
    let n = recvmsg(fd, &message, 0)
    let user = wireNowNs()
    if n < 0 {
        if errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR { continue }
        fail("recvmsg: \(String(cString: strerror(errno)))")
    }
    guard n >= 4 else { continue }
    var kernel: UInt64 = 0
    if kernelStamps {
        var off = 0
        let length = Int(message.msg_controllen)
        while off + 12 <= length {
            let cmsgLength = Int(control.load(fromByteOffset: off, as: UInt32.self))
            let level = control.load(fromByteOffset: off + 4, as: Int32.self)
            let type = control.load(fromByteOffset: off + 8, as: Int32.self)
            if cmsgLength < 12 { break }
            if level == SOL_SOCKET, type == SCM_TIMESTAMP_MONOTONIC, cmsgLength >= 20 {
                kernel = ticksToNs(control.loadUnaligned(fromByteOffset: off + 12, as: UInt64.self) &+ clockDiffStart)
            }
            off += (cmsgLength + 3) & ~3
        }
    }
    let bytes = UnsafeRawBufferPointer(start: buffer, count: n)
    let magic = UInt32(littleEndian: bytes.loadUnaligned(as: UInt32.self))
    switch magic {
    case WireMagic.hand:
        guard let p = HandPacket(bytes) else { continue }
        if firstPacket == 0 { firstPacket = user }
        // The newest sender is the one probed (a relaunched phone app comes from a new port).
        if peerLength != message.msg_namelen || memcmp(peer, from, Int(message.msg_namelen)) != 0 {
            peer.pointee = from.pointee
            peerLength = message.msg_namelen
            peerChanges += 1
        }
        arrivals.append(Arrival(kind: 0, hands: UInt8(p.handCount), seq: p.seq, bytes: Int32(n), capture: p.captureTimeNs,
                                send: p.sendTimeNs, kernel: kernel, user: user))
    case WireMagic.preview:
        guard firstPacket != 0, n >= PreviewPacket.headerBytes else { continue }
        let seq = UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: 4, as: UInt32.self))
        arrivals.append(Arrival(kind: 1, hands: 0, seq: seq, bytes: Int32(n), capture: 0, send: 0, kernel: kernel, user: user))
    case WireMagic.time:
        guard let probe = TimeProbe(Data(bytes)), probe.isPong else { continue }
        probes.append(Probe(t0: probe.hostSendNs, t1: probe.sensorReceiveNs, t2: probe.sensorSendNs, t3: user))
    default:
        if firstPacket != 0 { arrivals.append(Arrival(kind: 2, hands: 0, seq: 0, bytes: Int32(n), capture: 0, send: 0, kernel: kernel, user: user)) }
    }
}
let clockDiffEnd = continuousMinusAbsolute()

// --- analysis -------------------------------------------------------------------------------------

func percentile(_ sorted: [Double], _ q: Double) -> Double {
    guard !sorted.isEmpty else { return .nan }
    let x = q * Double(sorted.count - 1)
    let i = Int(x.rounded(.down)), j = min(i + 1, sorted.count - 1)
    return sorted[i] + (sorted[j] - sorted[i]) * (x - Double(i))
}
func spread(_ values: [Double]) -> [String: Any] {
    guard !values.isEmpty else { return ["n": 0] }
    let s = values.sorted()
    func r(_ v: Double) -> Double { (v * 1000).rounded() / 1000 }
    return ["n": s.count, "min": r(s[0]), "p50": r(percentile(s, 0.5)), "p90": r(percentile(s, 0.9)), "p99": r(percentile(s, 0.99)),
            "p999": r(percentile(s, 0.999)), "max": r(s[s.count - 1]), "mean": r(s.reduce(0, +) / Double(s.count))]
}

struct Offset { var at: UInt64; var offset: Int64; var roundTrip: Int64 }
let offsets: [Offset] = probes.compactMap { p in
    let a = Int64(bitPattern: p.t0 &- p.t1), b = Int64(bitPattern: p.t3 &- p.t2)
    let rt = Int64(bitPattern: p.t3 &- p.t0) - Int64(bitPattern: p.t2 &- p.t1)
    return rt >= 0 ? Offset(at: p.t3, offset: (a + b) / 2, roundTrip: rt) : nil
}
let globalBest = offsets.min { $0.roundTrip < $1.roundTrip }
/// The lowest-round-trip probe within 5 s of `t` (either side), else the best of the whole run.
var cursor = 0
func offset(at t: UInt64) -> Offset? {
    let window: UInt64 = 5_000_000_000
    while cursor < offsets.count, offsets[cursor].at &+ window < t { cursor += 1 }
    var best: Offset?
    var i = cursor
    while i < offsets.count, offsets[i].at <= t &+ window {
        if best == nil || offsets[i].roundTrip < best!.roundTrip { best = offsets[i] }
        i += 1
    }
    return best ?? globalBest
}

let hand = arrivals.filter { $0.kind == 0 }
guard let first = hand.first, let last = hand.last else { fail("no hand packet") }
let t0 = first.user
func ms(_ a: UInt64, _ b: UInt64) -> Double { Double(Int64(bitPattern: a &- b)) / 1e6 }

var transit: [Double] = [], ageKernel: [Double] = [], ageUser: [Double] = [], wake: [Double] = [], phone: [Double] = [], gaps: [Double] = []
var usedRoundTrips: [Double] = []
var lost = 0, reordered = 0, duplicates = 0, unstamped = 0
var highest = first.seq
var seen = Set<UInt32>()
struct Row { var t: Double; var transit: Double; var gap: Double }
var rows: [Row] = []
var previous: UInt64 = 0
var csv = opt.out == nil ? nil : "kind,t_ms,seq,hands,bytes,phone_capture_to_send_ms,transit_ms,age_at_kernel_ms,wake_ms,gap_ms,probe_round_trip_ms\n"
for (i, a) in hand.enumerated() {
    let arrival = a.kernel != 0 ? a.kernel : a.user
    if !seen.insert(a.seq).inserted { duplicates += 1 } else if i > 0 {
        // a packet that arrives after a later one was counted as missing when it was skipped, unless it is
        // older than the first packet received (then it was never counted, and taking it off would go negative)
        if a.seq > highest { lost += Int(a.seq - highest) - 1; highest = a.seq } else { reordered += 1; if a.seq > first.seq { lost -= 1 } }
    }
    let gap = previous == 0 ? 0 : ms(arrival, previous)
    previous = arrival
    if i > 0 { gaps.append(gap) }
    let p = ms(a.send, a.capture)
    phone.append(p)
    let w = a.kernel != 0 ? ms(a.user, a.kernel) : .nan
    if a.kernel != 0 { wake.append(w) }
    var tr = Double.nan, age = Double.nan, rt = Double.nan
    if let o = offset(at: a.user) {
        let sendHere = UInt64(bitPattern: Int64(bitPattern: a.send) &+ o.offset)
        let captureHere = UInt64(bitPattern: Int64(bitPattern: a.capture) &+ o.offset)
        tr = ms(arrival, sendHere); age = ms(arrival, captureHere); rt = Double(o.roundTrip) / 1e6
        transit.append(tr); ageUser.append(ms(a.user, captureHere)); usedRoundTrips.append(rt)
        // only arrivals the kernel stamped go into the kernel's statistic
        if a.kernel != 0 { ageKernel.append(age) }
    }
    // arrivals without a kernel stamp are counted whether or not the clocks could be related
    if a.kernel == 0 { unstamped += 1 }
    rows.append(Row(t: ms(arrival, t0) / 1000, transit: tr, gap: gap))
    csv?.append(String(format: "hand,%.3f,%u,%d,%d,%.3f,%.3f,%.3f,%.3f,%.3f,%.3f\n", ms(arrival, t0), a.seq, Int(a.hands), Int(a.bytes), p, tr, age, w, gap, rt))
}
for a in arrivals where a.kind != 0 {
    csv?.append(String(format: "%@,%.3f,%u,0,%d,,,,,,\n", a.kind == 1 ? "preview" : "other", ms(a.kernel != 0 ? a.kernel : a.user, t0), a.seq, Int(a.bytes)))
}
for o in offsets { csv?.append(String(format: "probe,%.3f,0,0,0,,,,,,%.3f\n", ms(o.at, t0), Double(o.roundTrip) / 1e6)) }

// Stalls: the longest silences, and how many packets then arrived together (within 3 ms of the first).
var stalls: [[String: Any]] = []
for i in rows.indices.sorted(by: { rows[$0].gap > rows[$1].gap }).prefix(12) where rows[i].gap > 12.5 {
    var burst = 1
    var j = i + 1
    while j < rows.count, (rows[j].t - rows[i].t) * 1000 <= 3 { burst += 1; j += 1 }
    stalls.append(["at_s": (rows[i].t * 100).rounded() / 100, "silence_ms": (rows[i].gap * 10).rounded() / 10, "then_together": burst,
                   // no answered probe yet: the transit is unknown, and JSON has no NaN
                   "transit_ms_of_first": rows[i].transit.isFinite ? (rows[i].transit * 10).rounded() / 10 : NSNull()])
}
// Per second: count, transit median and worst, longest silence.
var perSecond: [[String: Any]] = []
let secondsMeasured = Int((rows.last?.t ?? 0).rounded(.up))
var k = 0
for s in 0..<max(secondsMeasured, 1) {
    var tr: [Double] = [], g = 0.0, n = 0
    while k < rows.count, rows[k].t < Double(s + 1) {
        if !rows[k].transit.isNaN { tr.append(rows[k].transit) }
        g = max(g, rows[k].gap); n += 1; k += 1
    }
    tr.sort()
    func r(_ v: Double) -> Any { v.isNaN ? NSNull() : (v * 10).rounded() / 10 }
    perSecond.append(["s": s, "packets": n, "transit_p50": r(percentile(tr, 0.5)), "transit_p99": r(percentile(tr, 0.99)),
                      "transit_max": r(tr.last ?? .nan), "silence_max": r(g)])
}

let duration = ms(last.user, first.user) / 1000
let roundTrips = offsets.map { Double($0.roundTrip) / 1e6 }
let summary: [String: Any] = [
    "tool": "acwire-recv",
    "port": Int(opt.port),
    "seconds": (duration * 1000).rounded() / 1000,
    "kernel_stamps": kernelStamps,
    "hand_packets_without_kernel_stamp": unstamped,
    "clock": ["continuous_minus_absolute_drift_ns": Int64(bitPattern: ticksToNs(clockDiffEnd)) - Int64(bitPattern: ticksToNs(clockDiffStart)),
              "monotonic_raw_minus_continuous_ns": rawVsContinuousNs],
    "hand_packets": hand.count,
    "packets_per_second": (Double(hand.count) / max(duration, 1e-9) * 10).rounded() / 10,
    "previews": arrivals.filter { $0.kind == 1 }.count,
    "other_datagrams": arrivals.filter { $0.kind == 2 }.count,
    "sequence": ["first": Int(first.seq), "highest": Int(highest), "missing": lost, "late_out_of_order": reordered, "duplicates": duplicates],
    "sender_changes": peerChanges,
    "probes": ["answered": offsets.count, "round_trip_ms": spread(roundTrips),
               "offset_first_to_last_best_ms": offsets.count > 1
                   ? (Double((offset(at: last.user)?.offset ?? 0) - ({ cursor = 0; return offset(at: first.user)?.offset ?? 0 })()) / 1e6) : 0],
    "phone_capture_to_send_ms": spread(phone),
    "transit_ms": spread(transit),
    "age_at_kernel_ms": spread(ageKernel),
    "age_at_program_ms": spread(ageUser),
    "wake_ms": spread(wake),
    "round_trip_of_probe_used_ms": spread(usedRoundTrips),
    "gap_between_arrivals_ms": spread(gaps),
    "silences": ["over_12.5_ms": gaps.filter { $0 > 12.5 }.count, "over_25_ms": gaps.filter { $0 > 25 }.count,
                 "over_50_ms": gaps.filter { $0 > 50 }.count, "over_100_ms": gaps.filter { $0 > 100 }.count],
    "arrived_within_0.5_ms_of_previous": gaps.filter { $0 < 0.5 }.count,
    "longest_silences": stalls,
    "per_second": perSecond,
]
if let path = opt.out, let csv {
    do { try csv.write(toFile: path, atomically: true, encoding: .utf8) } catch { fail("cannot write \(path): \(error.localizedDescription)") }
}
let json = try JSONSerialization.data(withJSONObject: summary, options: [.sortedKeys])
FileHandle.standardOutput.write(json)
FileHandle.standardOutput.write("\n".data(using: .utf8)!)
