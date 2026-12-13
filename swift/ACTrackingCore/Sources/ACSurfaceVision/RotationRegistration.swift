// How far a round or square thing has turned, from its own texture.
//
// Method (chosen by measurement, see the tests): the thing's inside is unwrapped into polar coordinates about its
// centre (angle × radius, `angles` bins over the full turn), each ring has its mean AND its first angular harmonic
// removed (a light gradient across the thing is a cos θ pattern that stays put while the thing turns: left in,
// it would hold a plain disc at "not turning"), and the current unwrapping is compared with the reference at
// every angular shift by normalised cross-correlation (vDSP dot products over the angle-major array, three of them
// when part of the thing is hidden so the correlation is normalised over what both views show). The best shift,
// refined by a parabola through its neighbours, is the turn. When the texture has symmetries (a cap with six
// equal ridges), every peak within 90 % of the best is a candidate and the one nearest the predicted turn wins.
//
// Rejected, measured on the same synthetic cap turned in 7.3° steps (`testRegistrationMethodsCompared`):
// `VNHomographicImageRegistrationRequest` on the two crops: mean error 2.4°, worst 3.8° (a general alignment,
// pulled by the desk round the thing, with no confidence for "there is no texture"); the polar NCC here: mean
// 0.02°, worst 0.05°. `VNTranslationalImageRegistrationRequest` on the polar unwrappings: 0.70° every step, i.e.
// whole 2° bins (no sub-bin refinement, and it cannot wrap round the circle).
import Foundation
import Accelerate
import simd

public struct PolarSignature: Sendable {
    public let angles: Int
    public let rings: Int
    /// Angle-major: `values[a * rings + r]`, relative brightness with each ring's mean and first harmonic removed.
    public var values: [Float]
    /// 1 where the thing was seen, 0 where hidden (a hand) or outside the view.
    public var weights: [Float]
    /// RMS of `values` where seen: how much texture there is (relative brightness).
    public var texture: Double
    /// The part of the samples that were seen.
    public var visible: Double
}

public enum RotationRegistration {
    /// The polar signature of the thing centred at `centre` (desk metres) out to `radius`, from `inner`·radius,
    /// sampled from `view` (a fine desk picture). Samples for which `hidden` is true are weighted out.
    public static func signature(in view: DeskImage, centre: SIMD2<Double>, radius: Double, inner: Double = 0.25, angles: Int = 180,
                                 hidden: ((SIMD2<Double>) -> Bool)? = nil) -> PolarSignature {
        let rings = max(4, min(24, Int(((1 - inner) * radius / view.metresPerPixel).rounded())))
        var values = [Float](repeating: 0, count: angles * rings), weights = values
        var sum = 0.0, n = 0.0
        for a in 0..<angles {
            let t = Double(a) / Double(angles) * 2 * .pi
            let dir = SIMD2(cos(t), sin(t))
            for r in 0..<rings {
                let rad = radius * (inner + (1 - inner) * (Double(r) + 0.5) / Double(rings))
                let q = centre + dir * rad
                if let hidden, hidden(q) { continue }
                guard let c = view.sample(q) else { continue }
                let l = 0.299 * c.x + 0.587 * c.y + 0.114 * c.z
                values[a * rings + r] = l; weights[a * rings + r] = 1
                sum += Double(l); n += 1
            }
        }
        let mean = Float(n > 0 ? sum / n : 1)
        // Per ring: relative to the mean brightness; remove the ring's mean and its first harmonic (weighted fit).
        for r in 0..<rings {
            var m = simd_double3x3(0), v = SIMD3<Double>(0, 0, 0)
            for a in 0..<angles where weights[a * rings + r] > 0 {
                let t = Double(a) / Double(angles) * 2 * .pi
                let basis = SIMD3(1, cos(t), sin(t))
                m += simd_double3x3(columns: (basis * basis.x, basis * basis.y, basis * basis.z))
                v += basis * Double(values[a * rings + r])
            }
            let coef: SIMD3<Double> = abs(m.determinant) > 1e-6 ? m.inverse * v : SIMD3(m[0][0] > 0 ? v.x / m[0][0] : 0, 0, 0)
            for a in 0..<angles where weights[a * rings + r] > 0 {
                let t = Double(a) / Double(angles) * 2 * .pi
                let fit = coef.x + coef.y * cos(t) + coef.z * sin(t)
                values[a * rings + r] = (values[a * rings + r] - Float(fit)) / max(mean, 0.02)
            }
        }
        var e2 = 0.0
        for k in values.indices where weights[k] > 0 { e2 += Double(values[k] * values[k]) }
        return PolarSignature(angles: angles, rings: rings, values: values, weights: weights,
                              texture: n > 0 ? (e2 / n).squareRoot() : 0, visible: n / Double(angles * rings))
    }

