import ACSurface
import Foundation
import SwiftUI

/// Where to stand the phone so that it sees the desk, the five fingertips of a flat hand and their touches.
/// The decision is pure (the phone's pose and the fingertips in, advice out) so that it can be checked without
/// a phone; `DeskPlacementGuide` draws it on Desk › Camera.
enum DeskPlacement {
    /// PROVISIONAL. The range comes from a handful of positions tried on one desk with one phone (iPhone 17
    /// Pro Max), not from a protocol: 28 to 36 cm up and 44 to 50° down found the desk and saw touches or five
    /// fingers on Nara's desk (2026-12-13); 30 to 33 cm and 51 to 56° did on Matías's (ledger S-2, S-3). At
    /// 64 cm small things broke up; at 86° down the desk was not found; at 19° the phone saw the room.
    struct Target {
        /// Metres from the desk up to the camera.
        var height = 0.28...0.36
        /// Degrees below level.
        var lookingDown = 44.0...56.0
        /// Flatter than this the phone sees the room more than the desk.
        var tooFlat = 25.0
        /// Steeper than this it looks almost straight down.
        var tooSteep = 75.0
        /// Metres along the desk from the point under the phone. Small things held steady at 20 to 30 cm and
        /// broke into fragments at 50 to 70 cm (Nara's desk, 2026-12-13; nothing in between was tried).
        var near = 0.30
    }

    struct Pose: Equatable {
        var receiving = true
        /// The phone reports a desk plane (its own, or the level the depth sees most of).
        var deskSeen = true
        /// Metres above the desk; meaningless until a desk is seen.
        var height = 0.0
        /// Degrees below level; known before any desk is.
        var lookingDown = 0.0
    }

    /// One fingertip of the hand being checked, as the Mac already receives it.
    struct Tip: Equatable {
        var finger: Finger
        /// Metres above the desk; nil when the depth gave none.
        var height: Double?
        var isDown: Bool
    }

    enum Hand: Equatable {
        case none
        /// These fingertips are not seen at all.
        case missing([Finger], atEdge: Bool)
        /// All five are seen, but the depth gives no height for these: their touches cannot be told.
        case noHeight([Finger])
        /// All five have a height; these read as lifted.
        case lifted([Finger])
        /// All five read as touching.
        case flat
    }

    enum Step: Equatable { case connect, findDesk, tilt, height, hand, done }

    struct Advice: Equatable {
        var step: Step
        var head: String
        var detail: String
        /// Centimetres outside the range: negative is too low, positive too high, 0 inside.
        var heightOff = 0.0
        /// Degrees outside the range: negative is too flat, positive too steep, 0 inside.
        var tiltOff = 0.0
        var hand = Hand.none
        /// The pose is inside the range (whatever the hand says).
        var poseGood: Bool { step == .hand || step == .done }
    }

    /// How far a value is outside a range, signed; 0 inside.
    static func off(_ value: Double, _ range: ClosedRange<Double>) -> Double {
        value < range.lowerBound ? value - range.lowerBound : (value > range.upperBound ? value - range.upperBound : 0)
    }

    /// Metres along the desk from under the phone to where the middle of its picture lands.
    static func reach(_ pose: Pose) -> Double? {
        guard pose.deskSeen, pose.lookingDown > 5, pose.lookingDown < 89 else { return nil }
        return pose.height / tan(pose.lookingDown * .pi / 180)
    }

    static func hand(_ tips: [Tip], atEdge: Bool) -> Hand {
        guard !tips.isEmpty else { return .none }
        let seen = Set(tips.map(\.finger))
        let missing = Finger.allCases.filter { !seen.contains($0) }
        if !missing.isEmpty { return .missing(missing, atEdge: atEdge) }
        let blind = Finger.allCases.filter { f in !tips.contains { $0.finger == f && $0.height != nil } }
        if !blind.isEmpty { return .noHeight(blind) }
        let lifted = Finger.allCases.filter { f in !tips.contains { $0.finger == f && $0.isDown } }
        return lifted.isEmpty ? .flat : .lifted(lifted)
    }

