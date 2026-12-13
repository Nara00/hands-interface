// A surface packet as the engine wants it: the picture's geometry, and the hands as observations.
import ACWire
import Foundation
import simd

extension SurfacePacket {
    /// The geometry of the picture this packet was made from. Nil when the packet has no desk (the phone has
    /// not found one yet) or its numbers are not those of a camera over a plane.
    public var view: SurfaceView? {
        func d(_ v: SIMD3<Float>) -> SIMD3<Double> { SIMD3(Double(v.x), Double(v.y), Double(v.z)) }
        let n = d(SIMD3(plane.x, plane.y, plane.z))
        guard flags.contains(.planeTracked) || flags.contains(.planeFromDepth), camera.count == 4,
              abs(simd_length(n) - 1) < 0.01, focal.x > 1, focal.y > 1 else { return nil }
        return SurfaceView(focal: SIMD2(Double(focal.x), Double(focal.y)), centre: SIMD2(Double(centre.x), Double(centre.y)),
                           size: SIMD2(Double(imageWidth), Double(imageHeight)),
                           worldFromCamera: simd_double4x4(columns: (SIMD4(d(camera[0]), 0), SIMD4(d(camera[1]), 0), SIMD4(d(camera[2]), 0), SIMD4(d(camera[3]), 1))),
                           plane: SIMD4(n.x, n.y, n.z, Double(plane.w)))
    }

    /// The hands the tracker is sure enough of, numbered by their slot in the packet.
    public var observations: [HandObservation] {
        hands.enumerated().compactMap { i, h -> HandObservation? in
            guard h.hand.presence >= 0.5 else { return nil }
            return HandObservation(id: i, points: (0..<21).map { let q = h.hand.point($0); return SIMD2(Double(q.x), Double(q.y)) },
                                   depths: h.depths.map { $0 == 0 ? nil : Double($0) / 1000 })
        }
    }
}
