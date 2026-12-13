import Foundation
import simd

/// Desk metres in the seat's frame. DeskFrame has already turned the picture for the
/// person, so the near edge is always low y, even when the phone faces them.
public struct DeskFootprint {
    private typealias Point = SIMD2<Double>
    private let lo: Point
    private let hi: Point
    private let edges: [(normal: Point, limit: Double)]

    /// The oblique picture can leave empty corners inside its rectangular extent.
    /// Its projection onto a plane is convex, so only the outermost samples matter.
    public init(lo: SIMD2<Double>, hi: SIMD2<Double>, visible: [SIMD2<Double>]? = nil) {
        self.lo = lo
        self.hi = hi
        let points = visible ?? [lo, SIMD2(hi.x, lo.y), hi, SIMD2(lo.x, hi.y)]
        let sorted = points.sorted { ($0.x, $0.y) < ($1.x, $1.y) }
        func side(_ points: [Point]) -> [Point] {
            var line: [Point] = []
            for p in points {
                while line.count >= 2 {
                    let q = line[line.count - 1]
                    let a = q - line[line.count - 2], b = p - q
                    if a.x * b.y > a.y * b.x { break }
                    line.removeLast()
                }
                line.append(p)
            }
            return Array(line.dropLast())
        }
        let hull = side(sorted) + side(sorted.reversed())
        edges = hull.count < 3 ? [] : hull.indices.map { i in
            let d = hull[(i + 1) % hull.count] - hull[i]
            let n = simd_normalize(Point(d.y, -d.x))
            return (n, simd_dot(n, hull[i]))
        }
    }

    public func contains(_ shape: Shape) -> Bool {
        !edges.isEmpty && edges.allSatisfy { shape.farthest(along: $0.normal) <= $0.limit + 1e-9 }
    }

    public enum Refusal: LocalizedError {
        case noLayout, tooSmall
        public var errorDescription: String? {
            switch self {
            case .noLayout: return "The desk needs a visible area and controls to move."
            case .tooSmall: return "The controls won’t fit at 70% size. Aim the phone to show more desk."
            }
        }
    }

    /// Move the layout as a unit. Keep 2 cm clear of every edge and leave some bare
    /// desk between the person and the controls when there is room.
    public func bring(_ shapes: [Shape]) -> Result<[Shape], Refusal> {
        guard !shapes.isEmpty, !edges.isEmpty, hi.x > lo.x, hi.y > lo.y,
              shapes.allSatisfy({ $0.area.isFinite && $0.area > 0 }) else { return .failure(.noLayout) }
        func extent(_ n: Point) -> Double { shapes.map { $0.farthest(along: n) }.max()! }
        let x = Point(1, 0), y = Point(0, 1)
        let centre = Point(extent(x) - extent(-x), extent(y) - extent(-y)) / 2
        let mid = (lo + hi) / 2
        let reach = edges.map { extent($0.normal) - simd_dot(centre, $0.normal) }
        // At fixed x, each picture edge sets a lower or upper bound on the layout's y.
        func destination(_ scale: Double) -> Point? {
            var near = lo.y, far = hi.y
            for (edge, radius) in zip(edges, reach) {
                let n = edge.normal
                let room = edge.limit - 0.02 - radius * scale - n.x * mid.x
                if n.y > 1e-10 { far = min(far, room / n.y) }
                else if n.y < -1e-10 { near = max(near, room / n.y) }
                else if room < -1e-12 { return nil }
            }
            guard near <= far + 1e-12 else { return nil }
            return Point(mid.x, near + 0.2 * (far - near))
        }

        var scale = 1.0
        if destination(scale) == nil {
            guard destination(0.7) != nil else { return .failure(.tooSmall) }
            var high = scale
            scale = 0.7
            for _ in 0..<36 {
                let trial = (scale + high) / 2
                if destination(trial) == nil { high = trial } else { scale = trial }
            }
        }
        guard let target = destination(scale) else { return .failure(.tooSmall) }
        func move(_ p: Point) -> Point { target + (p - centre) * scale }
        return .success(shapes.map {
            switch $0 {
            case .rect(let c, let size, let angle): return .rect(centre: move(c), size: size * scale, angle: angle)
            case .circle(let c, let r): return .circle(centre: move(c), radius: r * scale)
            case .polygon(let points): return .polygon(points.map(move))
            }
        })
    }
}

private extension Shape {
    /// Furthest distance along a unit direction in metres. Testing the centre alone
    /// would miss a corner crossing the edge of the phone's picture.
    func farthest(along n: SIMD2<Double>) -> Double {
        switch self {
        case .rect(let c, let size, let angle):
            let axis = SIMD2(cos(angle), sin(angle))
            return simd_dot(c, n) + (size.x * abs(simd_dot(axis, n)) + size.y * abs(simd_dot(SIMD2(-axis.y, axis.x), n))) / 2
        case .circle(let c, let r): return simd_dot(c, n) + r
        case .polygon(let points): return points.map { simd_dot($0, n) }.max() ?? .infinity
        }
    }
}
