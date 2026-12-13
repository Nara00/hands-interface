import ACWire
import AppKit
import SceneKit
import simd

// A hand you can see in the room: a translucent "glass" hand at the hand's position and its hand-shaped shadow
// straight down on the floor. The layout of the 21 landmarks comes from the image (lateral only); the whole hand
// sits at ONE height, the hand's estimated height: there is no per-finger depth, and none is invented.

enum HandLayout {
    /// Bones drawn as capsules (and as shadow strips).
    static let bones: [(Int, Int)] = [
        (0, 1), (1, 2), (2, 3), (3, 4),            // thumb
        (5, 6), (6, 7), (7, 8),                    // index
        (9, 10), (10, 11), (11, 12),               // middle
        (13, 14), (14, 15), (15, 16),              // ring
        (17, 18), (18, 19), (19, 20),              // pinky
    ]   // the palm is one glass lens (cheaper than outline tubes: fewer overlapping additive layers)
    static let palm = [0, 5, 9, 13, 17]

    /// Landmark offsets from the palm centre in desk metres (x right, z towards the user; y = 0), at height
    /// `height` above the camera, for the oriented image. Nil without landmarks. Writes into `out` (21 entries).
    static func offsets(_ hand: WireHand, imageSize: CGSize, mapping: ImageMapping, height: Double, into out: inout [SIMD3<Double>]) -> Bool {
        let w = max(Double(imageSize.width), 1), h = max(Double(imageSize.height), 1)
        let fpw = SpatialEstimator.focalPerWidth
        var ax = 0.0, ay = 0.0
        for i in palm { ax += Double(hand.landmarks[3 * i]); ay += Double(hand.landmarks[3 * i + 1]) }
        ax /= Double(palm.count); ay /= Double(palm.count)
        guard ax.isFinite, ay.isFinite, height > 0.01 else { return false }
        if out.count != 21 { out = Array(repeating: .zero, count: 21) }
        for i in 0..<21 {
            // camera frame (x along the image, y down the image, z away), metres at the hand's height
            let dx = (Double(hand.landmarks[3 * i]) - ax) / fpw * height
            let dy = (Double(hand.landmarks[3 * i + 1]) - ay) * (h / w) / fpw * height
            out[i] = SpatialEstimator.user(SIMD3(dx, dy, 0), mapping)
        }
        return true
    }

    /// Soft strip: opaque core along the middle, soft sides and rounded soft ends (alpha only).
    static let softStrip: CGImage = {
        let w = 64, h = 128
        var px = [UInt8](repeating: 0, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let u = (Double(x) + 0.5) / Double(w) * 2 - 1          // -1...1 across
                let v = (Double(y) + 0.5) / Double(h) * 2 - 1          // -1...1 along
                // distance to a segment along v, in units of the half width
                let along = max(abs(v) * 2 - 1, 0)                     // ends occupy the outer quarters
                let d = (u * u + along * along).squareRoot()
                let a = max(0, min(1, (1 - d) / 0.55))
                let s = a * a * (3 - 2 * a)
                let o = (y * w + x) * 4
                let b = UInt8(s * 255)
                px[o] = b; px[o + 1] = b; px[o + 2] = b; px[o + 3] = b
            }
        }
        let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: StageArt.sRGB,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        return ctx.makeImage()!
    }()
}

/// One hand: glass capsules and its floor shadow. Built once; `update` only moves nodes and sets a few numbers.
final class HandVisual {
    // Tuning knobs (guessed).
    /// Finger radius in metres (a real finger is about 9 mm).
    static var fingerRadius = 0.011
    /// Shadow: extra softness (scene units) per scene unit of height, and darkness falloff with height.
    static var shadowSoftPerUnit: Float = 0.06
    static var shadowAlpha: Float = 0.36
    static var shadowFade: Float = 0.22

    private let glassRoot = SCNNode()
    private let shadowRoot = SCNNode()
    private var boneNodes: [SCNNode] = []
    private var jointNodes: [SCNNode] = []
    private var shadowBones: [SCNNode] = []
    private let palmShadow = SCNNode()
    private let palmGlass = SCNNode()
    private let glass: SCNMaterial
    private let tips: SCNMaterial
    private let shadowMat: SCNMaterial
    private let palmShadowMat: SCNMaterial
    private let floorY: Float

