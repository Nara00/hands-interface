import MapKit
import Network
import SwiftUI
import simd

/// The Map screen's logic: an Apple map the hands move.
///
/// * One hand pinching grabs the map: the map point that was under the hand where the fingers began to close
///   (`pressPos`) stays under what a dragged thing follows (`dragPos`) while the hand moves.
/// * Opening the fingers while moving lets the map glide on with the reader's release velocity and settle,
///   decaying 0.998 per millisecond (research digest, "Throws"): it comes to rest `v/1000 · d/(1-d)` further on.
///   A release slower than `stillSpeed` does not glide.
/// * Two hands pinching zoom by the ratio of their distance and turn by the angle between them, about the
///   point between them, which still pans. Every change in who holds the map (a second hand joins, one lets
///   go) takes the map as it is at that moment, so nothing jumps.
/// * A pinch that ends `cancelled` (the hand was lost, or the pinch was a fist closing) lets go where the map
///   is, with no glide.
/// * The buttons (an `AirControls` bar) zoom in and out about the centre (eased over 0.3 s), switch the map's
///   style and tilt, and fly to a few places; the same are offered to the palm-up menu.
///
/// The camera is `MapCamera`, which knows nothing of MapKit; `step` applies it to the map view once per
/// display frame, without animation.
@MainActor @Observable final class MapDemo: DemoActions {
    enum Style: String { case standard, satellite }
    struct Place { let id: String, title: String, lat: Double, lon: Double, span: Double }

    static let start = Place(id: "sf", title: "San Francisco", lat: 37.795, lon: -122.43, span: 30_000)
    static let places = [
        Place(id: "ba", title: "Buenos Aires", lat: -34.600, lon: -58.395, span: 22_000),
        Place(id: "rio", title: "Rio", lat: -22.950, lon: -43.205, span: 24_000),
        Place(id: "ny", title: "New York", lat: 40.735, lon: -73.990, span: 16_000),
    ]
    /// The momentum's decay per millisecond (digest) and the slowest release that glides, points per second.
    /// `stillSpeed` is a guess: nobody has tried it with live hands.
    static let decay = 0.998, stillSpeed = 60.0
    /// Pitch when tilted, degrees; the eased zoom's and tilt's durations, seconds.
    static let tiltPitch = 45.0, zoomTime = 0.3, tiltTime = 0.6

    // --- what the view observes (changes rarely)
    private(set) var style = Style.standard
    private(set) var tilted = false
    /// Tilted, the map shows terrain and buildings in 3D (MapKit's realistic elevation).
    @ObservationIgnored private(set) var realistic3D = true
    /// No network path, or MapKit said it could not load the map.
    private(set) var offline = false
    private(set) var loadFailed = false
    /// The camera's heading for the compass, in steps of a degree (so SwiftUI redraws it only while it turns).
    private(set) var north = 0.0
    let bar: AirControls

    // --- per frame (not observed: the map view is driven from `step`, not through SwiftUI)
    @ObservationIgnored private(set) var camera = MapCamera.looking(at: start.lat, start.lon, span: start.span, width: 1280)
    @ObservationIgnored private var size = CGSize.zero
    @ObservationIgnored private var placedFor = CGSize.zero
    /// Screen points per second the map glides with (no hand holds it).
    @ObservationIgnored private(set) var momentum = CGPoint.zero
    /// The glide the last release left with (points per second), for the self-check.
    @ObservationIgnored private(set) var releasedWith = CGPoint.zero

    /// One pinch holding the map, under its `pinchKey`.
    struct Hold {
        var order: Int
        var lastCursor: CGPoint
        var lastSpace: SIMD3<Double>
        /// Palm cursor path on the canvas (points) and palm path over the desk in the canvas plane (metres, x and
        /// z): their ratio maps the reader's release velocity onto the screen (as `BoardDemo` does).
        var pathPx = 0.0, pathMetres = 0.0
    }
    /// What the holding hands keep in place: one hand, the world point under it; two, the world point under
    /// their midpoint and the camera's scale and heading when the pair formed.
    struct Anchor {
        var keys: [Int]
        var world: SIMD2<Double>
        var distance0 = 0.0, scale0 = 0.0, heading0 = 0.0
        var angle0 = 0.0, lastAngle = 0.0, turned = 0.0
    }
    @ObservationIgnored private(set) var holds: [Int: Hold] = [:]
    @ObservationIgnored private(set) var anchor: Anchor?
    @ObservationIgnored private var holdOrder = 0

    // --- animations driven from `step`
    @ObservationIgnored private var zoom: (from: Double, to: Double, t: Double)?
    @ObservationIgnored private var tilt: (from: Double, to: Double, t: Double)?
    @ObservationIgnored private(set) var flight: MapFlight?

