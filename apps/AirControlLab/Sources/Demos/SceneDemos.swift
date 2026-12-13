import ACWire
import AppKit
import CoreGraphics
import Foundation
import SceneKit
import simd

// MARK: - 3D object gallery

/// A gallery of procedural objects in a studio. Pinch (anywhere) grabs the object: it follows the hand's
/// displacement on all three axes through a critically damped spring, and turning the hand turns it. Two pinching
/// hands scale, roll and pan it. Let go and it keeps drifting and spinning, slows down, and is eased back into view
/// if it left the comfortable box. Next / previous switch objects (menu, toolbar, arrow keys).
@MainActor final class ObjectDemo {
    // Tuning knobs (guessed; see the report).
    /// Spring response of the held object (rad/s): higher follows tighter, lower hides more tremor.
    static var followOmega: Float = 15
    /// Object turn per radian of hand heading.
    static var headingGain: Double = 1.4
    /// Damping of the free drift and spin after a release (1/s).
    static var driftDamping: Float = 1.3
    static var spinDamping: Float = 0.9
    /// Fastest drift a release can give (scene units/s).
    static var maxDrift: Float = 16

    let stage = Stage(floorY: -2.25)
    /// The surface the scene is drawn through (projection, hit tests), set by the view. The demo logic works in
    /// scene space and does not need it; it is here for screen-space effects.
    weak var view: SceneCanvas?
    /// The image-to-screen mapping of the active source (set by the view): orients the hand's landmarks.
    var imageMapping = ImageMapping()
    /// Scene units per metre for the drawn hand's own shape (uniform), as a fraction of the lateral gain.
    static var handSizeFactor: Float = 0.75
    static let cycleSeconds = ProcessInfo.processInfo.environment["AIRCONTROL_GALLERY_CYCLE"].flatMap(Double.init)
    var scene: SCNScene { stage.scene }
    var camera: SCNNode { stage.cameraNode }
    let mapping = StageMapping.objects

    let items: [GalleryItem]
    private let holder = SCNNode()     // position, scale
    private let leanNode = SCNNode()   // lean into the motion while held
    private let spinner = SCNNode()    // orientation
    private let accent = SCNLight()
    private let accentNode = SCNNode()
    private let cursors: CursorPool
    let hands: HandVisualPool
    private var filters = HandFilters()

    private(set) var index = 0
    private var outgoing: Int?
    private var transition: Double = 1
    private(set) var autoRotate = true

    private struct Grab { var key: Int; var hand0: SIMD3<Double>; var obj0: SIMD3<Float>; var heading0: Double; var orient0: simd_quatf }
    private var grab: Grab?
    /// The object's whole state at one moment, so a pinch taken back as a fist can be undone.
    private struct Pose {
        var position: SIMD3<Float>, velocity: SIMD3<Float>, drift: SIMD3<Float>, homing: Bool
        var orientation: simd_quatf, angularVelocity: SIMD3<Float>, scale: Float
    }
    /// Live pinches on the object, by `Pointer.pinchKey`, in the order they began: the first two hold it, a
    /// third waits for a place. `origin`: the object's pose when that pinch took it (nil while it waits).
    private var holders: [(key: Int, origin: Pose?)] = []
    private var spring = Spring3(.zero, omega: 15)
    private var target = SIMD3<Float>(repeating: 0)
    private var drift = SIMD3<Float>(repeating: 0)
    private var homing = false
    private var orientation = simd_quatf(angle: 0.35, axis: simd_normalize(SIMD3<Float>(1, 0.2, 0)))
    private var angularVelocity = SIMD3<Float>(0, 0.3, 0)
    private var scale: Float = 1
    private var shownScale: Float = 1
    private var lean = SIMD3<Float>(repeating: 0)
    private var pop: Float = 0
    private var anticipation: Float = 0
    private var lastTwo: TwoPointerGesture?
    private var idle = 0.0
    private var time = 0.0

    // self-test counters
    private(set) var totalRotationDeg = 0.0
    private(set) var minScale: Float = 1, maxScale: Float = 1
    private(set) var twoHandFrames = 0
    private(set) var grabCount = 0
    private(set) var maxTravel: Float = 0
    private var spaceMin = SIMD3<Double>(repeating: 9), spaceMax = SIMD3<Double>(repeating: -9)
    private var spaceSamples: [SIMD3<Double>] = []

    init() {
        items = Gallery.build()
        let s = stage
        s.cameraNode.position = SCNVector3(0, 0.75, 8.6)
        s.cameraNode.look(at: SCNVector3(0, -0.15, 0))
        s.placeKey(at: SIMD3(-3.5, 8, 5), lookAt: SIMD3(0, -0.6, 0))
        s.key.spotOuterAngle = 62
        s.key.spotInnerAngle = 18
        s.key.intensity = 1050
        s.rimNode.simdPosition = SIMD3(4.5, 3, -4)
        s.rim.intensity = 500
        if let cam = s.cameraNode.camera {
            cam.bloomThreshold = 1.5
            cam.bloomIntensity = 0.35
            cam.wantsDepthOfField = false   // GPU budget: the backdrop is soft enough without it
            cam.focusDistance = 8.6
            cam.fStop = 3.2
            cam.apertureBladeCount = 7
            cam.focalBlurSampleCount = 8
        }
        Studio.addCyclorama(to: s.scene.rootNode, floorY: s.floorY)
        // a second, warm rim from the other side: separates dark objects from the backdrop
        let warm = SCNLight()
        warm.type = .omni
        warm.intensity = 260
        warm.color = NSColor(calibratedRed: 1, green: 0.62, blue: 0.4, alpha: 1)
        let wn = SCNNode(); wn.light = warm; wn.simdPosition = SIMD3(-5, 1.5, -3)
        s.scene.rootNode.addChildNode(wn)

        holder.addChildNode(leanNode)
        leanNode.addChildNode(spinner)
        accent.type = .omni
        accent.intensity = 1
        accent.attenuationStartDistance = 0.4
        accent.attenuationEndDistance = 5
        accentNode.light = accent
        spinner.addChildNode(accentNode)
        for (i, it) in items.enumerated() {
            spinner.addChildNode(it.node)
            it.node.isHidden = i != index
        }
        s.scene.rootNode.addChildNode(holder)
        cursors = CursorPool(floorY: s.floorY, size: 0.28, parent: s.scene.rootNode)
        hands = HandVisualPool(floorY: s.floorY, parent: s.scene.rootNode)
        // automation: start on a given object (for snapshots of each)
        if let v = ProcessInfo.processInfo.environment["AIRCONTROL_GALLERY_INDEX"], let i = Int(v), items.indices.contains(i) {
            items[index].node.isHidden = true
            index = i
            items[i].node.isHidden = false
        }
        apply()
    }

    var currentName: String { items[index].name }

    // MARK: actions

    static let nextItem = MenuItem(id: "object.next", title: "Next object", symbol: "chevron.right")
    static let previousItem = MenuItem(id: "object.previous", title: "Previous object", symbol: "chevron.left")
    static let autoRotateItem = MenuItem(id: "object.autorotate", title: "Auto-rotate", symbol: "rotate.3d")

    var menuItems: [MenuItem] { [Self.previousItem, Self.nextItem, Self.autoRotateItem] }

    func perform(_ item: MenuItem) {
        switch item.id {
        case Self.nextItem.id: show(index + 1)
        case Self.previousItem.id: show(index - 1)
        case Self.autoRotateItem.id: autoRotate.toggle()
        default: break
        }
    }

    func show(_ i: Int) {
        let n = items.count
        let j = ((i % n) + n) % n
        guard j != index else { return }
        if let o = outgoing { items[o].node.isHidden = true }
        outgoing = index
        index = j
        transition = 0
        items[j].node.isHidden = false
        items[j].node.simdScale = SIMD3(repeating: 0.001)
        homing = true
        SoundEngine.shared.play(.select)
    }

    /// Everything that is hidden at start (the other gallery objects, the hands, the cursors) in view and tiny,
    /// or hidden again: what `Stage.warmUp` draws once at launch so that nothing is built when it first appears.
    func setWarm(_ on: Bool) {
        for (i, it) in items.enumerated() where i != index && i != outgoing {
            it.node.isHidden = !on
            it.node.simdScale = SIMD3(repeating: on ? 0.004 : 1)
            if on { it.animate(time) }
        }
        let at = holder.simdPosition
        hands.warm(at: at, done: !on)
        cursors.warm(at: at, done: !on)
    }

    /// Every hold is dropped as a cancelled end with no release velocity (the object stays where it is, still);
    /// a pinch still held afterwards takes nothing until it begins again.
    func cancelInteraction() {
        grab = nil; lastTwo = nil
        holders = []
        drift = .zero
        spring.velocity = .zero
        filters.removeAll()
        cursors.hideAll()
        hands.hideAll()
    }

    func reset() {
        grab = nil; lastTwo = nil
        holders = []
        drift = .zero
        homing = true
        scale = 1
        orientation = simd_quatf(angle: 0.35, axis: simd_normalize(SIMD3<Float>(1, 0.2, 0)))
        angularVelocity = SIMD3(0, 0.3, 0)
        autoRotate = true
        idle = 0
    }

    // MARK: step

