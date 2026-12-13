// Cups on the desk as dials for the windows of an app: turn a cup and let go, and the app it stands for comes
// to the front, or shows its next window.
//
// The cups are three clear plastic cups with a white spoon clipped flat on the lid. The clear plastic is next to
// invisible to the object finder; the spoon is not, and it is long, so it has a direction. Three cups look the
// same, so they are told apart by where they stand (the first in the row, the second, the third) and never by
// what they look like.
//
// The turn is read as "before and after", never while it happens: a hand on a cup hides the spoon, joins it in
// the picture, and the pictures come only a few a second. So a cup's direction is read only while it lies
// still with no hand near it, and compared with the direction it had the last time that was so. Turned by a
// step or more: that many steps, once. Turned by nearly a quarter turn or more: nobody's (a spoon seen as a
// line looks the same after half a turn, so a large turn could be either way round).
//
// Why a spoon 10 cm above the desk still has the right direction: the desk picture is everything projected onto
// the desk's plane along the camera's rays, and for a flat thing lying level that is a plain enlargement about
// the point under the camera. It lands further away and larger, but it is not turned.
//
// Built without a phone: the reader has only met drawn spoons (`selfCheck`). Untried on a real desk.
import ACSurface
import AppKit
import simd

/// The part with no side effects: objects and hands in, turns out.
struct CupDialReader {
    struct Tuning {
        /// A spoon as the desk picture shows it (enlarged by its height above the desk): length in metres, and
        /// how many times longer than wide at least.
        var length = 0.045...0.28
        var elongation = 1.8
        /// A spoon is white: its darkest colour channel at least this much of its brightest, and the mean of
        /// the three at least `brightness`. Measured on the oak desk (2026-12-13): spoons 0.90 0.87 0.78 and
        /// 0.88 0.91 0.92; the wood and slivers of its grain 0.53 0.40 0.28 up to 0.98 0.84 0.70 (0.5 to 0.7
        /// of the brightest); grey things 0.56 0.58 0.56 and darker.
        var whiteness = 0.78
        var brightness = 0.68
        /// Exactly `count` such things, still for this long with no hand near, are the cups.
        var count = 3
        var learnDelay = 1.0
        /// A cup is looked for this near where it stood (metres). It may be nudged, not carried off.
        var reach = 0.07
        /// How far a seen length may be from the learnt one (a hand joined to the spoon in the picture is longer).
        var lengthSlack = 0.30
        /// One step of the dial (radians, about 23°), the most steps one turn gives, and the largest turn that
        /// is still believed (about 77°).
        var step = 0.40
        var mostSteps = 3
        var largestTurn = 1.35
        /// The direction must have been the same (within `stillAngle`) for this long before it is read.
        var stillTime = 0.45
        var stillAngle = 0.07
        /// No hand may be this near the cup: the spoon's place in the picture, and where the cup really stands,
        /// which is nearer the point under the camera (the frame's origin) by up to `nearer` of the way.
        var handClear = 0.09
        var nearer = 0.45
        /// With none of the cups seen for this long they are forgotten, and three are looked for again.
        var forgetAfter = 8.0
    }

    struct Turn: Equatable {
        /// Which cup: 0 is the first in the row.
        var cup: Int
        /// Steps, positive clockwise as seen from above (turning it to the right).
        var steps: Int
    }

    struct Cup {
        var centre: SIMD2<Double>
        var length: Double
        /// The direction when it last lay still and clear, and was acted on or first seen.
        var rest: Double
        /// The direction now, and since when it has not changed.
        var seen: Double
        var stillSince: Double
        var lastSeen: Double
    }

    var tuning = Tuning()
    private(set) var cups: [Cup] = []
    private var candidatesSince: Double?
    /// What the person should be told: the cups were found, or lost.
    private(set) var news: String?
    /// What was looked at on the last frame, in words, for a person setting it up (and the diagnostics file).
    private(set) var lastLook = ""