    // --- the map view (none in the self-check)
    /// Made once, at launch (`preload`), and kept for the app's life: making it holds the main thread about
    /// 140 ms, and a place it has never shown takes it 1.4 to 2.4 s to draw (ledger A-4), so a view made when
    /// the screen opens stalls and then shows an empty grid. Until the Map screen takes it, it waits in the
    /// window behind the other screens (`MapParking`), showing where the map starts.
    @ObservationIgnored private(set) var mapView: MKMapView?
    @ObservationIgnored private var delegate: MapDelegate?
    @ObservationIgnored private weak var parking: NSView?
    /// The places still to fetch off screen, and the snapshot that is fetching one (`warm`).
    @ObservationIgnored private var toWarm: [MKMapSnapshotter.Options] = []
    @ObservationIgnored private var warming: MKMapSnapshotter?
    @ObservationIgnored private var warmStarted = false
    @ObservationIgnored private var applied: MapCamera?
    /// The camera MapKit reported right after the last apply: a different one later means its own (mouse)
    /// gestures moved it.
    @ObservationIgnored private var appliedMK: (lat: Double, lon: Double, distance: Double, heading: Double, pitch: Double)?
    /// MapKit's camera distance (metres, along the line of sight) is `focal · metres per point` at the centre:
    /// `focal` is measured on the map view whenever its size changes (`calibrate`). The first value is what was
    /// measured on a 1280-point-wide window; see `calibrate`.
    @ObservationIgnored private(set) var focal = 0.0
    @ObservationIgnored private var calibratedFor = CGSize.zero
    @ObservationIgnored private var calibrations = 0
    @ObservationIgnored private var monitor: NWPathMonitor?
    @ObservationIgnored private var debugWhere = 0.0
    /// Where the anchor should be drawn on this frame (the hand, or the two hands' midpoint).
    @ObservationIgnored private var heldAt: CGPoint?
    @ObservationIgnored private var debugErr = (n: 0, sum: 0.0, worst: 0.0, since: 0.0)

    init() {
        bar = AirControls(edge: .bottom, items: [
            .init(id: "zoomIn", title: "Zoom in", symbol: "plus.magnifyingglass"),
            .init(id: "zoomOut", title: "Zoom out", symbol: "minus.magnifyingglass"),
            .init(id: "style", title: "Satellite", symbol: "globe.americas"),
            .init(id: "tilt", title: "3D", symbol: "building.2"),
        ] + Self.places.map { .init(id: $0.id, title: $0.title, symbol: "airplane") })
        bar.onPress = { [weak self] id in self?.command(id) }
        // for measuring runs: AIRCONTROL_MAP="satellite,3d" starts in those modes ("nowarm": no places fetched off screen)
        let opts = ProcessInfo.processInfo.environment["AIRCONTROL_MAP"] ?? ""
        if opts.contains("satellite") { style = .satellite }
        if opts.contains("3d") { tilted = true; camera.pitch = Self.tiltPitch }
        if opts.contains("flatelevation") { realistic3D = false }
        syncBar()
    }

    // MARK: DemoActions

    func reset() {
        letGo()
        zoom = nil; tilt = nil; flight = nil
        if style != .standard { style = .standard }
        if tilted { tilted = false }
        restyle()
        placedFor = .zero                       // placed again at the next step, for the canvas's width
        if size.width > 0 { placeStart() }
    }

    var menuItems: [MenuItem] {
        [MenuItem(id: "zoomIn", title: "Zoom in", symbol: "plus.magnifyingglass"),
         MenuItem(id: "zoomOut", title: "Zoom out", symbol: "minus.magnifyingglass"),
         MenuItem(id: "style", title: style == .standard ? "Satellite" : "Map", symbol: style == .standard ? "globe.americas" : "map"),
         MenuItem(id: "tilt", title: tilted ? "Flat" : "3D", symbol: tilted ? "square" : "building.2"),
         MenuItem(id: "ba", title: "Buenos Aires", symbol: "airplane"),
         MenuItem(id: "ny", title: "New York", symbol: "airplane")]
    }
    func perform(_ item: MenuItem) { command(item.id) }

    func cancelInteraction() {
        letGo()
        bar.cancel()
    }

    // MARK: commands