    private var offsets: [SIMD3<Double>] = Array(repeating: .zero, count: 21)
    private var smoothed: [SIMD3<Float>] = Array(repeating: .zero, count: 21)
    private var hasShape = false
    private var opacity: Float = 0
    /// Where the hand was last seen (scene): a lost hand fades out there, it does not move.
    private var lastAnchor = SIMD3<Float>(repeating: 0)
    /// Scene positions of the 21 landmarks (valid while `isShown`).
    private(set) var points: [SIMD3<Float>] = Array(repeating: .zero, count: 21)
    private(set) var isShown = false
    /// Thumb-tip / index-tip midpoint relative to the anchor (scene units, horizontal).
    private(set) var pinchOffset = SIMD3<Float>(repeating: 0)
    /// For tests: the palm shadow's centre and radius (scene units).
    private(set) var shadowCentre = SIMD3<Float>(repeating: 0)
    private(set) var shadowRadius: Float = 0

    init(colour: NSColor, floorY: Float, parent: SCNNode) {
        self.floorY = floorY
        glass = SCNMaterial()
        glass.lightingModel = .constant
        glass.diffuse.contents = NSColor.black
        glass.emission.contents = colour
        glass.blendMode = .add
        glass.writesToDepthBuffer = false
        glass.readsFromDepthBuffer = true
        // glass: the rim glows, the face-on middle is nearly clear
        glass.shaderModifiers = [.fragment: """
            float3 n = normalize(_surface.normal);
            float3 v = normalize(_surface.view);
            float rim = pow(1.0 - abs(dot(n, v)), 1.7);
            _output.color.rgb *= (0.10 + 0.9 * rim);
            """]
        tips = glass.copy() as! SCNMaterial
        tips.emission.contents = NSColor(calibratedRed: 0.55, green: 1, blue: 0.65, alpha: 1)
        tips.emission.intensity = 0.001   // never exactly 0 (another shader)

        // an open tube (no end caps: caps would show as rings along a glass finger), radius 1, height 1, along y
        var vs: [SIMD3<Float>] = [], ns: [SIMD3<Float>] = [], idx: [Int32] = []
        let seg = 14
        for j in 0...seg {
            let a = Float(j) / Float(seg) * 2 * .pi
            let n = SIMD3<Float>(cos(a), 0, sin(a))
            vs += [n + SIMD3(0, -0.5, 0), n + SIMD3(0, 0.5, 0)]; ns += [n, n]
        }
        for j in 0..<Int32(seg) { let a = j * 2; idx += [a, a + 1, a + 2, a + 2, a + 1, a + 3] }
        let cyl = Procedural.mesh(vs, ns, nil, idx)
        cyl.materials = [glass]
        let sph = SCNSphere(radius: 1)
        sph.segmentCount = 12
        sph.materials = [glass]
        let tipSph = SCNSphere(radius: 1)
        tipSph.segmentCount = 12
        tipSph.materials = [tips]
        for _ in HandLayout.bones {
            let n = SCNNode(geometry: cyl)
            n.castsShadow = false
            n.renderingOrder = 90
            glassRoot.addChildNode(n)
            boneNodes.append(n)
        }
        for i in 0..<21 {
            let n = SCNNode(geometry: i == 4 || i == 8 ? tipSph : sph)
            n.castsShadow = false
            n.renderingOrder = 91
            glassRoot.addChildNode(n)
            jointNodes.append(n)
        }
        let palmG = SCNSphere(radius: 1)
        palmG.segmentCount = 24
        palmG.materials = [glass]
        palmGlass.geometry = palmG
        palmGlass.castsShadow = false
        palmGlass.renderingOrder = 89
        glassRoot.addChildNode(palmGlass)
        glassRoot.castsShadow = false
        parent.addChildNode(glassRoot)

        shadowMat = SCNMaterial()
        shadowMat.lightingModel = .constant
        shadowMat.diffuse.contents = NSColor.black
        shadowMat.transparent.contents = HandLayout.softStrip
        shadowMat.transparencyMode = .aOne
        shadowMat.writesToDepthBuffer = false
        palmShadowMat = shadowMat.copy() as! SCNMaterial
        palmShadowMat.transparent.contents = StageArt.softDisc
        let plane = SCNPlane(width: 1, height: 1)
        plane.materials = [shadowMat]
        let palmPlane = SCNPlane(width: 1, height: 1)
        palmPlane.materials = [palmShadowMat]
        for _ in 0..<16 {   // fingers and thumb (the palm outline is covered by the palm shadow)
            let n = SCNNode(geometry: plane)
            n.castsShadow = false
            n.renderingOrder = 49
            shadowRoot.addChildNode(n)
            shadowBones.append(n)
        }
        palmShadow.geometry = palmPlane
        palmShadow.castsShadow = false
        palmShadow.renderingOrder = 48
        shadowRoot.addChildNode(palmShadow)
        parent.addChildNode(shadowRoot)
        setVisible(false)
    }

    private func setVisible(_ v: Bool) { glassRoot.isHidden = !v; shadowRoot.isHidden = !v; isShown = v }