    /// The turn (radians, counter-clockwise, in (-π, π]) that takes `reference` to `current`, and its normalised
    /// correlation (−1...1). `predicted`: the turn expected, to choose among near-equal peaks. Nil when the two
    /// signatures differ in shape or overlap too little.
    public static func rotation(from reference: PolarSignature, to current: PolarSignature, predicted: Double? = nil) -> (angle: Double, score: Double)? {
        guard reference.angles == current.angles, reference.rings == current.rings else { return nil }
        let N = reference.angles, R = reference.rings, L = N * R
        let a = zip(reference.values, reference.weights).map { $0 * $1 }
        let b = zip(current.values, current.weights).map { $0 * $1 }
        let b2 = b + b
        let full = !reference.weights.contains(0) && !current.weights.contains(0)
        var num = [Float](repeating: 0, count: N), den = [Float](repeating: 0, count: N)
        a.withUnsafeBufferPointer { pa in
            b2.withUnsafeBufferPointer { pb in
                for s in 0..<N { vDSP_dotpr(pa.baseAddress!, 1, pb.baseAddress! + s * R, 1, &num[s], vDSP_Length(L)) }
            }
        }
        if full {
            var ea: Float = 0, eb: Float = 0
            vDSP_svesq(a, 1, &ea, vDSP_Length(L)); vDSP_svesq(b, 1, &eb, vDSP_Length(L))
            for s in 0..<N { den[s] = (ea * eb).squareRoot() }
        } else {
            let a2 = a.map { $0 * $0 }, wr = reference.weights
            let wc2 = current.weights + current.weights
            let bsq = b.map { $0 * $0 }, bsq2 = bsq + bsq
            var overlap = [Float](repeating: 0, count: N)
            for s in 0..<N {
                var e1: Float = 0, e2: Float = 0, o: Float = 0
                a2.withUnsafeBufferPointer { p in wc2.withUnsafeBufferPointer { q in vDSP_dotpr(p.baseAddress!, 1, q.baseAddress! + s * R, 1, &e1, vDSP_Length(L)) } }
                wr.withUnsafeBufferPointer { p in bsq2.withUnsafeBufferPointer { q in vDSP_dotpr(p.baseAddress!, 1, q.baseAddress! + s * R, 1, &e2, vDSP_Length(L)) } }
                wr.withUnsafeBufferPointer { p in wc2.withUnsafeBufferPointer { q in vDSP_dotpr(p.baseAddress!, 1, q.baseAddress! + s * R, 1, &o, vDSP_Length(L)) } }
                den[s] = (e1 * e2).squareRoot(); overlap[s] = o
            }
            for s in 0..<N where overlap[s] < 0.4 * Float(L) { den[s] = 0 }
        }
        var ncc = [Double](repeating: -1, count: N)
        for s in 0..<N where den[s] > 1e-12 { ncc[s] = Double(num[s] / den[s]) }
        guard let best = ncc.max(), best > -1 else { return nil }
        // Candidates: local maxima within 90 % of the best.
        var candidates: [Int] = []
        for s in 0..<N {
            let l = ncc[(s + N - 1) % N], r = ncc[(s + 1) % N]
            if ncc[s] >= l && ncc[s] >= r && ncc[s] >= 0.9 * best { candidates.append(s) }
        }
        if candidates.isEmpty, let s = ncc.firstIndex(of: best) { candidates = [s] }
        let step = 2 * Double.pi / Double(N)
        func refined(_ s: Int) -> Double {
            let l = ncc[(s + N - 1) % N], c = ncc[s], r = ncc[(s + 1) % N]
            let d = l - 2 * c + r
            let off = abs(d) > 1e-12 ? max(-0.5, min(0.5, 0.5 * (l - r) / d)) : 0
            var t = (Double(s) + off) * step
            if t > .pi { t -= 2 * .pi }
            return t
        }
        var pick = candidates.max { ncc[$0] < ncc[$1] }!
        if let p = predicted, candidates.count > 1 {
            pick = candidates.min { s1, s2 in
                abs(remainder(refined(s1) - p, 2 * .pi)) < abs(remainder(refined(s2) - p, 2 * .pi))
            }!
        }
        return (refined(pick), ncc[pick])
    }
}
