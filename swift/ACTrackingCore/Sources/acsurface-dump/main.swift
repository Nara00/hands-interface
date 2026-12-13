// A recorded Surface session, worked through again off line: every fingertip of every picture as the engine
// places it and decides it (CSV), and a summary to set the contact thresholds by.
//
//   swift run -c release acsurface-dump data/captures/surface-<date>/surface.acsrec [--csv touches.csv]
//       [--rest <metres>] [--down <metres>] [--up <metres>]      try other contact numbers on the same recording
//       [--labels steps.jsonl --offset <seconds>]                first step starts this far into the recording
//
// The recording is what a phone in Surface Mode sent ("ACS1" datagrams, `SurfaceRecording`). Times are the
// phone's capture times, from the first picture.
import ACSurface
import ACWire
import Foundation
import simd

var args = Array(CommandLine.arguments.dropFirst())
func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(2)
}

func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name) else { return nil }
    guard i + 1 < args.count, !args[i + 1].hasPrefix("--") else { fail("missing value for \(name)") }
    let v = args[i + 1]
    args.removeSubrange(i...(i + 1))
    return v
}
func number(_ name: String) -> Double? {
    guard let value = option(name) else { return nil }
    guard let n = Double(value), n.isFinite else { fail("invalid number for \(name): \(value)") }
    return n
}
let csvPath = option("--csv")
let labelsPath = option("--labels")
let offset = number("--offset")
var tuning = ContactEstimator.Tuning()
if let v = number("--rest") { tuning.restHeight = v }
if let v = number("--down") { tuning.downMargin = v }
if let v = number("--up") { tuning.upMargin = v }
guard args.count == 1, let path = args.first, !path.hasPrefix("--"), labelsPath != nil || offset == nil else {
    fail("usage: acsurface-dump <surface.acsrec> [--csv out.csv] [--rest m] [--down m] [--up m] [--labels labels.jsonl --offset seconds]")
}

struct Label: Decodable {
    let label: String
    let start_unix, end_unix: Double
}

struct PadCounts {
    var moves = 0, clicks = 0, scrolls = 0
    mutating func count(_ event: TrackpadEvent) {
        switch event {
        case .move: moves += 1
        case .button(_, true, _): clicks += 1
        case .scroll: scrolls += 1
        default: break
        }
    }
}

struct FingerCounts {
    var seen = 0, heights = 0, down = 0, landings = 0
    var pad = PadCounts()
}

struct StepReport {
    let label: String
    let interval: Range<Double>
    var frames = 0
    var fingers: [Int: FingerCounts] = [:]
    var pad = PadCounts()

    mutating func observe(_ touches: [SurfaceTouch], previouslyDown: Set<Int>) {
        frames += 1
        for tip in touches {
            var counts = fingers[tip.id] ?? FingerCounts()
            counts.seen += 1
            if tip.height != nil { counts.heights += 1 }
            if tip.isDown {
                counts.down += 1
                if !previouslyDown.contains(tip.id) { counts.landings += 1 }
            }
            fingers[tip.id] = counts
        }
    }

    func show() {
        let times = String(format: "%.3f..%.3f", interval.lowerBound, interval.upperBound)
        print("\(label) [\(times) s]  frames \(frames)  moves \(pad.moves)  clicks \(pad.clicks)  scroll \(pad.scrolls)")
        for id in fingers.keys.sorted() {
            guard let counts = fingers[id], let finger = Finger(rawValue: id % 8) else { continue }
            let fraction = counts.seen > 0 ? String(format: "%.3f", Double(counts.down) / Double(counts.seen)) : "-"
            print("  hand \(id / 8) \(finger)  height \(counts.heights)/\(counts.seen)  down \(fraction)  landings \(counts.landings)  moves \(counts.pad.moves)  clicks \(counts.pad.clicks)  scroll \(counts.pad.scrolls)")
        }
    }
}

