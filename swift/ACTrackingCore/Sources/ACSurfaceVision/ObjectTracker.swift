// Things on the desk from frame to frame: stable numbers, covered by a hand, turned, known again.
//
//   - Matching. Each frame's blobs are matched to the things already followed, cheapest first: near (within
//     `nearGate` plus half the thing's length) with a loose likeness, or far (within `farGate`) with a close
//     likeness (area, chromaticity, brightness). So a thing slid away or swapped with another keeps its number.
//   - Covered. A thing whose outline comes within `handMargin` of a hand is covered: where it is and how it lies are
//     frozen at the last clear view, it cannot go missing, and blobs over it (the part of it peeking out from
//     under the fingers) neither move it nor become new things. A blob that touches a hand never starts a thing.
//   - New things need `confirmDelay` of clear, still views away from the camera and desk edges. Already confirmed
//     things keep their ids when unsettled. A thing is removed only after `removalDelay` of being clearly absent (in
//     view, no hand over it, no blob for it).
//   - Angle. Chosen once, when the thing is confirmed: an elongated thing (length/width ≥ `elongatedRatio`) by its
//     long axis, the half-turn ambiguity resolved by continuity; a round or square thing by registering its
//     texture against a reference view (`RotationRegistration`), unwrapped by continuity, decided "textured" only
//     if the second clear view correlates with the first; otherwise nil, and it stays nil.
//   - Description (feature print, text: slow) runs when a thing is confirmed, and again when it has moved or
//     turned and has lain still and uncovered for `settleTime`; on a background queue unless `synchronous`.
//
// LIMITS: a round thing turned by more than half a turn while fully covered comes back off by a whole turn (its
// texture is unchanged by a whole turn and continuity picks the nearest); with `turnWhileCovered` its angle keeps
// being measured while at least 60 % of its texture is in view. An elongated thing turned by more than a quarter
// turn between two clear views may come back off by a half turn. The angle of a round thing is relative to how it
// lay when first seen; an elongated thing's is its axis on the desk.
import Foundation
import ACSurface
import simd

public final class ObjectTracker {
    public struct Settings: Sendable {
        public var removalDelay = 1.0
        /// Seconds from the first clear view to the fourth at four pictures a second.
        public var confirmDelay = 0.75
        public var handMargin = 0.015
        public var nearGate = 0.03
        public var farGate = 0.40
        public var elongatedRatio = 1.3
        /// Metres per pixel of the views taken for the angle and for the description.
        public var fineResolution = 0.0005
        public var textResolution = 0.0004
        /// Least texture (relative brightness RMS) and least correlation for the turn to count as seen.
        public var minTexture = 0.01
        public var minScore = 0.5
        public var turnWhileCovered = true
        public var readsText = true
        public var settleTime = 0.5
        /// Describe on the calling thread (tests); otherwise on a background queue, applied at a later update.
        public var synchronous = false
        public init() {}
    }

    enum AngleMethod { case undecided, axis, texture, none }

    final class Track {
        let id: Int
        var confirmed = false
        // Anchor of the current uninterrupted still interval. Comparing only successive frames misses slow drift.
        var firstSeen: Double?
        var firstCentre: SIMD2<Double>
        var firstAngle: Double
        var centre: SIMD2<Double>
        var outline: [SIMD2<Double>]
        var box: OrientedBox
        var area: Double
        var colour: SIMD3<Double>
        var covered = false
        var missingSince: Double?
        var stillSince: Double
        var method = AngleMethod.undecided
        var angle: Double?
        var key: PolarSignature?
        var textureConfirmed = false
        var keyAngle = 0.0
        var radius = 0.0
        var identity: String?
        var text: String?
        var appearance: Appearance?
        // A measured fallback for setup while Vision is preparing a feature
        // print. Never match a stored print to a provisional measurement.
        var outlineAppearance: Appearance {
            Appearance(area: area, length: box.size.x, width: box.size.y, colour: colour)
        }
        var describedPose: (SIMD2<Double>, Double)?
        var describing = false

