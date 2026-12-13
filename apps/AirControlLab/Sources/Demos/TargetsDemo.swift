import AppKit
import CoreGraphics
import Foundation
import UniformTypeIdentifiers

/// Pointing and clicking: one target at a time; move the cursor onto it and pinch. A pinch outside is a miss
/// (the target stays). After a block of trials the result screen shows hits, misses, time per target and a
/// Fitts-style throughput (mean of log2(D/W + 1) / MT over hits, nominal width). Every trial is logged.
final class TargetsDemo {
    struct Trial: Codable {
        var index: Int
        var targetX: Double, targetY: Double, targetDiameter: Double
        var startX: Double, startY: Double
        var distance: Double
        var indexOfDifficulty: Double
        var timeSeconds: Double
        var hit: Bool
        var clickX: Double, clickY: Double
        var pointer: String
        /// What `timeSeconds` is measured between: always "step" here. It runs from the first demo step that began
        /// with the target already there to the moment the fingers closed (`InputFrame.time - beganAge`, host clock).
        /// Neither end is a display presentation time, and the begin's capture time is only as good as the source's
        /// packet age: do not read it as motion-to-photon or as a measured reaction time.
        var timeBasis = "step"
    }

    struct Burst { var at: CGPoint; var t0: Double; var hit: Bool; var radius: Double }

    let trialsPerBlock = 20
    /// A press waiting for its pinch's commit: where and when it was made, and on which target. Kept by pinch serial.
    private struct Press { var pos: CGPoint; var at: Double; var pointer: String; var generation: Int }
    private var presses: [Int: Press] = [:]
    /// Numbers the targets: a press counts only against the target that was showing when it was made.
    private var generation = 0
    /// Frame time (`InputFrame.time`, host clock) of the first step that began with the current target already there:
    /// "shown" means that step. The demo cannot know when the display actually presented it, nor whether the window
    /// was visible (the fallback timer steps the demos while it is hidden). Nil until then.
    private(set) var targetShownAt: Double?
    private var trialIndex = 0
    /// The log keeps the latest trials only (it is saved as JSON; long sessions must not grow without bound).
    static let maxLoggedTrials = 2000
    private(set) var target: (center: CGPoint, diameter: Double, appeared: Double, start: CGPoint)?
    private(set) var trials: [Trial] = []
    /// The current block's hits (at most `trialsPerBlock`) and its count of misses: a block waiting for its 20 hits
    /// keeps a counter for the misses, not the misses themselves.
    private(set) var blockHits: [Trial] = []
    private(set) var misses = 0
    private(set) var bursts: [Burst] = []
    private(set) var finishedAt: Double?
    private(set) var time = 0.0
    private(set) var lastTrialTime: Double?
    private var rng = SplitMix(seed: 42)
    private var lastCursor = CGPoint(x: 0, y: 0)
    let sizes: [Double] = [44, 64, 96, 140]

    var hits: Int { blockHits.count }
    var completed: Int { hits }

    func reset() { target = nil; targetShownAt = nil; blockHits = []; misses = 0; finishedAt = nil; bursts = []; presses = [:]; generation += 1 }

    /// Forget presses in progress (nothing is counted); the block and its log stay.
    func cancelInteraction() { presses = [:] }

