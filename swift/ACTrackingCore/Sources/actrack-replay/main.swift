// Drives the Swift tracker from another process, one frame at a time.
//
//   actrack-replay --width W --height H --detector <path> --landmark <path> [--landmark2 <path>]
//                  [--units cpu|ne|all|gpu] [--max-hands 2]
//
// Protocol (binary, native endianness):
//   stdin : messages of one command byte plus payload: 'F' followed by W*H*3 bytes of interleaved RGB
//           (answered with one record), or 'R' (reset the tracking state; no answer). End of input ends the run.
//   stdout: one record of `recordFloats` float32 per frame:
//           [nHands, ranDetector, landmarkCalls, tDetCrop, tDetInfer, tLmCrop, tLmInfer, tLogic, tTotal, decodedCount]
//           then for each of maxHands slots: presence, handednessRaw, roi(cx, cy, w, h, rot),
//           63 landmarks (x, y normalised to the image; z as the pipeline reports it), 63 world landmarks.
//           Unused slots are zero with presence 0.
// The first thing written to stdout is one record-sized header: [magic 4242, recordFloats, maxHands, 0...].
import ACTracking
import ACTrackingCore
import CoreML
import Foundation

func fail(_ s: String) -> Never { FileHandle.standardError.write((s + "\n").data(using: .utf8)!); exit(2) }

var args: [String: String] = [:]
var it = CommandLine.arguments.dropFirst().makeIterator()
while let k = it.next() {
    guard k.hasPrefix("--"), let v = it.next() else { fail("bad argument \(k)") }
    args[String(k.dropFirst(2))] = v
}
guard let w = args["width"].flatMap({ Int($0) }), let h = args["height"].flatMap({ Int($0) }),
      let det = args["detector"], let lm = args["landmark"] else { fail("need --width --height --detector --landmark") }
let maxHands = Int(args["max-hands"] ?? "2") ?? 2
let units: MLComputeUnits
switch args["units"] ?? "cpu" {
case "cpu": units = .cpuOnly
case "ne": units = .cpuAndNeuralEngine
case "gpu": units = .cpuAndGPU
case "all": units = .all
default: fail("--units must be cpu, ne, gpu or all")
}

let headerFloats = 10, slotFloats = 2 + 5 + 63 + 63
let recordFloats = headerFloats + maxHands * slotFloats
let tracker: HandTracker
do {
    tracker = try HandTracker(
        models: HandModelURLs(detector: URL(fileURLWithPath: det), landmark: URL(fileURLWithPath: lm),
                              landmarkBatch2: args["landmark2"].map { URL(fileURLWithPath: $0) }),
        computeUnits: units, imageWidth: w, imageHeight: h, maxHands: maxHands)
} catch { fail("could not load models: \(error)") }

let frameBytes = w * h * 3
let frame = UnsafeMutablePointer<UInt8>.allocate(capacity: frameBytes)
var record = [Float](repeating: 0, count: recordFloats)

func writeRecord() {
    record.withUnsafeBytes { raw in
        var off = 0
        while off < raw.count {
            let n = write(STDOUT_FILENO, raw.baseAddress! + off, raw.count - off)
            if n <= 0 { exit(3) }
            off += n
        }
    }
}

record[0] = 4242; record[1] = Float(recordFloats); record[2] = Float(maxHands)
writeRecord()

var command: UInt8 = 0
while read(STDIN_FILENO, &command, 1) == 1 {
    if command == UInt8(ascii: "R") { tracker.reset(); continue }
    guard command == UInt8(ascii: "F") else { fail("unknown command byte \(command)") }
    var got = 0
    while got < frameBytes {
        let n = read(STDIN_FILENO, frame + got, frameBytes - got)
        if n <= 0 { break }
        got += n
    }
    if got < frameBytes { fail("truncated frame: \(got) of \(frameBytes) bytes") }
    let summary: FrameSummary
    do {
        summary = try tracker.process(.rgb8(base: UnsafePointer(frame), width: w, height: h, bytesPerRow: w * 3))
    } catch { fail("inference failed: \(error)") }
    let t = tracker.timings
    for i in 0..<recordFloats { record[i] = 0 }
    record[0] = Float(summary.handCount); record[1] = summary.ranDetector ? 1 : 0; record[2] = Float(t.landmarkCalls)
    record[3] = Float(t.detectorCrop); record[4] = Float(t.detectorInference); record[5] = Float(t.landmarkCrop)
    record[6] = Float(t.landmarkInference); record[7] = Float(t.logic); record[8] = Float(t.total)
    record[9] = Float(summary.decodedCount)
    for s in 0..<min(summary.handCount, maxHands) {
        let hand = tracker.core.hand(at: s)
        var o = headerFloats + s * slotFloats
        record[o] = hand.presence; record[o + 1] = hand.handednessRaw
        record[o + 2] = hand.roi.cx; record[o + 3] = hand.roi.cy; record[o + 4] = hand.roi.width
        record[o + 5] = hand.roi.height; record[o + 6] = hand.roi.rotation
        o += 7
        for k in 0..<63 { record[o + k] = hand.landmarks[k]; record[o + 63 + k] = hand.worldLandmarks[k] }
    }
    writeRecord()
}