    /// One thing to do at a time, the one that matters most first: a desk, then the tilt (it decides whether
    /// there is a desk at all), then the height. The hand comes after the camera and only when asked for
    /// (`checking`): hands pass through the picture all the time and must not change what the guide says.
    ///
    /// `holding` says the pose was good a moment ago: it then stays good until it is a whole centimetre or
    /// degree outside the range, so that a stand standing at the range's edge does not flip the advice.
    static func advise(_ pose: Pose, checking: Bool = false, tips: [Tip] = [], handAtEdge: Bool = false, holding: Bool = false, target: Target = Target()) -> Advice {
        var target = target
        if holding {
            target.height = target.height.lowerBound - 0.01...target.height.upperBound + 0.01
            target.lookingDown = target.lookingDown.lowerBound - 1...target.lookingDown.upperBound + 1
        }
        guard pose.receiving else {
            return Advice(step: .connect, head: "Waiting for iPhone",
                          detail: "Start Desk on the iPhone and stand it with the rear camera looking at your desk.")
        }
        // Whole degrees and centimetres: the stand does not move by less, and the advice must not flicker.
        let down = pose.lookingDown.rounded(), cm = (pose.height * 100).rounded()
        let tilt = off(down, target.lookingDown)
        let wanted = String(format: "%.0f to %.0f°", target.lookingDown.lowerBound, target.lookingDown.upperBound)
        guard pose.deskSeen else {
            if down < target.tooFlat {
                return Advice(step: .findDesk, head: "Tilt the phone down",
                              detail: String(format: "It looks only %.0f° below level and sees the room more than the desk. Aim it %@ down.", down, wanted),
                              tiltOff: tilt)
            }
            if down > target.tooSteep {
                return Advice(step: .findDesk, head: "Tilt the phone up",
                              detail: String(format: "It looks almost straight down (%.0f°) and has not found the desk. Aim it %@ down.", down, wanted),
                              tiltOff: tilt)
            }
            return Advice(step: .findDesk, head: "Looking for the desk",
                          detail: "Keep the phone still for a moment, with a clear patch of desk in front of the camera.", tiltOff: tilt)
        }
        let height = off(cm, (target.height.lowerBound * 100).rounded()...(target.height.upperBound * 100).rounded())
        let range = String(format: "%.0f to %.0f cm", target.height.lowerBound * 100, target.height.upperBound * 100)
        if tilt != 0 {
            return Advice(step: .tilt, head: String(format: tilt < 0 ? "Tilt the phone down %.0f°" : "Tilt the phone up %.0f°", abs(tilt)),
                          detail: String(format: "It looks %.0f° below level. Fingers were seen best at %@ down.", down, wanted),
                          heightOff: height, tiltOff: tilt)
        }
        if height != 0 {
            let why = height > 0 ? "From higher up, fingertips get small in the picture and break up."
                                 : "Lower than that has not been tried."
            return Advice(step: .height, head: String(format: height < 0 ? "Raise the phone %.0f cm" : "Lower the phone %.0f cm", abs(height)),
                          detail: String(format: "The camera is %.0f cm above the desk. Fingers were seen best at %@. %@", cm, range, why),
                          heightOff: height)
        }
        let hand = checking ? hand(tips, atEdge: handAtEdge) : .none
        func names(_ fingers: [Finger]) -> String { fingers.map { String(describing: $0) }.joined(separator: ", ") }
        switch hand {
        case .none:
            let place = reach(pose).map { String(format: ", about %.0f cm in front of the stand", $0 * 100) } ?? ""
            if checking {
                return Advice(step: .hand, head: "Lay your open hand flat on the desk",
                              detail: "Fingers apart\(place). Hold it still for a moment.", hand: hand)
            }
            return Advice(step: .hand, head: "Good here. Leave it still.",
                          detail: "Next: clear the desk and choose Learn the empty desk. Then Check my hand shows whether all five fingertips and their touches are seen.", hand: hand)
        case .missing(let fingers, let atEdge):
            let fix = atEdge ? "Your hand is at the edge of the picture: move it toward the middle, or the phone back a little."
                             : "Spread your fingers and keep the hand flat. If they stay missing, bring the phone a little nearer."
            return Advice(step: .hand, head: "\(5 - fingers.count) of 5 fingertips seen",
                          detail: "Missing: \(names(fingers)). \(fix)", hand: hand)
        case .noHeight(let fingers):
            return Advice(step: .hand, head: "5 fingertips seen, \(fingers.count) without a height",
                          detail: "The depth gives no height for \(names(fingers)), so a touch there cannot be told from a hover. Spread your fingers and hold still for a moment.", hand: hand)
        case .lifted(let fingers):
            return Advice(step: .hand, head: "5 fingertips seen, \(5 - fingers.count) touching",
                          detail: "With the hand flat, \(names(fingers)) read\(fingers.count == 1 ? "s" : "") as lifted. Keep the hand flat and choose My hand is flat.", hand: hand)
        case .flat:
            return Advice(step: .done, head: "All five fingertips touch",
                          detail: "Lift one finger at a time: only that one should switch to lifted. Then lift the hand: none should read as touching.", hand: hand)
        }
    }