    func step(_ input: InputFrame, dt: Double, size: CGSize) {
        time += dt
        bursts.removeAll { time - $0.t0 > 0.8 }
        if let primary = input.pointers.first { lastCursor = primary.px(size) }
        if let f = finishedAt {
            presses = [:]
            // result screen: a pinch after 1.5 s starts a new block (a committed one: not a fist closing)
            if time - f > 1.5, input.pointers.contains(where: \.committed) { reset() }
            return
        }
        // A target is shown from the first step that begins with it (a target that appears during a step, the first
        // one or the next after a hit, is drawn after that step). The demo cannot know when the display presented it,
        // so there is a gap, kept on purpose: a begin made after the target was drawn but before the next step began is
        // refused. Counting from the spawn step instead would credit the new target with presses made on the old one
        // in that step; refusing a press made within one step (8 to 17 ms) of the target appearing loses nothing a
        // person can do, since no one reacts that fast to a new target. A begin belongs to the target showing when the
        // fingers closed, `input.time - beganAge` (the reader can deliver a begin late, behind another hand's events):
        // a begin from before the current target was first shown was made on an earlier target, which is gone, and
        // counts for nothing.
        if target != nil, targetShownAt == nil { targetShownAt = input.time }
        if target == nil { spawn(size) }
        // A press shows at once (the ring) but counts only on its pinch's `committed` frame, from where and when
        // it was made (`pressPos` at the begin), and only against the target that was showing then. A pinch that
        // ends without committing (a fist, a lost hand) never counts, nor does a commit whose begin was not seen.
        // A press made in a step whose target has since been replaced counts for nothing and shows no ring.
        // Pointers in order: their events come in the order they happened.
        for p in input.pointers {
            let key = p.pinchKey
            if p.began {
                let at = input.time - p.beganAge
                if let shownAt = targetShownAt, at >= shownAt {
                    presses[key] = Press(pos: p.pressPx(size), at: at, pointer: p.isMouse ? "mouse" : (p.isRight ? "right" : "left"),
                                         generation: generation)
                } else {
                    presses[key] = nil
                }
            }
            if p.committed {
                if let pr = presses.removeValue(forKey: key), pr.generation == generation { commit(pr, size) }
                if finishedAt != nil { presses = [:]; return }
            }
            if p.ended { presses[key] = nil }
        }
        // a press whose pinch is no longer held (its end was not seen) goes
        let live = Set(input.pointers.filter(\.isPinching).map(\.pinchKey))
        if presses.keys.contains(where: { !live.contains($0) }) { presses = presses.filter { live.contains($0.key) } }
    }

    /// Presses not yet counted (drawn as a ring at once: feedback does not wait for the commit).
    var pressing: [CGPoint] { presses.values.map(\.pos) }

    private func commit(_ pr: Press, _ size: CGSize) {
        guard let t = target else { return }
        let pos = pr.pos
        let d = Double((pos - t.center).length)
        let hit = d <= t.diameter / 2 + 4
        let id = log2(Double((t.center - t.start).length) / t.diameter + 1)
        let trial = Trial(index: trialIndex, targetX: Double(t.center.x), targetY: Double(t.center.y), targetDiameter: t.diameter,
                          startX: Double(t.start.x), startY: Double(t.start.y), distance: Double((t.center - t.start).length),
                          indexOfDifficulty: id, timeSeconds: max(pr.at - (targetShownAt ?? pr.at), 0), hit: hit,
                          clickX: Double(pos.x), clickY: Double(pos.y), pointer: pr.pointer)
        trialIndex += 1
        trials.append(trial)
        if trials.count > Self.maxLoggedTrials { trials.removeFirst(trials.count - Self.maxLoggedTrials) }
        if hit { blockHits.append(trial) } else { misses += 1 }
        bursts.append(Burst(at: hit ? t.center : pos, t0: time, hit: hit, radius: t.diameter / 2))
        if hit {
            lastTrialTime = trial.timeSeconds
            if hits >= trialsPerBlock { finishedAt = time; target = nil; return }
            spawn(size, from: t.center)
        }
    }

    private func spawn(_ size: CGSize, from start: CGPoint? = nil) {
        let d = sizes[Int(rng.next() * Double(sizes.count)) % sizes.count]
        let s = start ?? lastCursor
        var c = CGPoint.zero
        for _ in 0..<20 {
            c = CGPoint(x: 80 + rng.next() * max(size.width - 160, 1), y: 110 + rng.next() * max(size.height - 220, 1))
            if (c - s).length > 180 { break }
        }
        target = (c, d, time, s)
        targetShownAt = nil
        // a new target: presses made on the one before can no longer count
        generation += 1
        presses = [:]
    }

    /// Mean of ID/MT over hits (bits/s), mean time per hit, error rate.
    var throughput: Double? {
        let h = blockHits.filter { $0.timeSeconds > 0.05 }
        guard !h.isEmpty else { return nil }
        return h.map { $0.indexOfDifficulty / $0.timeSeconds }.reduce(0, +) / Double(h.count)
    }

    var meanTime: Double? {
        let h = blockHits
        return h.isEmpty ? nil : h.map(\.timeSeconds).reduce(0, +) / Double(h.count)
    }

