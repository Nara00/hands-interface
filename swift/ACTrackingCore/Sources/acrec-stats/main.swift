// Runs a recorded packet stream through the interaction engine and prints what an application would
// have seen: every pinch (start, end, hand, where), per-hand identity lifetimes and two-hand gestures.
//
//   acrec-stats <file.acrec> [--rule v1|v2] [--no-in-view] [--no-duplicate-suppression]
//       rule 1 only: [--enter 0.30] [--leave 0.70] [--plain | --no-fist-rejection --no-arming --release-hold 0]
//       rule 2 only: [--set name=value ...]   (enter deep dwell leave hold arm refractory indexCurl fistIndex
//                    cancelIndex cancelWindow maxSizeRate gate gateJump gateMerged gateClear gateTimeout thumbStill)
//
// Output: one JSON object on stdout. Used by perception/scripts/eval_interaction.py to compare the
// engine's events with the spoken script of a take.
import ACInteraction
import ACWire
import Foundation

var args = Array(CommandLine.arguments.dropFirst())
guard let path = args.first else {
    FileHandle.standardError.write("usage: acrec-stats <file.acrec> [--no-fist-rejection] [--enter x] [--leave y]\n".data(using: .utf8)!)
    exit(2)
}
args.removeFirst()
var cfg = InteractionEngine.Config()
var traceID: Int?
var pointerCSV: String?
var i = 0
while i < args.count {
    switch args[i] {
    case "--no-fist-rejection": cfg.rejectFist = false
    case "--no-arming": cfg.requireArming = false
    case "--no-in-view": cfg.requireInView = false
    case "--no-duplicate-suppression": cfg.duplicateRadius = 0
    case "--release-hold": i += 1; cfg.pinchReleaseHold = Double(args[i])!
    case "--plain":      // thresholds only
        cfg.rejectFist = false; cfg.requireArming = false; cfg.requireInView = false; cfg.duplicateRadius = 0; cfg.pinchReleaseHold = 0
    case "--trace": i += 1; traceID = Int(args[i])!      // every frame of one identity, on stderr
    case "--pointer-csv": i += 1; pointerCSV = args[i]   // every hand on every frame: the pointer and its velocity
    case "--rule":
        i += 1
        switch args[i] {
        case "v1": cfg.pinchRule = .v1
        case "v2": cfg.pinchRule = .v2
        default: FileHandle.standardError.write("unknown rule \(args[i])\n".data(using: .utf8)!); exit(2)
        }
    case "--set":
        i += 1
        let kv = args[i].split(separator: "=", maxSplits: 1).map(String.init)
        guard kv.count == 2, let x = Double(kv[1]) else { FileHandle.standardError.write("--set name=value\n".data(using: .utf8)!); exit(2) }
        let f = Float(x)
        switch kv[0] {
        case "enter": cfg.pinch.enter = f
        case "deep": cfg.pinch.deep = f
        case "dwell": cfg.pinch.dwell = x
        case "leave": cfg.pinch.leave = f
        case "hold": cfg.pinch.hold = x
        case "arm": cfg.pinch.arm = f
        case "refractory": cfg.pinch.refractory = x
        case "indexCurl": cfg.pinch.indexCurl = f
        case "fistIndex": cfg.pinch.fistIndex = f
        case "cancelIndex": cfg.pinch.cancelIndex = f
        case "cancelWindow": cfg.pinch.cancelWindow = x
        case "maxSizeRate": cfg.pinch.maxSizeRate = f
        case "gate": cfg.pinch.gate = x != 0
        case "gateJump": cfg.pinch.gateJump = f
        case "gateMerged": cfg.pinch.gateMerged = f
        case "gateClear": cfg.pinch.gateClear = f
        case "gateTimeout": cfg.pinch.gateTimeout = x
        case "thumbStill": cfg.pinch.thumbStill = f
        case "releaseLead": cfg.spatial.releaseLead = x
        case "tiltFree": cfg.spatial.tiltFreeSize = x != 0
        case "leadSlowdownSpan": cfg.leadSlowdownSpan = x
        case "releaseWindow": cfg.spatial.releaseWindow = x
        default: FileHandle.standardError.write("unknown parameter \(kv[0])\n".data(using: .utf8)!); exit(2)
        }
    case "--enter": i += 1; cfg.pinchEnter = Float(args[i])!
    case "--leave": i += 1; cfg.pinchLeave = Float(args[i])!
    default: FileHandle.standardError.write("unknown argument \(args[i])\n".data(using: .utf8)!); exit(2)
    }
    i += 1
}

