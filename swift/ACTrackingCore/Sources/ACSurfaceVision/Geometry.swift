// Small plane geometry and pixel-mask tools shared by the finder and the tracker.
import Foundation
import ACSurface
import simd

extension ObjectFinder {
    /// Extend the mask from the wrist away from the middle knuckle. All distances are desk metres.
    public static func exclusions(for hands: [SurfaceHand], lo: SIMD2<Double>, hi: SIMD2<Double>) -> [[SIMD2<Double>]] {
        var masks = hands.map(\.outline).filter { $0.count >= 3 }
        for hand in hands {
            guard let wrist = hand.wrist else { continue }
            let axis = wrist - hand.knuckle
            let length = simd_length(axis)
            guard length.isFinite, length > 0.02 else { continue }
            let along = axis / length
            let across = SIMD2(-along.y, along.x) * 0.045  // 9 cm wide before the usual hand margin
            // Cover the desk's projection onto the arm, including the far corner of a diagonal cut.
            // Short sections keep the finder's circular shadow search local even on a large desk.
            let mid = simd_dot((lo + hi) / 2 - wrist, along)
            let half = simd_dot((hi - lo) / 2, simd_abs(along))
            var start = max(-0.02, mid - half)
            let end = mid + half
            while start < end {
                let next = min(start + 0.10, end)
                let a = wrist + along * start, b = wrist + along * next
                masks.append([a - across, b - across, b + across, a + across])
                start = next
            }
        }
        return masks
    }
}

enum Geometry {
    static func signedArea(_ p: [SIMD2<Double>]) -> Double {
        guard p.count >= 3 else { return 0 }
        var s = 0.0
        for i in p.indices { let a = p[i], b = p[(i + 1) % p.count]; s += a.x * b.y - b.x * a.y }
        return s / 2
    }

    static func contains(_ poly: [SIMD2<Double>], _ q: SIMD2<Double>) -> Bool {
        guard poly.count >= 3 else { return false }
        var inside = false
        var j = poly.count - 1
        for i in poly.indices {
            let a = poly[i], b = poly[j]
            if (a.y > q.y) != (b.y > q.y), q.x < (b.x - a.x) * (q.y - a.y) / (b.y - a.y) + a.x { inside.toggle() }
            j = i
        }
        return inside
    }

    static func distance(_ q: SIMD2<Double>, _ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double {
        let ab = b - a, l2 = simd_length_squared(ab)
        let t = l2 > 0 ? max(0, min(1, simd_dot(q - a, ab) / l2)) : 0
        return simd_length(q - (a + t * ab))
    }

    /// Distance from a point to a polygon's boundary (0 inside the polygon).
    static func distance(_ q: SIMD2<Double>, _ poly: [SIMD2<Double>]) -> Double {
        if contains(poly, q) { return 0 }
        guard !poly.isEmpty else { return .infinity }
        if poly.count == 1 { return simd_length(q - poly[0]) }
        var d = Double.infinity
        for i in poly.indices { d = min(d, distance(q, poly[i], poly[(i + 1) % poly.count])) }
        return d
    }

    /// Whether two polygons overlap or come within `margin` of each other.
    static func near(_ a: [SIMD2<Double>], _ b: [SIMD2<Double>], margin: Double) -> Bool {
        guard !a.isEmpty, !b.isEmpty else { return false }
        for p in a where distance(p, b) <= margin { return true }
        for p in b where distance(p, a) <= margin { return true }
        return false
    }

    /// Douglas-Peucker on a closed ring.
    static func simplify(_ ring: [SIMD2<Double>], tolerance: Double) -> [SIMD2<Double>] {
        guard ring.count > 4 else { return ring }
        var far = 0, best = -1.0
        for i in ring.indices { let d = simd_length(ring[i] - ring[0]); if d > best { best = d; far = i } }
        func dp(_ pts: ArraySlice<SIMD2<Double>>) -> [SIMD2<Double>] {
            guard pts.count > 2, let a = pts.first, let b = pts.last else { return Array(pts) }
            var idx = pts.startIndex, dm = -1.0
            for i in pts.indices.dropFirst().dropLast() { let d = distance(pts[i], a, b); if d > dm { dm = d; idx = i } }
            if dm <= tolerance { return [a, b] }
            let l = dp(pts[pts.startIndex...idx]), r = dp(pts[idx...])
            return l + r.dropFirst()
        }
        let first = dp(ring[0...far])
        let second = dp(ArraySlice(Array(ring[far...]) + [ring[0]]))
        return Array(first.dropLast()) + Array(second.dropLast())
    }

    /// Continuous angle: `a` moved by whole periods to be nearest `previous`.
    static func unwrap(_ a: Double, near previous: Double, period: Double) -> Double {
        a + period * ((previous - a) / period).rounded()
    }
}

/// A binary mask the size of a desk picture.
enum Mask {
    /// Marks pixels whose centre lies inside a polygon or within `margin` of it.
    static func fill(_ m: UnsafeMutablePointer<UInt8>, polygons: [[SIMD2<Double>]], margin: Double, on d: DeskImage, value: UInt8 = 1) {
        let res = d.metresPerPixel
        for poly in polygons where poly.count >= 3 {
            var lo = poly[0], hi = poly[0]
            for p in poly { lo = simd_min(lo, p); hi = simd_max(hi, p) }
            lo -= margin; hi += margin
            let p0 = d.pixel(of: SIMD2(lo.x, hi.y)), p1 = d.pixel(of: SIMD2(hi.x, lo.y))
            let i0 = max(0, Int(p0.x.rounded(.down))), i1 = min(d.width - 1, Int(p1.x.rounded(.up)))
            let j0 = max(0, Int(p0.y.rounded(.down))), j1 = min(d.height - 1, Int(p1.y.rounded(.up)))
            guard i0 <= i1, j0 <= j1 else { continue }
            // Scalar arithmetic: this loop runs over every pixel near every hand, every frame.
            let xs = poly.map(\.x), ys = poly.map(\.y), nv = poly.count
            let m2 = (margin + res * 0.01) * (margin + res * 0.01)
            for j in j0...j1 {
                let qy = d.lo.y + (Double(d.height - j) - 0.5) * res
                for i in i0...i1 {
                    let k = j * d.width + i
                    if m[k] == value { continue }
                    let qx = d.lo.x + (Double(i) + 0.5) * res
                    var inside = false, best = Double.infinity
                    var b = nv - 1
                    for a in 0..<nv {
                        let ax = xs[a], ay = ys[a], bx = xs[b], by = ys[b]
                        if (ay > qy) != (by > qy), qx < (bx - ax) * (qy - ay) / (by - ay) + ax { inside.toggle() }
                        let ex = bx - ax, ey = by - ay, l2 = ex * ex + ey * ey
                        var t = l2 > 0 ? ((qx - ax) * ex + (qy - ay) * ey) / l2 : 0
                        t = t < 0 ? 0 : (t > 1 ? 1 : t)
                        let dx = qx - (ax + t * ex), dy = qy - (ay + t * ey)
                        best = min(best, dx * dx + dy * dy)
                        b = a
                    }
                    if inside || best <= m2 { m[k] = value }
                }
            }
        }
    }