    /// The hand being checked, held steady: the same hand while it is in view (a second hand reaching for the
    /// Mac does not take over), and a fingertip the tracker drops for a few frames stays as it was.
    struct HandHold {
        /// Seconds a fingertip, or the whole hand, may go unseen before it counts as gone.
        var hold = 0.4
        private(set) var hand: Int?
        private var last: [Finger: Tip] = [:]
        private var seenAt: [Finger: Double] = [:]
        private var time = -Double.infinity

        mutating func update(_ hands: [Int: [Tip]], time now: Double) -> [Tip] {
            if now < time { self = HandHold(hold: hold) }
            time = now
            let lastSeen = seenAt.values.max() ?? -.infinity
            if hand.map({ hands[$0]?.isEmpty ?? true }) ?? true, now - lastSeen > hold {
                // (the fuller hand; the lower number on a tie, so that two equal hands do not alternate)
                hand = hands.filter { !$0.value.isEmpty }.max { ($0.value.count, -$0.key) < ($1.value.count, -$1.key) }?.key
                last = [:]; seenAt = [:]
            }
            for tip in hand.flatMap({ hands[$0] }) ?? [] { last[tip.finger] = tip; seenAt[tip.finger] = now }
            return Finger.allCases.compactMap { f in seenAt[f].flatMap { now - $0 <= hold ? last[f] : nil } }
        }
    }

    /// What one stand position gives, over a few seconds of a flat hand and one tap with each finger: the
    /// numbers the target range is set from.
    struct Sample {
        private(set) var frames = 0
        private var heightSum = 0.0, downSum = 0.0
        private var seen = [Int](repeating: 0, count: 5), measured = [Int](repeating: 0, count: 5)
        private var touching = [Int](repeating: 0, count: 5), lifts = [Int](repeating: 0, count: 5)
        private var heights = [[Double]](repeating: [], count: 5)
        private var wasDown = [Bool](repeating: false, count: 5)

        mutating func add(_ pose: Pose, tips: [Tip]) {
            frames += 1
            heightSum += pose.height; downSum += pose.lookingDown
            for finger in Finger.allCases {
                let i = finger.rawValue
                guard let tip = tips.first(where: { $0.finger == finger }) else { continue }
                seen[i] += 1
                if let h = tip.height { measured[i] += 1; heights[i].append(h) }
                if tip.isDown { touching[i] += 1 } else if wasDown[i] { lifts[i] += 1 }
                wasDown[i] = tip.isDown
            }
        }

        /// The height below which this share of a finger's readings lie, in millimetres.
        func centile(_ finger: Finger, _ share: Double) -> Double? {
            let sorted = heights[finger.rawValue].sorted()
            guard !sorted.isEmpty else { return nil }
            return sorted[min(sorted.count - 1, Int(Double(sorted.count) * share))] * 1000
        }

        func lifts(of finger: Finger) -> Int { lifts[finger.rawValue] }

        /// One line a person can paste: the pose, then for each finger how often it was seen, had a height and
        /// read as touching, how many times it lifted, and its low and high heights (5th and 98th centile).
        var line: String {
            guard frames > 0 else { return "no frames" }
            let n = Double(frames)
            var parts = [String(format: "%.1f cm up, %.1f° down, %d frames", heightSum / n * 100, downSum / n, frames)]
            for finger in Finger.allCases {
                let i = finger.rawValue
                let low = centile(finger, 0.05).map { String(format: "%.0f", $0) } ?? "–"
                let high = centile(finger, 0.98).map { String(format: "%.0f", $0) } ?? "–"
                parts.append(String(format: "%@ seen %.0f%% height %.0f%% touching %.0f%% lifts %d low %@ high %@ mm",
                                    String(describing: finger), Double(seen[i]) / n * 100, Double(measured[i]) / n * 100,
                                    Double(touching[i]) / n * 100, lifts[i], low, high))
            }
            return parts.joined(separator: " | ")
        }
    }