        init(id: Int, f: Found, time: Double) {
            self.id = id; firstSeen = time; firstCentre = f.centre; centre = f.centre; outline = f.outline; box = f.box
            firstAngle = f.box.angle; area = f.area; colour = f.colour; stillSince = time
        }
    }

    public var settings: Settings
    /// The workspace's things, to be known again.
    public var things: [Thing] = [] {
        didSet {
            // Naming a stationary thing changes the workspace without triggering another description.
            guard things != oldValue else { return }
            for t in tracks {
                identify(t)
            }
        }
    }
    private var tracks: [Track] = []
    private var lastTime: Double?
    private var nextID = 1
    private let queue = DispatchQueue(label: "ACSurfaceVision.describe", qos: .utility)
    private let lock = NSLock()
    private var finished: [Int: Appearance] = [:]

    public init(settings: Settings = Settings()) { self.settings = settings }

    /// What has been learnt of a followed thing's look (to store in a new `Thing`); nil until it was described.
    public func appearance(of id: Int) -> Appearance? { tracks.first { $0.id == id }?.appearance }

    public func setupAppearance(of id: Int) -> Appearance? {
        guard let t = tracks.first(where: { $0.id == id && $0.confirmed && $0.missingSince == nil }) else { return nil }
        let look = t.appearance ?? t.outlineAppearance
        // Two indistinguishable objects cannot be assigned safely.
        guard !tracks.contains(where: { other in
            other !== t && other.confirmed && look.compare(with: other.appearance ?? other.outlineAppearance).matches
        }) else { return nil }
        return look
    }

    private func identify(_ t: Track) {
        if let appearance = t.appearance {
            t.identity = Appearance.identify(appearance, among: things)
        } else if things.allSatisfy({ Appearance.decode($0.appearance)?.prints.isEmpty == true }) {
            t.identity = Appearance.identify(t.outlineAppearance, among: things)
        } else {
            t.identity = nil
        }
    }

    /// Blocks until descriptions running in the background are done; they are applied at the next update.
    public func waitForDescriptions() { queue.sync {} }

    /// One frame: what the finder found, the hands' outlines (metres), the time, and a view of the desk finer than
    /// the desk picture when there is one (the rectifier), for the angle and the description.
    public func update(found: [Found], hands: [[SIMD2<Double>]], time: Double, view: DeskView?) -> [SurfaceObject] {
        let S = settings
        applyFinished()

        // Don't count a gap longer than two picture periods as evidence of stillness.
        let gap = lastTime.map { time - $0 > 0.5 || time < $0 } ?? false
        lastTime = time
        for t in tracks {
            t.covered = hands.contains { Geometry.near(t.outline, $0, margin: S.handMargin) }
            if t.covered || gap { t.firstSeen = nil }
        }

        // Candidate pairs.
        var pairs: [(Double, Int, Int)] = []
        for (ti, t) in tracks.enumerated() where !t.covered {
            for (fi, f) in found.enumerated() {
                let d = simd_length(f.centre - t.centre)
                let like = likeness(t, f)
                if d <= S.nearGate + 0.5 * t.box.size.x && like < 3 {
                    pairs.append((d + 0.02 * like, ti, fi))
                } else if t.confirmed && !f.touchesHand && d <= S.farGate && like < 1 {
                    pairs.append((d + 0.02 * like + 0.05, ti, fi))
                }
            }
        }
        pairs.sort { $0.0 < $1.0 }
        var trackTaken = Set<Int>(), foundTaken = Set<Int>()
        for (_, ti, fi) in pairs where !trackTaken.contains(ti) && !foundTaken.contains(fi) {
            trackTaken.insert(ti); foundTaken.insert(fi)
            seen(tracks[ti], found[fi], time: time, view: view)
        }
        // Blobs over covered things belong to them.
        for (fi, f) in found.enumerated() where !foundTaken.contains(fi) {
            if tracks.contains(where: { $0.covered && Geometry.near(f.outline, $0.outline, margin: 0.02) }) { foundTaken.insert(fi) }
        }
        // Covered things: the turn, from what can be seen of them.
        if S.turnWhileCovered, let view {
            for t in tracks where t.covered && t.confirmed && t.method == .texture { measureTurn(t, view: view, hands: hands) }
        }

        // Things not seen.
        var keep: [Track] = []
        for (ti, t) in tracks.enumerated() {
            if trackTaken.contains(ti) || t.covered { if t.covered { t.missingSince = nil }; keep.append(t); continue }
            if !t.confirmed { continue }
            t.firstSeen = nil
            let since = t.missingSince ?? time
            t.missingSince = since
            if time - since < S.removalDelay { keep.append(t) }
        }
        tracks = keep

        // New things.
        for (fi, f) in found.enumerated() where !foundTaken.contains(fi) && !f.touchesHand && !f.touchesEdge {
            tracks.append(Track(id: nextID, f: f, time: time))
            nextID += 1
        }

        // Describe what is new, or moved and settled.
        for t in tracks where t.confirmed && !t.covered && !t.describing && t.missingSince == nil {
            let moved: Bool
            if let (c, a) = t.describedPose {
                moved = simd_length(t.centre - c) > 0.02 || abs((t.angle ?? a) - a) > 0.35
            } else { moved = true }
            if moved && (t.describedPose == nil || time - t.stillSince >= S.settleTime) { describe(t, view: view) }
        }
        applyFinished()
        return objects()
    }