    func command(_ id: String) {
        switch id {
        case "zoomIn", "zoomOut":
            letGo(); flight = nil
            let now = log2(camera.scale)
            let target = (zoom?.to ?? now) + (id == "zoomIn" ? 1 : -1)
            zoom = (now, min(max(target, log2(MapCamera.minScale)), log2(MapCamera.maxScale)), 0)
        case "style":
            style = style == .standard ? .satellite : .standard
            mapView?.preferredConfiguration = configuration
        case "north":
            letGo(); zoom = nil
            var to = camera; to.heading = 0
            flight = MapFlight(from: camera, to: to, viewWidth: Double(max(size.width, 1)))
        case "tilt":
            tilted.toggle()
            tilt = (camera.pitch, tilted ? Self.tiltPitch : 0, 0)
            flight = nil
            mapView?.preferredConfiguration = configuration
        default:
            guard let p = Self.places.first(where: { $0.id == id }) else { return }
            letGo(); zoom = nil
            let to = MapCamera.looking(at: p.lat, p.lon, span: p.span, width: Double(max(size.width, 1)), pitch: camera.pitch)
            flight = MapFlight(from: camera, to: to, viewWidth: Double(max(size.width, 1)))
        }
        syncBar()
    }

    private func restyle() {
        mapView?.preferredConfiguration = configuration
        syncBar()
    }

    private func syncBar() {
        for i in bar.items.indices {
            switch bar.items[i].id {
            case "style":
                bar.items[i].isOn = style == .satellite
            case "tilt":
                bar.items[i].isOn = tilted
            default: break
            }
        }
    }

    private func placeStart() {
        let s = Self.start
        camera = .looking(at: s.lat, s.lon, span: s.span, width: Double(size.width), pitch: tilted ? Self.tiltPitch : 0)
        placedFor = size
    }

    /// The hands let go of the map where it is: no glide.
    private func letGo() {
        holds = [:]; anchor = nil; momentum = .zero
    }

    // MARK: frame

    func step(_ input: InputFrame, dt: Double, size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        if placedFor == .zero { self.size = size; placeStart() }
        self.size = size
        let frame = bar.update(input, size: size)
        adoptMapGestures()
        hands(frame, dt: dt)
        animate(dt: dt)
        let h = (camera.heading * 180 / .pi).rounded() * .pi / 180
        if h != north { north = h }
        apply(frame)
        warmOnce()
    }

    private func pointer(_ key: Int, _ f: InputFrame) -> Pointer? { f.pointers.first { $0.pinchKey == key } }

    private func hands(_ f: InputFrame, dt: Double) {
        heldAt = nil
        var changed = false
        var fresh: [Int: CGPoint] = [:]               // new pinches: where they took hold (their press point)
        // a pair whose hand opens on this frame finishes with both hands as they are now (not when one is lost)
        if let a = anchor, a.keys.count == 2, let pa = pointer(a.keys[0], f), let pb = pointer(a.keys[1], f) {
            func opens(_ p: Pointer) -> Bool { p.ended && !p.cancelled }
            func trusted(_ p: Pointer) -> Bool { p.isPinching || opens(p) }
            if (opens(pa) || opens(pb)) && trusted(pa) && trusted(pb) { hold(f) }
        }
        for p in f.pointers {
            let key = p.pinchKey
            if p.ended, holds[key] != nil {
                if holds.count == 1, !p.cancelled, let h = holds[key] {
                    // the fingers opened: the last pose, then the glide the hand left with
                    hold(f)
                    let v = Self.screenVelocity(p.releaseVelocity ?? .zero, hold: h, space: p.space, size: size)
                    momentum = v.length >= Self.stillSpeed ? v : .zero
                    releasedWith = momentum
                }
                holds[key] = nil; changed = true
                continue
            }
            if p.began, !p.ended, p.isPinching, holds[key] == nil, holds.count < 2 {
                holdOrder += 1
                holds[key] = Hold(order: holdOrder, lastCursor: p.px(size), lastSpace: p.space)
                fresh[key] = p.pressPx(size)
                momentum = .zero; zoom = nil; flight = nil
                changed = true
            }
        }
        // a pinch no longer held whose end was not seen: let go where it is
        let live = Set(f.pointers.filter(\.isPinching).map(\.pinchKey))
        for key in holds.keys where !live.contains(key) { holds[key] = nil; changed = true }
        if changed { rebase(f, fresh) }
        hold(f)
        // the path each holding hand has made, for its release velocity
        for (key, var h) in holds {
            guard let p = pointer(key, f) else { continue }
            let c = p.px(size)
            h.pathPx += Double((c - h.lastCursor).length)
            h.pathMetres += simd_length(SIMD2(p.space.x - h.lastSpace.x, p.space.z - h.lastSpace.z))
            h.lastCursor = c; h.lastSpace = p.space
            holds[key] = h
        }
    }

