import Foundation
import simd

/// Metres in the workspace's seat frame. A crop changes the view, never the origin of the desk.
public struct DeskArea: Codable, Equatable, Sendable {
    public let lo: SIMD2<Double>
    public let hi: SIMD2<Double>

    public init(lo: SIMD2<Double>, hi: SIMD2<Double>) {
        self.lo = lo
        self.hi = hi
    }

    public var size: SIMD2<Double> { hi - lo }
    public var corners: [SIMD2<Double>] { [lo, SIMD2(hi.x, lo.y), hi, SIMD2(lo.x, hi.y)] }

    /// Reject unusable file values before turning metres into pixel counts, including when offline.
    public var usable: Bool {
        size.x >= 0.01 && size.y >= 0.01 && size.x <= 2 && size.y <= 2
            && simd_length(lo) <= 3 && simd_length(hi) <= 3
    }
}

/// The convex piece of desk actually imaged by the phone, in metres.
public struct DeskCoverage: Sendable {
    public let vertices: [SIMD2<Double>]
    private typealias Point = SIMD2<Double>
    private let edges: [(normal: Point, limit: Double)]

    public init?(visible: [SIMD2<Double>]) {
        guard visible.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return nil }
        let hull = SurfaceGeometry.hull(visible)
        guard hull.count >= 3 else { return nil }
        vertices = hull
        edges = hull.indices.map { i in
            let d = hull[(i + 1) % hull.count] - hull[i]
            let n = simd_normalize(Point(d.y, -d.x))
            return (n, simd_dot(n, hull[i]))
        }
    }

    /// Clip the finite reach of DeskFrame to the four picture edges. Working in homogeneous
    /// coordinates also handles a picture whose upper corners are above the horizon. Leave a
    /// pixel inside the picture for bilinear sampling and rounding the crop to whole pixels.
    public init?(bounds: DeskArea, pictureFromDesk h: simd_double3x3, pixels: SIMD2<Double>, inset: Double = 1) {
        let (x, y, z) = h.transpose.columns
        var polygon = bounds.corners
        for plane in [x - inset * z, (pixels.x - inset) * z - x, y - inset * z, (pixels.y - inset) * z - y] {
            guard var a = polygon.last else { return nil }
            var result: [Point] = []
            var da = simd_dot(plane, SIMD3(a, 1))
            for b in polygon {
                let db = simd_dot(plane, SIMD3(b, 1))
                if (da < 0) != (db < 0) { result.append(a + (b - a) * (da / (da - db))) }
                if db >= 0 { result.append(b) }
                a = b
                da = db
            }
            polygon = result
        }
        self.init(visible: polygon)
    }

    public func contains(_ area: DeskArea) -> Bool {
        edges.allSatisfy { n, limit in
            let corner = Point(n.x > 0 ? area.hi.x : area.lo.x, n.y > 0 ? area.hi.y : area.lo.y)
            return simd_dot(n, corner) <= limit + 1e-10
        }
    }

    /// For a fixed depth, intersect the horizontal spans at both ends. Convexity puts
    /// every intermediate row inside too. The available width is concave in near y,
    /// and the best width over all placements is concave in depth. Thus area has one
    /// maximum (possibly a plateau), which we can find without a sampling grid.
    public func fitted(maxSize: SIMD2<Double> = SIMD2(0.60, 0.40)) -> DeskArea {
        let near = vertices.map(\.y).min()!, far = vertices.map(\.y).max()!

        func maximum(_ a: Double, _ b: Double, _ score: (Double) -> Double) -> Double {
            var low = a, high = b
            // On a tie keep the lower end. Low y is the person's side for all four seats.
            for _ in 0..<44 {
                let step = (high - low) / 3
                if score(low + step) < score(high - step) { low += step } else { high -= step }
            }
            return score(low) >= score(b) ? low : b
        }

        func best(_ depth: Double) -> DeskArea {
            func span(_ y: Double) -> (left: Double, width: Double) {
                var left = -Double.infinity, right = Double.infinity
                for (n, limit) in edges where abs(n.x) > 1e-12 {
                    let end = n.y > 0 ? y + depth : y
                    let x = (limit - n.y * end) / n.x
                    if n.x > 0 { right = min(right, x) } else { left = max(left, x) }
                }
                // Keep negative widths during the search so disjoint spans still point towards a fit.
                return (left, right - left)
            }
            let y = maximum(near, far - depth) { min(maxSize.x, span($0).width) }
            let row = span(y)
            let width = min(maxSize.x, row.width)
            let lo = Point(row.left + (row.width - width) / 2, y)
            return DeskArea(lo: lo, hi: lo + Point(width, depth))
        }

        let depth = maximum(0, min(maxSize.y, far - near)) { best($0).size.x * $0 }
        return best(depth)
    }

    /// The closest reachable translation in metres. Slide along a sloping
    /// image boundary when the pointer goes past it, keeping the crop size.
    public func translated(_ start: DeskArea, by delta: SIMD2<Double>) -> DeskArea {
        guard delta.x.isFinite, delta.y.isFinite, delta != .zero else { return start }
        let target = DeskArea(lo: start.lo + delta, hi: start.hi + delta)
        if contains(target) { return target }
        // Each camera edge limits how far the closest crop corner can move.
        // Project the pointer onto each of the resulting line segments.
        let limits = edges.map { n, limit in
            let corner = Point(n.x > 0 ? start.hi.x : start.lo.x, n.y > 0 ? start.hi.y : start.lo.y)
            return (n, limit - simd_dot(n, corner))
        }
        var best = start
        var distance = Double.infinity
        for (normal, limit) in limits {
            let origin = normal * limit
            let tangent = Point(-normal.y, normal.x)
            var lo = -Double.infinity, hi = Double.infinity
            for (n, bound) in limits {
                let slope = simd_dot(n, tangent)
                let space = bound - simd_dot(n, origin)
                if slope > 1e-12 { hi = min(hi, space / slope) }
                if slope < -1e-12 { lo = max(lo, space / slope) }
            }
            guard lo <= hi + 1e-10 else { continue }
            let offset = origin + tangent * min(hi, max(lo, simd_dot(delta, tangent)))
            let candidate = DeskArea(lo: start.lo + offset, hi: start.hi + offset)
            let d = simd_distance(delta, offset)
            if d < distance && contains(candidate) { best = candidate; distance = d }
        }
        return best
    }

    /// Keep the opposite edges anchored. A corner can move in along one axis even
    /// when the other axis is already against a sloping edge of the picture.
    public func resized(_ start: DeskArea, side: SIMD2<Int>, by delta: SIMD2<Double>) -> DeskArea {
        var lo = start.lo, hi = start.hi
        for i in 0...1 {
            let minimum = min(start.size[i], 0.12)
            if side[i] < 0 { lo[i] = min(hi[i] - minimum, lo[i] + delta[i]) }
            if side[i] > 0 { hi[i] = max(lo[i] + minimum, hi[i] + delta[i]) }
        }
        let target = DeskArea(lo: lo, hi: hi)
        if contains(target) { return target }
        let inner = DeskArea(lo: simd_max(lo, start.lo), hi: simd_min(hi, start.hi))
        func at(_ fraction: Double) -> DeskArea {
            DeskArea(lo: inner.lo + (lo - inner.lo) * fraction, hi: inner.hi + (hi - inner.hi) * fraction)
        }
        var low = 0.0, high = 1.0
        for _ in 0..<30 {
            let mid = (low + high) / 2
            if contains(at(mid)) { low = mid } else { high = mid }
        }
        return at(low)
    }
}
