import ACSurface
import Foundation
import simd

extension DeskImage {
    /// Direction of a long straight edge on the rectified plane, in radians modulo
    /// a quarter turn. A desk edge and a side of the laptop can support the same axes.
    /// Padding, a short mark, or two conflicting directions cannot orient the map.
    public func deskEdgeAngle() -> Double? {
        guard metresPerPixel > 0, metresPerPixel.isFinite, width >= 8, height >= 8 else { return nil }
        let r = max(1, Int(min(32, 0.004 / metresPerPixel)))
        let step = max(r, max(width, height) / 240)
        let mid = (lo + hi) / 2
        var edges: [(point: SIMD2<Double>, gradient: SIMD2<Double>)] = []
        func grey(_ i: Int) -> Double {
            Double(0.25 * red[i] + 0.6 * green[i] + 0.15 * blue[i])
        }
        for y in stride(from: r, to: height - r, by: step) {
            for x in stride(from: r, to: width - r, by: step) {
                let i = y * width + x
                if let visible, !(visible[i] && visible[i - r] && visible[i + r] &&
                                  visible[i - r * width] && visible[i + r * width]) { continue }
                // Image rows run towards the person, opposite to desk y.
                let g = SIMD2(grey(i + r) - grey(i - r), grey(i - r * width) - grey(i + r * width))
                guard simd_length_squared(g) > 0.012 else { continue }
                edges.append((centre(ofPixel: x, y) - mid, simd_normalize(g)))
            }
        }
        guard edges.count >= 24, edges.count <= 6000 else { return nil }

        // For each line direction, count distinct 3 cm sections on a line within
        // a 1 cm band. Dense texture at one spot must not outweigh a long edge.
        var scores = Array(repeating: 0, count: 90)
        var votes = Array(repeating: UInt64.zero, count: 256)
        for degree in 0..<180 {
            let a = Double(degree) * .pi / 180
            let axis = SIMD2(cos(a), sin(a)), normal = SIMD2(-axis.y, axis.x)
            votes.withUnsafeMutableBufferPointer { $0.update(repeating: 0) }
            for e in edges where abs(simd_dot(e.gradient, normal)) > 0.84 {
                let bin = Int(floor(simd_dot(e.point, normal) / 0.01)) + 128
                let cell = Int(floor(simd_dot(e.point, axis) / 0.03)) + 32
                guard votes.indices.contains(bin), (0..<64).contains(cell) else { continue }
                votes[bin] |= 1 << cell
            }
            for line in votes where line.nonzeroBitCount >= 8 {
                let adjacent = (line & (line >> 1)).nonzeroBitCount
                let score = line.nonzeroBitCount + adjacent * 2
                scores[degree % 90] = max(scores[degree % 90], score)
            }
        }
        guard let best = scores.indices.max(by: { scores[$0] < scores[$1] }), scores[best] >= 22 else { return nil }
        var sum = 0.0, weight = 0.0
        for i in scores.indices {
            let delta = (i - best + 135) % 90 - 45
            if abs(delta) > 8 && scores[i] * 5 >= scores[best] * 4 { return nil }
            if abs(delta) <= 3 {
                let w = Double(scores[i] * scores[i])
                sum += Double(best + delta) * w
                weight += w
            }
        }
        return (sum / weight).remainder(dividingBy: 90) * .pi / 180
    }
}

extension DeskImage {
    /// The inscribed camera crop can include the person's lap. Only trim its near
    /// third, and only when a horizontal contrast step spans most of the crop.
    public func frontEdge(in area: DeskArea) -> Double? {
        guard area.usable, area.size.x >= 0.24, area.size.y >= 0.18 else { return nil }
        var best = 0
        var edge: Double?
        let weights = SIMD3<Float>(0.25, 0.6, 0.15)
        for y in stride(from: area.lo.y + 0.01, through: area.lo.y + area.size.y / 3, by: 0.002) {
            var light = 0, dark = 0
            for i in 0..<48 {
                let x = area.lo.x + (Double(i) + 0.5) * area.size.x / 48
                guard let a = sample(SIMD2(x, y + 0.007)), let b = sample(SIMD2(x, y - 0.007)) else { continue }
                let contrast = simd_dot(a - b, weights)
                if contrast > 0.11 { light += 1 }
                if contrast < -0.11 { dark += 1 }
            }
            let votes = max(light, dark)
            if votes >= 34 && votes > best { edge = y; best = votes }
        }
        return edge
    }
}