    /// Takes the map as it is now for the hands that hold it now.
    private func rebase(_ f: InputFrame, _ fresh: [Int: CGPoint]) {
        let keys = holds.sorted { $0.value.order < $1.value.order }.map(\.key)
        switch keys.count {
        case 1:
            let k = keys[0]
            guard let at = fresh[k] ?? pointer(k, f)?.dragPx(size) else { anchor = nil; return }
            anchor = Anchor(keys: keys, world: worldAt(at))
        case 2:
            guard let pa = pointer(keys[0], f), let pb = pointer(keys[1], f) else { anchor = nil; return }
            let a = pa.dragPx(size), b = pb.dragPx(size)
            let m = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
            let ang = atan2(Double(b.y - a.y), Double(b.x - a.x))
            anchor = Anchor(keys: keys, world: worldAt(m), distance0: max(Double((b - a).length), 1),
                            scale0: camera.scale, heading0: camera.heading, angle0: ang, lastAngle: ang)
        default:
            anchor = nil
        }
    }

    /// The camera that keeps the anchor under the hands as they are on this frame.
    private func hold(_ f: InputFrame) {
        guard var a = anchor else { return }
        if a.keys.count == 1 {
            guard let p = pointer(a.keys[0], f) else { return }
            camera.place(a.world, at: p.dragPx(size), in: size)
            heldAt = p.dragPx(size)
        } else {
            guard let pa = pointer(a.keys[0], f), let pb = pointer(a.keys[1], f) else { return }
            let pA = pa.dragPx(size), pB = pb.dragPx(size)
            let d = Double((pB - pA).length)
            guard d >= 1 else { return }
            let ang = atan2(Double(pB.y - pA.y), Double(pB.x - pA.x))
            a.turned += angleDelta(ang, a.lastAngle); a.lastAngle = ang     // unwrapped: more than half a turn is fine
            anchor = a
            camera.scale = MapCamera.clampScale(a.scale0 * d / a.distance0)
            camera.heading = a.heading0 - a.turned                          // the map turns with the hands
            camera.place(a.world, at: CGPoint(x: (pA.x + pB.x) / 2, y: (pA.y + pB.y) / 2), in: size)
            heldAt = CGPoint(x: (pA.x + pB.x) / 2, y: (pA.y + pB.y) / 2)
        }
    }

    /// The reader's velocity (metres per second, user axes) on the screen, in points per second: the hand's x is
    /// the canvas's x and its z (towards the user) the canvas's y, at the scale measured on this hold (palm cursor
    /// path over palm path, once the palm has moved 2 cm) or the nominal one before that (`BoardDemo.boardVelocity`).
    static func screenVelocity(_ v: SIMD3<Double>, hold h: Hold, space: SIMD3<Double>, size: CGSize) -> CGPoint {
        guard v.x.isFinite, v.z.isFinite, v.x != 0 || v.z != 0 else { return .zero }
        let nominal = Double(size.width) / (0.7 * max(space.y, 0.08) / SpatialEstimator.focalPerWidth)
        let perMetre = h.pathMetres >= 0.02 ? h.pathPx / h.pathMetres : nominal
        return CGPoint(x: v.x * perMetre, y: v.z * perMetre)
    }

    private func animate(dt: Double) {
        if holds.isEmpty, momentum != .zero {
            // per millisecond: v ← v·d, and the map moves v/1000 each millisecond, summed over this frame
            let d = Self.decay, dn = pow(d, dt * 1000)
            camera.pan(by: momentum * CGFloat(d * (1 - dn) / (1 - d) / 1000))
            momentum = momentum * CGFloat(dn)
            if momentum.length < 2 {                   // what is left of the glide, at once (under a point)
                camera.pan(by: momentum * CGFloat(d / (1 - d) / 1000))
                momentum = .zero
            }
        }
        if var z = zoom {
            z.t += dt
            let t = min(z.t / Self.zoomTime, 1), e = 1 - pow(1 - t, 3)
            camera.scale = MapCamera.clampScale(exp2(z.from + (z.to - z.from) * e))
            zoom = t >= 1 ? nil : z
        }
        if var p = tilt {
            p.t += dt
            let t = min(p.t / Self.tiltTime, 1), e = t * t * (3 - 2 * t)
            camera.pitch = p.from + (p.to - p.from) * e
            tilt = t >= 1 ? nil : p
        }
        if var fl = flight {
            fl.elapsed += dt
            let pitch = camera.pitch
            camera = fl.camera
            if tilt != nil { camera.pitch = pitch }
            flight = fl.done ? nil : fl
        }
    }

    // MARK: the map view