    /// The direction of a thing's long side from its outline, in (-π/2, π/2], with its length along that
    /// direction and its width across. Nil for less than a triangle. (From the outline and not from the
    /// tracker's own angle: that one is a texture match for round things and nil for some.)
    static func axis(of outline: [SIMD2<Double>]) -> (angle: Double, length: Double, width: Double)? {
        guard outline.count >= 3 else { return nil }
        // second moments of the outline as a wire: each edge weighs by its length
        var total = 0.0, mean = SIMD2<Double>.zero
        for i in outline.indices {
            let a = outline[i], b = outline[(i + 1) % outline.count], l = simd_distance(a, b)
            total += l; mean += (a + b) / 2 * l
        }
        guard total > 0 else { return nil }
        mean /= total
        var xx = 0.0, yy = 0.0, xy = 0.0
        for i in outline.indices {
            let a = outline[i] - mean, b = outline[(i + 1) % outline.count] - mean, l = simd_distance(a, b)
            // the exact integral of p pᵀ along the edge
            xx += l * (a.x * a.x + a.x * b.x + b.x * b.x) / 3
            yy += l * (a.y * a.y + a.y * b.y + b.y * b.y) / 3
            xy += l * (2 * a.x * a.y + a.x * b.y + b.x * a.y + 2 * b.x * b.y) / 6
        }
        let angle = wrap(0.5 * atan2(2 * xy, xx - yy))
        let u = SIMD2(cos(angle), sin(angle)), v = SIMD2(-u.y, u.x)
        let along = outline.map { simd_dot($0, u) }, across = outline.map { simd_dot($0, v) }
        return (angle, along.max()! - along.min()!, across.max()! - across.min()!)
    }

    /// An angle between two directions of a line: into (-π/2, π/2].
    static func wrap(_ a: Double) -> Double {
        var r = a.truncatingRemainder(dividingBy: .pi)
        if r > .pi / 2 { r -= .pi }
        if r <= -.pi / 2 { r += .pi }
        return r
    }

    func isWhite(_ colour: SIMD3<Double>?) -> Bool {
        guard let c = colour, c.max() > 0 else { return false }
        return c.min() / c.max() >= tuning.whiteness && (c.x + c.y + c.z) / 3 >= tuning.brightness
    }

    private func isClear(_ centre: SIMD2<Double>, of hands: [SurfaceHand]) -> Bool {
        // the stretch of desk from where the spoon is seen to where the cup may really stand
        let a = centre, b = centre * (1 - tuning.nearer)
        for h in hands {
            for p in h.outline + [h.palm, h.knuckle] {
                let ab = b - a, t = simd_length_squared(ab) > 0 ? min(max(simd_dot(p - a, ab) / simd_length_squared(ab), 0), 1) : 0
                if simd_distance(p, a + ab * t) < tuning.handClear { return false }
            }
        }
        return true
    }

