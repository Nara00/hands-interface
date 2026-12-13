// What the surface engine asks of the rest of the application: three narrow doors. The engine (the `ACSurface`
// package: regions, the trackpad, mappings) decides WHAT should happen and never touches the system; whoever
// stands behind these protocols makes it happen, and can be swapped for something that only writes down what
// it was asked (the checks do that: nothing is ever posted to the desktop by an automated run).
import ACSurface
import Foundation
import simd

/// What became of an action.
enum ActionOutcome: Equatable, Sendable {
    case done
    /// Not carried out, and why in a few words a person can read ("not authorised", "Accessibility is off").
    case refused(String)
    case failed(String)
}

/// Carries out what mappings ask for: the one place that touches the system.
@MainActor protocol ActionPerforming: AnyObject {
    /// `authorized`: the person's yes on the mapping this came from. Anything that runs code somebody wrote
    /// (`Action.needsAuthorization`: a shortcut, AppleScript, a shell command) is refused without it, whatever
    /// the workspace file or a piece of paper on the desk says.
    @discardableResult func perform(_ action: Action, authorized: Bool) -> ActionOutcome

    /// A continuous setting moved by a gesture. `change` has been through the mapping's curve and is in the
    /// setting's own unit: a fraction of the range for volume, brightness and the canvas's settings (0.1 is a
    /// tenth of the way), screen points for `pointer` and `scroll` (x and y), a ratio for `zoom` (0.05 is 5 %
    /// bigger), radians for `rotation`, and a whole number of key presses for `keys` (negative: the other key).
    /// `place`, when the gesture has one (a finger along a slider, 0...1), is where the setting should be.
    func drive(_ drive: Drive, change: SIMD2<Double>, place: Double?, phase: InteractionEvent.Phase)
}

/// The creative canvas as the engine sees it. Places are in the unit square of the canvas region: x to the
/// right, y away from the person (the canvas view decides how that lies on the screen).
@MainActor protocol CanvasControlling: AnyObject {
    /// `stroke`: a number for this stroke alone (a finger's or a pen's touch id), so two can be drawn at once.
    func strokeBegan(_ stroke: Int, at p: SIMD2<Double>)
    func strokeMoved(_ stroke: Int, to p: SIMD2<Double>)
    func strokeEnded(_ stroke: Int)
    /// Where a finger or a pen is over the canvas without touching it (nil: nowhere), for a cursor.
    func hover(at p: SIMD2<Double>?)
    func apply(_ action: Action.CanvasAction)
    /// The colour `pickColour` found: the engine looks it up (the thing touched, or the desk under the finger).
    func setColour(red: Double, green: Double, blue: Double)
    /// Each 0...1.
    var brushSize: Double { get set }
    var opacity: Double { get set }
    var hue: Double { get set }
}

/// One line of what the desk just did, for the person to read while setting it up.
struct SurfaceLogLine: Identifiable, Equatable {
    enum Kind: Equatable { case event, action, refused, note }
    let id: Int
    var time: Double
    var kind: Kind
    /// "Double knock on Lamp".
    var text: String
    /// "Play/Pause", or why it was refused.
    var detail: String
}
