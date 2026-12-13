import Foundation

/// What the hand is doing to the Mac's desktop at this moment: the one thing the desk driver says to whoever
/// shows it (`DeskHUD`, beside the Mac's pointer). The system's own cursor cannot be changed from outside the
/// frontmost app, so this is how a person knows which of the gestures the Mac has understood.
enum DeskActivity: Equatable {
    /// The four ways a closed fist can pull the desktop.
    enum Direction: String, CaseIterable {
        case left, right, up, down

        /// What pulling that way does, as the HUD names it.
        var title: String {
            switch self {
            case .left: "Next desktop"
            case .right: "Previous desktop"
            case .up: "Mission Control"
            case .down: "App windows"
            }
        }
        /// SF Symbol for it.
        var symbol: String {
            switch self {
            case .left: "arrow.left"
            case .right: "arrow.right"
            case .up: "rectangle.3.group"
            case .down: "macwindow.on.rectangle"
            }
        }
    }

    /// No hand is acting on the desktop: nothing is shown.
    case none
    /// A hand is seen and would act; the fingers are this far closed, 0 open ... 1 touching.
    case ready(closing: Double)
    /// The fingers are closed and have not moved: 0 ... 1 of the wait after which the pinch holds the button
    /// (a drag). Moving before that scrolls; opening before that clicks.
    case holding(progress: Double)
    /// The pinch is scrolling, up and down or sideways.
    case scroll(vertical: Bool)
    /// The pinch holds the left button: what is under the pointer is being dragged.
    case drag
    /// A fist holds the desktop: the four ways are offered; `chosen` once the hand has gone far enough one way
    /// (it is carried out when the hand opens).
    case grab(chosen: Direction?)
}