    static func selfCheck() -> [String: Any] {
        var failures: [String] = []
        func check(_ name: String, _ result: Bool) { if !result { failures.append(name) } }
        func pose(_ cm: Double, _ down: Double, desk: Bool = true) -> Pose {
            Pose(receiving: true, deskSeen: desk, height: cm / 100, lookingDown: down)
        }
        func tips(_ fingers: [Finger] = Finger.allCases, lifted: Set<Finger> = [], blind: Set<Finger> = []) -> [Tip] {
            fingers.map { Tip(finger: $0, height: blind.contains($0) ? nil : (lifted.contains($0) ? 0.03 : -0.002), isDown: !lifted.contains($0) && !blind.contains($0)) }
        }
        check("waitsForPhone", advise(Pose(receiving: false)).step == .connect)
        // the six states drawn as prototypes, and the positions tried on the real desks
        let flat = advise(pose(0, 19, desk: false))
        check("tooFlatFindsNoDesk", flat.step == .findDesk && flat.head == "Tilt the phone down")
        let steep = advise(pose(0, 86, desk: false))
        check("straightDownFindsNoDesk", steep.step == .findDesk && steep.head == "Tilt the phone up")
        check("looksForDeskInRange", advise(pose(0, 47, desk: false)).head == "Looking for the desk")
        let shallow = advise(pose(32, 38))
        check("tiltBeforeHeight", shallow.step == .tilt && shallow.tiltOff == -6 && shallow.head == "Tilt the phone down 6°")
        check("tiltUp", advise(pose(32, 62)).head == "Tilt the phone up 6°")
        let high = advise(pose(64, 47))
        check("tooHigh", high.step == .height && high.heightOff == 28 && high.head == "Lower the phone 28 cm")
        let low = advise(pose(20, 47))
        check("tooLow", low.step == .height && low.heightOff == -8 && low.head == "Raise the phone 8 cm")
        for (cm, down) in [(28.0, 50.0), (35.8, 47.0), (30.8, 51.0), (32.1, 56.0), (36.0, 44.0)] {
            check("good \(cm) cm \(down)°", advise(pose(cm, down)).poseGood)
        }
        // a millimetre of jitter at the edge of the range must not flip the advice
        check("edgeDoesNotFlicker", advise(pose(36.4, 43.6)).poseGood && !advise(pose(36.6, 47)).poseGood)
        let empty = advise(pose(32, 47))
        check("goodHere", empty.step == .hand && empty.hand == .none && empty.head == "Good here. Leave it still.")
        // hands in the picture change nothing until the check is asked for
        check("handsIgnoredUntilAsked", advise(pose(32, 47), tips: tips([.thumb, .index])) == empty)
        let asked = advise(pose(32, 47), checking: true)
        check("asksForAHand", asked.step == .hand && asked.hand == .none && asked.head == "Lay your open hand flat on the desk" && asked.detail.contains("30 cm in front"))
        let three = advise(pose(32, 47), checking: true, tips: tips([.thumb, .index, .middle]))
        check("fingersMissing", three.hand == .missing([.ring, .little], atEdge: false) && three.head == "3 of 5 fingertips seen" && three.detail.contains("nearer"))
        check("fingersMissingAtEdge", advise(pose(32, 47), checking: true, tips: tips([.thumb, .index, .middle]), handAtEdge: true).detail.contains("edge of the picture"))
        let blind = advise(pose(32, 47), checking: true, tips: tips(blind: [.ring]))
        check("noHeight", blind.hand == .noHeight([.ring]) && blind.step == .hand)
        let lifted = advise(pose(32, 47), checking: true, tips: tips(lifted: [.index]))
        check("oneLifted", lifted.hand == .lifted([.index]) && lifted.head == "5 fingertips seen, 4 touching" && lifted.detail.contains("index reads as lifted"))
        let done = advise(pose(32, 47), checking: true, tips: tips())
        check("flatHandIsDone", done.step == .done && done.hand == .flat && done.head == "All five fingertips touch")
        // a hand never hides a bad pose
        check("poseBeforeHand", advise(pose(64, 47), checking: true, tips: tips()).step == .height)

        // a stand at the edge of the range: good stays good until a whole unit outside
        check("holdsAtTheEdge", !advise(pose(27, 47)).poseGood && advise(pose(27, 47), holding: true).poseGood
              && !advise(pose(26, 47), holding: true).poseGood && advise(pose(32, 57), holding: true).poseGood)
        // the hand being checked: a dropped fingertip is held, a second hand does not take over, a gone hand goes
        var hold = HandHold()
        let whole = tips(), other = tips([.index, .middle])
        check("holdTakesFullerHand", hold.update([0: other, 1: whole], time: 0).count == 5 && hold.hand == 1)
        check("holdKeepsDroppedTip", hold.update([0: other, 1: tips([.thumb, .index, .middle, .ring])], time: 0.1).count == 5)
        check("holdDropsLostTip", hold.update([0: other, 1: tips([.thumb, .index, .middle, .ring])], time: 0.6).count == 4)
        check("holdKeepsItsHand", hold.update([0: whole, 1: tips([.thumb, .index])], time: 0.7).count == 4 && hold.hand == 1)
        check("holdBridgesAGap", hold.update([0: other], time: 0.9).count == 4 && hold.hand == 1)
        check("holdMovesOn", hold.update([0: other], time: 1.4).map(\.finger) == [.index, .middle] && hold.hand == 0)
        check("holdEmpties", hold.update([:], time: 2).isEmpty)

        // the measurement: 60 frames flat, then the index lifts for 12 and comes back
        var sample = Sample()
        for frame in 0..<120 {
            sample.add(pose(32, 47), tips: tips(lifted: (60..<72).contains(frame) ? [.index] : []))
        }
        check("sampleCountsOneLift", sample.lifts(of: .index) == 1 && sample.lifts(of: .ring) == 0)
        check("sampleHeights", sample.centile(.index, 0.05) == -2 && sample.centile(.index, 0.98) == 30 && sample.centile(.ring, 0.98) == -2)
        check("sampleLine", sample.line.hasPrefix("32.0 cm up, 47.0° down, 120 frames | thumb seen 100% height 100% touching 100% lifts 0 low -2 high -2 mm"))
        return ["pass": failures.isEmpty, "failures": failures]
    }
}

