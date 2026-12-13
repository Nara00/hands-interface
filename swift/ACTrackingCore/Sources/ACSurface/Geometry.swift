// From a picture to the desk: where a point of the camera's picture lies on the desk, whatever the angle the
// phone looks from.
//
// The phone stands away from the Mac and looks at the desk obliquely, so nothing can be read off the picture
// directly: a centimetre near the phone and a centimetre at the far edge are very different numbers of
// pixels. Each frame therefore carries the camera's pinhole, where the camera is, and the desk's plane (from
// the phone's own world tracking, or from gravity and a known height), and everything is put on the desk in
// metres before anything else looks at it:
//
//   a fingertip seen in the picture   ->  the ray from the camera through that pixel
//   with a depth for that pixel       ->  the point in space: its place on the desk is straight below it,
//                                         and its height above the desk is known
//   without one                       ->  where the ray meets the desk: right for a finger that touches,
//                                         too far from the camera for one that hovers (by its height over
//                                         the tangent of the angle the camera looks down at)
//
// NOTHING HERE HAS BEEN TRIED ON A PHONE YET: the arithmetic is checked against synthetic cameras only.
import Foundation
import simd

/// One picture's geometry.
public struct SurfaceView: Equatable, Sendable {
    /// The pinhole of the picture the landmarks are measured in: focal lengths and principal point, in pixels
    /// of that picture, and the picture's size. x to the right, y DOWN, from the top-left corner.
    public var focal: SIMD2<Double>
    public var centre: SIMD2<Double>
    public var size: SIMD2<Double>
    /// The camera in the world, the way ARKit holds it: the columns are the camera's right, its up and its
    /// BACK (it looks along its own -z), then where it is. Metres.
    public var worldFromCamera: simd_double4x4
    /// The desk: `n · X + d = 0` for every point X of it, in the world, with n of length one pointing up
    /// out of the desk.
    public var plane: SIMD4<Double>

    public init(focal: SIMD2<Double>, centre: SIMD2<Double>, size: SIMD2<Double>, worldFromCamera: simd_double4x4, plane: SIMD4<Double>) {
        self.focal = focal; self.centre = centre; self.size = size; self.worldFromCamera = worldFromCamera; self.plane = plane
    }

    public var position: SIMD3<Double> { worldFromCamera.columns.3.xyz }
    public var normal: SIMD3<Double> { plane.xyz }
    /// Which way the camera looks.
    public var forward: SIMD3<Double> { -worldFromCamera.columns.2.xyz }
    /// How high the camera is above the desk.
    public var height: Double { simd_dot(normal, position) + plane.w }
    /// How far below the horizon the camera looks, radians: a quarter turn is straight down.
    public var elevation: Double { asin(max(-1, min(1, -simd_dot(simd_normalize(forward), normal)))) }

    /// The direction, in the world, of what is seen at `p` (0...1 across and down the picture). Not of length
    /// one: it advances one metre along the way the camera looks, so a depth map's value times it is the point.
    public func direction(through p: SIMD2<Double>) -> SIMD3<Double> {
        let px = p * size
        let c = SIMD3((px.x - centre.x) / focal.x, -(px.y - centre.y) / focal.y, -1)
        return (worldFromCamera * SIMD4(c, 0)).xyz
    }

    /// Where the ray through `p` meets the desk. Nil when it does not (a pixel at or above the horizon).
    public func onDesk(_ p: SIMD2<Double>) -> SIMD3<Double>? {
        let d = direction(through: p), fall = simd_dot(normal, d)
        guard fall < -1e-6 else { return nil }
        return position + d * (-height / fall)
    }

    /// The point seen at `p`, `depth` metres from the camera along the way it looks (a depth map's value).
    public func point(_ p: SIMD2<Double>, depth: Double) -> SIMD3<Double> { position + direction(through: p) * depth }

    /// How far above the desk a point is.
    public func height(of X: SIMD3<Double>) -> Double { simd_dot(normal, X) + plane.w }

    /// Where a point of the world is seen in the picture (0...1), nil behind the camera.
    public func picture(of X: SIMD3<Double>) -> SIMD2<Double>? {
        let c = (worldFromCamera.inverse * SIMD4(X, 1)).xyz
        guard c.z < -1e-6 else { return nil }
        return SIMD2(focal.x * c.x / -c.z + centre.x, focal.y * -c.y / -c.z + centre.y) / size
    }
}