    mutating func step(time t: Double, objects: [SurfaceObject], hands: [SurfaceHand]) -> [Turn] {
        news = nil
        // what could be a spoon, lying where it can be read
        var spoons: [(centre: SIMD2<Double>, angle: Double, length: Double, calm: Bool)] = []
        for o in objects {
            guard let a = Self.axis(of: o.outline), a.width > 0 else { continue }
            // (once the cups are known, what stands where a cup stood is looked at whatever its size: a hand
            // joined to the spoon must be seen as "not a spoon now", not as nothing)
            let spoonLike = tuning.length.contains(a.length) && a.length / a.width >= tuning.elongation && isWhite(o.colour)
            guard spoonLike || !cups.isEmpty else { continue }
            spoons.append((o.centre, a.angle, a.length, spoonLike && o.isSettled && !o.isCovered && isClear(o.centre, of: hands)))
        }

        lastLook = objects.map { o -> String in
            guard let a = Self.axis(of: o.outline) else { return "#\(o.id) no outline" }
            // (the colour too: a white spoon and a sliver of wood grain can be the same size)
            let c = (o.colour.map { String(format: " rgb %.2f %.2f %.2f", $0.x, $0.y, $0.z) } ?? "") + (isWhite(o.colour) ? " WHITE" : "")
            return String(format: "#%d at %.0f,%.0f cm %.1fx%.1f cm %.0f°%@%@%@%@", o.id, o.centre.x * 100, o.centre.y * 100, a.length * 100, a.width * 100,
                          a.angle * 180 / .pi, c, o.isSettled ? "" : " moving", o.isCovered ? " covered" : "", isClear(o.centre, of: hands) ? "" : " hand-near")
        }.joined(separator: " | ")

        if cups.isEmpty {
            // three calm spoons, for a moment: the first is the one furthest from the person, or, for a row
            // across the desk, the one on the left
            let calm = spoons.filter(\.calm)
            guard calm.count == tuning.count, spoons.count == tuning.count else { candidatesSince = nil; return [] }
            guard let since = candidatesSince else { candidatesSince = t; return [] }
            guard t - since >= tuning.learnDelay else { return [] }
            let xs = calm.map(\.centre.x), ys = calm.map(\.centre.y)
            let column = ys.max()! - ys.min()! >= xs.max()! - xs.min()!
            let row = calm.sorted { column ? $0.centre.y > $1.centre.y : $0.centre.x < $1.centre.x }
            cups = row.map { Cup(centre: $0.centre, length: $0.length, rest: $0.angle, seen: $0.angle, stillSince: t, lastSeen: t) }
            candidatesSince = nil
            news = "Cups found: \(cups.count) in a \(column ? "column" : "row")"
            return []
        }

        var turns: [Turn] = []
        for i in cups.indices {
            var c = cups[i]
            defer { cups[i] = c }
            // the nearest thing to where this cup stood, if it is nearer to this cup than to another
            guard let s = spoons.min(by: { simd_distance($0.centre, c.centre) < simd_distance($1.centre, c.centre) }),
                  simd_distance(s.centre, c.centre) <= tuning.reach,
                  !cups.indices.contains(where: { $0 != i && simd_distance(cups[$0].centre, s.centre) < simd_distance(c.centre, s.centre) }) else { continue }
            c.lastSeen = t
            // a hand near it, a thing still moving, or a blob of another size (a hand joined to it): not read
            guard s.calm, abs(s.length - c.length) <= tuning.lengthSlack * c.length else { c.stillSince = t; continue }
            if abs(Self.wrap(s.angle - c.seen)) > tuning.stillAngle { c.seen = s.angle; c.stillSince = t; continue }
            guard t - c.stillSince >= tuning.stillTime else { continue }
            c.centre = s.centre
            let d = Self.wrap(c.seen - c.rest)
            guard abs(d) >= tuning.step else { continue }
            c.rest = c.seen
            guard abs(d) <= tuning.largestTurn else { continue }        // either way round: nobody's
            let n = min(tuning.mostSteps, Int(abs(d) / tuning.step))
            // (the desk's frame has x to the right and y away: a positive angle is anticlockwise from above)
            turns.append(Turn(cup: i, steps: d < 0 ? n : -n))
        }
        if let last = cups.map(\.lastSeen).max(), t - last >= tuning.forgetAfter {
            cups = []
            news = "Cups lost: looking for three again"
        }
        return turns
    }
}

/// The reader, and what a turn does on this Mac.
@MainActor final class CupDials {
    /// The app each cup stands for, first cup first, by bundle identifier.
    static let standardApps = ["com.google.Chrome", "com.googlecode.iterm2", "com.todesktop.230313mzl4w4u92"]   // Chrome, iTerm, Cursor
    private static let onKey = "surface.cupDials"

    var apps = CupDials.standardApps
    var reader = CupDialReader()
    /// Off until the person asks for it: three long things on any desk would otherwise be taken for cups.
    var isOn: Bool { didSet { defaults?.set(isOn, forKey: Self.onKey) } }
    private let defaults: UserDefaults?