    /// At launch (the app's model calls it; the self-check never does): makes the map view.
    func preload() {
        guard mapView == nil else { return }
        let v = MKMapView(frame: NSRect(x: 0, y: 0, width: 1210, height: 796))
        v.showsUserLocation = false                 // never: the demo does not ask where the user is
        v.showsCompass = false                      // under the sensor inset there: `MapCompass` instead
        v.showsZoomControls = false
        v.showsPitchControl = false
        v.showsScale = false
        v.autoresizingMask = [.width, .height]
        let d = MapDelegate(self)
        v.delegate = d
        delegate = d
        v.preferredConfiguration = configuration
        mapView = v
        let m = NWPathMonitor()
        m.pathUpdateHandler = { [weak self] path in
            let down = path.status != .satisfied
            DispatchQueue.main.async { if self?.offline != down { self?.offline = down } }
        }
        m.start(queue: DispatchQueue(label: "map.network"))
        monitor = m
    }

    /// Puts the map view in `host`, filling it: the Map screen's place, or the waiting place.
    func move(to host: NSView) {
        guard let v = mapView, v.superview !== host else { return }
        v.frame = host.bounds
        host.addSubview(v)                          // (which takes it from where it was)
    }
    /// The waiting place came to be: the map view goes there unless the Map screen has it.
    func park(in host: NSView) {
        parking = host
        if mapView?.superview == nil { move(to: host) }
    }
    /// The Map screen is gone: back to the waiting place.
    func leave(_ host: NSView) {
        if mapView?.superview === host, let parking { move(to: parking) }
    }
    /// The waiting map view has its size: it shows the start (or where the hands left it) at the scale the
    /// screen will want, measured (`calibrate`), so opening the screen changes nothing. Then the places the
    /// buttons lead to are fetched.
    func settle(in size: CGSize) {
        guard size.width > 0, size.height > 0, let v = mapView, v.superview === parking else { return }
        self.size = size
        if placedFor == .zero { placeStart() }
        for _ in 0..<4 { apply(.empty) }            // each one measures once, until the scale is right
        warmOnce()
    }
    func mapLoaded(_ ok: Bool) { if loadFailed == ok { loadFailed = !ok } }

    /// Fetches, off screen and one at a time, what the buttons lead to: every place at the span a flight lands
    /// on and wider (the way there), as a map and as satellite, flat and tilted. A map view shows a place a
    /// snapshot was made of in 0.15 to 0.35 s; one it has never shown takes 1.4 to 2.4 s (ledger A-4). Nothing
    /// here knows where the user is: the places are the fixed list above.
    private func warmOnce() {
        // (once the view's scale is measured: the snapshots are asked for by the camera's distance)
        guard !warmStarted, mapView != nil, calibrations >= 4 else { return }
        warmStarted = true
        guard !(ProcessInfo.processInfo.environment["AIRCONTROL_MAP"] ?? "").contains("nowarm") else { return }
        let all = [Self.start] + Self.places
        func options(_ p: Place, _ times: Double, _ style: Style, pitch: Double) -> MKMapSnapshotter.Options {
            let c = MapCamera.looking(at: p.lat, p.lon, span: p.span * times, width: Double(size.width))
            let o = MKMapSnapshotter.Options()
            o.camera = MKMapCamera(lookingAtCenter: CLLocationCoordinate2D(latitude: p.lat, longitude: p.lon),
                                   fromDistance: focal * c.metresPerPoint, pitch: CGFloat(pitch), heading: 0)
            o.size = size
            let elevation: MKMapConfiguration.ElevationStyle = pitch > 0 && realistic3D ? .realistic : .flat
            o.preferredConfiguration = style == .standard ? MKStandardMapConfiguration(elevationStyle: elevation)
                                                          : MKHybridMapConfiguration(elevationStyle: elevation)
            return o
        }
        toWarm = []
        for style in [Style.standard, .satellite] {
            for times in [1, 4, 16, 64, 0.5] { toWarm += all.map { options($0, times, style, pitch: 0) } }
        }
        for style in [Style.standard, .satellite] { toWarm += all.map { options($0, 1, style, pitch: Self.tiltPitch) } }
        dlog("MAP warming \(toWarm.count) views off screen")
        warmNext(started: hostNow(), done: 0)
    }

    private func warmNext(started: Double, done: Int) {
        guard !toWarm.isEmpty else {
            warming = nil
            dlog(String(format: "MAP warmed: %d views in %.1f s", done, hostNow() - started))
            return
        }
        let s = MKMapSnapshotter(options: toWarm.removeFirst())
        warming = s
        s.start(with: .global(qos: .utility)) { [weak self] snapshot, _ in
            DispatchQueue.main.async {
                // (no network, or MapKit refused: the rest would fail the same way)
                if snapshot == nil { self?.toWarm = []; dlog("MAP warming stopped: a view could not be fetched") }
                self?.warmNext(started: started, done: done + (snapshot == nil ? 0 : 1))
            }
        }
    }

