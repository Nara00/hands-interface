// aclab-send: a stand-in for the iPhone sensor, to test the Lab's network source without a phone.
// Replays a recording over UDP in real time on its own clock, answers the host's time probes, and optionally
// sends synthetic preview JPEGs. Strictly the wire format of ACWire/Packets.swift.
//
//   aclab-send --acrec <track.acrec> [--to 127.0.0.1:47470] [--seconds 20] [--start 60] [--latency-ms 10]
//              [--clock-offset-ms 0] [--drop 0.0] [--preview-fps 0]
//
// --clock-offset-ms shifts every sender time (capture, send, pong) so the host has a real offset to estimate.
// --latency-ms is how long after a frame's capture time its packet is sent (a stand-in for camera + inference).
// --drop drops that fraction of hand packets (to see the loss counter).
import ACWire
import CoreGraphics
import Foundation
import ImageIO
import Network
import UniformTypeIdentifiers

func fail(_ s: String) -> Never { FileHandle.standardError.write((s + "\n").data(using: .utf8)!); exit(2) }

var args: [String: String] = [:]
var it = CommandLine.arguments.dropFirst().makeIterator()
while let k = it.next() {
    guard k.hasPrefix("--"), let v = it.next() else { fail("bad argument \(k)") }
    args[String(k.dropFirst(2))] = v
}
guard let path = args["acrec"] else { fail("need --acrec <file>") }
let target = (args["to"] ?? "127.0.0.1:\(WireService.defaultPort)").split(separator: ":")
guard target.count == 2, let port = NWEndpoint.Port(String(target[1])) else { fail("--to host:port") }
let seconds = Double(args["seconds"] ?? "20") ?? 20
let startAt = Double(args["start"] ?? "0") ?? 0
let latencyNs = UInt64((Double(args["latency-ms"] ?? "10") ?? 10) * 1e6)
let offsetNs = Int64((Double(args["clock-offset-ms"] ?? "0") ?? 0) * 1e6)
let dropRate = Double(args["drop"] ?? "0") ?? 0
let previewFps = Double(args["preview-fps"] ?? "0") ?? 0

let all: [HandPacket]
do { all = try TrackRecording.read(URL(fileURLWithPath: path)).sorted { $0.captureTimeNs < $1.captureTimeNs } } catch { fail("cannot read \(path): \(error)") }
guard let first = all.first else { fail("empty recording") }
let t0 = first.captureTimeNs + UInt64(startAt * 1e9)
let packets = all.filter { $0.captureTimeNs >= t0 && $0.captureTimeNs < t0 + UInt64(seconds * 1e9) }
guard !packets.isEmpty else { fail("no packets in the requested window") }

/// The sender's clock: the host's monotonic clock shifted by the simulated offset.
func senderNow() -> UInt64 { UInt64(bitPattern: Int64(bitPattern: wireNowNs()) &+ offsetNs) }

let queue = DispatchQueue(label: "send")
let conn = NWConnection(host: NWEndpoint.Host(String(target[0])), port: port, using: .udp)
var pongs = 0
func receive() {
    conn.receiveMessage { data, _, _, error in
        let t1 = senderNow()
        if let data, let probe = TimeProbe(data), !probe.isPong {
            conn.send(content: probe.pong(receivedAt: t1, sentAt: senderNow()).encoded(), completion: .idempotent)
            pongs += 1
        }
        if error == nil { receive() }
    }
}
conn.start(queue: queue)
receive()

func previewJPEG(_ n: Int) -> Data {
    let w = 480, h = 270
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    let k = CGFloat(n % 60) / 60
    ctx.setFillColor(CGColor(red: 0.1, green: 0.12 + 0.1 * k, blue: 0.25, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
    ctx.setFillColor(CGColor(red: 0.9, green: 0.5, blue: 0.3, alpha: 1))
    ctx.fillEllipse(in: CGRect(x: CGFloat(w) * k, y: 100, width: 60, height: 60))
    let out = NSMutableData()
    let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, ctx.makeImage()!, [kCGImageDestinationLossyCompressionQuality: 0.6] as CFDictionary)
    CGImageDestinationFinalize(dest)
    return out as Data
}

// Real-time replay: frame k is "captured" at start + (orig_k - orig_0) on the sender clock and sent latencyNs later.
let senderStart = senderNow() + 200_000_000
var sent = 0, dropped = 0, previews = 0
var nextPreview = senderStart
var buffer = [UInt8](repeating: 0, count: HandPacket.maxBytes)
var rng = SystemRandomNumberGenerator()
FileHandle.standardError.write("aclab-send: \(packets.count) packets (\(String(format: "%.1f", seconds)) s) to \(target[0]):\(port)\n".data(using: .utf8)!)
for (k, orig) in packets.enumerated() {
    let capture = senderStart + (orig.captureTimeNs - packets[0].captureTimeNs)
    let due = capture + latencyNs
    while true {
        let now = senderNow()
        if now >= due { break }
        let wait = due - now
        if wait > 2_000_000 { usleep(useconds_t((wait - 1_000_000) / 1000)) }
    }
    if previewFps > 0, senderNow() >= nextPreview {
        let pv = PreviewPacket(seq: UInt32(previews), captureTimeNs: capture, width: 480, height: 270, jpeg: previewJPEG(previews))
        conn.send(content: pv.encoded(), completion: .idempotent)
        previews += 1
        nextPreview += UInt64(1e9 / previewFps)
    }
    if dropRate > 0, Double.random(in: 0..<1, using: &rng) < dropRate { dropped += 1; continue }
    var p = orig
    p.seq = UInt32(k)
    p.captureTimeNs = capture
    p.sendTimeNs = senderNow()
    p.deliveryMicros = UInt16(latencyNs / 2000)
    p.processMicros = UInt16(latencyNs / 2000)
    let n = buffer.withUnsafeMutableBytes { p.encode(into: $0) }
    conn.send(content: Data(buffer[0..<n]), completion: .idempotent)
    sent += 1
}
usleep(300_000)
print("{\"sent\": \(sent), \"dropped\": \(dropped), \"previews\": \(previews), \"pongs\": \(pongs), \"clockOffsetMsSimulated\": \(Double(offsetNs) / 1e6), \"latencyMs\": \(Double(latencyNs) / 1e6)}")
conn.cancel()