    func step(_ input: InputFrame, dt: Double, size: CGSize) {
        let fdt = Float(min(max(dt, 1e-4), 0.05))
        time += dt
        // automation: AIRCONTROL_GALLERY_CYCLE=<seconds> shows the next object every so often (hitch checks)
        if let c = Self.cycleSeconds, c > 0, Int((time - dt) / c) != Int(time / c) { show(index + 1) }
        filters.update(input, dt: dt)
        for p in input.pointers where !p.isMouse {
            spaceMin = simd_min(spaceMin, p.space); spaceMax = simd_max(spaceMax, p.space)
            if spaceSamples.count < 30000 { spaceSamples.append(p.space) }
        }
        // Pinches in delivery order (reading pointers by id gives the events in the order they happened): each
        // pointer's end first, then its begin. A pinch that ends and one that begins on the same frame: the
        // object leaves the first and belongs to the second. Keyed by `pinchKey`, never by hand id.
        let ordered = input.pointers.sorted { $0.id < $1.id }
        // a holding pinch whose pointer is gone without an end (the tracker always delivers one; kept as a
        // guard): a cancelled end with no release velocity
        for h in holders where !ordered.contains(where: { $0.pinchKey == h.key }) { endHold(h.key, nil) }
        for p in ordered {
            let key = p.pinchKey
            if holders.contains(where: { $0.key == key }) {
                if p.ended || !p.isPinching { endHold(key, p) }
            } else if p.began && p.isPinching && !p.ended {
                holders.append((key, nil))
            }
            // the first two pinches hold the object; each remembers the pose it took it in
            for i in holders.indices.prefix(2) where holders[i].origin == nil {
                holders[i].origin = currentPose()
                grabCount += 1; pop = 1; SoundEngine.shared.play(.grab)
            }
        }
        let holding = holders.prefix(2).compactMap { h in ordered.first { $0.pinchKey == h.key } }
        var held = false
        if holding.count >= 2, let g = TwoPointerGesture(holding[0], holding[1], size: size) {
            // two hands: scale (distance), roll (angle), pan (midpoint)
            grab = nil
            held = true
            let unitsPerPx = Float(2 * 8.6 * tan(20 * Double.pi / 180)) / Float(max(size.height, 1))
            if let l = lastTwo, l.a == g.a, l.b == g.b {
                let ds = Float(g.distance / max(l.distance, 1))
                scale = min(max(scale * ds, 0.35), 2.2)
                let roll = Float(angleDelta(g.angle, l.angle))
                orientation = simd_quatf(angle: -roll, axis: SIMD3(0, 0, 1)) * orientation
                totalRotationDeg += Double(abs(roll)) * 180 / .pi
                target.x += Float(g.midpoint.x - l.midpoint.x) * unitsPerPx
                target.y -= Float(g.midpoint.y - l.midpoint.y) * unitsPerPx
                target = Self.clampReach(target)
                angularVelocity += (SIMD3(0, 0, -roll / fdt) - angularVelocity) * min(1, fdt * 12)
            } else {
                target = spring.position
            }
            lastTwo = g
            twoHandFrames += 1
            idle = 0
        } else {
            lastTwo = nil
            if let p = holding.first, let f = filters[p.id] {
                held = true
                if grab?.key != p.pinchKey {
                    grab = Grab(key: p.pinchKey, hand0: f.space, obj0: spring.position, heading0: f.heading, orient0: orientation)
                    homing = false
                    drift = .zero
                }
                let g = grab!
                target = Self.clampReach(g.obj0 + mapping.sceneDelta(f.space - g.hand0))
                maxTravel = max(maxTravel, simd_length(spring.position - g.obj0))
                let turn = Float(-(f.heading - g.heading0) * Self.headingGain)
                let next = simd_quatf(angle: turn, axis: SIMD3(0, 1, 0)) * g.orient0
                let delta = next * orientation.inverse
                let w = delta.angle > 1e-5 ? delta.axis * (delta.angle > .pi ? delta.angle - 2 * .pi : delta.angle) / fdt : .zero
                angularVelocity += (w - angularVelocity) * min(1, fdt * 12)
                totalRotationDeg += Double(abs(delta.angle > .pi ? 2 * .pi - delta.angle : delta.angle)) * 180 / .pi
                orientation = next
                idle = 0
            }
        }

        // motion
        if held {
            spring.omega = Self.followOmega
            spring.step(to: target, dt: fdt)
        } else if homing {
            spring.omega = 4.5
            spring.step(to: .zero, dt: fdt)
            target = spring.position
            if simd_length(spring.position) < 0.01 && simd_length(spring.velocity) < 0.05 { homing = false }
        } else {
            // free drift with damping, eased back into the comfortable box
            var p = spring.position
            drift *= exp(-Self.driftDamping * fdt)
            let lo = SIMD3<Float>(-2.6, -1.0, -5), hi = SIMD3<Float>(2.6, 1.7, 2.4)
            for i in 0..<3 {
                let out = p[i] < lo[i] ? p[i] - lo[i] : (p[i] > hi[i] ? p[i] - hi[i] : 0)
                if out != 0 { drift[i] += (-9 * out - 5 * drift[i]) * fdt }
            }
            p += drift * fdt
            spring.position = p
            spring.velocity = drift
            target = p
        }

        // rotation: inertia, then a slow idle spin
        // (only when free: while held, one or two hands set the orientation directly and angularVelocity is just
        // the estimate kept for the release, so the rotation is applied once)
        if !held {
            let spin = simd_length(angularVelocity)
            if spin > 1e-4 {
                orientation = simd_quatf(angle: spin * fdt, axis: angularVelocity / spin) * orientation
                totalRotationDeg += Double(spin * fdt) * 180 / .pi
            }
            idle += dt
            angularVelocity *= exp(-Self.spinDamping * fdt)
            if idle > 2.0, autoRotate {
                angularVelocity += (SIMD3<Float>(0, 0.3, 0) - angularVelocity) * min(1, fdt * 0.6)
            }
        }
        orientation = simd_normalize(orientation)

        // micro-interactions: lean into motion, anticipation while the fingers close, a pop on grab
        let v = held ? spring.velocity : SIMD3<Float>(repeating: 0)
        lean += (v - lean) * min(1, fdt * 8)
        let firstPinch = input.pointers.first.flatMap { filters[$0.id]?.pinch } ?? 0
        anticipation += (Float(held ? 0 : firstPinch) - anticipation) * min(1, fdt * 14)
        pop = max(0, pop - fdt * 4)
        shownScale += (scale - shownScale) * min(1, fdt * 10)

        // switching objects: the old one shrinks away, the new one springs in
        if outgoing != nil || transition < 1 {
            transition = min(1, transition + dt / 0.6)
            if let o = outgoing {
                let k = Float(min(1, transition * 2.2))
                items[o].node.simdScale = SIMD3(repeating: max(1 - k * k, 0.001))
                if k >= 1 { items[o].node.isHidden = true; outgoing = nil }
            }
            let t = Float(max(0, transition - 0.15) / 0.85)
            let back: Float = 1.7
            let e = 1 + (back + 1) * pow(t - 1, 3) + back * pow(t - 1, 2)   // easeOutBack
            items[index].node.simdScale = SIMD3(repeating: max(e, 0.001))
        }
        items[index].animate(time)
        if let o = outgoing { items[o].animate(time) }
        let it = items[index]
        let grow = Float(min(1, max(0, transition)))
        accent.intensity = it.accentColor == nil ? 1 : max(it.accentIntensity(time) * CGFloat(grow), 1)
        if let c = it.accentColor, accent.color as? NSColor != c { accent.color = c }
        accentNode.simdPosition = it.accentPosition

        minScale = min(minScale, scale); maxScale = max(maxScale, scale)
        apply()

        // the glass hands and their shadows
        let fl = filters
        hands.update(input, mapping: imageMapping, scale: mapping.gain.x * Self.handSizeFactor, dt: fdt) { [mapping] p in
            guard let f = fl[p.id] else { return nil }
            return (mapping.scene(f.space), f.space.y, Float(f.pinch))
        }
        // cursors: the ring at the pinch point (or the hand), wrapped around the object while it is held
        for p in input.pointers {
            guard let c = cursors.cursor(for: p), let f = filters[p.id] else { continue }
            let holdsIt = held && holding.contains { $0.id == p.id }
            let hv = hands.shown(for: p.id)
            c.handShown = hv != nil
            let at = holdsIt ? holder.simdPosition : mapping.scene(f.space) + (hv?.pinchOffset ?? .zero)
            c.update(present: true, at: at, pinch: Float(f.pinch), pinching: p.isPinching,
                     grabbing: holdsIt ? items[index].radius * shownScale : nil, hover: 1, dt: fdt)
        }
        cursors.retire(live: input.pointers, dt: fdt)
    }

    private func currentPose() -> Pose {
        Pose(position: spring.position, velocity: spring.velocity, drift: drift, homing: homing,
             orientation: orientation, angularVelocity: angularVelocity, scale: scale)
    }

    private func restore(_ o: Pose) {
        spring.position = o.position; spring.velocity = o.velocity; target = o.position
        drift = o.drift; homing = o.homing
        orientation = o.orientation; angularVelocity = o.angularVelocity; scale = o.scale
    }