func readSteps(_ path: String, offset: Double) throws -> [StepReport] {
    let contents = try String(contentsOfFile: path, encoding: .utf8)
    let decoder = JSONDecoder()
    var first: Double?
    var steps: [StepReport] = []
    for (i, line) in contents.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
        if line.allSatisfy(\.isWhitespace) { continue }
        guard let step = try? decoder.decode(Label.self, from: Data(line.utf8)), step.end_unix > step.start_unix else {
            fail("\(path):\(i + 1): expected label, start_unix and a later end_unix")
        }
        let origin = first ?? step.start_unix
        first = origin
        let start = step.start_unix - origin + offset, end = step.end_unix - origin + offset
        steps.append(StepReport(label: step.label, interval: start..<end))
    }
    if steps.isEmpty { fail("\(path): no labels") }
    return steps
}

var steps: [StepReport] = []
if let labelsPath {
    do { steps = try readSteps(labelsPath, offset: offset ?? 0) }
    catch { fail("cannot read \(labelsPath): \(error.localizedDescription)") }
}

let entries: [(arrivedNs: UInt64, datagram: Data)]
do { entries = try SurfaceRecording.read(URL(fileURLWithPath: path)) } catch {
    FileHandle.standardError.write(Data("cannot read \(path): \(error.localizedDescription)\n".utf8))
    exit(1)
}

var estimator = ContactEstimator(tuning: tuning)
let desk = Workspace(name: "Desk", regions: [
    Region(id: "desk", name: "The desk", kind: .trackpad, shape: .rect(centre: .zero, size: SIMD2(8, 8), angle: 0))
])
var interactor = SurfaceInteractor()
var previousTips: [SurfaceTouch] = [], scrollTips: [SurfaceTouch] = []
var frame: DeskFrame?
var csv = "t,hand,finger,x,y,height,down,contact\n"
var packets = 0, withDesk = 0, tracked = 0, withDepth = 0, tracking = 0, pictures = 0
var handCounts = [0, 0, 0]
var first: UInt64?, last: UInt64 = 0
var heights: [Finger: [Double]] = [:], noHeight: [Finger: Int] = [:], seenFinger: [Finger: Int] = [:]
var wasDown = Set<Int>(), landings = 0, lifts = 0, downFrames = 0
var cameraHeights: [Double] = [], lookingDown: [Double] = []

for e in entries {
    guard let p = SurfacePacket(e.datagram) else {
        if PreviewPacket(e.datagram) != nil { pictures += 1 }
        continue
    }
    if first != nil, p.captureTimeNs <= last { continue }
    packets += 1
    if first == nil { first = p.captureTimeNs }
    last = p.captureTimeNs
    handCounts[min(p.hands.count, 2)] += 1
    if p.flags.contains(.planeTracked) { tracked += 1 }
    if p.flags.contains(.hasDepth) { withDepth += 1 }
    if p.flags.contains(.tracking) { tracking += 1 }
    guard let view = p.view else {
        // As in the hub, losing the desk cancels the gesture without manufacturing a click.
        estimator = ContactEstimator(tuning: tuning)
        _ = interactor.cancelTrackpads()
        wasDown = []
        previousTips = []
        scrollTips = []
        continue
    }
    withDesk += 1
    cameraHeights.append(view.height)
    lookingDown.append(view.elevation * 180 / .pi)
    if frame == nil || !p.flags.contains(.tracking) { frame = DeskFrame.under(view) }
    guard var f = frame else { continue }
    f.up = view.normal
    f.origin -= view.normal * view.height(of: f.origin)
    frame = f
    let t = Double(p.captureTimeNs &- (first ?? 0)) * 1e-9
    let placed = SurfaceGeometry.place(p.observations, view: view, frame: f)
    let decided = estimator.step(time: t, touches: placed.touches)
    let down = Set(decided.filter(\.isDown).map(\.id))
    if !steps.isEmpty {
        // Replay gaps and pre-roll too. A held finger crossing a label boundary lands only once.
        let output = interactor.step(SurfaceFrame(time: t, touches: decided, hands: placed.hands), workspace: desk)
        let active = steps.indices.filter { steps[$0].interval.contains(t) }
        for i in active { steps[i].observe(decided, previouslyDown: wasDown) }
        // A second hand resting flat cannot own the pointer. Keep its individual
        // height and landing counts without obscuring the moving hand's events.
        let hands = Dictionary(grouping: decided.filter(\.isDown), by: \.hand)
        let tips = hands.values.filter { $0.count < 5 }.flatMap { $0 }.filter { $0.finger != .thumb }
        for item in output.trackpad {
            // The recognizer reports events for the pad. Credit only unambiguous contributors.
            // A click arrives on release, and scroll momentum belongs to the original pair.
            let participants: [SurfaceTouch]
            switch item.event {
            case .move: participants = tips.count == 1 ? tips : []
            case .button(let button, true, _):
                let pressed = tips.isEmpty ? previousTips : tips
                participants = pressed.count == (button == .right ? 2 : 1) ? pressed : []
            case .scroll(_, let phase):
                if phase == .began { scrollTips = tips.count == 2 ? tips : [] }
                participants = scrollTips
            default: continue
            }
            for i in active {
                steps[i].pad.count(item.event)
                for tip in participants { steps[i].fingers[tip.id, default: FingerCounts()].pad.count(item.event) }
            }
        }
        previousTips = tips
    }
    landings += down.subtracting(wasDown).count
    lifts += wasDown.subtracting(down).count
    wasDown = down
    for (raw, touch) in zip(placed.touches, decided) {
        seenFinger[touch.finger, default: 0] += 1
        if let h = raw.height { heights[touch.finger, default: []].append(h) } else { noHeight[touch.finger, default: 0] += 1 }
        if touch.isDown { downFrames += 1 }
        if csvPath != nil {
            csv += String(format: "%.4f,%d,%@,%.4f,%.4f,%@,%d,%.2f\n", t, touch.hand, "\(touch.finger)", touch.at.x, touch.at.y,
                          raw.height.map { String(format: "%.4f", $0) } ?? "", touch.isDown ? 1 : 0, touch.contact)
        }
    }
}