/// The desk's own coordinates: x to the person's right, y away from them, metres.
///
/// By default the frame hangs from the phone: its origin is the point of the desk straight below the camera
/// and y runs the way the camera looks. A phone left on its stand therefore gives the same frame every day
/// with nothing to line up, and regions drawn once stay where they were. `quarterTurns` says where the person
/// sits: 0 behind the phone, 1 to its left, 2 facing it across the desk, 3 to its right.
/// Within a session the frame is fixed in the world when it is made, so a phone that is nudged does not move
/// the regions for as long as its world tracking holds.
public struct DeskFrame: Equatable, Sendable {
    public var origin: SIMD3<Double>
    public var x: SIMD3<Double>
    public var y: SIMD3<Double>
    public var up: SIMD3<Double>

    public init(origin: SIMD3<Double>, x: SIMD3<Double>, y: SIMD3<Double>, up: SIMD3<Double>) {
        self.origin = origin; self.x = x; self.y = y; self.up = up
    }

    /// Nil when the view has no usable desk: the plane's normal is not a direction, or the camera is under it.
    public static func under(_ view: SurfaceView, quarterTurns: Int = 0) -> DeskFrame? {
        let n = view.normal
        guard abs(simd_length(n) - 1) < 1e-3, view.height > 0.02 else { return nil }
        let foot = view.position - n * view.height
        // the way the camera looks, laid on the desk; straight down, the top of the picture is "away"
        var ahead = view.forward - n * simd_dot(view.forward, n)
        if simd_length(ahead) < 0.05 {
            let top = view.worldFromCamera.columns.1.xyz
            ahead = top - n * simd_dot(top, n)
        }
        guard simd_length(ahead) > 1e-6 else { return nil }
        var y = simd_normalize(ahead), x = simd_cross(y, n)
        // From the phone's left the person faces along the phone's right.
        for _ in 0..<(((quarterTurns % 4) + 4) % 4) { (x, y) = (-y, x) }
        return DeskFrame(origin: foot, x: x, y: y, up: n)
    }

    /// A point of the world: its place on the desk (straight below it) and its height above the desk.
    public func place(_ X: SIMD3<Double>) -> (at: SIMD2<Double>, height: Double) {
        let q = X - origin
        return (SIMD2(simd_dot(q, x), simd_dot(q, y)), simd_dot(q, up))
    }

    public func world(_ p: SIMD2<Double>, height: Double = 0) -> SIMD3<Double> { origin + x * p.x + y * p.y + up * height }

    /// The frame in which two marks on the desk, seen in THIS frame at `seen.a` and `seen.b`, are at
    /// `kept.a` and `kept.b`: how regions drawn once find their desk again after the phone was moved (the
    /// person touches the same two marks). The marks' distance is not forced to agree: nil when it differs by
    /// more than `tolerance` of itself, which means these are not the same two marks, or the scale is off.
    public func registered(seen: (a: SIMD2<Double>, b: SIMD2<Double>), kept: (a: SIMD2<Double>, b: SIMD2<Double>), tolerance: Double = 0.08) -> DeskFrame? {
        let ds = seen.b - seen.a, dk = kept.b - kept.a
        let ls = simd_length(ds), lk = simd_length(dk)
        guard ls > 0.03, lk > 0.03, abs(ls - lk) <= tolerance * lk else { return nil }
        let turn = atan2(dk.y, dk.x) - atan2(ds.y, ds.x)
        let c = cos(turn), s = sin(turn)
        // kept = R(turn) * seen + t
        let nx = x * c - y * s, ny = x * s + y * c
        let ra = SIMD2(seen.a.x * c - seen.a.y * s, seen.a.x * s + seen.a.y * c)
        let t = kept.a - ra
        return DeskFrame(origin: origin - nx * t.x - ny * t.y, x: nx, y: ny, up: up)
    }

    /// Desk metres to picture pixels (of `view`), as a homography: `pixel ~ H · (x, y, 1)`. Its inverse takes
    /// pixels to the desk. For warping the picture to the desk seen from straight above.
    public func pictureFromDesk(_ view: SurfaceView) -> simd_double3x3 {
        let inv = view.worldFromCamera.inverse
        func cam(_ v: SIMD4<Double>) -> SIMD3<Double> { let c = (inv * v).xyz; return SIMD3(c.x, -c.y, -c.z) }   // x right, y down, z ahead
        let k = simd_double3x3(columns: (SIMD3(view.focal.x, 0, 0), SIMD3(0, view.focal.y, 0), SIMD3(view.centre.x, view.centre.y, 1)))
        return k * simd_double3x3(columns: (cam(SIMD4(x, 0)), cam(SIMD4(y, 0)), cam(SIMD4(origin, 1))))
    }