    /// Carries an action out (false: not armed, or it failed). The hub lends its own dispatcher, so an automated
    /// run posts nothing here either.
    var perform: (Action) -> Bool = { _ in false }
    var frontApp: () -> String? = { NSWorkspace.shared.frontmostApplication?.bundleIdentifier }
    var note: (_ text: String, _ detail: String) -> Void = { _, _ in }
    /// "Move focus to next window" as this Mac has it (Command-` on a US keyboard, another key on others).
    var nextWindow: KeyStroke = CupDials.nextWindowKey(settings: DeskEvents.hotKeys())

    init(defaults: UserDefaults? = .standard) {
        self.defaults = defaults
        isOn = defaults?.bool(forKey: Self.onKey) ?? false
    }

    /// The system's shortcut for the next window of the app in front: symbolic hot key 27. Its parameters are
    /// a character, a key code and the modifier flags; without the setting, Command with the key left of 1.
    static func nextWindowKey(settings: [String: Any]?) -> KeyStroke {
        let standard = KeyStroke(key: 50, modifiers: [.command])
        guard let entry = settings?["27"] as? [String: Any],
              let p = (entry["value"] as? [String: Any])?["parameters"] as? [Int], p.count >= 3, p[1] != 65535 else { return standard }
        let flags = CGEventFlags(rawValue: UInt64(p[2]))
        var m = Set<KeyStroke.Modifier>()
        if flags.contains(.maskCommand) { m.insert(.command) }
        if flags.contains(.maskAlternate) { m.insert(.option) }
        if flags.contains(.maskControl) { m.insert(.control) }
        if flags.contains(.maskShift) { m.insert(.shift) }
        return KeyStroke(key: UInt16(p[1]), modifiers: m)
    }

    /// A file that gets a line a second of what the reader sees, when the app is started with
    /// `AIRCONTROL_CUPS_LOG=<path>`: for setting the cups up on a real desk without watching the screen.
    private let diagnostics: FileHandle? = {
        guard let path = ProcessInfo.processInfo.environment["AIRCONTROL_CUPS_LOG"], !Dictation.isAutomatedRun else { return nil }
        FileManager.default.createFile(atPath: path, contents: nil)
        return FileHandle(forWritingAtPath: path)
    }()
    private var diagnosedAt = -Double.infinity
    private func diagnose(_ line: String) { diagnostics?.write(Data((line + "\n").utf8)) }

    /// Every frame the desk shows.
    func see(_ frame: SurfaceFrame) {
        guard isOn else { return }
        let turns = reader.step(time: frame.time, objects: frame.objects, hands: frame.hands)
        if let news = reader.news { note(news, ""); diagnose(news) }
        if diagnostics != nil, frame.time - diagnosedAt >= 1 {
            diagnosedAt = frame.time
            let cups = reader.cups.map { String(format: "rest %.0f° now %.0f°", $0.rest * 180 / .pi, $0.seen * 180 / .pi) }.joined(separator: ", ")
            diagnose(String(format: "t %.1f hands %d cups [%@] things: %@", frame.time, frame.hands.count, cups, reader.lastLook))
        }
        for turn in turns { diagnose("TURN cup \(turn.cup + 1) steps \(turn.steps) front \(frontApp() ?? "?")") }
        for turn in turns where apps.indices.contains(turn.cup) {
            let app = apps[turn.cup], name = "Cup \(turn.cup + 1)"
            if frontApp() != app {
                // the first turn only brings the app forward: its front window is where the person left it
                note("\(name) turned", perform(.launch(bundleID: app)) ? "\(app) to the front" : "shown only")
            } else {
                var key = nextWindow
                if turn.steps < 0 { key.modifiers.insert(.shift) }       // the same shortcut with Shift goes back
                var done = true
                for _ in 0..<abs(turn.steps) { done = perform(.key(key)) && done }
                note("\(name) turned", done ? "\(abs(turn.steps)) window\(abs(turn.steps) == 1 ? "" : "s") \(turn.steps > 0 ? "on" : "back")" : "shown only")
            }
        }
    }
}
