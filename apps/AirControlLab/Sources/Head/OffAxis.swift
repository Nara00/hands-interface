import simd

/// Off-axis ("window") projection: the screen is a window into the scene, and the picture is the view of that
/// window from where the eye really is. Pure maths, no AppKit or SceneKit.
///
/// Conventions (the SceneKit ones checked against SceneKit itself by `OffAxis.selfCheck`, in HeadChecks.swift):
/// - Everything is in the axes of the demo's own camera: x right, y up, the camera looks down -z. The default eye
///   (the demo camera's node) is the origin. Units are scene units.
/// - The window is a rectangle in a plane perpendicular to the camera's view axis: `centre` (normally
///   `(0, 0, -distance)`), `halfWidth`, `halfHeight`.
/// - Matrices are column-vector (`clip = P * p`) with METAL's depth range: near maps to NDC z = 0, far to 1.
///   Careful, SceneKit is not symmetric here (found offscreen on 2026-12-08, macOS 27 SDK, and re-checked on every
///   `--selftest`): the GETTER `SCNCamera.projectionTransform` of a
///   camera built from a field of view returns the OpenGL form (m33 = -(f+n)/(f-n), m43 = -2fn/(f-n), z in
///   -1...1), but a matrix SET on the camera is used verbatim with Metal's 0...1 clip depth. Setting the OpenGL
///   form back clips everything nearer than about twice zNear and changes the depth `projectPoint` reports; the
///   Metal form (m33 = f/(n-f), m43 = nf/(n-f)) draws and projects exactly like the camera's own projection.
///   x and y rows are the same in both. `simd_float4x4(SCNMatrix4)` is the same matrix: SCNMatrix4's m34 = -1 is
///   `columns.2.3`.
enum OffAxis {
    struct Window: Equatable {
        var centre: SIMD3<Double>
        var halfWidth: Double
        var halfHeight: Double
    }

    struct Frustum {
        /// Projection for a camera at `translation` with the demo camera's orientation.
        var projection: simd_double4x4
        /// Where the eye is, in the demo camera's axes (add it to the camera node's local position, or put a child
        /// node there).
        var translation: SIMD3<Double>
    }

    /// The symmetric perspective SceneKit builds from a field of view (degrees) and the viewport aspect
    /// (width / height). `vertical`: the field of view spans the height (SceneKit's default
    /// `projectionDirection`), else the width.
    static func symmetric(fovDegrees: Double, aspect: Double, near: Double, far: Double, vertical: Bool = true) -> simd_double4x4 {
        let t = tan(fovDegrees * .pi / 360)
        let halfH = vertical ? t : t / aspect
        return matrix(left: -halfH * aspect * near, right: halfH * aspect * near, bottom: -halfH * near, top: halfH * near,
                      near: near, far: far)
    }

    /// The window that a symmetric camera sees exactly at `distance` along its view axis.
    static func window(fovDegrees: Double, aspect: Double, distance: Double, vertical: Bool = true) -> Window {
        let t = tan(fovDegrees * .pi / 360) * distance
        let halfH = vertical ? t : t / aspect
        return Window(centre: SIMD3(0, 0, -distance), halfWidth: halfH * aspect, halfHeight: halfH)
    }

    /// The frustum from `eye` (demo camera axes) through `window`. Nil when the eye is not in front of the window
    /// plane (no window projection exists there). `near` and `far` are measured from the eye along the view axis,
    /// as SCNCamera's zNear and zFar are.
    static func frustum(eye: SIMD3<Double>, window w: Window, near: Double, far: Double) -> Frustum? {
        let e = eye - w.centre                  // eye relative to the window centre
        guard e.z > 1e-9, near > 0, far > near else { return nil }
        let s = near / e.z                      // window edges, seen from the eye, scaled onto the near plane
        let p = matrix(left: (-w.halfWidth - e.x) * s, right: (w.halfWidth - e.x) * s,
                       bottom: (-w.halfHeight - e.y) * s, top: (w.halfHeight - e.y) * s, near: near, far: far)
        return Frustum(projection: p, translation: eye)
    }

    /// glFrustum's x and y rows with Metal's 0...1 depth, column-vector.
    static func matrix(left l: Double, right r: Double, bottom b: Double, top t: Double, near n: Double, far f: Double) -> simd_double4x4 {
        simd_double4x4(columns: (
            SIMD4(2 * n / (r - l), 0, 0, 0),
            SIMD4(0, 2 * n / (t - b), 0, 0),
            SIMD4((r + l) / (r - l), (t + b) / (t - b), f / (n - f), -1),
            SIMD4(0, 0, n * f / (n - f), 0)))
    }

    /// Single precision, as SceneKit holds it.
    static func float(_ m: simd_double4x4) -> simd_float4x4 {
        simd_float4x4(columns: (SIMD4<Float>(m.columns.0), SIMD4<Float>(m.columns.1), SIMD4<Float>(m.columns.2), SIMD4<Float>(m.columns.3)))
    }

    /// Normalised device coordinates of a point given in the demo camera's axes, seen through `f`.
    static func ndc(_ p: SIMD3<Double>, _ f: Frustum) -> SIMD3<Double> {
        let q = p - f.translation
        let c = f.projection * SIMD4(q, 1)
        return SIMD3(c.x, c.y, c.z) / c.w
    }
}