    /// The things as last reported.
    public func objects() -> [SurfaceObject] {
        var holders: [String: Int] = [:]
        for t in tracks where t.confirmed { if let i = t.identity { holders[i, default: 0] += 1 } }
        return tracks.filter(\.confirmed).map { t in
            var object = SurfaceObject(id: t.id, identity: t.identity.flatMap { holders[$0] == 1 ? $0 : nil }, outline: t.outline, centre: t.centre,
                                       angle: t.method == .none ? nil : t.angle, text: t.text, colour: t.colour, isCovered: t.covered)
            object.hasAppearance = t.appearance != nil || (things.isEmpty && t.missingSince == nil)
            object.isAmbiguous = t.identity != nil && object.identity == nil
            object.isSettled = t.firstSeen.map { (lastTime ?? $0) - $0 >= settings.confirmDelay } ?? false
            return object
        }
    }

    /// 0: alike; 1: at the edge of "the same thing"; more: different.
    private func likeness(_ t: Track, _ f: Found) -> Double {
        let area = log(Appearance.ratio(t.area, f.area)) / log(1.3)
        let chroma = simd_length(Appearance.chroma(t.colour) - Appearance.chroma(f.colour)) / 0.04
        let b1 = t.colour.x + t.colour.y + t.colour.z, b2 = f.colour.x + f.colour.y + f.colour.z
        let bright = log(Appearance.ratio(b1, b2)) / log(1.5)
        return max(area, chroma, bright)
    }

    private func seen(_ t: Track, _ f: Found, time: Double, view: DeskView?) {
        let S = settings
        t.missingSince = nil
        if f.touchesHand || f.touchesEdge { t.firstSeen = nil; return }
        if simd_length(f.centre - t.centre) > 0.003 || abs(remainder(f.box.angle - t.box.angle, .pi)) > 0.05 { t.stillSince = time }
        t.centre = f.centre; t.outline = f.outline; t.box = f.box; t.area = f.area; t.colour = f.colour
        // A round blob's box can swing wildly at rest. Use the axis only for an elongated thing.
        let turned = f.elongation >= S.elongatedRatio && abs(remainder(f.box.angle - t.firstAngle, .pi)) > 0.10
        if t.firstSeen == nil || simd_length(f.centre - t.firstCentre) > 0.005 || turned {
            t.firstSeen = time; t.firstCentre = f.centre; t.firstAngle = f.box.angle
        }
        if !t.confirmed {
            guard let since = t.firstSeen, time - since >= S.confirmDelay else { return }
            t.confirmed = true
            if !things.isEmpty { identify(t) }
        }
        switch t.method {
        case .undecided:
            if f.elongation >= S.elongatedRatio {
                t.method = .axis
                t.angle = f.box.angle
            } else if let view, let sig = signature(t, view: view, hands: []) {
                // Textured only once the next clear view correlates with this one (see `measureTurn`).
                if sig.texture >= S.minTexture { t.key = sig; t.keyAngle = 0; t.angle = 0; t.method = .texture; t.textureConfirmed = false }
                else { t.method = .none }
            } else { t.method = .none }
        case .axis:
            t.angle = Geometry.unwrap(f.box.angle, near: t.angle ?? f.box.angle, period: .pi)
        case .texture:
            if let view { measureTurn(t, view: view, hands: []) }
        case .none:
            break
        }
    }