    /// - Parameters:
    ///   - anchor: the hand's position in the scene (palm centre), already filtered; nil when the hand is gone
    ///     (it fades out where it was last seen, with its last shape).
    ///   - height: the hand's height above the camera in metres (the one depth of the whole hand).
    ///   - scale: scene units per metre for the hand's own shape (uniform: a hand must not be stretched).
    func update(pointer p: Pointer?, anchor given: SIMD3<Float>?, height: Double, scale: Float, imageSize: CGSize, mapping: ImageMapping,
                pinch: Float, dt: Float) {
        if let given { lastAnchor = given }
        let anchor = lastAnchor
        var have = false
        if let p, let hand = p.hand {
            have = HandLayout.offsets(hand, imageSize: imageSize, mapping: mapping, height: height, into: &offsets)
        }
        opacity += ((have ? 1 : 0) - opacity) * (1 - exp(-dt * (have ? 12 : 6)))
        if !have && opacity < 0.02 { setVisible(false); hasShape = false; return }
        setVisible(true)
        if have {
            // light smoothing of the shape (the landmarks shimmer); the anchor is already filtered
            let k = hasShape ? 1 - exp(-dt * 28) : 1
            for i in 0..<21 { smoothed[i] += (SIMD3<Float>(offsets[i]) * scale - smoothed[i]) * k }
            hasShape = true
        }
        for i in 0..<21 { points[i] = anchor + smoothed[i] }
        pinchOffset = (smoothed[4] + smoothed[8]) / 2

        let r = Float(Self.fingerRadius) * scale
        for (k, (a, b)) in HandLayout.bones.enumerated() {
            let pa = points[a], pb = points[b]
            var d = pb - pa
            let len = simd_length(d)
            let n = boneNodes[k]
            if len < 1e-5 { n.isHidden = true; continue }
            n.isHidden = false
            d /= len
            n.simdPosition = (pa + pb) / 2
            n.simdOrientation = simd_quatf(from: SIMD3(0, 1, 0), to: d)
            // bones overlap a little at the joints so a finger reads as one piece, not as beads
            n.simdScale = SIMD3(r, len + r * 0.8, r)
        }
        // spheres only at the fingertips (the thumb and index tips light up as the pinch closes)
        for i in 0..<21 {
            let tip = i == 4 || i == 8 || i == 12 || i == 16 || i == 20
            jointNodes[i].isHidden = !tip
            jointNodes[i].simdPosition = points[i]
            jointNodes[i].simdScale = SIMD3(repeating: r * (i == 4 || i == 8 ? 1.2 : 1.0))
        }
        // the palm: a flattened glass lens over the knuckles and the wrist
        do {
            var c = SIMD3<Float>(repeating: 0)
            for i in HandLayout.palm { c += points[i] }
            c /= Float(HandLayout.palm.count)
            let across = simd_length(points[5] - points[17]), along = simd_length(points[9] - points[0])
            let fwd = simd_normalize(points[9] - points[0] + SIMD3(0, 0, 1e-6))
            let yaw = atan2(fwd.x, fwd.z)
            palmGlass.simdPosition = c
            palmGlass.simdOrientation = simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0))
            palmGlass.simdScale = SIMD3(across * 0.62, r * 1.3, along * 0.55)
        }
        glass.emission.intensity = CGFloat(max(opacity * (0.9 + 0.5 * pinch), 0.001))
        tips.emission.intensity = CGFloat(max(opacity * (0.6 + 2.4 * pinch * pinch), 0.001))

        // the shadow: straight down, wider and lighter as the hand rises
        let h = max(anchor.y - floorY, 0)
        let soft = Self.shadowSoftPerUnit * h * scale / 12
        let fy = floorY + 0.003
        for k in 0..<16 {
            let (a, b) = HandLayout.bones[k]
            let pa = SIMD3(points[a].x, fy, points[a].z), pb = SIMD3(points[b].x, fy, points[b].z)
            let d = pb - pa
            let len = simd_length(d)
            let n = shadowBones[k]
            n.simdPosition = (pa + pb) / 2
            let yaw = atan2(-d.x, -d.z)
            n.simdOrientation = simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: -.pi / 2, axis: SIMD3(1, 0, 0))
            // the strip's core is ~45% of its width and its soft ends take a quarter of its length at each end
            let width = 2 * r / 0.45 + 2 * soft
            n.simdScale = SIMD3(width, len * 2 + width * 0.5, 1)
        }
        var c = SIMD3<Float>(repeating: 0)
        for i in HandLayout.palm { c += points[i] }
        c /= Float(HandLayout.palm.count)
        let across = simd_length(SIMD2(points[5].x - points[17].x, points[5].z - points[17].z))
        let along = simd_length(SIMD2(points[9].x - points[0].x, points[9].z - points[0].z))
        let pd = SIMD2(points[9].x - points[0].x, points[9].z - points[0].z)
        palmShadow.simdPosition = SIMD3(c.x, fy - 0.001, c.z)
        palmShadow.simdOrientation = simd_quatf(angle: atan2(-pd.x, -pd.y), axis: SIMD3(0, 1, 0)) * simd_quatf(angle: -.pi / 2, axis: SIMD3(1, 0, 0))
        palmShadow.simdScale = SIMD3(across * 1.5 + 2 * soft, along * 1.4 + 2 * soft, 1)
        shadowCentre = SIMD3(c.x, fy, c.z)
        shadowRadius = (across * 1.5 + 2 * soft) / 2
        let alpha = opacity * Self.shadowAlpha / (1 + Self.shadowFade * h)
        shadowMat.transparency = CGFloat(max(alpha, 0.001))
        palmShadowMat.transparency = CGFloat(max(alpha, 0.001))
    }

    func hide() { opacity = 0; hasShape = false; setVisible(false) }

    /// A different hand takes this visual: nothing of the previous hand's shape or fade is kept.
    func reassign() { hide() }

    /// Drawn tiny at `p` (warm-up of its pipelines), or hidden again.
    func warm(at p: SIMD3<Float>, done: Bool) {
        if done { hide(); return }
        setVisible(true)
        for n in boneNodes + jointNodes + shadowBones + [palmShadow, palmGlass] {
            n.isHidden = false; n.simdPosition = p; n.simdScale = SIMD3(repeating: 0.002)
        }
        glass.emission.intensity = 0.5; tips.emission.intensity = 0.5
        shadowMat.transparency = 0.3; palmShadowMat.transparency = 0.3
    }
}