    /// Ends the hold of pinch `key` (`p`: its pointer on the ending frame; nil when it vanished). A fist closing
    /// (`cancelledAsFist`) is taken back: the object returns to the pose this pinch took it in, as if never
    /// grabbed. Any other end, cancelled or not, when no other pinch still holds the object: it leaves with the
    /// reader's release velocity, `throwGain * (releaseVelocity ?? .zero)`, and nothing else (no spring
    /// velocity, no threshold, no choice between two). One deliberate rule on that velocity: its length is
    /// capped at `maxDrift` (the direction is kept). While another pinch still holds the object, an ordinary end
    /// hands it over: no throw; the one left takes it again from where it is.
    private func endHold(_ key: Int, _ p: Pointer?) {
        guard let i = holders.firstIndex(where: { $0.key == key }) else { return }
        let h = holders.remove(at: i)
        grab = nil; lastTwo = nil
        guard let origin = h.origin else { return }   // it was waiting and never held the object
        if p?.cancelledAsFist == true {
            restore(origin)
            return
        }
        guard holders.isEmpty else { return }
        var v = mapping.throwGain * SIMD3<Float>(p?.releaseVelocity ?? .zero)
        let speed = simd_length(v)
        if speed > Self.maxDrift { v *= Self.maxDrift / speed }
        drift = v
        spring.velocity = v
        homing = false
        // a sideways toss also spins it a little, like a thrown object
        angularVelocity += simd_cross(SIMD3<Float>(0, 1, 0), v) * -0.12
        SoundEngine.shared.play(.release, gain: min(1, 0.35 + simd_length(v) / 12))
    }

    private static func clampReach(_ p: SIMD3<Float>) -> SIMD3<Float> {
        simd_clamp(p, SIMD3(-4.2, -1.5, -10), SIMD3(4.2, 2.8, 3.8))
    }

    private func apply() {
        holder.simdPosition = spring.position
        let s = shownScale * (1 + 0.05 * anticipation + 0.07 * pop * pop)
        holder.simdScale = SIMD3(repeating: s)
        let speed = simd_length(lean)
        if speed > 1e-3 {
            let axis = simd_normalize(simd_cross(SIMD3<Float>(0, 1, 0), lean) + SIMD3(0, 0, 1e-6))
            leanNode.simdOrientation = simd_quatf(angle: min(speed * 0.035, 0.3), axis: axis)
        } else {
            leanNode.simdOrientation = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
        }
        spinner.simdOrientation = orientation
    }

    /// Test hooks.
    var objectPosition: SIMD3<Float> { spring.position }
    var objectOrientation: simd_quatf { orientation }
    var objectScale: Float { scale }

    var summary: [String: Any] {
        func r(_ v: SIMD3<Double>) -> [Double] { [v.x, v.y, v.z].map { ($0 * 1000).rounded() / 1000 } }
        return ["totalRotationDeg": Int(totalRotationDeg), "minScale": Double(minScale), "maxScale": Double(maxScale),
                "twoHandFrames": twoHandFrames, "grabs": grabCount, "maxTravelScene": Double((maxTravel * 100).rounded() / 100),
                "handSpaceMin": r(spaceMin), "handSpaceMax": r(spaceMax), "item": currentName,
                // CPU time of building the glass hands and their shadows each frame (headless: no GPU time)
                "handVisualCostMs": ["mean": (hands.meanCost * 1e6).rounded() / 1000, "max": (hands.maxCost * 1e6).rounded() / 1000],
                "handSpaceP5P50P95": (0..<3).map { a -> [Double] in
                    let v = spaceSamples.map { $0[a] }.sorted()
                    return v.isEmpty ? [] : [0.05, 0.5, 0.95].map { (v[Int(Double(v.count - 1) * $0)] * 1000).rounded() / 1000 }
                }]
    }
}

// MARK: - studio set

enum Studio {
    /// A seamless backdrop: floor curving up into a back wall, matte, so light falls off softly behind objects.
    static func addCyclorama(to root: SCNNode, floorY: Float, backZ: Float = -7, radius: Float = 5, colour: NSColor = NSColor(calibratedRed: 0.075, green: 0.08, blue: 0.1, alpha: 1)) {
        var profile: [(y: Float, z: Float, ny: Float, nz: Float)] = []
        profile.append((floorY, 30, 1, 0))
        let cornerZ = backZ + radius
        profile.append((floorY, cornerZ, 1, 0))
        for i in 1...24 {
            let a = Float(i) / 24 * .pi / 2
            profile.append((floorY + radius - radius * cos(a), cornerZ - radius * sin(a), cos(a), sin(a)))
        }
        profile.append((floorY + 40, backZ, 0, 1))
        var vs: [SIMD3<Float>] = [], ns: [SIMD3<Float>] = [], uvs: [CGPoint] = [], idx: [Int32] = []
        for (k, p) in profile.enumerated() {
            for x: Float in [-60, 60] {
                vs.append(SIMD3(x, p.y, p.z)); ns.append(SIMD3(0, p.ny, p.nz))
                uvs.append(CGPoint(x: Double(x + 60) / 120, y: Double(k) / Double(profile.count - 1)))
            }
        }
        for k in 0..<Int32(profile.count - 1) {
            let a = k * 2
            idx += [a, a + 1, a + 2, a + 2, a + 1, a + 3]
        }
        let g = Procedural.mesh(vs, ns, uvs, idx)
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = colour
        m.roughness.contents = 0.92
        m.metalness.contents = 0
        g.materials = [m]
        let n = SCNNode(geometry: g)
        n.castsShadow = false
        root.addChildNode(n)
    }
}

// MARK: - physics room

/// A room with depth: balls on a rack in front, ten pins and two block towers at the back. Pinch near a ball (or
/// anywhere: the nearest ball flies to the hand) to hold it; it follows the hand on three axes through a critically
/// damped spring; let go and it leaves with the hand's release velocity, mapped into the room.
@MainActor final class PhysicsDemo {
    // Tuning knobs (guessed; see the report).
    /// Held-ball spring (rad/s).
    static var followOmega: Float = 18
    /// Balls within this scene distance of the cursor are grabbed where they are; farther ones fly to the hand.
    static var magnetRadius: Float = 1.6
    /// No ball farther than this is summoned.
    static var summonRadius: Float = 9
    // Launch rules. A released ball leaves with the reader's release velocity (`releaseVelocity ?? .zero`, m/s,
    // desk axes) times `mapping.throwGain`, and with nothing else: no spring velocity, no display-derived
    // velocity, no threshold. Three deliberate rules act on that one velocity, and together they turn its
    // direction by at most `maxAssistDeg` (StageChecks asserts it):
    //  1. vertical trust: the height velocity comes from the noisiest estimate and is scaled by `verticalTrust`
    //     (turns the direction by at most 6.4 degrees, at 48 degrees of elevation);
    //  2. lob: a throw into the room (scene z speed beyond -3, gravity on) gets upward speed, a fraction
    //     `lobAssist` of what gravity takes over the flight to the targets, at most `lobMaxRatio` of its
    //     horizontal speed (at most 8 degrees) and at most 4 units/s;
    //  3. the speed is capped at `maxThrowSpeed` (length only, the direction is kept).
    static var verticalTrust: Double = 0.8
    static var lobAssist: Float = 0.5
    static var lobMaxRatio: Float = 0.14
    static var maxThrowSpeed: Float = 30
    static let maxAssistDeg: Float = 15
    static var gravity: Float = 9.8

    let stage = Stage(floorY: 0, environmentIntensity: 1.7, fov: 50)
    /// The surface the scene is drawn through (projection, hit tests), set by the view. The demo logic works in
    /// scene space and does not need it; it is here for screen-space effects.
    weak var view: SceneCanvas?
    /// The image-to-screen mapping of the active source (set by the view): orients the hand's landmarks.
    var imageMapping = ImageMapping()
    /// Scene units per metre for the drawn hand's own shape (uniform), as a fraction of the lateral gain.
    static var handSizeFactor: Float = 0.75
    var scene: SCNScene { stage.scene }
    var camera: SCNNode { stage.cameraNode }
    let mapping = StageMapping.physics
    static let roomHalfWidth: Float = 4.7, roomBack: Float = -9.5, roomFront: Float = 6.6, roomHeight: Float = 5.2
    static let targetZ: Float = -6
    /// Nodes the mirror floor reflects.
    static let reflectedCategory = 2

    private struct Body {
        let node: SCNNode
        let home: SCNMatrix4
        var lastVelocity = SIMD3<Float>(repeating: 0)
        var lastSound = 0.0
    }
    private struct Ball {
        let node: SCNNode
        let material: SCNMaterial
        let baseEmission: CGFloat
        let radius: Float
        var active: Bool
        var lastVelocity = SIMD3<Float>(repeating: 0)
        var lastSound = 0.0
        var hover: Float = 0
        var spawnedAt = 0.0
    }
    /// A ball held by one pinch. `origin*`: where the ball was and how it moved when it was taken, so a pinch
    /// taken back as a fist can put it back as if it had never been grabbed.
    private struct Hold {
        var ball: Int; var spring: Spring3; var offset: SIMD3<Float>
        var originPosition: SIMD3<Float>; var originOrientation: simd_quatf
        var originVelocity: SCNVector3; var originAngular: SCNVector4
    }

    private var balls: [Ball] = []
    private var targets: [Body] = []
    /// Held balls by `Pointer.pinchKey` (never by hand id: a hand can end one pinch and begin another between frames).
    private var holds: [Int: Hold] = [:]
    /// Pinches whose grab found the ball under the hand still held by another pinch: retried every frame while
    /// that pinch is held.
    private var waiting = Set<Int>()
    private var filters = HandFilters()
    private let cursors: CursorPool
    let hands: HandVisualPool
    private var time = 0.0
    private var lastAnySound = 0.0
    private var knockedFor = 0.0
    private var resetPhase: Double?
    private var activeOrder: [Int] = []

