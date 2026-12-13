// Does a map snapshot of a place, made off screen, make a map view show that place sooner? (Ledger A-4.)
// Each place is either shown cold or after a snapshot of it; what is timed is the map view saying it is fully
// rendered. Use places this Mac has never shown: MapKit keeps what it fetched on disk, so a place can be cold once.
//
//   swiftc -O -o probe main.swift
//   ./probe [satellite] <name>:<lat>:<lon>:cold|warm ...
//
// It opens a small window with a map and asks Apple's map service for the places named; nothing else.
import AppKit
import MapKit

final class D: NSObject, MKMapViewDelegate {
    var onRendered: ((Bool) -> Void)?
    func mapViewDidFinishRenderingMap(_ m: MKMapView, fullyRendered: Bool) { onRendered?(fullyRendered) }
}
struct Place { let name: String, lat: Double, lon: Double }
let size = NSSize(width: 1210, height: 796)
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let w = NSWindow(contentRect: NSRect(origin: NSPoint(x: 60, y: 60), size: size), styleMask: [.titled], backing: .buffered, defer: false)
let map = MKMapView(frame: NSRect(origin: .zero, size: size))
let d = D()
map.delegate = d
map.showsUserLocation = false
w.contentView!.addSubview(map)
w.orderFrontRegardless()

func camera(_ p: Place) -> MKMapCamera {
    MKMapCamera(lookingAtCenter: CLLocationCoordinate2D(latitude: p.lat, longitude: p.lon), fromDistance: 30_000, pitch: 0, heading: 0)
}
func config(_ satellite: Bool) -> MKMapConfiguration { satellite ? MKHybridMapConfiguration(elevationStyle: .flat) : MKStandardMapConfiguration(elevationStyle: .flat) }
func now() -> Double { ProcessInfo.processInfo.systemUptime }

/// Shows `p` and calls back with the seconds until the map view says it is fully rendered (10 s at most).
func show(_ p: Place, then done: @escaping (Double) -> Void) {
    let t0 = now()
    var finished = false
    d.onRendered = { full in
        guard full, !finished else { return }
        finished = true; d.onRendered = nil
        done(now() - t0)
    }
    map.setCamera(camera(p), animated: false)
    DispatchQueue.main.asyncAfter(deadline: .now() + 10) { if !finished { finished = true; d.onRendered = nil; done(-1) } }
}
func snapshot(_ p: Place, satellite: Bool, then done: @escaping (Double) -> Void) {
    let o = MKMapSnapshotter.Options()
    o.camera = camera(p); o.size = size; o.preferredConfiguration = config(satellite)
    let t0 = now()
    let s = MKMapSnapshotter(options: o)
    s.start(with: .global(qos: .utility)) { snap, err in
        DispatchQueue.main.async { _ = s; done(snap == nil ? -1 : now() - t0) }
    }
}
func wait(_ s: Double, _ f: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: f) }

let args = CommandLine.arguments
let satellite = args.contains("satellite")
// name:lat:lon:cold|warm
let tests: [(Place, Bool)] = args.dropFirst().filter { $0.contains(":") }.map {
    let f = $0.split(separator: ":").map(String.init)
    return (Place(name: f[0], lat: Double(f[1])!, lon: Double(f[2])!), f[3] == "warm")
}
map.preferredConfiguration = config(satellite)
var i = 0
func next() {
    guard i < tests.count else { print("done"); exit(0) }
    let (p, warm) = tests[i]; i += 1
    if warm {
        snapshot(p, satellite: satellite) { ts in
            wait(1) { show(p) { t in print(String(format: "%@ %@ after a snapshot (which took %.2f s): fully rendered in %.2f s", satellite ? "satellite" : "standard", p.name, ts, t)); wait(2, next) } }
        }
    } else {
        show(p) { t in print(String(format: "%@ %@ cold: fully rendered in %.2f s", satellite ? "satellite" : "standard", p.name, t)); wait(2, next) }
    }
}
// the first place (never measured) settles the view
show(Place(name: "start", lat: 37.795, lon: -122.43)) { _ in wait(2, next) }
app.run()