    var summary: [String: Any] {
        let all = trials
        let h = all.filter(\.hit)
        // On a recording the targets appear at random places the recorded hand never aimed at, so hits are expected
        // to be near zero there; the miss distance says how far the presses landed from the target.
        let missD = all.filter { !$0.hit }.map { (($0.clickX - $0.targetX) * ($0.clickX - $0.targetX) + ($0.clickY - $0.targetY) * ($0.clickY - $0.targetY)).squareRoot() }.sorted()
        return ["trials": all.count, "hits": h.count, "misses": all.count - h.count,
                "hitsOnRandomTargetsExpectedNearZeroOnRecordings": true,
                "medianMissDistancePx": missD.isEmpty ? 0 : Int(missD[missD.count / 2]),
                "meanTimePerHitS": h.isEmpty ? 0 : h.map(\.timeSeconds).reduce(0, +) / Double(h.count),
                "throughputBitsPerS": h.isEmpty ? 0 : h.map { $0.indexOfDifficulty / max($0.timeSeconds, 0.05) }.reduce(0, +) / Double(h.count)]
    }

    func logJSON() -> Data {
        struct Log: Codable { var app = "AirControlLab"; var kind = "targets"; var created: String; var trials: [TargetsDemo.Trial]; var throughputBitsPerS: Double? }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? enc.encode(Log(created: ISO8601DateFormatter().string(from: Date()), trials: trials, throughputBitsPerS: throughput))) ?? Data()
    }

    @MainActor func saveLog() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "targets-\(Int(Date().timeIntervalSince1970)).json"
        if panel.runModal() == .OK, let url = panel.url { try? logJSON().write(to: url) }
    }
}

/// Scripted pointers for the 2D demos' own checks (Targets, Board, Paint).
enum DemoScript {
    static let size = CGSize(width: 1280, height: 800)
    static func norm(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x / size.width, y: p.y / size.height) }
    static func frame(_ p: [Pointer], _ t: Double) -> InputFrame {
        InputFrame(time: t, pointers: p, imageSize: CGSize(width: 1920, height: 1080), engineTwoHand: nil)
    }
    static func pointer(id: Int, at pos: CGPoint, pinching: Bool, began: Bool = false, committed: Bool = false, ended: Bool = false,
                        asFist: Bool = false, release: SIMD3<Double>? = nil, space: SIMD3<Double> = SIMD3(0, 0.25, 0)) -> Pointer {
        var p = Pointer(id: id, pos: pos, pinchPos: pos, isPinching: pinching, began: began, ended: ended, isRight: true,
                        isFist: asFist, aperture: pinching ? 0.1 : 1, size: 0.25, isMouse: false, hand: nil)
        p.pinchSerial = id
        p.committed = committed
        p.cancelled = asFist; p.cancelledAsFist = asFist
        p.releaseVelocity = ended ? (release ?? .zero) : nil
        p.pressPos = pos; p.dragPos = pos
        p.space = space
        return p
    }
}

extension TargetsDemo {
    /// A committed click on the target scores once; a pinch taken back as a fist scores nothing.
    static func selfCheck() -> [String: Any] {
        typealias S = DemoScript
        func run(fist: Bool) -> (trials: Int, hits: Int) {
            let tg = TargetsDemo()
            var t = 0.0
            func step(_ p: [Pointer]) { tg.step(S.frame(p, t), dt: 1.0 / 120, size: S.size); t += 1.0 / 120 }
            step([]); step([])
            let c = S.norm(tg.target!.center)
            step([S.pointer(id: 1, at: c, pinching: true, began: true)])
            for _ in 0..<5 { step([S.pointer(id: 1, at: c, pinching: true)]) }
            step([S.pointer(id: 1, at: c, pinching: !fist, committed: !fist, ended: fist, asFist: fist)])
            for _ in 0..<5 { step([S.pointer(id: 1, at: c, pinching: !fist)]) }
            step([S.pointer(id: 1, at: c, pinching: false, ended: !fist)])
            return (tg.trials.count, tg.hits)
        }
        let click = run(fist: false), fist = run(fist: true)
        return ["click": [click.trials, click.hits], "fist": [fist.trials, fist.hits],
                "pass": click.trials == 1 && click.hits == 1 && fist.trials == 0]
    }
}