    /// 3×3 erosion or dilation (outside the picture counts as unset).
    static func morph(_ m: UnsafeMutablePointer<UInt8>, _ w: Int, _ h: Int, dilate: Bool) {
        let t = UnsafeMutablePointer<UInt8>.allocate(capacity: w * h)
        defer { t.deallocate() }
        for j in 0..<h {
            for i in 0..<w {
                let k = j * w + i
                let a = i > 0 ? m[k - 1] : 0, b = m[k], c = i < w - 1 ? m[k + 1] : 0
                t[k] = dilate ? ((a | b | c) != 0 ? 1 : 0) : ((a & b & c) != 0 ? 1 : 0)
            }
        }
        for j in 0..<h {
            for i in 0..<w {
                let k = j * w + i
                let a = j > 0 ? t[k - w] : 0, b = t[k], c = j < h - 1 ? t[k + w] : 0
                m[k] = dilate ? ((a | b | c) != 0 ? 1 : 0) : ((a & b & c) != 0 ? 1 : 0)
            }
        }
    }

    /// 8-connected components of the set pixels: the pixel indices of each.
    static func components(_ m: UnsafeMutablePointer<UInt8>, _ w: Int, _ h: Int) -> [[Int]] {
        let label = UnsafeMutablePointer<Int32>.allocate(capacity: w * h)
        label.initialize(repeating: 0, count: w * h)
        defer { label.deallocate() }
        var out: [[Int]] = []
        var stack: [Int] = []
        for s in 0..<(w * h) where m[s] != 0 && label[s] == 0 {
            let id = Int32(out.count + 1)
            var pix: [Int] = []
            label[s] = id; stack.append(s)
            while let k = stack.popLast() {
                pix.append(k)
                let i = k % w, j = k / w
                for dj in -1...1 {
                    let y = j + dj
                    if y < 0 || y >= h { continue }
                    for di in -1...1 {
                        let x = i + di
                        if x < 0 || x >= w || (di == 0 && dj == 0) { continue }
                        let n = y * w + x
                        if m[n] != 0 && label[n] == 0 { label[n] = id; stack.append(n) }
                    }
                }
            }
            out.append(pix)
        }
        return out
    }

    /// Outer boundary of a region given as a local grid (1 = inside), Moore-neighbour tracing; pixel coordinates
    /// of the boundary pixels' centres, in tracing order.
    static func trace(_ g: [UInt8], _ w: Int, _ h: Int) -> [SIMD2<Int>] {
        guard let s = g.firstIndex(of: 1) else { return [] }
        let start = SIMD2(s % w, s / w)
        func inside(_ p: SIMD2<Int>) -> Bool { p.x >= 0 && p.y >= 0 && p.x < w && p.y < h && g[p.y * w + p.x] != 0 }
        let dirs: [SIMD2<Int>] = [SIMD2(1, 0), SIMD2(1, 1), SIMD2(0, 1), SIMD2(-1, 1), SIMD2(-1, 0), SIMD2(-1, -1), SIMD2(0, -1), SIMD2(1, -1)]
        func dirIndex(_ d: SIMD2<Int>) -> Int { dirs.firstIndex(of: d) ?? 4 }
        var contour = [start]
        var c = start, b = start &+ SIMD2(-1, 0)
        let b0 = b
        var guardCount = 0
        while guardCount < 4 * g.count + 8 {
            guardCount += 1
            let k0 = dirIndex(b &- c)
            var moved = false
            for t in 1...8 {
                let k = (k0 + t) % 8
                let n = c &+ dirs[k]
                if inside(n) {
                    b = c &+ dirs[(k0 + t - 1) % 8]
                    c = n
                    moved = true
                    break
                }
            }
            if !moved { break }
            if c == start && b == b0 { break }
            if c == start && contour.count > 2 && guardCount > 2 * g.count { break }
            contour.append(c)
        }
        if contour.count > 1, contour.last == start { contour.removeLast() }
        return contour
    }
}
