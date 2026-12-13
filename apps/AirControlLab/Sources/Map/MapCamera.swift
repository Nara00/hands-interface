import CoreGraphics
import Foundation
import simd

/// The map's camera as the hands move it, knowing nothing of MapKit: a point of the Web Mercator square
/// (x east 0...1 from the antimeridian, y south 0...1, the same orientation as the screen), how many screen
/// points one whole world width covers at the centre, which way the camera looks and how far it is tilted.
/// Flat: a world point `w` is drawn at `centre of view + R(-heading) · (w - center) · scale`, with `R(θ)` the
/// screen's rotation (y down, so a positive angle turns clockwise). With pitch, that holds at the centre of the
/// view only (the perspective MapKit adds is not modelled).
struct MapCamera: Equatable {
    var center: SIMD2<Double>
    /// Screen points per world width (the Mercator square's side).
    var scale: Double
    /// Radians, clockwise from north, as MapKit's `heading` (in degrees there): what the camera looks towards
    /// is up on the screen.
    var heading: Double
    /// Degrees from looking straight down.
    var pitch: Double

    /// From a whole continent (the world about 4,000 points wide) to a street (a third of a metre per point).
    static let minScale = 4096.0, maxScale = 134_217_728.0      // 2^12 ... 2^27
    /// The equator's length in metres (WGS 84), as MapKit's Mercator uses it.
    static let earth = 40_075_016.686

    // MARK: projections

    static func rotate(_ v: SIMD2<Double>, _ a: Double) -> SIMD2<Double> {
        let c = cos(a), s = sin(a)
        return SIMD2(v.x * c - v.y * s, v.x * s + v.y * c)
    }
    static func mid(_ size: CGSize) -> SIMD2<Double> { SIMD2(Double(size.width) / 2, Double(size.height) / 2) }
    static func vec(_ p: CGPoint) -> SIMD2<Double> { SIMD2(Double(p.x), Double(p.y)) }

    func toScreen(_ w: SIMD2<Double>, in size: CGSize) -> CGPoint {
        let s = Self.mid(size) + Self.rotate(w - center, -heading) * scale
        return CGPoint(x: s.x, y: s.y)
    }
    func toWorld(_ p: CGPoint, in size: CGSize) -> SIMD2<Double> {
        center + Self.rotate(Self.vec(p) - Self.mid(size), heading) / scale
    }
    /// Moves the centre so that world point `w` is drawn at `p`.
    mutating func place(_ w: SIMD2<Double>, at p: CGPoint, in size: CGSize) {
        center = w - Self.rotate(Self.vec(p) - Self.mid(size), heading) / scale
    }
    /// Moves what is drawn by `d` screen points (the map follows a hand that moved by `d`).
    mutating func pan(by d: CGPoint) {
        center -= Self.rotate(Self.vec(d), heading) / scale
    }
    static func clampScale(_ s: Double) -> Double { min(max(s, minScale), maxScale) }

    // MARK: geography

    static func mercator(lat: Double, lon: Double) -> SIMD2<Double> {
        let phi = min(max(lat, -85), 85) * .pi / 180
        return SIMD2((lon + 180) / 360, (1 - log(tan(phi) + 1 / cos(phi)) / .pi) / 2)
    }
    static func latLon(_ w: SIMD2<Double>) -> (lat: Double, lon: Double) {
        let lat = atan(sinh(.pi * (1 - 2 * w.y))) * 180 / .pi
        var lon = w.x * 360 - 180
        lon = lon - 360 * ((lon + 180) / 360).rounded(.down)
        return (lat, lon)
    }
    var latitude: Double { Self.latLon(center).lat }
    /// Metres on the ground per screen point at the centre.
    var metresPerPoint: Double { Self.earth * cos(latitude * .pi / 180) / scale }

    /// A camera centred on a place, showing `span` metres across `width` points.
    static func looking(at lat: Double, _ lon: Double, span: Double, width: Double, heading: Double = 0, pitch: Double = 0) -> MapCamera {
        MapCamera(center: mercator(lat: lat, lon: lon), scale: clampScale(width * earth * cos(lat * .pi / 180) / span),
                  heading: heading, pitch: pitch)
    }
}

/// An eased flight from one camera to another along the path that zooms out just enough to keep both ends in
/// view (van Wijk and Nuij 2003, "Smooth and efficient zooming and panning", with their rho = 1.42).
struct MapFlight {
    let from: MapCamera, to: MapCamera
    let duration: Double
    var elapsed = 0.0
    private let width: Double, w0: Double, w1: Double, u1: Double, r0: Double, length: Double
    private let direction: SIMD2<Double>
    private static let rho = 1.42

    init(from a: MapCamera, to b: MapCamera, viewWidth: Double) {
        from = a; to = b
        let width = max(viewWidth, 1)
        let w0 = width / a.scale, w1 = width / b.scale
        let d = b.center - a.center
        let u1 = simd_length(d)
        self.width = width; self.w0 = w0; self.w1 = w1; self.u1 = u1
        direction = u1 > 0 ? d / u1 : .zero
        let rho = Self.rho, rho2 = rho * rho
        if u1 * a.scale < 0.5 {                                   // (no pan worth the name: a pure zoom)
            r0 = 0; length = abs(log(w1 / w0)) / rho
        } else {
            func bi(_ wi: Double, _ sign: Double) -> Double { (w1 * w1 - w0 * w0 + sign * rho2 * rho2 * u1 * u1) / (2 * wi * rho2 * u1) }
            func r(_ x: Double) -> Double { log(-x + (x * x + 1).squareRoot()) }
            let r0 = r(bi(w0, 1))
            self.r0 = r0
            length = (r(bi(w1, -1)) - r0) / rho
        }
        // about half a second per unit of the path's length, never a jump and never a wait
        duration = min(max(length * 0.5, 0.8), 4.0)
    }

    var done: Bool { elapsed >= duration }

    /// The camera `elapsed` seconds in (eased in and out).
    var camera: MapCamera {
        let t = min(max(elapsed / duration, 0), 1)
        let e = t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2
        let s = e * length, rho = Self.rho
        var u: Double, w: Double
        if u1 * from.scale < 0.5 {
            u = u1 * e
            w = w0 * exp((w1 >= w0 ? 1 : -1) * rho * s)
        } else {
            u = w0 / (rho * rho) * (cosh(r0) * tanh(rho * s + r0) - sinh(r0))
            w = w0 * cosh(r0) / cosh(rho * s + r0)
        }
        if t >= 1 { u = u1; w = w1 }
        var c = from
        c.center = from.center + direction * u
        c.scale = width / w
        c.heading = from.heading + angleDelta(to.heading, from.heading) * e
        c.pitch = from.pitch + (to.pitch - from.pitch) * e
        return c
    }
}