/// The placement guide on Desk › Camera: what to move and which way, and the flat-hand check.
///
/// The instruction follows the phone's pose only. Hands come and go in the picture all the time (the Mac's own
/// trackpad is often in view), so the fingertips are looked at only while the person asks for the check, and
/// every row keeps its height whatever it says: nothing under it moves.
struct DeskPlacementGuide: View {
    let hub: SurfaceHub
    @State private var checking = false
    @State private var hold = DeskPlacement.HandHold()
    @State private var tips: [DeskPlacement.Tip] = []
    @State private var handAtEdge = false
    @State private var wasGood = false
    @State private var sample: DeskPlacement.Sample?
    @State private var sampleStart = 0.0
    @State private var lastLine: String?
    /// Learning the empty desk as a step the person starts: a countdown to get the hands out, then the hub's
    /// own "learn the empty desk again", then a plain "done".
    private enum Learn: Equatable { case idle, counting(until: Date), learning, done(Date) }
    @State private var learn = Learn.idle
    /// Seconds between the click and the learning: time to take the hand off the mouse and out of view.
    private static let learnCountdown = 4.0
    /// Seconds: five of a flat hand, then time to lift and tap each finger once.
    private static let sampleLength = 15.0
    private static let letters = ["T", "I", "M", "R", "L"]

    private var pose: DeskPlacement.Pose {
        let s = hub.status
        return DeskPlacement.Pose(receiving: s.receiving, deskSeen: s.deskFound || s.deskGuessed, height: s.cameraHeight, lookingDown: s.lookingDown)
    }

