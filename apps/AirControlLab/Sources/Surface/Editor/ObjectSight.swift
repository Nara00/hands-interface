import ACSurface
import simd
import SwiftUI

/// What the phone makes of the things on the desk, in words: for each named object whether it is seen, turned
/// which way, under a hand, or lost among look-alikes; and how many things have no name yet. A gesture on an
/// object that does nothing has two very different causes (the object is not recognised, or it is and its
/// rule does not fire: Activity shows the second), and without this line the two look the same.
enum ObjectSight {
    struct Line: Equatable {
        let name: String
        let state: String
        /// Recognised well enough for its gestures to be read now.
        let ok: Bool
    }

    static func lines(objects: [SurfaceObject], things: [Thing]) -> [Line] {
        let alike = objects.filter(\.isAmbiguous).count
        return things.map { thing in
            guard let o = objects.first(where: { $0.identity == thing.id }) else {
                // Two things with the same look: the tracker gives the name to neither.
                // (one look-alike alone on screen: its twin is outside the place marked for objects, where the
                // screen shows nothing, but the tracker compares everything in the phone's view)
                let state = alike > 1 ? "one of \(alike) look-alikes: cannot tell which"
                    : alike == 1 ? "looks like something outside the objects area: cannot tell which" : "not seen"
                return Line(name: thing.name, state: state, ok: false)
            }
            if o.isCovered { return Line(name: thing.name, state: "under a hand", ok: true) }
            // Clockwise is positive, as a dial's steps count it.
            guard let angle = o.angle else { return Line(name: thing.name, state: "seen, no direction: a turn cannot be read", ok: false) }
            return Line(name: thing.name, state: String(format: "seen, %.0f°", -angle * 180 / .pi), ok: true)
        }
    }

    /// How far across a thing must be to be offered as a control, metres. The finder outlines everything that
    /// differs from the empty desk it learnt: a glass, the laptop's edge, where an arm lay. On Nara's desk
    /// (13 Dec, phone at 28 cm) those were pieces 3 to 4.5 cm across, the spoon of a cup 6.5 cm, a lid is 10,
    /// a card 8.5. Guessed from that one picture; the rest stays one click away, not gone.
    static let controlSpan = 0.05...0.22

    /// The longest stretch across its outline, metres.
    static func span(_ o: SurfaceObject) -> Double {
        let points = o.outline.count > 48 ? stride(from: 0, to: o.outline.count, by: o.outline.count / 48).map { o.outline[$0] } : o.outline
        var best = 0.0
        for (i, a) in points.enumerated() { for b in points[(i + 1)...] { best = max(best, simd_distance(a, b)) } }
        return best
    }

    /// A thing without a name that is worth offering as a control: seen steadily and of a control's size.
    /// Look-alikes count too: they are the person's controls, and saying why they cannot be told apart helps.
    static func isCandidate(_ o: SurfaceObject) -> Bool {
        // (no outline: its size is not known, and a thing is not hidden for what is not known)
        o.identity == nil && o.isSettled && (o.outline.count < 2 || controlSpan.contains(span(o)))
    }

    /// With pictures arriving and not one thing found: said, so that a cup the phone does not see reads as that.
    static let nothing = "none recognised on the desk"

    /// The things on the desk that belong to no named object, or nil when there are none: first those that
    /// could be a control, then the clutter and what is still being looked at, as a count only.
    static func strangers(objects: [SurfaceObject]) -> String? {
        let unnamed = objects.filter { $0.identity == nil }
        let offered = unnamed.filter(isCandidate).count
        let scanning = unnamed.filter { !$0.isSettled }.count, others = unnamed.count - offered - scanning
        var parts: [String] = []
        if offered > 0 { parts.append(offered == 1 ? "1 thing you can add" : "\(offered) things you can add") }
        if others > 0 { parts.append(others == 1 ? "1 other thing" : "\(others) other things") }
        if scanning > 0 { parts.append("\(scanning) still being looked at") }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
}

/// One line above the map: "Objects   ● Cup 1 seen, 35°   ● Cup 2 not seen   · 2 things without a name".
struct ObjectSightRow: View {
    let model: SurfaceModel

    var body: some View {
        let lines = ObjectSight.lines(objects: model.mapObjects, things: model.workspace.things)
        let others = ObjectSight.strangers(objects: model.mapObjects)
        // Objects are found in the phone's pictures: without them there is nothing to say.
        if model.deskImage != nil || !lines.isEmpty || others != nil {
            HStack(spacing: 14) {
                Label("Objects", systemImage: "cube").foregroundStyle(.secondary)
                ForEach(lines.indices, id: \.self) { i in
                    HStack(spacing: 5) {
                        Circle().fill(lines[i].ok ? Theme.pinch : EditorStyle.warning).frame(width: 7, height: 7)
                        Text(lines[i].name).fontWeight(.bold)
                        Text(lines[i].state).foregroundStyle(lines[i].ok ? Color.secondary : EditorStyle.warning)
                    }
                }
                if let others { Text(others).foregroundStyle(.secondary) }
                if lines.isEmpty && others == nil { Text(ObjectSight.nothing).foregroundStyle(.secondary) }
                Spacer(minLength: 0)
            }
            .lineLimit(1).font(.system(size: 12.5, weight: .medium)).monospacedDigit()
            .padding(.horizontal, 18).frame(height: 28)
            .help("What the phone recognises right now. An object that is not seen, has no direction or is one of several look-alikes cannot trigger its rules; one that is seen and still does nothing has a rule problem: look at Activity below. \"Other things\" are too small or too large to be a control (a glass, an edge, where an arm lay); Desk settings › Outline unassigned objects shows them.")
        }
    }
}