    private(set) var gravityOn = true
    private(set) var slowMotion = false
    private(set) var throwsCount = 0
    /// Pins knocked over or moved, blocks displaced (counted separately; `knockedDown` is their sum).
    private(set) var pinsDown = 0
    private(set) var blocksDown = 0
    private(set) var pinCount = 0
    var blockCount: Int { targets.count - pinCount }
    var knockedDown: Int { pinsDown + blocksDown }
    /// Scene velocity given to the last released ball, and release sounds played (for the self-test).
    private(set) var lastRelease: SIMD3<Float>?
    private(set) var releaseSounds = 0
    /// For the self-test: how many balls are held.
    var holdCount: Int { holds.count }

    init() {
        let s = stage
        s.scene.physicsWorld.gravity = SCNVector3(0, -Self.gravity, 0)
        s.scene.physicsWorld.timeStep = 1.0 / 120
        s.cameraNode.position = SCNVector3(0, 2.7, 8.6)
        s.cameraNode.look(at: SCNVector3(0, 1.05, -3))
        s.key.type = .directional
        s.key.intensity = 1300
        s.key.orthographicScale = 11
        s.key.shadowRadius = 6
        s.key.zFar = 40
        // inside the room, under the ceiling: a directional light's shadow camera starts at its node
        s.placeKey(at: SIMD3(-1.9, 4.9, 1.0), lookAt: SIMD3(0.5, 0, -2))
        s.key.zNear = 0.05
        s.rimNode.simdPosition = SIMD3(0, 2.5, -2)
        s.rim.intensity = 160
        s.rim.attenuationStartDistance = 1
        s.rim.attenuationEndDistance = 12
        if let cam = s.cameraNode.camera {
            cam.bloomIntensity = 0.5
            cam.screenSpaceAmbientOcclusionIntensity = 0   // GPU budget (see Stage)
        }
        cursors = CursorPool(floorY: 0, size: 0.34, parent: s.scene.rootNode)
        hands = HandVisualPool(floorY: 0, parent: s.scene.rootNode)
        buildRoom()
        buildTargets()
        buildBalls()
    }

    // MARK: building

    private func buildRoom() {
        let root = scene.rootNode
        let w = Self.roomHalfWidth, back = Self.roomBack, front = Self.roomFront, h = Self.roomHeight
        let floor = SCNFloor()
        floor.reflectivity = 0.12
        floor.reflectionFalloffEnd = 2.5
        // GPU budget: the mirror renders the scene a second time; it now reflects only the things that move (balls,
        // pins, blocks: category 2), not the room, its lights or the hands. NOT `reflectionResolutionScaleFactor`:
        // setting it to any value (even the default 0.5) makes the reflection vanish when SceneKit is drawn by a
        // hand-driven SCNRenderer, as the app's host does (found 2026-12-08 by bisection on demo3d-a at 20 s).
        floor.reflectionCategoryBitMask = Self.reflectedCategory
        floor.width = CGFloat(2 * w)
        floor.length = 40
        let fm = SCNMaterial()
        fm.lightingModel = .physicallyBased
        fm.diffuse.contents = Self.tiles()
        fm.diffuse.wrapS = .repeat; fm.diffuse.wrapT = .repeat
        fm.diffuse.contentsTransform = SCNMatrix4MakeScale(5, 5, 1)
        fm.roughness.contents = 0.55
        floor.materials = [fm]
        let floorNode = SCNNode(geometry: floor)
        floorNode.physicsBody = .static()
        floorNode.physicsBody?.friction = 0.7
        floorNode.physicsBody?.restitution = 0.5
        root.addChildNode(floorNode)

        let wallM = StageArt.pbr(NSColor(calibratedRed: 0.11, green: 0.115, blue: 0.14, alpha: 1), rough: 0.85)
        let backM = StageArt.pbr(NSColor(calibratedRed: 0.13, green: 0.125, blue: 0.15, alpha: 1), rough: 0.8)
        func wall(_ size: SIMD3<Float>, _ at: SIMD3<Float>, _ m: SCNMaterial?) {
            let b = SCNBox(width: CGFloat(size.x), height: CGFloat(size.y), length: CGFloat(size.z), chamferRadius: 0)
            if let m { b.materials = [m] }
            let n = SCNNode(geometry: m == nil ? nil : b)
            n.simdPosition = at
            n.physicsBody = SCNPhysicsBody(type: .static, shape: SCNPhysicsShape(geometry: b, options: nil))
            n.physicsBody?.restitution = 0.6
            n.castsShadow = false
            root.addChildNode(n)
        }
        let depth = front - back
        wall(SIMD3(2 * w + 2, h + 2, 1), SIMD3(0, h / 2, back - 0.5), backM)
        wall(SIMD3(1, h + 2, depth + 2), SIMD3(-w - 0.5, h / 2, (back + front) / 2), wallM)
        wall(SIMD3(1, h + 2, depth + 2), SIMD3(w + 0.5, h / 2, (back + front) / 2), wallM)
        wall(SIMD3(2 * w + 2, 1, depth + 2), SIMD3(0, h + 0.5, (back + front) / 2), wallM)   // ceiling
        wall(SIMD3(2 * w + 2, h + 2, 1), SIMD3(0, h / 2, front + 0.5), nil)               // glass in front of the camera

        // cove light strips along the floor edges and across the back: they draw the room's perspective
        let strip = StageArt.glow(NSColor(calibratedRed: 0.55, green: 0.7, blue: 1, alpha: 1), intensity: 2.2)
        strip.readsFromDepthBuffer = true
        strip.writesToDepthBuffer = true
        strip.blendMode = .alpha
        func lightStrip(_ size: SIMD3<Float>, _ at: SIMD3<Float>) {
            let b = SCNBox(width: CGFloat(size.x), height: CGFloat(size.y), length: CGFloat(size.z), chamferRadius: 0)
            b.materials = [strip]
            let n = SCNNode(geometry: b)
            n.simdPosition = at
            n.castsShadow = false
            root.addChildNode(n)
        }
        lightStrip(SIMD3(0.04, 0.04, depth), SIMD3(-w + 0.02, 0.02, (back + front) / 2))
        lightStrip(SIMD3(0.04, 0.04, depth), SIMD3(w - 0.02, 0.02, (back + front) / 2))
        lightStrip(SIMD3(2 * w, 0.04, 0.04), SIMD3(0, 0.02, back + 0.02))
        lightStrip(SIMD3(2 * w, 0.03, 0.03), SIMD3(0, h - 0.02, back + 0.02))
        lightStrip(SIMD3(0.03, 0.03, depth), SIMD3(-w + 0.02, h - 0.02, (back + front) / 2))
        lightStrip(SIMD3(0.03, 0.03, depth), SIMD3(w - 0.02, h - 0.02, (back + front) / 2))
        // soft wash on the back wall
        let wash = SCNLight()
        wash.type = .spot
        wash.intensity = 550
        wash.color = NSColor(calibratedRed: 1, green: 0.85, blue: 0.7, alpha: 1)
        wash.spotInnerAngle = 30
        wash.spotOuterAngle = 95
        wash.castsShadow = false   // GPU budget: one shadow-casting light (the key) per scene
        wash.shadowMode = .deferred
        wash.shadowRadius = 12
        wash.shadowSampleCount = 8
        wash.shadowColor = NSColor(white: 0, alpha: 0.45)
        let wn = SCNNode(); wn.light = wash
        wn.simdPosition = SIMD3(0, h - 0.3, Self.targetZ + 3.5)
        wn.simdLook(at: SIMD3(0, 0, Self.targetZ - 1))
        root.addChildNode(wn)
    }

    private func buildTargets() {
        let root = scene.rootNode
        // ten pins
        let k: Float = 1.4   // pin size
        let pin = Procedural.lathe([(0.0, 0), (0.1, 0.0), (0.13, 0.06), (0.15, 0.22), (0.145, 0.36), (0.1, 0.5), (0.065, 0.62),
                                    (0.07, 0.7), (0.085, 0.8), (0.08, 0.88), (0.05, 0.94), (0.0, 0.96)].map { ($0.0 * k, $0.1 * k) }, sides: 32)
        let pm = SCNMaterial()
        pm.lightingModel = .physicallyBased
        pm.diffuse.contents = Self.pinStripes()
        pm.roughness.contents = 0.18
        pm.multiply.contents = NSColor(white: 0.72, alpha: 1)
        pm.clearCoat.contents = 0.8
        pm.clearCoatRoughness.contents = 0.05
        pin.materials = [pm]
        let pinShape = SCNPhysicsShape(shapes: [
            SCNPhysicsShape(geometry: SCNCylinder(radius: CGFloat(0.14 * k), height: CGFloat(0.5 * k)), options: nil),
            SCNPhysicsShape(geometry: SCNCylinder(radius: CGFloat(0.08 * k), height: CGFloat(0.46 * k)), options: nil)],
            transforms: [NSValue(scnMatrix4: SCNMatrix4MakeTranslation(0, 0.25 * CGFloat(k), 0)), NSValue(scnMatrix4: SCNMatrix4MakeTranslation(0, 0.73 * CGFloat(k), 0))])
        let spacing: Float = 0.42 * k
        for row in 0..<4 {
            for k in 0...row {
                let x = (Float(k) - Float(row) / 2) * spacing
                let z = Self.targetZ - Float(row) * spacing * 0.87
                let n = SCNNode(geometry: pin)
                n.simdPosition = SIMD3(x, 0.001, z)
                n.physicsBody = SCNPhysicsBody(type: .dynamic, shape: pinShape)
                n.physicsBody?.mass = 0.8
                n.physicsBody?.friction = 0.5
                n.physicsBody?.restitution = 0.35
                n.physicsBody?.angularDamping = 0.2
                n.categoryBitMask |= Self.reflectedCategory
                root.addChildNode(n)
                targets.append(Body(node: n, home: n.transform))
            }
        }
        pinCount = targets.count   // targets[0..<pinCount] are pins, the rest blocks
        // two block towers
        let hues: [CGFloat] = [0.58, 0.95]
        for (side, xc) in [Float(-2.7), 2.7].enumerated() {
            let mats = (0..<3).map { k in
                StageArt.pbr(NSColor(hue: (hues[side] + CGFloat(k) * 0.03).truncatingRemainder(dividingBy: 1), saturation: 0.6 - CGFloat(k) * 0.1, brightness: 0.8, alpha: 1), rough: 0.4)
            }
            let bw: Float = 0.3, bl: Float = 0.9, bh: Float = 0.26
            for layer in 0..<6 {
                for k in 0..<3 {
                    let b = SCNBox(width: CGFloat(bl), height: CGFloat(bh), length: CGFloat(bw), chamferRadius: 0.02)
                    b.materials = [mats[(layer + k) % 3]]
                    let n = SCNNode(geometry: b)
                    let off = (Float(k) - 1) * (bw + 0.005)
                    if layer % 2 == 0 {
                        n.simdPosition = SIMD3(xc, bh / 2 + Float(layer) * (bh + 0.001), Self.targetZ - 0.4 + off)
                    } else {
                        n.simdPosition = SIMD3(xc + off, bh / 2 + Float(layer) * (bh + 0.001), Self.targetZ - 0.4)
                        n.simdEulerAngles = SIMD3(0, .pi / 2, 0)
                    }
                    n.physicsBody = .dynamic()
                    n.physicsBody?.mass = 0.5
                    n.physicsBody?.friction = 0.7
                    n.physicsBody?.restitution = 0.15
                    n.categoryBitMask |= Self.reflectedCategory
                    root.addChildNode(n)
                    targets.append(Body(node: n, home: n.transform))
                }
            }
        }
    }