    /// What the map view should be configured with (style and elevation).
    var configuration: MKMapConfiguration {
        let elevation: MKMapConfiguration.ElevationStyle = tilted && realistic3D ? .realistic : .flat
        switch style {
        case .standard: return MKStandardMapConfiguration(elevationStyle: elevation)
        case .satellite: return MKHybridMapConfiguration(elevationStyle: elevation)
        }
    }

    /// MapKit's own gestures (the mouse, the trackpad) moved the map: the camera becomes what it shows, unless a
    /// hand or an animation is moving it.
    private func adoptMapGestures() {
        guard let v = mapView, let last = appliedMK, focal > 0, holds.isEmpty, momentum == .zero, zoom == nil, tilt == nil, flight == nil
        else { return }
        let c = v.camera
        let moved = abs(c.centerCoordinate.latitude - last.lat) > 1e-9 || abs(c.centerCoordinate.longitude - last.lon) > 1e-9
            || abs(c.centerCoordinateDistance / last.distance - 1) > 1e-4 || abs(angleDelta(c.heading * .pi / 180, last.heading * .pi / 180)) > 1e-4
            || abs(c.pitch - last.pitch) > 0.01
        guard moved else { return }
        var cam = camera
        cam.center = MapCamera.mercator(lat: c.centerCoordinate.latitude, lon: c.centerCoordinate.longitude)
        cam.heading = c.heading * .pi / 180
        cam.pitch = c.pitch
        cam.scale = MapCamera.clampScale(focal * MapCamera.earth * cos(c.centerCoordinate.latitude * .pi / 180) / c.centerCoordinateDistance)
        camera = cam
        applied = cam
        appliedMK = (c.centerCoordinate.latitude, c.centerCoordinate.longitude, c.centerCoordinateDistance, c.heading, c.pitch)
    }

    /// The camera onto the map view, without animation, if it changed.
    private func apply(_ f: InputFrame) {
        guard let v = mapView, v.bounds.width > 0, v.bounds.height > 0 else { return }
        if focal <= 0 { focal = Self.focalGuess(v.bounds.size) }
        if v.bounds.size != calibratedFor { calibrations = 0; calibratedFor = v.bounds.size; applied = nil }
        guard camera != applied else { return }
        let ll = MapCamera.latLon(camera.center)
        let distance = focal * camera.metresPerPoint
        let mk = MKMapCamera(lookingAtCenter: CLLocationCoordinate2D(latitude: ll.lat, longitude: ll.lon), fromDistance: distance,
                             pitch: CGFloat(camera.pitch), heading: camera.heading * 180 / .pi)
        v.setCamera(mk, animated: false)
        applied = camera
        let c = v.camera
        appliedMK = (c.centerCoordinate.latitude, c.centerCoordinate.longitude, c.centerCoordinateDistance, c.heading, c.pitch)
        if calibrations < 4 { calibrate(v, wanted: distance) }
        if camera.pitch > 0.5, let a = anchor, let target = heldAt { correctPerspective(v, a.world, target) }
        if debugReplay { measure(v, f) }
        if debugReplay, f.time - debugWhere > 2 {
            debugWhere = f.time
            let ll = MapCamera.latLon(camera.center)
            dlog(String(format: "MAP at %.4f, %.4f, %.0f m across, heading %.0f, pitch %.0f, %@", ll.lat, ll.lon, camera.metresPerPoint * Double(size.width),
                        camera.heading * 180 / .pi, camera.pitch, style.rawValue))
        }
    }

    /// The world point drawn at canvas point `p`: the flat model's, or, tilted, MapKit's own (the model does not
    /// know the perspective), if the map view shows the model's camera and the point is on the ground.
    private func worldAt(_ p: CGPoint) -> SIMD2<Double> {
        if camera.pitch > 0.5, let v = mapView, applied == camera {
            let q = v.isFlipped ? p : CGPoint(x: p.x, y: v.bounds.height - p.y)
            let c = v.convert(q, toCoordinateFrom: v)
            if CLLocationCoordinate2DIsValid(c) { return MapCamera.mercator(lat: c.latitude, lon: c.longitude) }
        }
        return camera.toWorld(p, in: size)
    }

    /// MapKit's drawing of world point `w`, in canvas points.
    private func drawn(_ v: MKMapView, _ w: SIMD2<Double>) -> CGPoint {
        let ll = MapCamera.latLon(w)
        var q = v.convert(CLLocationCoordinate2D(latitude: ll.lat, longitude: ll.lon), toPointTo: v)
        if !v.isFlipped { q.y = v.bounds.height - q.y }
        return q
    }