/// Hand visuals assigned to pointer ids, like `CursorPool`.
final class HandVisualPool {
    private var visuals: [HandVisual] = []
    private var owner: [Int?]
    /// Cost of the last `update` call (seconds), its running mean and maximum (for the report).
    private(set) var lastCost = 0.0, meanCost = 0.0, maxCost = 0.0
    private var samples = 0

    init(floorY: Float, parent: SCNNode) {
        let colours = [NSColor(calibratedRed: 0.45, green: 0.85, blue: 1, alpha: 1), NSColor(calibratedRed: 1, green: 0.7, blue: 0.45, alpha: 1)]
        for i in 0..<4 { visuals.append(HandVisual(colour: colours[i % 2], floorY: floorY, parent: parent)) }
        owner = Array(repeating: nil, count: visuals.count)
    }

    func visual(for p: Pointer) -> HandVisual? {
        if let i = owner.firstIndex(of: p.id) { return visuals[i] }
        // a free visual, preferably one that has finished fading out a hand that left
        let preferred = p.isRight ? [0, 2, 1, 3] : [1, 3, 0, 2]
        guard let i = preferred.first(where: { owner[$0] == nil && !visuals[$0].isShown }) ?? preferred.first(where: { owner[$0] == nil })
        else { return nil }
        owner[i] = p.id
        visuals[i].reassign()
        return visuals[i]
    }

    /// One call per frame: every live pointer's hand, then fades the rest. `anchor` maps a pointer to its scene
    /// anchor, height (metres) and pinch (0...1), or nil to skip it.
    func update(_ input: InputFrame, mapping: ImageMapping, scale: Float, dt: Float,
                anchor: (Pointer) -> (SIMD3<Float>, Double, Float)?) {
        let t0 = CACurrentMediaTime()
        var used = Set<Int>()
        for p in input.pointers where !p.isMouse {
            guard let a = anchor(p), let v = visual(for: p), let i = owner.firstIndex(of: p.id) else { continue }
            used.insert(i)
            v.update(pointer: p, anchor: a.0, height: a.1, scale: scale, imageSize: input.imageSize, mapping: mapping, pinch: a.2, dt: dt)
        }
        for i in owner.indices where !used.contains(i) {
            owner[i] = nil
            visuals[i].update(pointer: nil, anchor: nil, height: 0, scale: scale, imageSize: input.imageSize, mapping: mapping, pinch: 0, dt: dt)
        }
        lastCost = CACurrentMediaTime() - t0
        samples += 1
        meanCost += (lastCost - meanCost) / Double(samples)
        if samples > 30 { maxCost = max(maxCost, lastCost) }
    }

    /// The visual showing this pointer's hand, if any.
    func shown(for id: Int) -> HandVisual? {
        guard let i = owner.firstIndex(of: id), visuals[i].isShown else { return nil }
        return visuals[i]
    }

    func hideAll() { for v in visuals { v.hide() }; owner = owner.map { _ in nil } }

    func warm(at p: SIMD3<Float>, done: Bool) {
        for (i, v) in visuals.enumerated() where owner[i] == nil { v.warm(at: p, done: done) }
    }
}