    private func buildBalls() {
        let looks: [(NSColor, CGFloat, CGFloat, CGFloat)] = [   // colour, metal, rough, emission
            (NSColor(calibratedRed: 0.95, green: 0.2, blue: 0.25, alpha: 1), 0.0, 0.12, 0),
            (NSColor(calibratedRed: 0.96, green: 0.94, blue: 0.9, alpha: 1), 0.0, 0.22, 0),
            (NSColor(calibratedRed: 0.25, green: 0.95, blue: 0.85, alpha: 1), 0.0, 0.3, 0.9),
            (NSColor(calibratedRed: 1.0, green: 0.78, blue: 0.4, alpha: 1), 1.0, 0.22, 0),
            (NSColor(white: 0.04, alpha: 1), 0.0, 0.35, 0),
            (NSColor(calibratedRed: 0.45, green: 0.4, blue: 1.0, alpha: 1), 0.3, 0.15, 0),
        ]
        for i in 0..<12 {
            let look = looks[i % looks.count]
            let r: Float = 0.3
            let s = SCNSphere(radius: CGFloat(r))
            s.segmentCount = 48
            let m = StageArt.pbr(look.0, metal: look.1, rough: look.2)
            m.clearCoat.contents = look.1 > 0.5 ? 0 : 1
            m.clearCoatRoughness.contents = 0.04
            m.emission.contents = look.3 > 0 ? look.0 : NSColor(white: 1, alpha: 1)
            m.emission.intensity = max(look.3, 0.001)   // never exactly 0: SceneKit compiles another shader for 0
            s.materials = [m]
            let n = SCNNode(geometry: s)
            n.physicsBody = SCNPhysicsBody(type: .dynamic, shape: SCNPhysicsShape(geometry: s, options: nil))
            n.physicsBody?.mass = 1.2
            n.physicsBody?.restitution = 0.55
            n.physicsBody?.friction = 0.4
            n.physicsBody?.rollingFriction = 0.05
            n.physicsBody?.damping = 0.05
            n.physicsBody?.angularDamping = 0.3
            n.physicsBody?.continuousCollisionDetectionThreshold = CGFloat(r)
            n.categoryBitMask |= Self.reflectedCategory
            balls.append(Ball(node: n, material: m, baseEmission: look.3, radius: r, active: false))
        }
        for i in 0..<6 { activate(i, at: rackPosition(i)) }
        for i in 6..<balls.count { park(i) }
    }

    /// A ball not in play stays in the scene (hidden, still, far below): its shaders are compiled with the rest
    /// at start, so adding a ball later cannot stall a frame.
    private func park(_ i: Int) {
        let n = balls[i].node
        if n.parent == nil { scene.rootNode.addChildNode(n) }
        n.isHidden = true
        n.physicsBody?.type = .kinematic
        n.simdPosition = SIMD3(Float(i) * 2, -40, 0)
        balls[i].active = false
    }

    private func rackPosition(_ i: Int) -> SIMD3<Float> {
        SIMD3((Float(i % 6) - 2.5) * 0.85, 0.3 + Float(i / 6) * 0.7, 2.4 + (i % 2 == 0 ? 0 : 0.35))
    }

    private func activate(_ i: Int, at p: SIMD3<Float>) {
        let n = balls[i].node
        n.simdPosition = p
        n.simdOrientation = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
        n.physicsBody?.type = .dynamic
        n.physicsBody?.velocity = SCNVector3Zero
        n.physicsBody?.angularVelocity = SCNVector4Zero
        if n.parent == nil { scene.rootNode.addChildNode(n) }
        n.isHidden = false
        n.physicsBody?.resetTransform()
        balls[i].active = true
        balls[i].lastVelocity = .zero
        balls[i].spawnedAt = time
        activeOrder.removeAll { $0 == i }
        activeOrder.append(i)
    }

    private static func tiles() -> CGImage {
        let n = 256
        let ctx = StageArt.context(n, n)
        ctx.setFillColor(CGColor(srgbRed: 0.10, green: 0.105, blue: 0.125, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: n, height: n))
        var rng = SplitMix(seed: 12)
        for i in 0..<2 { for j in 0..<2 {
            let k = CGFloat(0.94 + rng.next() * 0.1)
            ctx.setFillColor(CGColor(srgbRed: 0.12 * k, green: 0.125 * k, blue: 0.145 * k, alpha: 1))
            ctx.fill(CGRect(x: i * 128 + 2, y: j * 128 + 2, width: 124, height: 124))
        } }
        return ctx.makeImage()!
    }

    private static func pinStripes() -> CGImage {
        let ctx = StageArt.context(4, 128)
        ctx.setFillColor(CGColor(srgbRed: 0.96, green: 0.95, blue: 0.93, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 4, height: 128))
        ctx.setFillColor(CGColor(srgbRed: 0.9, green: 0.15, blue: 0.2, alpha: 1))
        // v runs from the base (0) to the top (1); CoreGraphics y is flipped in the texture
        ctx.fill(CGRect(x: 0, y: 128 - 86, width: 4, height: 5))
        ctx.fill(CGRect(x: 0, y: 128 - 96, width: 4, height: 5))
        return ctx.makeImage()!
    }

    // MARK: actions

    static let gravityItem = MenuItem(id: "physics.gravity", title: "Gravity", symbol: "arrow.down.to.line")
    static let slowItem = MenuItem(id: "physics.slow", title: "Slow motion", symbol: "tortoise")
    static let addBallItem = MenuItem(id: "physics.addBall", title: "Add a ball", symbol: "plus.circle")

    var menuItems: [MenuItem] {
        [MenuItem(id: Self.gravityItem.id, title: gravityOn ? "Gravity off" : "Gravity on", symbol: gravityOn ? "moon.stars" : "arrow.down.to.line"),
         MenuItem(id: Self.slowItem.id, title: slowMotion ? "Normal speed" : "Slow motion", symbol: slowMotion ? "hare" : "tortoise"),
         Self.addBallItem]
    }

    func perform(_ item: MenuItem) {
        switch item.id {
        case Self.gravityItem.id: setGravity(!gravityOn)
        case Self.slowItem.id: setSlowMotion(!slowMotion)
        case Self.addBallItem.id: addBall()
        default: break
        }
    }

    func setGravity(_ on: Bool) {
        gravityOn = on
        scene.physicsWorld.gravity = SCNVector3(0, on ? -Self.gravity : 0, 0)
        var rng = SplitMix(seed: UInt64(time * 1000) | 1)
        for b in balls where b.active { kick(b.node, &rng, on) }
        for t in targets { kick(t.node, &rng, on) }
    }

    private func kick(_ n: SCNNode, _ rng: inout SplitMix, _ gravity: Bool) {
        guard let body = n.physicsBody, body.type == .dynamic else { return }
        body.damping = gravity ? 0.05 : 0.02
        body.angularDamping = gravity ? 0.3 : 0.05
        if !gravity {
            // float up gently, each at its own pace
            body.velocity = SCNVector3(Float(rng.next() - 0.5) * 0.4, Float(0.4 + rng.next() * 0.8), Float(rng.next() - 0.5) * 0.4)
            body.angularVelocity = SCNVector4(Float(rng.next()), Float(rng.next()), Float(rng.next()), Float(rng.next() * 0.8))
        }
        body.applyForce(SCNVector3(0, 0, 0), asImpulse: true)   // wakes the body
    }

    func setSlowMotion(_ on: Bool) {
        slowMotion = on
        scene.physicsWorld.speed = on ? 0.3 : 1
    }

