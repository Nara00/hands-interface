import Foundation

/// Where one hand is in space, from one camera: the image gives two directions, the apparent size of the palm
/// gives the distance. Camera frame, metres: x to the image's right, y down the image, z away from the camera.
///
/// The distance is coarse. The palm's apparent size also changes when the hand turns or closes (5th to 95th
/// percentile spread 7 to 12% with the hand hovering in place, 17 to 30% while it rolls; takes `demo3d-a` and
/// `air-v1-a`), and its real size is assumed (`palmMetres`), so absolute distances are only as good as that guess.
/// Differences over a fraction of a second are much better than that: on the 19 scripted throws of take `demo3d-a`
/// (forward, back, left, right, up, down) the velocity read here at the release pointed within 20 degrees of the
/// direction asked on average, 44 to 47 at worst depending on the tracker stream, and always on the asked side
/// (`perception/scripts/eval_throws.py`, ledger T-1).
public struct SpatialEstimator: Sendable {
    public struct Parameters: Sendable {
        /// Focal length over image width. Default: the iPhone's 0.5x camera in its 1920x1080 240 fps mode
        /// (horizontal field of view 106.2 degrees as reported by the device).
        public var focalPerWidth = 0.5 / tan(106.2 * Double.pi / 360)
        /// Real length of what `HandGeometry.palmSize` measures. ASSUMED, not measured per user.
        public var palmMetres = 0.10
        /// Low-pass of the distance used for the position (Hz).
        public var depthCutoff = 4.0
        /// Time constant of the low-pass on the distance's rate of change (seconds).
        public var depthRateTau = 0.04
        /// Line fits over this long, ending at the release, give the release velocity.
        public var releaseWindow = 0.15
        /// The release window ends this long before the release time it is asked for.
        public var releaseLead = 0.0
        /// How long samples are kept. A release can be reported long after it happened (a pinch held through
        /// a doubt for up to `PinchTrigger.Parameters.gateTimeout`), and its window lies before that.
        public var historySpan = 1.4
        /// Take the hand's size from `PalmScale` (does not shrink when the palm tilts) instead of
        /// `HandGeometry.palmSize`. The engine decides which size it passes to `add`. Ledger T-3: on two takes of
        /// one person the height read while the hand stays in place varies less in 12 of 17 scripted segments
        /// (a quarter to a half less while pinching, half-pinching or rolling the wrist) and more in 5 (palm
        /// turned up, a held fist). OFF by default (review 06, C): one person, a template fitted on the very
        /// takes it was tried on, and nobody measured the real height. The pinch rule and the matching of
        /// hands use `palmSize` either way. The lab app has a switch to compare the two with a live hand.
        public var tiltFreeSize = false
        public init() {}
    }

    public var parameters: Parameters
    /// Distance from the camera, smoothed; nil before the first sample.
    public private(set) var depth: Double?
    /// Its rate of change, metres per second.
    public private(set) var depthRate = 0.0
    private var lastTime: Double?
    private var samples: [(t: Double, u: Double, v: Double, logSize: Double)] = []

    public init(parameters: Parameters = Parameters()) { self.parameters = parameters }

    public mutating func reset() { depth = nil; depthRate = 0; lastTime = nil; samples.removeAll(keepingCapacity: true) }

