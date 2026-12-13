// What a mapping can ask the Mac to do. Data only: the application carries these out (`ActionDispatcher` in
// the lab app), and is the one place that knows how. Adding a kind of action means a case here and its
// carrying out there; perception and the mapping engine do not change.
import Foundation

/// A key with its modifiers, as macOS numbers them (virtual key code; modifiers by name).
public struct KeyStroke: Codable, Hashable, Sendable {
    public enum Modifier: String, Codable, Sendable, CaseIterable { case command, option, control, shift, function }
    public var key: UInt16
    public var modifiers: Set<Modifier>
    // Keep trust marks stable across launches. A Set can otherwise encode
    // Shift-Command in a different order on the next read of the same file.
    public func encode(to encoder: Encoder) throws {
        var box = encoder.container(keyedBy: CodingKeys.self)
        try box.encode(key, forKey: .key)
        try box.encode(modifiers.sorted { $0.rawValue < $1.rawValue }, forKey: .modifiers)
    }
    public init(key: UInt16, modifiers: Set<Modifier> = []) { self.key = key; self.modifiers = modifiers }
}

/// Something that happens once.
public enum Action: Codable, Hashable, Sendable {
    case none
    case key(KeyStroke)
    /// Several keystrokes, one after another.
    case keys([KeyStroke])
    /// Text typed as if on the keyboard.
    case type(String)
    case click(MouseButton, count: Int)
    case launch(bundleID: String)
    case openURL(String)
    case media(Media)
    case system(SystemAction)
    /// A step of a setting: +1 or -1 key presses' worth (`amount` in those steps), or mute.
    case volume(Step)
    case brightness(Step)
    /// A shortcut of the Shortcuts app, by name. Needs the mapping's authorisation.
    case shortcut(String)
    /// AppleScript source. Needs the mapping's authorisation.
    case appleScript(String)
    /// A shell command line. Needs the mapping's authorisation.
    case shell(String)
    /// Another workspace becomes the active one, by name.
    case workspace(String)
    /// For the creative canvas (the demonstration of the platform, not a part of it).
    case canvas(CanvasAction)
    /// A feedback sound alone, by name (`sound` of the lab app's sound set).
    case sound(String)

    public enum MouseButton: String, Codable, Sendable { case left, right, middle }
    public enum Media: String, Codable, Sendable, CaseIterable { case playPause, next, previous }
    public enum SystemAction: String, Codable, Sendable, CaseIterable {
        case missionControl, appExpose, showDesktop, launchpad, nextSpace, previousSpace, spotlight, lockScreen, screenshot
    }
    public enum Step: Codable, Hashable, Sendable { case up(Int), down(Int), toggleMute }
    public enum CanvasAction: Codable, Hashable, Sendable {
        case undo, redo, clear
        case tool(String)                              // "pen", "eraser", "line", ...
        case colour(red: Double, green: Double, blue: Double)
        /// The colour of what was touched: the thing's own, or the desk's under the finger just before it came.
        case pickColour
    }

    /// Runs code somebody wrote, or can: never without the person's yes on that mapping. A shortcut, a script
    /// and a shell command always; a link that is not a web page (a file can be a program, and many schemes
    /// run things); and text with a line break in it, which a terminal in front would run as a command.
    public var needsAuthorization: Bool {
        switch self {
        case .shortcut, .appleScript, .shell:
            return true
        case .openURL(let link):
            let scheme = link.split(separator: ":", maxSplits: 1).first.map { $0.lowercased() } ?? ""
            return !(scheme == "http" || scheme == "https") || !link.contains("://")
        case .type(let text):
            return text.contains { $0.isNewline }
        default:
            return false
        }
    }
}

/// Something a continuous value drives for as long as the gesture lasts: a dial that is the volume, two
/// fingers that zoom, a slider that is the brush's size.
public enum Drive: Codable, Hashable, Sendable {
    /// The system's output volume and the display's brightness, 0...1.
    case volume, brightness
    /// The pointer, a scroll, a zoom, a rotation: what a trackpad sends.
    case pointer, scroll, zoom, rotation
    /// A key pressed once for every `per` of travel (radians for a turn, metres for a slide, a ratio for a
    /// pinch), one key each way: a jog dial that sends the arrow keys.
    case keys(forward: KeyStroke, back: KeyStroke, per: Double)
    /// One action at each deliberate step of a physical object.
    case objectSteps(ObjectSteps)
    /// The canvas's brush size and opacity, and its colour's hue.
    case canvasBrushSize, canvasOpacity, canvasHue

    /// How the gesture's value becomes the setting.
    public struct Curve: Codable, Hashable, Sendable {
        /// The setting's change per unit of the gesture (per radian, per metre).
        public var gain: Double
        /// Travel that does nothing, either way from where the gesture began.
        public var deadZone: Double
        /// The setting moves in steps of this size (0: smoothly), with a tick per step.
        public var step: Double
        public init(gain: Double = 1, deadZone: Double = 0, step: Double = 0) { self.gain = gain; self.deadZone = deadZone; self.step = step }
    }
}
