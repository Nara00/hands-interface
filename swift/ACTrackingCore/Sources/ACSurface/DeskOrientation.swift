import Foundation
import simd

extension DeskFrame {
    /// Rotate the basis in the actual plane. The camera projection, fingers and
    /// hit testing all use this frame. The point under the phone stays fixed.
    public func aligned(by radians: Double) -> DeskFrame {
        let c = cos(radians), s = sin(radians)
        return DeskFrame(origin: origin, x: x * c + y * s, y: y * c - x * s, up: up)
    }

    /// A straight edge gives four possible headings. Choose the one whose
    /// positive y points most nearly along the person's outstretched hand.
    public static func heading(away: SIMD2<Double>, edge: Double?) -> Double? {
        guard simd_length(away) > 0.02, away.x.isFinite, away.y.isFinite else { return nil }
        let heading = atan2(-away.x, away.y)
        guard let edge, edge.isFinite else { return heading }
        return heading - (heading - edge).remainder(dividingBy: .pi / 2)
    }
}

/// Use repeated observations of the same axis, even across the ±45° seam.
public struct DeskEdgeConsensus {
    public init() {}
    private var vector = SIMD2<Double>.zero
    private var count = 0
    public mutating func observe(_ radians: Double?) -> Double? {
        guard let radians, radians.isFinite else { self = Self(); return nil }
        let v = SIMD2(cos(4 * radians), sin(4 * radians))
        if count > 0 && simd_dot(simd_normalize(vector), v) < cos(4 * 4 * .pi / 180) {
            self = Self()
        }
        vector += v
        count += 1
        return count >= 3 ? atan2(vector.y, vector.x) / 4 : nil
    }
}