    func addBall() {
        let i = balls.indices.first { !balls[$0].active } ?? activeOrder.first { idx in !holds.values.contains { $0.ball == idx } } ?? 0
        var rng = SplitMix(seed: UInt64(time * 1000) | 3)
        activate(i, at: SIMD3(Float(rng.next() - 0.5) * 3, 3.6, 1.5 + Float(rng.next())))
        SoundEngine.shared.play(.tick)
    }

    /// The parked balls, the hands and the cursors in view and tiny, or hidden again (see `ObjectDemo.setWarm`).
    func setWarm(_ on: Bool) {
        let at = SIMD3<Float>(0, 1.2, 0)
        hands.warm(at: at, done: !on)
        cursors.warm(at: at, done: !on)
        for i in balls.indices where !balls[i].active {
            balls[i].node.isHidden = !on
            balls[i].node.simdPosition = on ? at + SIMD3(0, 0, -0.5) : SIMD3(Float(i) * 2, -40, 0)
            balls[i].node.simdScale = SIMD3(repeating: on ? 0.01 : 1)
        }
    }

    /// Let go of every held ball where it is (no throw, no sound: a cancelled end with no release velocity) and
    /// forget the hands and every waiting grab; the room stays as it is. A pinch still held afterwards takes
    /// nothing until it begins again.
    func cancelInteraction() {
        for (_, h) in holds {
            let n = balls[h.ball].node
            n.simdPosition = h.spring.position
            n.physicsBody?.type = .dynamic
            n.physicsBody?.resetTransform()
            n.physicsBody?.velocity = SCNVector3Zero
            n.physicsBody?.angularVelocity = SCNVector4Zero
        }
        holds = [:]
        waiting = []
        filters.removeAll()
        cursors.hideAll()
        hands.hideAll()
    }

    func reset() {
        for (_, h) in holds { balls[h.ball].node.physicsBody?.type = .dynamic }
        holds = [:]
        waiting = []
        setGravity(true)
        setSlowMotion(false)
        for i in balls.indices {
            if i < 6 { activate(i, at: rackPosition(i)) } else { park(i) }
        }
        activeOrder = Array(0..<6)
        resetTargets()
        knockedFor = 0
        resetPhase = nil
        throwsCount = 0
        releaseSounds = 0
        lastRelease = nil
    }

    private func resetTargets() {
        for t in targets {
            t.node.transform = t.home
            t.node.physicsBody?.velocity = SCNVector3Zero
            t.node.physicsBody?.angularVelocity = SCNVector4Zero
            t.node.physicsBody?.resetTransform()
        }
        for i in targets.indices { targets[i].lastVelocity = .zero }
    }

    // MARK: step

    func step(_ input: InputFrame, dt: Double, size: CGSize) {
        let fdt = Float(min(max(dt, 1e-4), 0.05))
        time += dt
        filters.update(input, dt: dt)
        // the glass hands first: a ball is held between thumb and index, so the grab point needs the hand's shape
        let fl = filters
        hands.update(input, mapping: imageMapping, scale: mapping.gain.x * Self.handSizeFactor, dt: fdt) { [mapping] p in
            guard let f = fl[p.id] else { return nil }
            return (mapping.scene(f.space), f.space.y, Float(f.pinch))
        }

        // Pinches in delivery order (reading pointers by id gives the events in the order they happened): for
        // each pointer its release first, then its grab. A ball let go by one hand and taken by another on the
        // same frame belongs to the taker. Holds are keyed by `pinchKey`.
        let ordered = input.pointers.sorted { $0.id < $1.id }
        // a held pinch whose pointer is gone without an end (the tracker always delivers one; kept as a guard):
        // a cancelled end with no release velocity
        for (key, h) in holds where !ordered.contains(where: { $0.pinchKey == key }) {
            holds[key] = nil
            release(h, pointer: nil)
        }
        waiting = waiting.filter { k in ordered.contains { $0.pinchKey == k && $0.isPinching && !$0.ended } }
        var hoverBall: [Int: Int] = [:]
        var releasedNow = Set<Int>()
        for p in ordered {
            let key = p.pinchKey
            if var h = holds[key] {
                if p.isPinching && !p.ended, let f = filters[p.id] {
                    // held: follows its hand (stepped once, here). The offset melts away: a far ball flies to
                    // the hand, a near one settles into it.
                    h.offset *= exp(-fdt * (simd_length(h.offset) > Self.magnetRadius ? 5 : 9))
                    let r = balls[h.ball].radius
                    let lo = SIMD3<Float>(-Self.roomHalfWidth + r, r + 0.01, Self.roomBack + r), hi = SIMD3<Float>(Self.roomHalfWidth - r, Self.roomHeight - r, Self.roomFront - r)
                    let target = simd_clamp(handPoint(f, p.id) + h.offset, lo, hi)
                    h.spring.omega = Self.followOmega
                    h.spring.step(to: target, dt: fdt)
                    balls[h.ball].node.simdPosition = h.spring.position
                    holds[key] = h
                } else {
                    holds[key] = nil
                    release(h, pointer: p)
                    releasedNow.insert(h.ball)
                }
                continue
            }
            guard let f = filters[p.id] else { waiting.remove(key); continue }
            let c = handPoint(f, p.id)
            if p.isPinching && !p.ended && (p.began || waiting.contains(key)) {
                // the ball under the hand is held by another pinch: wait for it (retried every frame while
                // this pinch is held); otherwise the nearest free ball, summoned from up to `summonRadius`
                if let (i, d) = nearestBall(to: c, freeOnly: false), d < Self.magnetRadius, isHeld(i) {
                    waiting.insert(key)
                } else {
                    waiting.remove(key)
                    if let (i, d) = nearestBall(to: c, freeOnly: true), d < Self.summonRadius {
                        grab(i, key: key, hand: c, releasedThisFrame: releasedNow.contains(i))
                    }
                }
            }
            if holds[key] == nil, let (i, d) = nearestBall(to: c, freeOnly: true), d < Self.magnetRadius { hoverBall[p.id] = i }
        }

        // hover glow
        for i in balls.indices where balls[i].active {
            let want: Float = hoverBall.values.contains(i) ? 1 : (holds.values.contains { $0.ball == i } ? 0.6 : 0)
            balls[i].hover += (want - balls[i].hover) * min(1, fdt * 10)
            let e = max(balls[i].baseEmission + CGFloat(balls[i].hover) * (balls[i].baseEmission > 0 ? 0.5 : 0.16), 0.001)
            if abs(balls[i].material.emission.intensity - e) > 0.005 { balls[i].material.emission.intensity = e }
        }

        sounds()
        keepInside()
        autoResetTargets(dt)

        // cursors
        for p in input.pointers {
            guard let c = cursors.cursor(for: p), let f = filters[p.id] else { continue }
            let h = holds[p.pinchKey]
            c.handShown = hands.shown(for: p.id) != nil
            let at = h.map { balls[$0.ball].node.simdPosition } ?? handPoint(f, p.id)
            c.update(present: true, at: at, pinch: Float(f.pinch), pinching: p.isPinching,
                     grabbing: h.map { balls[$0.ball].radius } , hover: hoverBall[p.id] != nil ? 1 : 0, dt: fdt)
        }
        cursors.retire(live: input.pointers, dt: fdt)
    }

    /// Where a hand holds things: between thumb and index when its shape is known, else the palm.
    private func handPoint(_ f: HandFilter, _ id: Int) -> SIMD3<Float> {
        mapping.scene(f.space) + (hands.shown(for: id)?.pinchOffset ?? .zero)
    }

    /// Nearest active ball (only those no pinch holds, with `freeOnly`); depth differences count half (depth is
    /// hard to judge).
    private func nearestBall(to c: SIMD3<Float>, freeOnly: Bool) -> (Int, Float)? {
        var best: (Int, Float)?
        for i in balls.indices where balls[i].active && !(freeOnly && isHeld(i)) {
            var d = balls[i].node.presentation.simdWorldPosition - c
            d.z *= 0.5
            let l = simd_length(d)
            if l < (best?.1 ?? .greatestFiniteMagnitude) { best = (i, l) }
        }
        return best
    }

    private func isHeld(_ i: Int) -> Bool { holds.values.contains { $0.ball == i } }

    /// Takes ball `i` for the pinch `key`, remembering where it was and how it moved (for a fist's take-back).
    /// A ball let go on this same frame is read from its model, which the release has just set (its
    /// presentation still shows the last drawn frame).
    private func grab(_ i: Int, key: Int, hand c: SIMD3<Float>, releasedThisFrame: Bool) {
        let n = balls[i].node
        let at = releasedThisFrame ? n.simdWorldPosition : n.presentation.simdWorldPosition
        let orientation = releasedThisFrame ? n.simdOrientation : n.presentation.simdOrientation
        let v = n.physicsBody?.velocity ?? SCNVector3Zero
        let w = n.physicsBody?.angularVelocity ?? SCNVector4Zero
        var spring = Spring3(at, omega: Self.followOmega)
        spring.velocity = SIMD3(Float(v.x), Float(v.y), Float(v.z)) * 0.5   // the hold's start, not a release
        n.simdPosition = at
        n.simdOrientation = orientation
        n.physicsBody?.type = .kinematic
        holds[key] = Hold(ball: i, spring: spring, offset: at - c, originPosition: at, originOrientation: orientation,
                          originVelocity: v, originAngular: w)
        SoundEngine.shared.play(.grab)
    }