    /// Tilted, the flat model puts the held point near, not under, the hand: moves the centre until MapKit draws
    /// it under the hand (Newton steps on MapKit's own projection; moving the centre by Δ moves the drawing of a
    /// ground point as moving the point by -Δ does).
    private func correctPerspective(_ v: MKMapView, _ w: SIMD2<Double>, _ target: CGPoint) {
        for _ in 0..<3 {
            let d = drawn(v, w), e = d - target
            guard e.length > 0.25, e.length.isFinite else { break }
            let eps = 20 / camera.scale
            let dx = (drawn(v, w + SIMD2(eps, 0)) - d) * CGFloat(1 / eps), dy = (drawn(v, w + SIMD2(0, eps)) - d) * CGFloat(1 / eps)
            let det = Double(dx.x * dy.y - dy.x * dx.y)
            guard abs(det) > 1e-9, det.isFinite else { break }
            let step = SIMD2(Double(dy.y * e.x - dy.x * e.y), Double(-dx.y * e.x + dx.x * e.y)) / det
            guard simd_length(step) * camera.scale < 400 else { break }      // (the hand above the horizon)
            camera.center += step
            let ll = MapCamera.latLon(camera.center)
            let c = v.camera
            c.centerCoordinate = CLLocationCoordinate2D(latitude: ll.lat, longitude: ll.lon)
            v.setCamera(c, animated: false)
        }
        applied = camera
        let c = v.camera
        appliedMK = (c.centerCoordinate.latitude, c.centerCoordinate.longitude, c.centerCoordinateDistance, c.heading, c.pitch)
    }

    /// A first guess for `focal` before the first measurement (MapKit's vertical field of view is not
    /// documented); `calibrate` replaces it on the first frame.
    static func focalGuess(_ size: CGSize) -> Double { Double(size.height) * 1.2 }

    /// Measures the scale the map view actually shows at its centre, along the screen's horizontal (square to the
    /// line of sight, so it holds when tilted), with `convert(_:toPointTo:)`, and corrects `focal` by the error.
    /// Not when MapKit did not take the distance asked for (it clamps its own zoom range).
    private func calibrate(_ v: MKMapView, wanted distance: Double) {
        guard abs(v.camera.centerCoordinateDistance / distance - 1) < 1e-3 else {
            dlog(String(format: "MAP calib: MapKit took distance %.0f m for %.0f m asked: not measured", v.camera.centerCoordinateDistance, distance))
            return
        }
        let probe = 200.0                                           // points either side of the centre
        let dw = MapCamera.rotate(SIMD2(probe, 0), camera.heading) / camera.scale
        func pt(_ w: SIMD2<Double>) -> CGPoint {
            let ll = MapCamera.latLon(w)
            return v.convert(CLLocationCoordinate2D(latitude: ll.lat, longitude: ll.lon), toPointTo: v)
        }
        let a = pt(camera.center - dw), b = pt(camera.center + dw), c = pt(camera.center)
        let shown = Double((b - a).length) / (2 * probe)            // shown points per model point
        guard shown.isFinite, shown > 0.05 else { return }
        calibrations += 1
        let before = focal
        focal *= shown
        let mid = CGPoint(x: v.bounds.midX, y: v.bounds.midY)
        dlog(String(format: "MAP calib %d: view %.0fx%.0f (canvas %.0fx%.0f, flipped %@), distance %.0f m, lat %.3f, pitch %.0f, heading %.0f: shown/model %.5f, focal %.2f -> %.2f pt (%.4f x view height); centre drawn at (%.1f, %.1f), view centre (%.1f, %.1f); screen-right probe drawn at (%.1f, %.1f)",
                    calibrations, v.bounds.width, v.bounds.height, size.width, size.height, v.isFlipped ? "yes" : "no", distance, camera.latitude,
                    camera.pitch, camera.heading * 180 / .pi, shown, before, focal, focal / Double(v.bounds.height), c.x, c.y, mid.x, mid.y, b.x, b.y))
        if abs(shown - 1) > 1e-3 { applied = nil } else { calibrations = 4 }   // again next frame, or done
    }