    var body: some View {
        let pose = pose
        let target = DeskPlacement.Target()
        let advice = DeskPlacement.advise(pose, checking: checking, tips: tips, handAtEdge: handAtEdge, holding: wasGood, target: target)
        let good = advice.step == .done || (advice.poseGood && !checking)
        let readiness = DeskReadinessStore.shared.state(hub)
        // While the empty desk is being learnt, that is the one thing the page says.
        let words: (head: String, detail: String) = {
            switch learn {
            case .counting: return ("Take your hands out of view", "The empty desk is learnt when the count ends. Whatever lies on the desk then becomes part of it: clear it first.")
            case .learning: return (readiness.isCalibrating ? "Learning the empty desk…" : readiness.title, readiness.detail)
            case .idle, .done: return (advice.head, advice.detail)
            }
        }()
        VStack(spacing: 10) {
            Text(words.head).font(.system(size: 26, weight: .bold)).foregroundStyle(good && !isCounting && learn != .learning ? Theme.pinch : Color.primary)
                .lineLimit(1).minimumScaleFactor(0.7).frame(height: 32)
            Text(words.detail).font(.system(size: 15)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .lineLimit(2).frame(maxWidth: 760).frame(height: 40, alignment: .top)
            if pose.receiving {
                HStack(alignment: .top, spacing: 30) {
                    gauge("HEIGHT", pose.deskSeen ? pose.height * 100 : nil, "cm", target.height.lowerBound * 100...target.height.upperBound * 100,
                          scale: 10...70, off: advice.heightOff, low: "Raise", high: "Lower")
                    gauge("LOOKING DOWN", pose.lookingDown, "°", target.lookingDown, scale: 0...90, off: advice.tiltOff, low: "Tilt down", high: "Tilt up")
                    // Step two, after the camera: shown only while the person checks a hand.
                    if checking { fingers(tips) }
                }
                .frame(height: 78)
                HStack(spacing: 14) {
                    if checking {
                        Button("My hand is flat") { hub.learnRest() }
                            .disabled(tips.isEmpty)
                            .help("Lay your hand flat first. The height each finger has now becomes its resting height.")
                        if sample != nil {
                            let left = max(0, Self.sampleLength - (hub.model.frame.time - sampleStart))
                            Text(left > 10 ? String(format: "Keep the hand flat · %.0f s", left) : String(format: "Lift and tap each finger once · %.0f s", left))
                                .font(.callout.monospacedDigit()).foregroundStyle(EditorStyle.warning).frame(width: 250)
                            Button("Cancel") { sample = nil }
                        } else {
                            Button("Measure this position") { sampleStart = hub.model.frame.time; sample = DeskPlacement.Sample() }
                                .disabled(!pose.deskSeen || Dictation.isAutomatedRun)
                                .help("15 seconds: a flat hand for five, then lift and tap each finger once. Writes one line of numbers for this stand position.")
                            Button("Done") { stopChecking() }
                        }
                        // The fingertips are followed only while the check is on (this is what reads every frame).
                        Color.clear.frame(width: 0, height: 0).onChange(of: hub.model.frame.time) { _, time in follow(time, pose: pose) }
                    } else {
                        learnControls(readiness, poseGood: advice.poseGood)
                        // (enabled outside the range too: a position is measured before it is known to be good)
                        Group {
                            if advice.poseGood && readiness.isReady {
                                Button("Check my hand") { checking = true }.buttonStyle(.borderedProminent)
                            } else {
                                Button("Check my hand") { checking = true }.disabled(!pose.deskSeen)
                            }
                        }
                        .help("Lay one hand flat on the desk to see which fingertips the phone sees and which read as touching.")
                    }
                }
                .controlSize(.regular).frame(height: 28)
                let reach = DeskPlacement.reach(pose)
                Text(String(format: "The middle of the picture lands %.0f cm in front of the stand. Keep objects and your hand within about %.0f cm of the stand's foot: farther away, small things broke up.", (reach ?? 0) * 100, target.near * 100))
                    .font(.callout).foregroundStyle((reach ?? 0) > target.near + 0.10 ? AnyShapeStyle(EditorStyle.warning) : AnyShapeStyle(.secondary))
                    .lineLimit(1).minimumScaleFactor(0.7).frame(maxWidth: 900).opacity(reach == nil ? 0 : 1)
                if let lastLine {
                    Text(lastLine).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.tertiary)
                        .textSelection(.enabled).lineLimit(3).frame(maxWidth: 900)
                }
                Text("Provisional ranges: from a few stand positions tried on one desk.")
                    .font(.caption).foregroundStyle(.tertiary)
            }
        }
        // (from the first drawing on: a stand already in place is held too)
        .onChange(of: advice.poseGood, initial: true) { _, good in wasGood = good }
        .onChange(of: pose.receiving) { _, on in if !on { stopChecking(); learn = .idle } }
        .onChange(of: hub.status.learning) { _, learning in
            if learn == .learning, !learning { learn = .done(Date()) }
        }
        // (a move of the phone undoes the "done": the top bar says to learn the desk again)
        .onChange(of: hub.status.reframing) { _, moving in if moving, learn != .idle { learn = .idle } }
    }