    /// The launch velocity (scene units/s) for a release velocity `rv` (m/s, desk axes): `throwGain * rv` and
    /// the three launch rules listed with the tuning knobs. Exposed for the self-test.
    func throwVelocity(release rv: SIMD3<Double>, from position: SIMD3<Float>) -> SIMD3<Float> {
        var v = rv
        v.y *= Self.verticalTrust
        var s = mapping.throwGain * SIMD3<Float>(v)
        if s.z < -3, gravityOn {
            let flight = max(position.z - Self.targetZ, 0.5) / -s.z
            let horizontal = simd_length(SIMD2(s.x, s.z))
            s.y += min(Self.lobAssist * 0.5 * Self.gravity * flight, 4, Self.lobMaxRatio * horizontal)
        }
        let speed = simd_length(s)
        if speed > Self.maxThrowSpeed { s *= Self.maxThrowSpeed / speed }
        return s
    }

    /// Ends a hold. A fist closing (`cancelledAsFist`) is taken back: the ball goes back where it was taken and
    /// moves as it did then, silently, as if it had never been grabbed. Any other end, cancelled (the hand was
    /// lost) or not: the ball leaves from where it is held with the launch velocity of `releaseVelocity ?? .zero`.
    private func release(_ h: Hold, pointer p: Pointer?) {
        let n = balls[h.ball].node
        n.physicsBody?.type = .dynamic
        if p?.cancelledAsFist == true {
            n.simdPosition = h.originPosition
            n.simdOrientation = h.originOrientation
            n.physicsBody?.resetTransform()
            n.physicsBody?.velocity = h.originVelocity
            n.physicsBody?.angularVelocity = h.originAngular
            let v = SIMD3(Float(h.originVelocity.x), Float(h.originVelocity.y), Float(h.originVelocity.z))
            balls[h.ball].lastVelocity = v
            lastRelease = v
            return
        }
        let v = throwVelocity(release: p?.releaseVelocity ?? .zero, from: h.spring.position)
        n.simdPosition = h.spring.position
        n.physicsBody?.resetTransform()
        n.physicsBody?.velocity = SCNVector3(v.x, v.y, v.z)
        let spin = simd_cross(SIMD3<Float>(0, 1, 0), v) / balls[h.ball].radius * 0.25
        n.physicsBody?.angularVelocity = simd_length(spin) > 1e-3
            ? SCNVector4(spin.x / simd_length(spin), spin.y / simd_length(spin), spin.z / simd_length(spin), simd_length(spin)) : SCNVector4Zero
        balls[h.ball].lastVelocity = v
        lastRelease = v
        let speed = simd_length(v)
        if speed > 3 { throwsCount += 1 }
        releaseSounds += 1
        SoundEngine.shared.play(.release, gain: min(1, 0.3 + speed / 15))
    }

    /// Impacts from sudden changes of velocity (main thread, no contact delegate): rate-limited, gain by strength.
    private func sounds() {
        func check(_ v: SCNVector3?, _ last: inout SIMD3<Float>, _ lastSound: inout Double, mass: Float) {
            guard let v else { return }
            let now = SIMD3(Float(v.x), Float(v.y), Float(v.z))
            let dv = simd_length(now - last)
            last = now
            guard dv > 1.2, time - lastSound > 0.12, time - lastAnySound > 0.035 else { return }
            lastSound = time; lastAnySound = time
            let gain = min(1, (dv - 1.2) / 8 * mass + 0.15)
            SoundEngine.shared.play(.impact, gain: gain, pitch: 1 / mass.squareRoot())
        }
        let held = Set(holds.values.map(\.ball))
        for i in balls.indices where balls[i].active && !held.contains(i) {
            var lv = balls[i].lastVelocity, ls = balls[i].lastSound
            check(balls[i].node.physicsBody?.velocity, &lv, &ls, mass: 1.2)
            balls[i].lastVelocity = lv; balls[i].lastSound = ls
        }
        for i in targets.indices {
            var lv = targets[i].lastVelocity, ls = targets[i].lastSound
            check(targets[i].node.physicsBody?.velocity, &lv, &ls, mass: 0.6)
            targets[i].lastVelocity = lv; targets[i].lastSound = ls
        }
    }

    /// Anything that escaped the room comes back to the rack.
    private func keepInside() {
        for i in balls.indices where balls[i].active {
            let p = balls[i].node.presentation.simdWorldPosition
            if p.y < -2 || abs(p.x) > Self.roomHalfWidth + 1 || p.z < Self.roomBack - 1 || p.z > Self.roomFront + 2 {
                activate(i, at: rackPosition(i % 6) + SIMD3(0, 1.5, 0))
            }
        }
    }

    private func autoResetTargets(_ dt: Double) {
        var knocked = 0, pins = 0
        for (k, t) in targets.enumerated() {
            let p = t.node.presentation
            let home = float4x4(t.home)
            let up = p.simdWorldTransform.columns.1
            let homePos = SIMD3<Float>(home.columns.3.x, home.columns.3.y, home.columns.3.z)
            if simd_length(p.simdWorldPosition - homePos) > 0.35 || up.y < 0.75 { knocked += 1; if k < pinCount { pins += 1 } }
        }
        pinsDown = pins
        blocksDown = knocked - pins
        if let ph = resetPhase {
            // a short beat, then everything is back (no opacity fade: a node's first frame below full opacity
            // needs another shader, compiled in the middle of play)
            resetPhase = ph + dt
            if ph + dt >= 0.3 { resetPhase = nil; resetTargets(); SoundEngine.shared.play(.tick) }
            return
        }
        knockedFor = Double(knocked) >= Double(targets.count) * 0.6 ? knockedFor + dt : 0
        if knockedFor > 3 { knockedFor = 0; resetPhase = 0 }
    }

}

// MARK: - headless checks

/// What a person would feel, checked without a window: run from the self-test.
@MainActor enum StageChecks {
    static func pointer(id: Int = 1, space: SIMD3<Double> = SIMD3(0, 0.25, 0.02), pinching: Bool, began: Bool = false, ended: Bool = false,
                        release: SIMD3<Double>? = nil, heading: Double = 0, pos: CGPoint = CGPoint(x: 0.5, y: 0.5),
                        cancelled: Bool = false, asFist: Bool = false) -> Pointer {
        var p = Pointer(id: id, pos: pos, pinchPos: pos, isPinching: pinching, began: began,
                        ended: ended, isRight: true, isFist: asFist, aperture: pinching ? 0.1 : 1, size: 0.25, isMouse: false, hand: nil)
        p.space = space
        p.releaseVelocity = release
        p.heading = heading
        p.cancelled = cancelled || asFist
        p.cancelledAsFist = asFist
        p.pinchAmount = pinching ? 1 : 0
        return p
    }

    static func frame(_ p: [Pointer], _ t: Double) -> InputFrame { InputFrame(time: t, pointers: p, imageSize: CGSize(width: 1920, height: 1080), engineTwoHand: nil) }

    /// Fraction of triangles whose winding agrees with their vertex normals (1 = all face outwards).
    static func windingAgreement(_ g: SCNGeometry) -> Double? {
        guard let vs = g.sources(for: .vertex).first, let ns = g.sources(for: .normal).first,
              vs.bytesPerComponent == 4, ns.bytesPerComponent == 4, vs.usesFloatComponents, ns.usesFloatComponents else { return nil }
        func read(_ src: SCNGeometrySource) -> [SIMD3<Float>] {
            src.data.withUnsafeBytes { raw in
                (0..<src.vectorCount).map { i in
                    let o = src.dataOffset + i * src.dataStride
                    return SIMD3(raw.load(fromByteOffset: o, as: Float.self), raw.load(fromByteOffset: o + 4, as: Float.self),
                                 raw.load(fromByteOffset: o + 8, as: Float.self))
                }
            }
        }
        let v = read(vs), n = read(ns)
        var agree = 0, total = 0
        for e in g.elements where e.primitiveType == .triangles {
            let idx: [Int] = e.data.withUnsafeBytes { raw in
                (0..<(e.primitiveCount * 3)).map { k in
                    e.bytesPerIndex == 4 ? Int(raw.load(fromByteOffset: k * 4, as: UInt32.self))
                        : e.bytesPerIndex == 2 ? Int(raw.load(fromByteOffset: k * 2, as: UInt16.self)) : Int(raw.load(fromByteOffset: k, as: UInt8.self))
                }
            }
            for t in 0..<e.primitiveCount {
                let a = idx[3 * t], b = idx[3 * t + 1], c = idx[3 * t + 2]
                guard a < v.count, b < v.count, c < v.count else { continue }
                let f = simd_cross(v[b] - v[a], v[c] - v[a])
                guard simd_length(f) > 1e-10 else { continue }
                total += 1
                if simd_dot(f, n[a] + n[b] + n[c]) > 0 { agree += 1 }
            }
        }
        return total == 0 ? nil : Double(agree) / Double(total)
    }

    static func run() -> [String: Any] {
        var out = body()
        out["pass"] = !out.values.contains { ($0 as? [String: Any])?["pass"] as? Bool == false }
        // GPU cost table (slow: about a minute), on request
        if ProcessInfo.processInfo.environment["AIRCONTROL_STAGE_BENCH"] != nil { out["gpuBench"] = StageBench.run() }
        return out
    }

    private static func r2(_ v: SIMD3<Float>) -> [Double] { [v.x, v.y, v.z].map { Double(($0 * 100).rounded() / 100) } }

