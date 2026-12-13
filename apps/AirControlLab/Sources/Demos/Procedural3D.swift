import AppKit
import CoreGraphics
import Foundation
import SceneKit
import simd

// Procedural geometry, textures and the gallery's objects. Everything is built in code once, at start-up.

enum Procedural {
    /// Equirectangular studio environment: dark gradient, a few soft boxes, a warm horizon. Used for
    /// image-based lighting and reflections.
    static func environment(width: Int = 1024, height: Int = 512, dim: CGFloat = 1) -> CGImage {
        let ctx = StageArt.context(width, height)
        let cs = StageArt.sRGB
        let sky = CGGradient(colorsSpace: cs, colors: [
            CGColor(srgbRed: 0.10 * dim, green: 0.13 * dim, blue: 0.24 * dim, alpha: 1),
            CGColor(srgbRed: 0.03 * dim, green: 0.04 * dim, blue: 0.08 * dim, alpha: 1),
            CGColor(srgbRed: 0.20 * dim, green: 0.10 * dim, blue: 0.08 * dim, alpha: 1),
            CGColor(srgbRed: 0.01, green: 0.01, blue: 0.02, alpha: 1)] as CFArray, locations: [0, 0.45, 0.52, 1])!
        // CoreGraphics origin is bottom-left: top of the image is the sky
        ctx.drawLinearGradient(sky, start: CGPoint(x: 0, y: height), end: CGPoint(x: 0, y: 0), options: [])
        func softbox(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ c: CGColor) {
            let g = CGGradient(colorsSpace: cs, colors: [c, c.copy(alpha: 0)!] as CFArray, locations: [0, 1])!
            ctx.saveGState()
            ctx.translateBy(x: x * CGFloat(width), y: y * CGFloat(height))
            ctx.scaleBy(x: w, y: h)
            ctx.drawRadialGradient(g, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 1, options: [])
            ctx.restoreGState()
        }
        softbox(0.25, 0.78, 140, 60, CGColor(srgbRed: 1 * dim, green: 0.97 * dim, blue: 0.92 * dim, alpha: 1))
        softbox(0.62, 0.70, 90, 40, CGColor(srgbRed: 0.55 * dim, green: 0.75 * dim, blue: 1 * dim, alpha: 1))
        softbox(0.85, 0.62, 70, 70, CGColor(srgbRed: 1 * dim, green: 0.45 * dim, blue: 0.75 * dim, alpha: 0.9))
        softbox(0.05, 0.55, 120, 30, CGColor(srgbRed: 1 * dim, green: 0.62 * dim, blue: 0.3 * dim, alpha: 0.8))
        // thin strip lights: they make crisp highlights travel along metal and facets
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.9))
        ctx.fill(CGRect(x: CGFloat(width) * 0.40, y: CGFloat(height) * 0.80, width: CGFloat(width) * 0.12, height: 5))
        ctx.fill(CGRect(x: CGFloat(width) * 0.72, y: CGFloat(height) * 0.86, width: 6, height: CGFloat(height) * 0.08))
        return ctx.makeImage()!
    }

    /// Horizontal anodised-metal gradient for the knot.
    static func anodised(width: Int = 512) -> CGImage {
        let ctx = StageArt.context(width, 4)
        let cols: [CGColor] = [
            CGColor(srgbRed: 0.20, green: 0.85, blue: 0.95, alpha: 1), CGColor(srgbRed: 0.45, green: 0.35, blue: 0.98, alpha: 1),
            CGColor(srgbRed: 0.98, green: 0.35, blue: 0.70, alpha: 1), CGColor(srgbRed: 1.00, green: 0.72, blue: 0.30, alpha: 1),
            CGColor(srgbRed: 0.20, green: 0.85, blue: 0.95, alpha: 1)]
        let g = CGGradient(colorsSpace: StageArt.sRGB, colors: cols as CFArray, locations: [0, 0.25, 0.5, 0.75, 1])!
        ctx.drawLinearGradient(g, start: .zero, end: CGPoint(x: width, y: 0), options: [])
        return ctx.makeImage()!
    }

    static func mesh(_ vs: [SIMD3<Float>], _ ns: [SIMD3<Float>], _ uvs: [CGPoint]? = nil, _ idx: [Int32]) -> SCNGeometry {
        var sources = [SCNGeometrySource(vertices: vs.map { SCNVector3($0.x, $0.y, $0.z) }),
                       SCNGeometrySource(normals: ns.map { SCNVector3($0.x, $0.y, $0.z) })]
        if let uvs { sources.append(SCNGeometrySource(textureCoordinates: uvs)) }
        return SCNGeometry(sources: sources, elements: [SCNGeometryElement(indices: idx, primitiveType: .triangles)])
    }

    /// Flat-shaded mesh from triangles; each face is turned to face away from `centre` (fine for star-shaped solids).
    static func faceted(_ tris: [(SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)], centre: SIMD3<Float> = .zero) -> SCNGeometry {
        var vs: [SIMD3<Float>] = [], ns: [SIMD3<Float>] = [], idx: [Int32] = []
        for (a0, b0, c0) in tris {
            var a = a0, b = b0, c = c0
            var n = simd_cross(b - a, c - a)
            guard simd_length(n) > 1e-9 else { continue }
            n = simd_normalize(n)
            if simd_dot(n, (a + b + c) / 3 - centre) < 0 { swap(&b, &c); n = -n }
            let i = Int32(vs.count)
            vs += [a, b, c]; ns += [n, n, n]; idx += [i, i + 1, i + 2]
        }
        return mesh(vs, ns, nil, idx)
    }

    /// A solid of revolution-like stack of rings (y, radius, count, phase) joined by a zipper: the gem's facets.
    static func ringSolid(_ rings: [(y: Float, r: Float, n: Int, phase: Float)]) -> SCNGeometry {
        func pts(_ ring: (y: Float, r: Float, n: Int, phase: Float)) -> [(SIMD3<Float>, Float)] {
            (0..<ring.n).map { i in
                let a = ring.phase + Float(i) / Float(ring.n) * 2 * .pi
                return (SIMD3(ring.r * cos(a), ring.y, ring.r * sin(a)), a)
            }
        }
        var tris: [(SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)] = []
        for k in 0..<(rings.count - 1) {
            let A = pts(rings[k]), B = pts(rings[k + 1])
            if A.count == 1 || B.count == 1 {
                let apex = A.count == 1 ? A[0].0 : B[0].0
                let R = A.count == 1 ? B : A
                for i in 0..<R.count { tris.append((apex, R[i].0, R[(i + 1) % R.count].0)) }
                continue
            }
            // walk both rings by angle
            var i = 0, j = 0
            func ang(_ r: [(SIMD3<Float>, Float)], _ k: Int) -> Float { r[k % r.count].1 + Float(k / r.count) * 2 * .pi }
            while i < A.count || j < B.count {
                let nextA = ang(A, i + 1), nextB = ang(B, j + 1)
                if j >= B.count || (i < A.count && nextA <= nextB) {
                    tris.append((A[i % A.count].0, A[(i + 1) % A.count].0, B[j % B.count].0)); i += 1
                } else {
                    tris.append((A[i % A.count].0, B[(j + 1) % B.count].0, B[j % B.count].0)); j += 1
                }
            }
        }
        // caps
        if let top = rings.first, top.n > 2 {
            let p = pts(top).map(\.0), c = SIMD3<Float>(0, top.y, 0)
            for i in 0..<p.count { tris.append((c, p[i], p[(i + 1) % p.count])) }
        }
        return faceted(tris)
    }

    /// (p, q) torus knot swept by a circle, with parallel-transport frames (no twisting seams).
    static func torusKnot(p: Double = 2, q: Double = 3, tube: Float = 0.42, segments: Int = 600, sides: Int = 48) -> SCNGeometry {
        func curve(_ t: Double) -> SIMD3<Float> {
            let r = cos(q * t) + 2.2
            return SIMD3(Float(r * cos(p * t)), Float(-sin(q * t)) * 1.1, Float(r * sin(p * t)))
        }
        return sweep(curve, tube: { _ in tube }, segments: segments, sides: sides, uRepeat: 3)
    }

    /// A circle swept along a closed curve (t in 0..2pi), radius per t.
    static func sweep(_ curve: (Double) -> SIMD3<Float>, tube: (Double) -> Float, segments: Int, sides: Int, uRepeat: Double = 1) -> SCNGeometry {
        var centres: [SIMD3<Float>] = [], tangents: [SIMD3<Float>] = []
        for i in 0...segments {
            let t = Double(i) / Double(segments) * 2 * .pi
            centres.append(curve(t))
            tangents.append(simd_normalize(curve(t + 1e-4) - curve(t - 1e-4)))
        }
        var normal = simd_normalize(simd_cross(tangents[0], SIMD3(0, 1, 0.3)))
        var normals: [SIMD3<Float>] = []
        for i in 0...segments {
            if i > 0 { normal = simd_normalize(normal - simd_dot(normal, tangents[i]) * tangents[i]) }
            normals.append(normal)
        }
        let endN = normals[segments], startN = normals[0]
        let twist = atan2(simd_dot(simd_cross(endN, startN), tangents[segments]), simd_dot(endN, startN))
        var vs: [SIMD3<Float>] = [], ns: [SIMD3<Float>] = [], uvs: [CGPoint] = []
        for i in 0...segments {
            let a = twist * Float(i) / Float(segments)
            let t = tangents[i]
            var n = normals[i]
            n = n * cos(a) + simd_cross(t, n) * sin(a)
            let b = simd_cross(t, n)
            let r = tube(Double(i) / Double(segments) * 2 * .pi)
            for j in 0...sides {
                let th = Float(j) / Float(sides) * 2 * .pi
                let dir = n * cos(th) + b * sin(th)
                vs.append(centres[i] + dir * r)
                ns.append(dir)
                uvs.append(CGPoint(x: Double(i) / Double(segments) * uRepeat, y: Double(j) / Double(sides)))
            }
        }
        var idx: [Int32] = []
        let row = sides + 1
        for i in 0..<segments {
            for j in 0..<sides {
                let a = Int32(i * row + j), b = Int32((i + 1) * row + j), c = Int32((i + 1) * row + j + 1), d = Int32(i * row + j + 1)
                idx += [a, c, b, a, d, c]   // outward: matches the vertex normals (checked in StageChecks)
            }
        }
        return mesh(vs, ns, uvs, idx)
    }

    /// Surface of revolution of a profile (radius, y), smooth normals: bowling pins, vases.
    static func lathe(_ profile: [(r: Float, y: Float)], sides: Int = 40) -> SCNGeometry {
        var vs: [SIMD3<Float>] = [], ns: [SIMD3<Float>] = [], uvs: [CGPoint] = [], idx: [Int32] = []
        let m = profile.count
        for (k, p) in profile.enumerated() {
            let prev = profile[max(k - 1, 0)], next = profile[min(k + 1, m - 1)]
            let dr = next.r - prev.r, dy = next.y - prev.y
            let n2 = simd_normalize(SIMD2<Float>(dy, -dr))   // outward normal in (r, y)
            for j in 0...sides {
                let a = Float(j) / Float(sides) * 2 * .pi
                vs.append(SIMD3(p.r * cos(a), p.y, p.r * sin(a)))
                ns.append(simd_normalize(SIMD3(n2.x * cos(a), n2.y, n2.x * sin(a))))
                uvs.append(CGPoint(x: Double(j) / Double(sides), y: Double(k) / Double(m - 1)))
            }
        }
        let row = Int32(sides + 1)
        for k in 0..<(m - 1) {
            for j in 0..<Int32(sides) {
                let a = Int32(k) * row + j, b = a + row
                idx += [a, b, a + 1, b, b + 1, a + 1]
            }
        }
        return mesh(vs, ns, uvs, idx)
    }

    /// Flat annulus in the xz plane; u runs across the ring (inner to outer), for banded ring textures.
    static func annulus(inner: Float, outer: Float, segments: Int = 160) -> SCNGeometry {
        var vs: [SIMD3<Float>] = [], ns: [SIMD3<Float>] = [], uvs: [CGPoint] = [], idx: [Int32] = []
        for i in 0...segments {
            let a = Float(i) / Float(segments) * 2 * .pi
            let d = SIMD3<Float>(cos(a), 0, sin(a))
            vs += [d * inner, d * outer]; ns += [SIMD3(0, 1, 0), SIMD3(0, 1, 0)]
            uvs += [CGPoint(x: 0, y: Double(i) / Double(segments)), CGPoint(x: 1, y: Double(i) / Double(segments))]
        }
        for i in 0..<Int32(segments) {
            let a = i * 2
            idx += [a, a + 2, a + 1, a + 1, a + 2, a + 3]
        }
        return mesh(vs, ns, uvs, idx)
    }

    /// Icosphere (subdivided icosahedron) vertices and faces.
    static func icosphere(_ level: Int) -> (v: [SIMD3<Float>], f: [(Int, Int, Int)]) {
        let t = Float((1 + 5.0.squareRoot()) / 2)
        var v: [SIMD3<Float>] = [[-1, t, 0], [1, t, 0], [-1, -t, 0], [1, -t, 0], [0, -1, t], [0, 1, t], [0, -1, -t], [0, 1, -t],
                                 [t, 0, -1], [t, 0, 1], [-t, 0, -1], [-t, 0, 1]].map { simd_normalize($0) }
        var f: [(Int, Int, Int)] = [(0, 11, 5), (0, 5, 1), (0, 1, 7), (0, 7, 10), (0, 10, 11), (1, 5, 9), (5, 11, 4), (11, 10, 2), (10, 7, 6),
                                    (7, 1, 8), (3, 9, 4), (3, 4, 2), (3, 2, 6), (3, 6, 8), (3, 8, 9), (4, 9, 5), (2, 4, 11), (6, 2, 10), (8, 6, 7), (9, 8, 1)]
        for _ in 0..<level {
            var cache: [Int: Int] = [:]
            func mid(_ a: Int, _ b: Int) -> Int {
                let key = min(a, b) << 16 | max(a, b)
                if let i = cache[key] { return i }
                v.append(simd_normalize((v[a] + v[b]) / 2)); cache[key] = v.count - 1
                return v.count - 1
            }
            f = f.flatMap { (a, b, c) -> [(Int, Int, Int)] in
                let ab = mid(a, b), bc = mid(b, c), ca = mid(c, a)
                return [(a, ab, ca), (b, bc, ab), (c, ca, bc), (ab, bc, ca)]
            }
        }
        return (v, f)
    }

    /// Banded gas-giant texture with soft turbulence and a storm.
    static func gasGiant(width: Int = 1024, height: Int = 512) -> CGImage {
        let ctx = StageArt.context(width, height)
        var rng = SplitMix(seed: 21)
        let palette: [(CGFloat, CGFloat, CGFloat)] = [(0.93, 0.80, 0.62), (0.80, 0.58, 0.40), (0.97, 0.90, 0.76), (0.70, 0.45, 0.32),
                                                       (0.88, 0.72, 0.55), (0.62, 0.50, 0.46), (0.95, 0.86, 0.70)]
        var y: CGFloat = 0
        while y < CGFloat(height) {
            let h = CGFloat(4 + rng.next() * 28)
            let c = palette[Int(rng.next() * Double(palette.count)) % palette.count]
            ctx.setFillColor(CGColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1))
            // wavy band edge
            let path = CGMutablePath()
            path.move(to: CGPoint(x: 0, y: y))
            let ph = rng.next() * 6, amp = CGFloat(1 + rng.next() * 3)
            for x in stride(from: 0, through: width, by: 8) {
                path.addLine(to: CGPoint(x: CGFloat(x), y: y + amp * CGFloat(sin(Double(x) * 0.02 + ph))))
            }
            path.addLine(to: CGPoint(x: CGFloat(width), y: y + h + 2)); path.addLine(to: CGPoint(x: 0, y: y + h + 2)); path.closeSubpath()
            ctx.addPath(path); ctx.fillPath()
            y += h
        }
        // storm
        let g = CGGradient(colorsSpace: StageArt.sRGB, colors: [CGColor(srgbRed: 0.85, green: 0.42, blue: 0.28, alpha: 0.95),
                                                                 CGColor(srgbRed: 0.85, green: 0.5, blue: 0.35, alpha: 0)] as CFArray, locations: [0, 1])!
        ctx.saveGState()
        ctx.translateBy(x: CGFloat(width) * 0.3, y: CGFloat(height) * 0.38)
        ctx.scaleBy(x: 2.2, y: 1)
        ctx.drawRadialGradient(g, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 22, options: [])
        ctx.restoreGState()
        return ctx.makeImage()!
    }

    /// Ring bands with gaps, u = radius (texture is horizontal), alpha encodes density.
    static func ringBands(width: Int = 512) -> CGImage {
        let ctx = StageArt.context(width, 4)
        var rng = SplitMix(seed: 33)
        for x in 0..<width {
            let u = Double(x) / Double(width)
            var a = 0.35 + 0.5 * rng.next()
            if u > 0.55 && u < 0.6 { a *= 0.08 }       // the big gap
            if u < 0.05 || u > 0.97 { a *= 0.2 }
            a *= 0.6 + 0.4 * sin(u * 70)
            let warm = CGFloat(0.75 + 0.25 * rng.next())
            ctx.setFillColor(CGColor(srgbRed: warm, green: warm * 0.88, blue: warm * 0.74, alpha: CGFloat(max(a, 0))))
            ctx.fill(CGRect(x: x, y: 0, width: 1, height: 4))
        }
        return ctx.makeImage()!
    }

    /// Rocky moon / ceramic speckle.
    static func speckle(_ base: (CGFloat, CGFloat, CGFloat), size: Int = 256, seed: UInt64 = 4) -> CGImage {
        let ctx = StageArt.context(size, size)
        ctx.setFillColor(CGColor(srgbRed: base.0, green: base.1, blue: base.2, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
        var rng = SplitMix(seed: seed)
        for _ in 0..<900 {
            let r = CGFloat(0.5 + rng.next() * 3), k = CGFloat(0.7 + rng.next() * 0.5)
            ctx.setFillColor(CGColor(srgbRed: base.0 * k, green: base.1 * k, blue: base.2 * k, alpha: 0.6))
            ctx.fillEllipse(in: CGRect(x: CGFloat(rng.next()) * CGFloat(size), y: CGFloat(rng.next()) * CGFloat(size), width: r, height: r))
        }
        return ctx.makeImage()!
    }
}

// MARK: - gallery

/// One object of the gallery: its node (centred, radius about `radius`), a name, and an idle animation driven from
/// `step` (no SceneKit actions: the motion is deterministic and frame-locked).
final class GalleryItem {
    let name: String
    let node = SCNNode()
    let radius: Float
    var animate: (Double) -> Void = { _ in }
    /// An object's own glow on its surroundings. Not a light of its own: the gallery has ONE accent light that is
    /// always in the scene and takes this colour and intensity (adding or removing a light changes every
    /// material's shader in SceneKit, which stalls a frame for hundreds of milliseconds).
    var accentColor: NSColor?
    var accentPosition = SIMD3<Float>(repeating: 0)
    var accentIntensity: (Double) -> CGFloat = { _ in 0 }

    init(name: String, radius: Float) { self.name = name; self.radius = radius }
}

enum Gallery {
    static func build() -> [GalleryItem] {
        // order matters: AIRCONTROL_GALLERY_INDEX and the caption dots follow it
        [knot(), gem(), planet(), gyroscope(), blob(), tower(), mobius()]
    }

    // 1. torus knot in brushed anodised metal
    static func knot() -> GalleryItem {
        let it = GalleryItem(name: "Torus knot", radius: 1.6)
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = Procedural.anodised()
        m.diffuse.wrapS = .repeat
        m.metalness.contents = 0.95
        m.roughness.contents = Procedural.roughnessStreaks
        m.roughness.intensity = 0.4
        m.roughness.wrapS = .repeat; m.roughness.wrapT = .repeat
        m.roughness.contentsTransform = SCNMatrix4MakeScale(6, 1, 1)
        m.clearCoat.contents = 0.5
        m.clearCoatRoughness.contents = 0.06
        let g = Procedural.torusKnot()
        g.materials = [m]
        let n = SCNNode(geometry: g)
        n.simdScale = SIMD3(repeating: 0.5)
        it.node.addChildNode(n)
        return it
    }

    // 2. faceted gem with a glowing heart
    static func gem() -> GalleryItem {
        let it = GalleryItem(name: "Faceted gem", radius: 1.5)
        let g = Procedural.ringSolid([
            (0.46, 0.56, 8, .pi / 8),     // table
            (0.32, 0.84, 16, 0),          // star and kite facets
            (0.08, 1.0, 32, 0),           // girdle top
            (-0.02, 1.0, 32, 0),          // girdle bottom
            (-0.5, 0.55, 16, .pi / 16),   // pavilion
            (-0.98, 0, 1, 0)])            // culet
        // A rasteriser cannot refract, so the stone is faked the way it reads: every flat facet gets its own depth
        // of blue (a hash of its normal, which changes as the stone turns: the facets twinkle), a cold rim, and
        // spectral "fire" where a facet catches one of two wandering lights. Opaque: no sorting artefacts.
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = NSColor(calibratedRed: 0.05, green: 0.16, blue: 0.6, alpha: 1)
        m.metalness.contents = 0.0
        m.roughness.contents = 0.02
        m.clearCoat.contents = 1
        m.clearCoatRoughness.contents = 0.0
        m.shaderModifiers = [.fragment: """
            float t = scn_frame.time;
            float3 n = normalize(_surface.normal);
            float3 v = normalize(_surface.view);
            float h = fract(sin(dot(floor(n * 5.0 + 0.5), float3(12.9898, 78.233, 37.719))) * 43758.5453);
            float fres = pow(1.0 - abs(dot(n, v)), 3.0);
            float3 deep = float3(0.0, 0.03, 0.22);
            float3 bright = float3(0.25, 0.55, 1.0);
            float3 body = mix(deep, bright, h * h);
            float3 l1 = normalize(float3(sin(t * 0.9), 0.7, cos(t * 0.9)));
            float3 l2 = normalize(float3(cos(t * 1.3), -0.3, sin(t * 1.3)));
            float glint = pow(max(dot(n, l1), 0.0), 24.0) + pow(max(dot(n, l2), 0.0), 30.0);
            float3 fire = 0.5 + 0.5 * cos(6.2831 * (h + float3(0.0, 0.33, 0.67)));
            _output.color.rgb = _output.color.rgb * 0.3 + body * body * 1.6 + mix(float3(1.0), fire, 0.6) * glint * 2.6 + bright * fres * 0.5;
            """]
        g.materials = [m]
        let n = SCNNode(geometry: g)
        n.simdScale = SIMD3(repeating: 1.35)
        it.node.addChildNode(n)
        it.accentColor = NSColor(calibratedRed: 0.35, green: 0.6, blue: 1, alpha: 1)
        it.accentPosition = SIMD3(0, -1.2, 0)
        it.accentIntensity = { t in CGFloat(260 + 80 * sin(t * 2.1)) }
        return it
    }

    // 3. ringed planet with a small moon
    static func planet() -> GalleryItem {
        let it = GalleryItem(name: "Ringed planet", radius: 1.9)
        let tilt = SCNNode()
        tilt.eulerAngles = SCNVector3(0.3, 0, 0.2)
        let s = SCNSphere(radius: 0.95)
        s.segmentCount = 96
        let pm = SCNMaterial()
        pm.lightingModel = .physicallyBased
        pm.diffuse.contents = Procedural.gasGiant()
        pm.roughness.contents = 0.75
        pm.multiply.contents = NSColor(white: 0.8, alpha: 1)
        pm.metalness.contents = 0
        s.materials = [pm]
        let body = SCNNode(geometry: s)
        tilt.addChildNode(body)
        let ring = Procedural.annulus(inner: 1.25, outer: 2.05)
        let rm = SCNMaterial()
        rm.lightingModel = .physicallyBased
        rm.diffuse.contents = Procedural.ringBands()
        rm.roughness.contents = 0.9
        rm.multiply.contents = NSColor(white: 0.62, alpha: 1)
        rm.isDoubleSided = true
        rm.transparencyMode = .aOne
        rm.writesToDepthBuffer = true
        ring.materials = [rm]
        let ringNode = SCNNode(geometry: ring)
        tilt.addChildNode(ringNode)
        // atmosphere: a faint additive shell
        let atmo = SCNSphere(radius: 1.0)
        atmo.segmentCount = 64
        let am = SCNMaterial()
        am.lightingModel = .constant
        am.diffuse.contents = NSColor.black
        am.emission.contents = NSColor(calibratedRed: 1, green: 0.75, blue: 0.5, alpha: 1)
        am.emission.intensity = 0.35
        am.blendMode = .add
        am.writesToDepthBuffer = false
        am.shaderModifiers = [.fragment: """
            float3 n = normalize(_surface.normal);
            float3 v = normalize(_surface.view);
            float rim = pow(1.0 - abs(dot(n, v)), 3.0);
            _output.color.rgb *= rim;
            """]
        atmo.materials = [am]
        let atmoNode = SCNNode(geometry: atmo)
        atmoNode.castsShadow = false
        tilt.addChildNode(atmoNode)
        let orbit = SCNNode()
        let moonG = SCNSphere(radius: 0.16)
        moonG.segmentCount = 32
        let mm = StageArt.pbr(NSColor(white: 0.75, alpha: 1), rough: 0.9)
        mm.diffuse.contents = Procedural.speckle((0.72, 0.72, 0.74))
        moonG.materials = [mm]
        let moon = SCNNode(geometry: moonG)
        moon.position = SCNVector3(2.5, 0.25, 0)
        orbit.addChildNode(moon)
        it.node.addChildNode(tilt)
        it.node.addChildNode(orbit)
        it.animate = { t in
            body.simdOrientation = simd_quatf(angle: Float(t * 0.25), axis: SIMD3(0, 1, 0))
            orbit.simdOrientation = simd_quatf(angle: Float(t * 0.45), axis: simd_normalize(SIMD3(0.15, 1, 0)))
        }
        return it
    }

    // 4. gyroscope of nested rings around a glowing core
    static func gyroscope() -> GalleryItem {
        let it = GalleryItem(name: "Gyroscope", radius: 1.7)
        let metals: [(NSColor, CGFloat)] = [(NSColor(calibratedRed: 1.0, green: 0.78, blue: 0.45, alpha: 1), 0.22),
                                            (NSColor(calibratedRed: 0.9, green: 0.9, blue: 0.95, alpha: 1), 0.12),
                                            (NSColor(calibratedRed: 1.0, green: 0.62, blue: 0.5, alpha: 1), 0.18)]
        var gimbals: [SCNNode] = []
        var parent = it.node
        for (k, r) in [Float(1.6), 1.3, 1.02].enumerated() {
            let tor = SCNTorus(ringRadius: CGFloat(r), pipeRadius: 0.055)
            tor.ringSegmentCount = 120
            tor.pipeSegmentCount = 24
            let m = StageArt.pbr(metals[k].0, metal: 1, rough: metals[k].1)
            m.roughness.contents = Procedural.roughnessStreaks
            m.roughness.intensity = metals[k].1 * 3
            tor.materials = [m]
            let g = SCNNode()
            let ring = SCNNode(geometry: tor)
            ring.eulerAngles.x = .pi / 2
            g.addChildNode(ring)
            // pivots: small spheres where the ring is held by its parent
            let pinG = SCNSphere(radius: 0.085)
            pinG.materials = [StageArt.pbr(NSColor(white: 0.2, alpha: 1), metal: 1, rough: 0.25)]
            for s: Float in [-1, 1] {
                let pin = SCNNode(geometry: pinG)
                pin.simdPosition = SIMD3(s * r, 0, 0)
                g.addChildNode(pin)
            }
            parent.addChildNode(g)
            gimbals.append(g)
            parent = g
        }
        let coreG = SCNSphere(radius: 0.36)
        coreG.segmentCount = 48
        let cm = SCNMaterial()
        cm.lightingModel = .physicallyBased
        cm.diffuse.contents = NSColor(white: 0.05, alpha: 1)
        cm.metalness.contents = 1
        cm.roughness.contents = 0.08
        cm.emission.contents = NSColor(calibratedRed: 1, green: 0.45, blue: 0.25, alpha: 1)
        cm.emission.intensity = 0.9
        cm.shaderModifiers = [.fragment: """
            float3 n = normalize(_surface.normal);
            float3 v = normalize(_surface.view);
            float f = pow(1.0 - abs(dot(n, v)), 2.0);
            _output.color.rgb += float3(1.0, 0.55, 0.3) * f * 2.0;
            """]
        coreG.materials = [cm]
        let core = SCNNode(geometry: coreG)
        parent.addChildNode(core)
        it.accentColor = NSColor(calibratedRed: 1, green: 0.55, blue: 0.3, alpha: 1)
        it.accentIntensity = { _ in 450 }
        it.animate = { t in
            gimbals[0].simdOrientation = simd_quatf(angle: Float(t * 0.6), axis: SIMD3(0, 1, 0))
            gimbals[1].simdOrientation = simd_quatf(angle: Float(t * 1.1), axis: SIMD3(1, 0, 0))
            gimbals[2].simdOrientation = simd_quatf(angle: Float(t * 1.7), axis: SIMD3(0, 0, 1))
            cm.emission.intensity = CGFloat(0.8 + 0.4 * sin(t * 3))
        }
        return it
    }

    // 5. soft blob: a sphere breathing through a vertex shader, iridescent skin
    static func blob() -> GalleryItem {
        let it = GalleryItem(name: "Soft blob", radius: 1.5)
        let s = SCNSphere(radius: 1.25)
        s.segmentCount = 128
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = NSColor(calibratedRed: 0.85, green: 0.3, blue: 0.75, alpha: 1)
        m.metalness.contents = 0.15
        m.roughness.contents = 0.25
        m.multiply.contents = NSColor(white: 0.8, alpha: 1)
        m.clearCoat.contents = 1
        m.clearCoatRoughness.contents = 0.03
        m.shaderModifiers = [
            .geometry: """
                float t = scn_frame.time;
                float3 p = _geometry.position.xyz;
                float3 n = _geometry.normal;
                float a = 3.1 * p.x + t * 1.3, b = 2.7 * p.y + t * 1.7 + 1.0, c = 3.3 * p.z + t * 1.1 + 2.0;
                float e = 4.2 * (p.x + p.y - p.z) + t * 2.3;
                float d = 0.5 * (sin(a) + sin(b) + sin(c)) + 0.35 * sin(e);
                float3 grad = float3(1.55 * cos(a), 1.35 * cos(b), 1.65 * cos(c)) + 1.47 * cos(e) * float3(1.0, 1.0, -1.0);
                float amp = 0.075;
                _geometry.position.xyz += n * d * amp;
                float3 gt = grad - dot(grad, n) * n;
                _geometry.normal = normalize(n - amp * gt);
                """,
            .surface: """
                float3 v = normalize(_surface.view);
                float f = 1.0 - abs(dot(normalize(_surface.normal), v));
                float3 irid = 0.5 + 0.5 * cos(6.2831 * (f * 1.1 + float3(0.0, 0.33, 0.67)));
                _surface.diffuse.rgb = mix(_surface.diffuse.rgb, irid, 0.25 + 0.65 * f);
                """]
        s.materials = [m]
        it.node.addChildNode(SCNNode(geometry: s))
        return it
    }

    // 6. low-poly twisted tower: faceted slabs, ceramic and one gold band
    static func tower() -> GalleryItem {
        let it = GalleryItem(name: "Twisted tower", radius: 1.7)
        let n = 15
        let ceramic = StageArt.pbr(NSColor(calibratedRed: 0.93, green: 0.91, blue: 0.88, alpha: 1), rough: 0.55)
        let coral = StageArt.pbr(NSColor(calibratedRed: 1.0, green: 0.45, blue: 0.38, alpha: 1), rough: 0.5)
        let gold = StageArt.pbr(NSColor(calibratedRed: 1.0, green: 0.8, blue: 0.45, alpha: 1), metal: 1, rough: 0.2)
        var slabs: [SCNNode] = []
        for i in 0..<n {
            let k = Float(i) / Float(n - 1)
            let w = CGFloat(1.5 - 0.75 * k)
            let b = SCNBox(width: w, height: 0.17, length: w * 0.62, chamferRadius: 0.025)
            b.materials = [i == 9 ? gold : (i % 4 == 2 ? coral : ceramic)]
            let s = SCNNode(geometry: b)
            s.simdPosition = SIMD3(0, -1.45 + Float(i) * 0.205, 0)
            it.node.addChildNode(s)
            slabs.append(s)
        }
        it.animate = { t in
            let twist = 0.1 + 0.04 * sin(t * 0.6)
            for (i, s) in slabs.enumerated() {
                s.simdOrientation = simd_quatf(angle: Float(Double(i) * twist), axis: SIMD3(0, 1, 0))
            }
        }
        return it
    }

    // 7. three-half-twist ribbon in polished titanium with an inner glow
    static func mobius() -> GalleryItem {
        let it = GalleryItem(name: "Twisted ribbon", radius: 1.6)
        let segs = 260, across = 12
        var vs: [SIMD3<Float>] = [], ns: [SIMD3<Float>] = [], uvs: [CGPoint] = [], idx: [Int32] = []
        func point(_ u: Float, _ v: Float) -> SIMD3<Float> {
            let r: Float = 1.25
            let h = v * 0.48
            return SIMD3((r + h * cos(u * 1.5)) * cos(u), h * sin(u * 1.5) * 1.2, (r + h * cos(u * 1.5)) * sin(u))
        }
        // three half twists: the band closes on itself after one turn (one-sided, drawn double-sided)
        for i in 0...segs {
            let u = Float(i) / Float(segs) * 2 * .pi
            for j in 0...across {
                let v = Float(j) / Float(across) * 2 - 1
                let p = point(u, v)
                let du = point(u + 1e-3, v) - point(u - 1e-3, v), dv = point(u, v + 1e-3) - point(u, v - 1e-3)
                vs.append(p)
                ns.append(simd_normalize(simd_cross(du, dv)))
                uvs.append(CGPoint(x: Double(i) / Double(segs) * 2, y: Double(j) / Double(across)))
            }
        }
        let row = Int32(across + 1)
        for i in 0..<Int32(segs) {
            for j in 0..<Int32(across) {
                let a = i * row + j, b = a + row
                idx += [a, b, a + 1, a + 1, b, b + 1]
            }
        }
        let g = Procedural.mesh(vs, ns, uvs, idx)
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = Procedural.anodised()
        m.diffuse.wrapS = .repeat
        m.diffuse.contentsTransform = SCNMatrix4MakeScale(1, 1, 1)
        m.metalness.contents = 1
        m.roughness.contents = 0.16
        m.isDoubleSided = true
        g.materials = [m]
        let node = SCNNode(geometry: g)
        it.node.addChildNode(node)
        it.animate = { t in
            node.simdOrientation = simd_quatf(angle: Float(t * 0.3), axis: simd_normalize(SIMD3(0.2, 1, 0.1)))
        }
        return it
    }
}

extension Procedural {
    static let roughnessStreaks: CGImage = StageArt.brushed()
}