    /// One observation: palm centre and palm size in pixels, on a monotonic clock.
    public mutating func add(centre: SIMD2<Double>, size: Double, imageWidth: Int, at t: Double) {
        guard size.isFinite, size > 0, centre.x.isFinite, centre.y.isFinite, imageWidth > 0, t.isFinite else { return }
        let p = parameters
        let f = p.focalPerWidth * Double(imageWidth)
        let raw = f * p.palmMetres / size
        if let last = lastTime, let d = depth, t > last, t - last < 0.25 {
            let dt = t - last
            let next = d + (raw - d) * (1 - exp(-dt * 2 * .pi * p.depthCutoff))
            depthRate += ((next - d) / dt - depthRate) * (1 - exp(-dt / max(p.depthRateTau, 1e-4)))
            depth = next
        } else if lastTime.map({ t > $0 }) ?? true {
            depth = raw; depthRate = 0
            samples.removeAll(keepingCapacity: true)
        } else {
            return                                  // not later than the previous sample
        }
        lastTime = t
        samples.append((t, centre.x, centre.y, log(size)))
        let cut = t - max(p.historySpan, 2 * p.releaseWindow)
        if let k = samples.firstIndex(where: { $0.t >= cut }), k > 0 { samples.removeFirst(k) }
    }

    /// A point of the image (pixels) at the hand's distance, in the camera frame.
    public func position(of point: SIMD2<Double>, imageWidth: Int, imageHeight: Int) -> SIMD3<Double>? {
        guard let z = depth, imageWidth > 0 else { return nil }
        let f = parameters.focalPerWidth * Double(imageWidth)
        return SIMD3((point.x - Double(imageWidth) / 2) / f * z, (point.y - Double(imageHeight) / 2) / f * z, z)
    }

    /// Velocity of a point of the image moving at `pixelsPerSecond`, with the distance changing as measured.
    public func velocity(of point: SIMD2<Double>, pixelsPerSecond: SIMD2<Double>, imageWidth: Int, imageHeight: Int) -> SIMD3<Double> {
        guard let z = depth, imageWidth > 0 else { return SIMD3(repeating: 0) }
        let f = parameters.focalPerWidth * Double(imageWidth)
        let x = (point.x - Double(imageWidth) / 2) / f, y = (point.y - Double(imageHeight) / 2) / f
        return SIMD3(pixelsPerSecond.x / f * z + x * depthRate, pixelsPerSecond.y / f * z + y * depthRate, depthRate)
    }

    /// Velocity of the palm over the `releaseWindow` that ends at `time` (which may be a little in the past:
    /// a release is reported after it happened): a straight line fitted to the palm's positions in space, each
    /// from one unfiltered sample (exact for a hand moving at constant velocity in any direction). Nil with
    /// fewer than 4 samples in the window (a stream of 30 per second gives 4 or 5), when they cover less than
    /// half of it (a hand that had only just appeared, or samples bunched at one end), when two neighbours are
    /// farther apart than half of it, or when the window is older than the history kept.
    public func velocity(endingAt time: Double, imageWidth: Int, imageHeight: Int) -> SIMD3<Double>? {
        guard imageWidth > 0, time.isFinite else { return nil }
        let end = time - parameters.releaseLead
        let w = samples.filter { $0.t <= end + 1e-6 && $0.t >= end - parameters.releaseWindow }
        guard w.count >= 4, let first = w.first, let last = w.last, last.t - first.t >= 0.5 * parameters.releaseWindow else { return nil }
        // no hole of more than half the window inside it: two bunches of samples are two points, not a path
        for (a, b) in zip(w, w.dropFirst()) where b.t - a.t > 0.5 * parameters.releaseWindow { return nil }
        let f = parameters.focalPerWidth * Double(imageWidth)
        let cx = Double(imageWidth) / 2, cy = Double(imageHeight) / 2
        let points = w.map { s -> SIMD3<Double> in
            let z = f * parameters.palmMetres / exp(s.logSize)
            return SIMD3((s.u - cx) / f * z, (s.v - cy) / f * z, z)
        }
        let n = Double(w.count)
        let mt = w.reduce(0) { $0 + $1.t } / n
        let mp = points.reduce(SIMD3<Double>(repeating: 0), +) / n
        var stt = 0.0, stp = SIMD3<Double>(repeating: 0)
        for (s, q) in zip(w, points) {
            let d = s.t - mt
            stt += d * d; stp += (q - mp) * d
        }
        return stt > 0 ? stp / stt : nil
    }
}