    private static func body() -> [String: Any] {
        var out: [String: Any] = [:]
        let size = CGSize(width: 1280, height: 800), dt = 1.0 / 120

        // procedural meshes: every triangle faces the way its normals say (the ribbon is one-sided, drawn double-sided)
        var winding: [String: Any] = [:]
        var windingOK = true
        for item in Gallery.build() {
            var worst = 1.0
            item.node.enumerateHierarchy { n, _ in
                if let g = n.geometry, g.sources.count > 0, let a = windingAgreement(g) { worst = min(worst, a) }
            }
            winding[item.name] = (worst * 1000).rounded() / 1000
            if worst < 0.98 && item.name != "Twisted ribbon" { windingOK = false }
        }
        winding["pass"] = windingOK
        out["meshWinding"] = winding

        // physics: grab the nearest ball, hold it, end the pinch with `end`
        let phys = PhysicsDemo()
        func physicsEnd(_ end: Pointer?) {
            phys.reset()
            var t = 0.0
            let start = SIMD3<Double>(0, 0.2, 0.08)
            for _ in 0..<20 { phys.step(frame([pointer(space: start, pinching: false)], t), dt: dt, size: size); t += dt }
            phys.step(frame([pointer(space: start, pinching: true, began: true)], t), dt: dt, size: size); t += dt
            for _ in 0..<60 { phys.step(frame([pointer(space: start, pinching: true)], t), dt: dt, size: size); t += dt }
            phys.step(frame(end.map { [$0] } ?? [], t), dt: dt, size: size)
        }
        // a throw leaves in the direction of the release velocity (mapped), within the launch rules' maxAssistDeg
        var throwsOut: [String: Any] = [:]
        var throwsOK = true
        for (name, v) in [("intoScreen", SIMD3<Double>(0, 0, -1.5)), ("up", SIMD3(0, 1.5, 0)), ("right", SIMD3(1.5, 0, 0)), ("left", SIMD3(-1.5, 0, 0)),
                          ("towardUser", SIMD3(0, 0, 1.2)), ("diagonalUpIntoScreen", SIMD3(0.6, 0.6, -1.2)), ("gentle", SIMD3(0.05, 0, -0.1))] {
            physicsEnd(pointer(space: SIMD3(0, 0.2, 0.08), pinching: false, ended: true, release: v))
            let got = phys.lastRelease ?? .zero, want = phys.mapping.throwGain * SIMD3<Float>(v)
            let deg = acos(min(1, simd_dot(simd_normalize(got), simd_normalize(want)))) * 180 / .pi
            let pass = simd_length(got) > 0 && deg <= PhysicsDemo.maxAssistDeg
            throwsOK = throwsOK && pass
            throwsOut[name] = ["ballVelocity": r2(got), "deg": Double((deg * 10).rounded() / 10)]
        }
        throwsOut["pass"] = throwsOK
        out["physicsThrows"] = throwsOut
        // a fist puts the ball down still and silently; a lost hand (no velocity) or a vanished one drops it
        let endAt = SIMD3<Double>(0.06, 0.2, 0.02)
        physicsEnd(pointer(space: endAt, pinching: false, ended: true, release: .zero, asFist: true))
        let fistV = phys.lastRelease ?? SIMD3(repeating: 9), fistSounds = phys.releaseSounds
        physicsEnd(pointer(space: endAt, pinching: false, ended: true, cancelled: true))
        let lostV = phys.lastRelease ?? SIMD3(repeating: 9), lostHeld = phys.holdCount
        physicsEnd(nil)
        let goneV = phys.lastRelease ?? SIMD3(repeating: 9), goneHeld = phys.holdCount
        out["physicsEnds"] = ["fistVelocity": r2(fistV), "fistSounds": fistSounds, "lostVelocity": r2(lostV), "vanishedVelocity": r2(goneV),
                              "pass": simd_length(fistV) < 0.05 && fistSounds == 0 && simd_length(lostV) < 1e-6 && simd_length(goneV) < 1e-6
                                  && lostHeld == 0 && goneHeld == 0]

        // gallery: a pinch moves the object on all three axes, the hand's heading turns it, two hands scale it
        let obj = ObjectDemo()
        func home() -> Double { obj.reset(); var t = 0.0; for _ in 0..<400 { obj.step(frame([], t), dt: dt, size: size); t += dt }; return t }
        let start = SIMD3<Double>(0, 0.25, 0.02)
        var moves: [String: Any] = [:]
        var movesOK = true
        for (name, d) in [("intoScreen", SIMD3<Double>(0, 0, -0.08)), ("up", SIMD3(0, 0.08, 0)), ("right", SIMD3(0.08, 0, 0))] {
            var t = home()
            let before = obj.objectPosition
            obj.step(frame([pointer(space: start, pinching: true, began: true)], t), dt: dt, size: size); t += dt
            for k in 1...120 { obj.step(frame([pointer(space: start + d * Double(min(k, 60)) / 60, pinching: true)], t), dt: dt, size: size); t += dt }
            let delta = obj.objectPosition - before
            let axis = d.x != 0 ? 0 : (d.y != 0 ? 1 : 2)
            let pass = (delta[axis] > 0) == (d[axis] > 0) && abs(delta[axis]) > 0.5
            movesOK = movesOK && pass
            moves[name] = r2(delta)
        }
        do {   // heading +0.5 rad (to the right) turns it clockwise seen from above
            var t = home()
            obj.step(frame([pointer(space: start, pinching: true, began: true)], t), dt: dt, size: size); t += dt
            let q0 = obj.objectOrientation
            for k in 1...60 { obj.step(frame([pointer(space: start, pinching: true, heading: 0.5 * Double(k) / 60)], t), dt: dt, size: size); t += dt }
            let dq = obj.objectOrientation * q0.inverse
            let yaw = dq.angle * (dq.axis.y >= 0 ? 1 : -1)
            movesOK = movesOK && yaw < -0.5 && yaw > -0.9
            moves["turnRightYaw"] = Double((yaw * 100).rounded() / 100)
        }
        do {   // two hands moving apart scale it up
            var t = home()
            let pa = CGPoint(x: 0.4, y: 0.5)
            var pb = CGPoint(x: 0.6, y: 0.5)
            obj.step(frame([pointer(id: 1, pinching: true, began: true, pos: pa), pointer(id: 2, pinching: true, began: true, pos: pb)], t), dt: dt, size: size); t += dt
            for _ in 0..<10 { pb.x += 0.01; obj.step(frame([pointer(id: 1, pinching: true, pos: pa), pointer(id: 2, pinching: true, pos: pb)], t), dt: dt, size: size); t += dt }
            movesOK = movesOK && obj.objectScale > 1.3
            moves["twoHandScale"] = Double((obj.objectScale * 100).rounded() / 100)
        }
        moves["pass"] = movesOK
        out["objectMoves"] = moves
        do {   // a fist returns the object to where the pinch took it
            var t = home()
            let p0 = obj.objectPosition
            obj.step(frame([pointer(space: start, pinching: true, began: true)], t), dt: dt, size: size); t += dt
            for k in 1...40 { obj.step(frame([pointer(space: start + SIMD3(0.003 * Double(k), 0, 0), pinching: true)], t), dt: dt, size: size); t += dt }
            let moved = simd_length(obj.objectPosition - p0)
            obj.step(frame([pointer(space: start, pinching: false, ended: true, release: .zero, asFist: true)], t), dt: dt, size: size)
            let back = simd_length(obj.objectPosition - p0)
            out["objectFist"] = ["movedWhileHeld": Double(moved), "fromOriginAfter": Double(back), "pass": moved > 0.3 && back < 0.01]
        }

        // the hand's shadow lies straight under the hand, and grows (softer) as the hand rises
        do {
            let tpl: [Float] = [0.5, 0.8, 0.42, 0.75, 0.37, 0.7, 0.34, 0.65, 0.32, 0.6, 0.45, 0.6, 0.44, 0.52, 0.44, 0.47, 0.44, 0.43,
                                0.5, 0.58, 0.5, 0.5, 0.5, 0.45, 0.5, 0.4, 0.55, 0.6, 0.56, 0.52, 0.56, 0.47, 0.56, 0.43,
                                0.6, 0.63, 0.62, 0.57, 0.63, 0.53, 0.64, 0.5]
            var lm = SIMD64<Float>(repeating: 0)
            for i in 0..<21 { lm[3 * i] = tpl[2 * i]; lm[3 * i + 1] = tpl[2 * i + 1] }
            let hand = WireHand(presence: 1, handednessRaw: 0.9, landmarks: lm)
            func shadowAt(height: Double) -> (off: Float, radius: Float, onFloor: Bool) {
                let phys = PhysicsDemo()
                var t = 0.0
                var p = pointer(space: SIMD3(0.05, height, 0.02), pinching: false)
                p.hand = hand
                for _ in 0..<90 { phys.step(frame([p], t), dt: dt, size: size); t += dt }
                guard let v = phys.hands.shown(for: p.id) else { return (99, 0, false) }
                let a = phys.mapping.scene(SIMD3(0.05, height, 0.02))
                return (simd_length(SIMD2(v.shadowCentre.x - a.x, v.shadowCentre.z - a.z)), v.shadowRadius, abs(v.shadowCentre.y) < 0.01)
            }
            let low = shadowAt(height: 0.15), high = shadowAt(height: 0.35)
            out["handShadow"] = ["offsetLow": Double(low.off), "offsetHigh": Double(high.off), "radiusLow": Double(low.radius), "radiusHigh": Double(high.radius),
                                 "pass": low.off < 0.05 && high.off < 0.05 && high.radius > low.radius && low.onFloor && high.onFloor]
        }
        return out
    }
}
