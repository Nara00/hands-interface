import ACSurface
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
                return Line(name: thing.name, state: alike > 1 ? "one of \(alike) look-alikes: cannot tell which" : "not seen", ok: false)
            }
            if o.isCovered { return Line(name: thing.name, state: "under a hand", ok: true) }
            // Clockwise is positive, as a dial's steps count it.
            guard let angle = o.angle else { return Line(name: thing.name, state: "seen, no direction: a turn cannot be read", ok: false) }
            return Line(name: thing.name, state: String(format: "seen, %.0f°", -angle * 180 / .pi), ok: true)
        }
    }

    /// With pictures arriving and not one thing found: said, so that a cup the phone does not see reads as that.
    static let nothing = "none recognised on the desk"

    /// The things on the desk that belong to no named object, or nil when there are none.
    static func strangers(objects: [SurfaceObject]) -> String? {
        let unnamed = objects.filter { $0.identity == nil && !$0.isAmbiguous }
        let ready = unnamed.filter { $0.isSettled && $0.hasAppearance }.count, scanning = unnamed.count - ready
        var parts: [String] = []
        if ready > 0 { parts.append(ready == 1 ? "1 thing without a name" : "\(ready) things without a name") }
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
            .help("What the phone recognises right now. An object that is not seen, has no direction or is one of several look-alikes cannot trigger its rules; one that is seen and still does nothing has a rule problem: look at Activity below.")
        }
    }
}