func centile(_ v: [Double], _ q: Double) -> Double { v.isEmpty ? .nan : v.sorted()[min(v.count - 1, Int(Double(v.count - 1) * q + 0.5))] }
let seconds = Double(last &- (first ?? last)) * 1e-9
func share(_ n: Int) -> String { packets == 0 ? "-" : String(format: "%.0f %%", Double(n) / Double(packets) * 100) }
print("\(path)")
print(String(format: "packets %d over %.1f s (%.1f a second); pictures kept %d", packets, seconds, seconds > 0 ? Double(packets) / seconds : 0, pictures))
print("with a desk \(share(withDesk)) (a tracked plane \(share(tracked))); with depth \(share(withDepth)); the phone knowing its place \(share(tracking))")
print("hands per picture: none \(share(handCounts[0])), one \(share(handCounts[1])), two \(share(handCounts[2]))")
if !cameraHeights.isEmpty {
    print(String(format: "camera %.1f cm above the desk (median), looking %.0f degrees down", centile(cameraHeights, 0.5) * 100, centile(lookingDown, 0.5)))
}
print(String(format: "contact numbers used: rest %.1f mm, down at +%.1f, up at +%.1f", tuning.restHeight * 1000, tuning.downMargin * 1000, tuning.upMargin * 1000))
print("fingertip heights above the desk, millimetres (5th, 25th, 50th, 75th, 95th centile), and how often there was none:")
for finger in Finger.allCases {
    let h = heights[finger] ?? [], n = seenFinger[finger] ?? 0
    guard n > 0 else { continue }
    let none = String(format: "%.0f %%", Double(noHeight[finger] ?? 0) / Double(n) * 100)
    print(String(format: "  %-7@ %6.1f %6.1f %6.1f %6.1f %6.1f   no height %@ of %d", "\(finger)" as NSString,
                 centile(h, 0.05) * 1000, centile(h, 0.25) * 1000, centile(h, 0.5) * 1000, centile(h, 0.75) * 1000, centile(h, 0.95) * 1000, none as NSString, n))
}
print("landings \(landings), lifts \(lifts), finger-frames down \(downFrames)")
if !steps.isEmpty {
    print("Guided steps (seconds from first packet, end exclusive). Height and down use all frames seeing that finger.")
    print("Trackpad totals count presses once and include all scroll phases. Finger rows credit identifiable participants, including both tips of a scroll.")
    for step in steps { step.show() }
}
if let csvPath {
    do { try csv.write(toFile: csvPath, atomically: true, encoding: .utf8); print("wrote \(csvPath)") } catch {
        FileHandle.standardError.write(Data("cannot write \(csvPath): \(error.localizedDescription)\n".utf8))
        exit(1)
    }
}