    private var isCounting: Bool { if case .counting = learn { return true }; return false }

    /// The step between the camera and the hand: the empty desk, learnt when the person says.
    @ViewBuilder private func learnControls(_ readiness: DeskReadiness, poseGood: Bool) -> some View {
        switch learn {
        case .counting(let until):
            TimelineView(.periodic(from: .now, by: 0.25)) { context in
                Text(String(format: "Hands out of view · learning in %.0f s", max(0, until.timeIntervalSince(context.date)).rounded(.up)))
                    .font(.callout.monospacedDigit()).foregroundStyle(EditorStyle.warning).frame(width: 260)
            }
            Button("Cancel") { learn = .idle }
        case .learning:
            Text(readiness.isCalibrating ? "Learning · keep hands out of view" : readiness.title)
                .font(.callout).foregroundStyle(EditorStyle.warning).frame(width: 260)
            Button("Cancel") { learn = .idle }
        case .idle, .done:
            if case .done = learn, readiness.isReady {
                Label("Done · empty desk learnt", systemImage: "checkmark.circle.fill").font(.callout).foregroundStyle(Theme.pinch)
            }
            Group {
                if poseGood && !readiness.isReady {
                    Button("Learn the empty desk") { startLearning() }.buttonStyle(.borderedProminent)
                } else {
                    Button(readiness.isReady ? "Learn the empty desk again" : "Learn the empty desk") { startLearning() }
                }
            }
            .disabled(!pose.deskSeen)
            .help("Clear the desk first. You get a few seconds to take your hands out of the phone's view; then it learns what the empty desk looks like, so that objects and hands stand out from it.")
        }
    }