let packets = try TrackRecording.read(URL(fileURLWithPath: path))
let engine = InteractionEngine(config: cfg)
struct Open { var id: Int; var t0: Double; var seen: Double; var x: Double; var y: Double; var outer: Int; var committed: Double? }
var suspectFrames = 0
var open: [Int: Open] = [:]
var pinches: [[String: Any]] = []
var firstSeen: [Int: Double] = [:], lastSeen: [Int: Double] = [:], frames: [Int: Int] = [:]
var rightFrames: [Int: Int] = [:], handednessTurns: [Int: Int] = [:], lastRight: [Int: Bool] = [:]
var twoHandFrames = 0, twoHandEpisodes = 0, inTwoHand = false
var path2 = 0.0, pathRaw = 0.0
var notAccepted = 0
var lastCursor: [Int: SIMD2<Double>] = [:], lastRaw: [Int: SIMD2<Double>] = [:]

var csv = pointerCSV == nil ? nil : "t,id,cursor_x,cursor_y,raw_x,raw_y,velocity_x,velocity_y,lead_confidence,pinching,space_x,space_y,space_z\n"
for p in packets {
    let t = Double(p.captureTimeNs) * 1e-9
    let f = engine.update(p, time: t)
    // a packet the engine did not take (the same time again, or an earlier one) is the previous frame once
    // more: it is counted, and nothing in it is counted twice
    guard engine.lastDisposition == .accepted else { notAccepted += 1; continue }
    for h in f.hands {
        // image-normalised positions, velocity per second; what `HandState.advanced(by:)` reads ahead with
        if h.pinch != .ended {
            csv?.append(String(format: "%.6f,%d,%.6f,%.6f,%.6f,%.6f,%.5f,%.5f,%.4f,%d,%.5f,%.5f,%.5f\n", t, h.id, h.cursor.x, h.cursor.y, h.rawCursor.x, h.rawCursor.y,
                               h.cursorVelocity.x, h.cursorVelocity.y, h.leadConfidence, h.isPinching ? 1 : 0, h.space.x, h.space.y, h.space.z))
        }
        if h.id == traceID {
            let g = HandGeometry(h.hand, imageWidth: Int(p.imageWidth), imageHeight: Int(p.imageHeight))
            FileHandle.standardError.write(String(format: "%.4f %@ pinching %d aperture %.3f index %.2f outer %d index-middle %.2f palm %.0f in view %d suspect %d\n",
                t, "\(h.pinch)", h.isPinching ? 1 : 0, h.aperture, g.indexExtension, h.extendedOuterFingers, g.indexToMiddle, g.palmSize,
                g.pinchIsInView(imageWidth: Int(p.imageWidth), imageHeight: Int(p.imageHeight)) ? 1 : 0, h.pinchIsSuspect ? 1 : 0).data(using: .utf8)!)
        }
        if h.pinchCommitted { open[h.pinchSerial]?.committed = t }
        // a pinch is its number, not the hand's identity (identities are reused)
        if h.pinch == .ended, let o = open.removeValue(forKey: h.pinchSerial) {
            // t0 / t1: when the fingers closed / opened; *_seen: when the engine said so
            var e: [String: Any] = ["id": h.id, "serial": h.pinchSerial, "t0": o.t0, "t1": max(h.pinchTime ?? t, o.t0), "t0_seen": o.seen,
                                    "t1_seen": max(t, o.seen),
                                    "x0": o.x, "y0": o.y, "x1": h.pinchPoint.x, "y1": h.pinchPoint.y, "outer_fingers_at_start": o.outer]
            if let c = o.committed { e["committed_seen"] = c }
            // how it ended when not by the fingers opening: a fist closing, the fingertips out of sight (the
            // hand still followed), or the hand lost (also: two hands that could not be told apart)
            if h.cancelled { e["cancelled"] = h.cancelledAsFist ? "fist" : (h.cancelledUnseen ? "unseen" : "lost") }
            if let v = h.releaseVelocity { e["release_velocity_camera_m_s"] = [v.x, v.y, v.z] }
            e["space_at_release_m"] = [h.space.x, h.space.y, h.space.z]
            pinches.append(e)
            continue
        }
        if h.pinchIsSuspect { suspectFrames += 1 }
        if h.pinch == .began {
            open[h.pinchSerial] = Open(id: h.id, t0: h.pinchTime ?? t, seen: t, x: h.pinchPoint.x, y: h.pinchPoint.y, outer: h.extendedOuterFingers,
                                       committed: h.pinchCommitted ? t : nil)
        }
        if firstSeen[h.id] == nil { firstSeen[h.id] = t }
        lastSeen[h.id] = t
        frames[h.id, default: 0] += 1
        if h.isRight { rightFrames[h.id, default: 0] += 1 }
        if let l = lastRight[h.id], l != h.isRight { handednessTurns[h.id, default: 0] += 1 }
        lastRight[h.id] = h.isRight
        if let c = lastCursor[h.id], let r = lastRaw[h.id] {
            let a = h.cursor - c, b = h.rawCursor - r
            path2 += (a * a).sum().squareRoot(); pathRaw += (b * b).sum().squareRoot()
        }
        lastCursor[h.id] = h.cursor; lastRaw[h.id] = h.rawCursor
    }
    if f.twoHand != nil { twoHandFrames += 1; if !inTwoHand { twoHandEpisodes += 1 } }
    inTwoHand = f.twoHand != nil
}
if let pointerCSV, let csv {
    do { try csv.write(toFile: pointerCSV, atomically: true, encoding: .utf8) } catch {
        FileHandle.standardError.write("cannot write \(pointerCSV): \(error.localizedDescription)\n".data(using: .utf8)!); exit(2)
    }
}
let lastT = packets.last.map { Double($0.captureTimeNs) * 1e-9 } ?? 0
// still closed when the recording ends: not an end. The times say "at least until"; never before the start.
for (serial, o) in open {
    var e: [String: Any] = ["id": o.id, "serial": serial, "t0": o.t0, "t1": max(lastT, o.t0), "t0_seen": o.seen, "t1_seen": max(lastT, o.seen),
                            "x0": o.x, "y0": o.y, "x1": o.x, "y1": o.y, "outer_fingers_at_start": o.outer, "open_at_end": true]
    if let c = o.committed { e["committed_seen"] = c }
    pinches.append(e)
}
pinches.sort { ($0["t0"] as! Double) < ($1["t0"] as! Double) }
let ids = frames.keys.sorted().map { id -> [String: Any] in
    ["id": id, "t0": firstSeen[id]!, "t1": lastSeen[id]!, "frames": frames[id]!,
     "right_fraction": Double(rightFrames[id] ?? 0) / Double(frames[id]!), "handedness_turns": handednessTurns[id] ?? 0]
}
let out: [String: Any] = [
    "packets": packets.count, "seconds": lastT,
    "config": cfg.pinchRule == .v1
        ? ["rule": "v1", "enter": cfg.pinchEnter, "leave": cfg.pinchLeave, "reject_fist": cfg.rejectFist, "arming": cfg.requireArming,
           "in_view": cfg.requireInView, "duplicate_radius": cfg.duplicateRadius, "release_hold_s": cfg.pinchReleaseHold,
           "max_missed_s": cfg.maxMissedSeconds]
        : ["rule": "v2", "enter": cfg.pinch.enter, "deep": cfg.pinch.deep, "dwell_s": cfg.pinch.dwell, "leave": cfg.pinch.leave,
           "hold_s": cfg.pinch.hold, "arm": cfg.pinch.arm, "refractory_s": cfg.pinch.refractory, "index_curl": cfg.pinch.indexCurl,
           "fist_index": cfg.pinch.fistIndex, "cancel_index": cfg.pinch.cancelIndex, "cancel_window_s": cfg.pinch.cancelWindow,
           "max_size_rate": cfg.pinch.maxSizeRate, "gate": cfg.pinch.gate, "gate_jump": cfg.pinch.gateJump,
           "gate_merged": cfg.pinch.gateMerged, "gate_clear": cfg.pinch.gateClear, "gate_timeout_s": cfg.pinch.gateTimeout,
           "thumb_still": cfg.pinch.thumbStill, "in_view": cfg.requireInView, "duplicate_radius": cfg.duplicateRadius,
           "max_missed_s": cfg.maxMissedSeconds, "max_blind_s": cfg.pinch.maxBlind, "stopped_penalty": cfg.stoppedPenalty,
           "ownership_margin": cfg.ownershipMargin, "tilt_free_size": cfg.spatial.tiltFreeSize],
    "packets_not_accepted": notAccepted,
    "suspect_frames": suspectFrames,
    "pinches": pinches, "identities": ids,
    "two_hand": ["frames": twoHandFrames, "episodes": twoHandEpisodes],
    "cursor_path_filtered_over_raw": pathRaw > 0 ? path2 / pathRaw : 0,
]
FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: out, options: [.sortedKeys]))