    private func signature(_ t: Track, view: DeskView, hands: [[SIMD2<Double>]]) -> PolarSignature? {
        if t.radius == 0 { t.radius = 0.85 * min((t.area / .pi).squareRoot(), t.box.size.y / 2) }
        let r = t.radius, res = settings.fineResolution
        guard r > 2 * res, let crop = view.crop(lo: t.centre - r - 4 * res, hi: t.centre + r + 4 * res, metresPerPixel: res) else { return nil }
        let margin = settings.handMargin
        let hidden: ((SIMD2<Double>) -> Bool)? = hands.isEmpty ? nil : { q in hands.contains { Geometry.distance(q, $0) <= margin } }
        return RotationRegistration.signature(in: crop, centre: t.centre, radius: r, hidden: hidden)
    }

    private func measureTurn(_ t: Track, view: DeskView, hands: [[SIMD2<Double>]]) {
        guard let key = t.key, let sig = signature(t, view: view, hands: hands) else { return }
        if !hands.isEmpty && sig.visible < 0.6 { return }
        let predicted = (t.angle ?? t.keyAngle) - t.keyAngle
        guard let r = RotationRegistration.rotation(from: key, to: sig, predicted: predicted) else { return }
        if !t.textureConfirmed {
            // The second clear view decides: a texture that does not correlate with itself is noise (a plain disc).
            if hands.isEmpty {
                if r.score >= settings.minScore { t.textureConfirmed = true } else { t.method = .none; t.angle = nil; return }
            } else { return }
        }
        guard r.score >= settings.minScore else { return }
        let a = Geometry.unwrap(t.keyAngle + r.angle, near: t.angle ?? t.keyAngle, period: 2 * .pi)
        t.angle = a
        if hands.isEmpty && r.score < 0.8 { t.key = sig; t.keyAngle = a }
    }

    private func describe(_ t: Track, view: DeskView?) {
        guard let view else { return }
        let res = settings.textResolution
        let half = simd_length(t.box.size) / 2 + 0.006
        guard let crop = view.crop(lo: t.box.centre - half, hi: t.box.centre + half, metresPerPixel: res) else { return }
        let upright = crop.resampled(centre: t.box.centre, size: t.box.size + 0.006, angle: t.box.angle, metresPerPixel: res)
        let area = t.area, box = t.box, colour = t.colour, id = t.id, reads = settings.readsText
        t.describedPose = (t.centre, t.angle ?? 0)
        t.describing = true
        let job = { [weak self] in
            let text = reads ? upright.cgImage().flatMap(TextReader.read) : nil
            let a = Appearance.describe(upright: upright, area: area, box: box, colour: colour, text: text)
            guard let self else { return }
            self.lock.lock(); self.finished[id] = a; self.lock.unlock()
        }
        if settings.synchronous { job() } else { queue.async(execute: job) }
    }

    private func applyFinished() {
        lock.lock(); let done = finished; finished = [:]; lock.unlock()
        for (id, a) in done {
            guard let t = tracks.first(where: { $0.id == id }) else { continue }
            t.describing = false
            t.appearance = a
            t.text = a.text
            if t.identity == nil { t.identity = Appearance.identify(a, among: things) }
        }
    }
}