    private func startLearning() {
        let until = Date().addingTimeInterval(Self.learnCountdown)
        learn = .counting(until: until)
        // (GCD, as everywhere in this app; a cancelled or restarted count is told by its own end time)
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.learnCountdown) {
            guard learn == .counting(until: until) else { return }
            hub.relearnDesk()
            learn = .learning
        }
    }

    private func stopChecking() {
        checking = false; sample = nil; tips = []; handAtEdge = false
        hold = DeskPlacement.HandHold()
    }

    /// One frame of the check: the hand being checked, held steady, and the measurement if one is running.
    private func follow(_ time: Double, pose: DeskPlacement.Pose) {
        // A packet without a desk plane can leave the last good frame in the model.
        let touches = pose.receiving && pose.deskSeen ? hub.model.frame.touches : []
        let hands = Dictionary(grouping: touches, by: \.hand).mapValues { $0.map { DeskPlacement.Tip(finger: $0.finger, height: $0.height, isDown: $0.isDown) } }
        var hold = hold
        let held = hold.update(hands, time: time)
        self.hold = hold
        if held != tips { tips = held }
        let mine = touches.filter { $0.hand == hold.hand }
        // (3 cm: the piece of desk in view is kept in whole centimetres and follows the phone a second late)
        let e = hub.model.extent, margin = 0.03
        let edge = mine.contains { $0.at.x < e.lo.x + margin || $0.at.y < e.lo.y + margin || $0.at.x > e.hi.x - margin || $0.at.y > e.hi.y - margin }
        if edge != handAtEdge { handAtEdge = edge }
        guard var next = sample else { return }
        // (the measurement counts what the tracker gave on this frame, not what was held over)
        next.add(pose, tips: hold.hand.flatMap { hands[$0] } ?? [])
        if time - sampleStart >= Self.sampleLength { finish(next) } else { sample = next }
    }

    private func finish(_ done: DeskPlacement.Sample) {
        sample = nil
        let line = done.line
        lastLine = line
        hub.model.note(.note, "Stand position measured", line)
        // One line per position, kept outside the repository: the numbers describe a person's hand.
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("AirControlLab")
        let file = folder.appendingPathComponent("placement-measurements.txt")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let stamp = ISO8601DateFormatter().string(from: Date())
        let old = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        try? (old + stamp + "  " + line + "\n").write(to: file, atomically: true, encoding: .utf8)
    }

    /// A value against its target band: where it is, and which way to go.
    private func gauge(_ title: String, _ value: Double?, _ unit: String, _ range: ClosedRange<Double>, scale: ClosedRange<Double>,
                       off: Double, low: String, high: String) -> some View {
        let width = 190.0
        func x(_ v: Double) -> Double { (min(max(v, scale.lowerBound), scale.upperBound) - scale.lowerBound) / (scale.upperBound - scale.lowerBound) * width }
        let tint = off == 0 ? Theme.pinch : EditorStyle.warning
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(EditorStyle.caption).foregroundStyle(.secondary)
                Spacer()
                Text(value.map { String(format: "%.0f%@", $0, unit == "°" ? unit : " " + unit) } ?? "–")
                    .font(.system(size: 20, weight: .bold, design: .rounded).monospacedDigit())
            }
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.12)).frame(width: width, height: 8)
                Capsule().fill(Theme.pinch.opacity(0.5)).frame(width: x(range.upperBound) - x(range.lowerBound), height: 8).offset(x: x(range.lowerBound))
                if let value { Circle().fill(tint).frame(width: 14, height: 14).offset(x: x(value) - 7) }
            }
            .frame(height: 14)
            Text(value == nil ? "No desk yet" : (off == 0 ? "Good" : String(format: "%@ %.0f%@", off < 0 ? low : high, abs(off), unit == "°" ? unit : " " + unit)))
                .font(EditorStyle.body(13, .semibold)).foregroundStyle(value == nil ? Color.secondary : tint)
            Text(String(format: "target %.0f to %.0f%@", range.lowerBound, range.upperBound, unit == "°" ? unit : " " + unit))
                .font(.caption).foregroundStyle(.tertiary)
        }
        .frame(width: width)
    }

    /// The five fingertips of the hand being checked: filled when touching, a ring when lifted, dashed when
    /// the depth gave no height, faint when not seen. Under each, its height above the desk.
    private func fingers(_ tips: [DeskPlacement.Tip]) -> some View {
        let seen = Set(tips.map(\.finger)).count
        let touching = Set(tips.filter(\.isDown).map(\.finger)).count
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text("FLAT HAND").font(EditorStyle.caption).foregroundStyle(.secondary)
                Spacer()
                Text(seen == 0 ? "no hand" : "\(seen) of 5 seen · \(touching) touching")
                    .font(EditorStyle.body(13, .semibold)).foregroundStyle(seen == 5 && touching == 5 ? Theme.pinch : Color.secondary)
            }
            HStack(spacing: 10) {
                ForEach(Finger.allCases, id: \.self) { finger in
                    let tip = tips.first { $0.finger == finger }
                    VStack(spacing: 3) {
                        ZStack {
                            if let tip, tip.isDown {
                                Circle().fill(Theme.pinch)
                            } else if let tip, tip.height != nil {
                                Circle().stroke(Color.primary.opacity(0.8), lineWidth: 2)
                            } else {
                                Circle().stroke(tip == nil ? Color.white.opacity(0.2) : EditorStyle.warning, style: StrokeStyle(lineWidth: 2, dash: [3, 3]))
                            }
                            Text(Self.letters[finger.rawValue]).font(.system(size: 12, weight: .bold, design: .rounded))
                                .foregroundStyle(tip?.isDown == true ? Color.black : (tip == nil ? Color.secondary : Color.primary))
                        }
                        .frame(width: 30, height: 30)
                        Text(tip == nil ? "not seen" : (tip?.height.map { String(format: "%.0f mm", $0 * 1000) } ?? "no height"))
                            .font(.system(size: 9.5, weight: .medium).monospacedDigit()).foregroundStyle(.secondary)
                    }
                    .frame(width: 46)
                    .help("\(String(describing: finger).capitalized): " + (tip == nil ? "not seen" : (tip?.isDown == true ? "touching" : (tip?.height == nil ? "seen, no height from the depth" : "lifted"))))
                }
            }
        }
        .frame(width: 270)
    }
}