    /// The part of the desk the picture shows, as a box in desk metres, no further than `reach` from the
    /// phone's foot (an oblique camera sees the desk out to the horizon; nothing useful is out there).
    public func extent(seenBy view: SurfaceView, reach: Double = 0.9) -> (lo: SIMD2<Double>, hi: SIMD2<Double>)? {
        // The tripod can move far from the original origin. Keep world coordinates
        // stable for saved controls, but follow the camera with the working range.
        let foot = place(view.position).at
        var lo = SIMD2(repeating: Double.infinity), hi = -lo
        for i in 0...8 { for j in 0...8 {
            guard let X = view.onDesk(SIMD2(Double(i) / 8, Double(j) / 8)) else { continue }
            var p = place(X).at
            let far = simd_distance(p, foot)
            if far > reach { p = foot + (p - foot) * (reach / far) }
            lo = simd_min(lo, p); hi = simd_max(hi, p)
        } }
        return lo.x < hi.x && lo.y < hi.y ? (lo, hi) : nil
    }
}

/// A hand as the tracker reports it for one picture: its 21 landmarks (0...1 across and down the picture,
/// in the hand model's usual order) and, where a depth sensor saw them, how far each is from the camera
/// along the way it looks.
public struct HandObservation: Sendable {
    public var id: Int
    public var points: [SIMD2<Double>]
    public var depths: [Double?]
    public init(id: Int, points: [SIMD2<Double>], depths: [Double?] = []) { self.id = id; self.points = points; self.depths = depths }
}

public enum SurfaceGeometry {
    /// The fingertips, in the hand model's order.
    public static let tips = [4, 8, 12, 16, 20]
    /// Depths outside this are a hole in the depth map or the wall behind, not a hand.
    public static let depthRange = 0.08...2.5
    /// The guided session's flat index read −2.4 mm. Slides reached −8 mm at the 5th
    /// percentile, and a +4 mm cut lost 89–93% of sliding frames. Allow noise down to
    /// −15 mm and keep the sign so each fingertip can learn its own resting level.
    public static let thinnest = -0.015

    /// A touch's id: the same for the same finger of the same hand.
    public static func touchID(hand: Int, finger: Finger) -> Int { hand * 8 + finger.rawValue }

    /// The hands of one picture put on the desk: a touch per fingertip (its `isDown` and `contact` are not
    /// decided here: `ContactEstimator` does that) and what each hand covers.
    public static func place(_ hands: [HandObservation], view: SurfaceView, frame: DeskFrame) -> (touches: [SurfaceTouch], hands: [SurfaceHand]) {
        var touches: [SurfaceTouch] = [], out: [SurfaceHand] = []
        for h in hands where h.points.count == 21 {
            func put(_ i: Int) -> (at: SIMD2<Double>, height: Double?)? {
                if i < h.depths.count, let z = h.depths[i], depthRange.contains(z) {
                    let p = frame.place(view.point(h.points[i], depth: z))
                    // Keep the old cut for the palm and joints. Far below or high above the
                    // desk we likely saw background, so only the ray gives a usable position.
                    let minimum = tips.contains(i) ? thinnest : 0.004
                    if p.height >= minimum, p.height < 0.40 { return (p.at, p.height) }
                }
                return view.onDesk(h.points[i]).map { (frame.place($0).at, nil) }
            }
            let placed = (0..<21).map(put)
            for f in Finger.allCases {
                guard let p = placed[tips[f.rawValue]] else { continue }
                touches.append(SurfaceTouch(id: touchID(hand: h.id, finger: f), hand: h.id, finger: f, at: p.at, height: p.height, contact: 0, isDown: false))
            }
            let all = placed.compactMap { $0?.at }
            guard let knuckle = placed[10]?.at, all.count >= 3 else { continue }
            let palm = [0, 5, 17].compactMap { placed[$0]?.at }
            var hand = SurfaceHand(id: h.id, knuckle: knuckle, palm: palm.isEmpty ? knuckle : palm.reduce(.zero, +) / Double(palm.count), outline: hull(all))
            hand.wrist = placed[0]?.at
            out.append(hand)
        }
        return (touches, out)
    }

    /// The convex outline of some points, counter-clockwise.
    public static func hull(_ points: [SIMD2<Double>]) -> [SIMD2<Double>] {
        let p = points.sorted { $0.x != $1.x ? $0.x < $1.x : $0.y < $1.y }
        guard p.count > 2 else { return p }
        func turn(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ c: SIMD2<Double>) -> Double { (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x) }
        var lower: [SIMD2<Double>] = [], upper: [SIMD2<Double>] = []
        for q in p {
            while lower.count >= 2, turn(lower[lower.count - 2], lower[lower.count - 1], q) <= 0 { lower.removeLast() }
            lower.append(q)
        }
        for q in p.reversed() {
            while upper.count >= 2, turn(upper[upper.count - 2], upper[upper.count - 1], q) <= 0 { upper.removeLast() }
            upper.append(q)
        }
        return Array(lower.dropLast() + upper.dropLast())
    }
}

extension SIMD4 where Scalar == Double {
    var xyz: SIMD3<Double> { SIMD3(x, y, z) }
}