    /// Debug: how far the map point a hand holds is drawn from the hand (MapKit's own projection, in canvas
    /// points), logged once a second while a hand holds the map.
    private func measure(_ v: MKMapView, _ f: InputFrame) {
        guard let a = anchor, a.keys.count == 1, let p = pointer(a.keys[0], f) else { return }
        let ll = MapCamera.latLon(a.world)
        var q = v.convert(CLLocationCoordinate2D(latitude: ll.lat, longitude: ll.lon), toPointTo: v)
        if !v.isFlipped { q.y = v.bounds.height - q.y }
        let e = Double((q - p.dragPx(size)).length)
        debugErr.n += 1; debugErr.sum += e; debugErr.worst = max(debugErr.worst, e)
        if f.time - debugErr.since > 1 {
            dlog(String(format: "MAP hold: %d frames, held point drawn %.2f pt from the hand on average, %.2f at worst (pitch %.0f)",
                        debugErr.n, debugErr.sum / Double(debugErr.n), debugErr.worst, camera.pitch))
            debugErr = (0, 0, 0, f.time)
        }
    }
}

/// The Map screen.
struct MapScreenView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let map = model.map
        DemoContainer {
            ZStack {
                Theme.backdrop
                MapKitView(demo: map)
                // the header's text stays readable over a bright map
                VStack {
                    LinearGradient(colors: [.black.opacity(0.55), .clear], startPoint: .top, endPoint: .bottom).frame(height: 130)
                    Spacer()
                }
                .allowsHitTesting(false)
            }
        } chrome: {
            ZStack {
                DemoHeader(screen: .map) { DemoToolbar(actions: map, reset: model.resetCurrentDemo) }
                AirBar(controls: map.bar)
                VStack { HStack { MapCompass(demo: map).padding(.leading, 22).padding(.top, 92); Spacer() }; Spacer() }
                if map.offline || map.loadFailed {
                    VStack {
                        Label(map.offline ? "No network: the map cannot load its tiles" : "The map could not load (no network?)",
                              systemImage: "wifi.slash")
                            .font(.system(size: 15, weight: .semibold, design: .rounded))
                            .padding(.horizontal, 16).padding(.vertical, 10)
                            .background(.ultraThinMaterial, in: Capsule())
                            .padding(.top, 96)
                        Spacer()
                    }
                    .allowsHitTesting(false)
                }
            }
        }
    }
}

/// Where north is, while the map is turned (tap it, or Reset, to turn north up again).
private struct MapCompass: View {
    let demo: MapDemo
    var body: some View {
        let h = demo.north
        Image(systemName: "location.north.fill")
            .font(.system(size: 18, weight: .bold))
            .foregroundStyle(.white, .red)
            .rotationEffect(.radians(-h))
            .frame(width: 40, height: 40)
            .background(.ultraThinMaterial, in: Circle())
            .opacity(abs(angleDelta(h, 0)) > 0.02 ? 1 : 0)
            .onTapGesture { demo.command("north") }
    }
}

/// The Map screen's place for the map view (`MapDemo.mapView`, made at launch). Its camera is set by
/// `MapDemo.step` once per display frame, its style by the demo's commands: SwiftUI only says where it is.
private struct MapKitView: NSViewRepresentable {
    let demo: MapDemo

    func makeNSView(context: Context) -> NSView {
        let host = NSView()
        demo.move(to: host)
        return host
    }
    func updateNSView(_ host: NSView, context: Context) { demo.move(to: host) }
    static func dismantleNSView(_ host: NSView, coordinator: Coordinator) { coordinator.demo.leave(host) }
    func makeCoordinator() -> Coordinator { Coordinator(demo: demo) }
    final class Coordinator { let demo: MapDemo; init(demo: MapDemo) { self.demo = demo } }
}

/// Where the map view waits while another screen is shown: in the window, at the screens' size, under an
/// opaque cover (`ContentView`). In a window it loads and draws its map; nobody sees it there.
struct MapParking: NSViewRepresentable {
    let demo: MapDemo

    func makeNSView(context: Context) -> NSView {
        let host = Host()
        host.demo = demo
        demo.park(in: host)
        return host
    }
    func updateNSView(_ host: NSView, context: Context) {}

    final class Host: NSView {
        weak var demo: MapDemo?
        override func layout() {
            super.layout()
            demo?.settle(in: bounds.size)
        }
    }
}

@MainActor private final class MapDelegate: NSObject, MKMapViewDelegate {
    weak var demo: MapDemo?
    init(_ d: MapDemo) { demo = d }
    func mapViewDidFinishLoadingMap(_ mapView: MKMapView) { demo?.mapLoaded(true); dlog("MAP loaded") }
    func mapViewDidFailLoadingMap(_ mapView: MKMapView, withError error: Error) {
        demo?.mapLoaded(false); dlog("MAP failed to load: \(error.localizedDescription)")
    }
    func mapViewDidFinishRenderingMap(_ mapView: MKMapView, fullyRendered: Bool) { dlog("MAP rendered (fully: \(fullyRendered))") }
}
