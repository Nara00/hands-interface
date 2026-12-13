import Foundation

/// Command-line arguments, for automation. Unknown arguments are ignored (Xcode and LaunchServices add their own).
///
///   --repo <dir>                 repository root (else $AIRCONTROL_REPO, else found by walking up from the app)
///   --source replay[:<folder>] | camera | net
///   --screen home|live|board|object|physics|targets|paint|particles|water|instrument|map|reader|controls
///   --workspace <name>           open a saved Desk workspace (defaults to the last one used)
///   --speed 1|0.5|0.25           replay speed
///   --seek <seconds>             replay start position
///   --desk-off                   Desk starts OFF: gestures are recorded and shown, never posted
///   --mouse                      start with the mouse fallback on
///   --snapshot <png> --after <s> write a PNG of the main window after s seconds
///   --stats <json>               with --snapshot: also write the source statistics as JSON
///   --quit                       quit after the snapshot
///   --then <screen>@<seconds>    with --snapshot: switch to that screen that long after launch (may repeat)
///   --selftest <acrec>           run a recording through engine and demos headlessly, print JSON, exit
///   --head-sim x,y,z | sweep     "screen as a window" on, with a simulated head (metres from the centred default,
///                                z positive = farther from the screen) or a 4 s left-right sweep; no camera
struct LaunchOptions {
    var repo: URL?
    var source: SourceKind?
    var replayFolder: URL?
    var screen: Screen?
    var workspace: String?
    var speed: Double?
    var seek: Double?
    var mouse = false
    /// Desk starts OFF (only shown): for recording gestures without moving the pointer.
    var deskOff = false
    var snapshot: URL?
    var after: Double = 3
    var stats: URL?
    var quit = false
    var then: [(screen: Screen, at: Double)] = []
    var selftest: URL?
    var headSim: String?

    static let current = LaunchOptions(CommandLine.arguments)

    init(_ argv: [String]) {
        deskOff = argv.dropFirst().contains("--desk-off")
        var i = 1
        func next() -> String? {
            guard i + 1 < argv.count, !argv[i + 1].hasPrefix("--") else { return nil }
            i += 1
            return argv[i]
        }
        func url(_ s: String) -> URL { URL(fileURLWithPath: (s as NSString).expandingTildeInPath).standardizedFileURL }
        while i < argv.count {
            switch argv[i] {
            case "--repo": if let v = next() { repo = url(v) }
            case "--source":
                if let v = next() {
                    if v.hasPrefix("replay") {
                        source = .replay
                        if let c = v.firstIndex(of: ":") { replayFolder = url(String(v[v.index(after: c)...])) }
                    } else if v == "camera" { source = .camera } else if v == "net" || v == "iphone" { source = .network }
                }
            case "--screen": if let v = next() { screen = Screen(rawValue: v) }
            case "--workspace": workspace = next()
            case "--speed": if let v = next() { speed = Double(v) }
            case "--seek": if let v = next() { seek = Double(v) }
            case "--mouse": mouse = true
            case "--snapshot": if let v = next() { snapshot = url(v) }
            case "--after": if let v = next(), let d = Double(v) { after = d }
            case "--stats": if let v = next() { stats = url(v) }
            case "--quit": quit = true
            case "--then":
                if let v = next()?.split(separator: "@"), v.count == 2, let s = Screen(rawValue: String(v[0])), let t = Double(v[1]) { then.append((s, t)) }
            case "--selftest": if let v = next() { selftest = url(v) }
            case "--head-sim": headSim = next()
            default: break
            }
            i += 1
        }
    }
}

/// Finds the repository root (the directory holding `swift/ACTrackingCore` and `data/`), never by an absolute path.
enum RepoLocator {
    static func root() -> URL? {
        if let r = LaunchOptions.current.repo { return r }
        if let e = ProcessInfo.processInfo.environment["AIRCONTROL_REPO"], !e.isEmpty {
            return URL(fileURLWithPath: e)
        }
        for start in [Bundle.main.bundleURL, URL(fileURLWithPath: FileManager.default.currentDirectoryPath)] {
            var u = start.standardizedFileURL
            for _ in 0..<12 {
                if isRoot(u) { return u }
                let p = u.deletingLastPathComponent()
                if p == u { break }
                u = p
            }
        }
        return nil
    }

    static func isRoot(_ u: URL) -> Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: u.appendingPathComponent("swift/ACTrackingCore/Package.swift").path)
            && fm.fileExists(atPath: u.appendingPathComponent("data").path)
    }

    static var defaultTake: URL? { root()?.appendingPathComponent("data/captures/air-flash") }

    static var takes: [URL] {
        guard let r = root() else { return [] }
        let dir = r.appendingPathComponent("data/captures")
        let items = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return items.filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent("track.acrec").path) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    static var models: URL? { root()?.appendingPathComponent("models/coreml") }
}
