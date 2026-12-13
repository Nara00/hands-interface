// The engine's data in plain English, for the editor and the log: "⇧⌘K", "Double knock", "Swipe left with 3
// fingers", "Play/Pause", "Turn → Volume". Code that an action would run is only ever shown shortened and in
// quotation marks here; the authorisation sheet is the one place it is shown whole.
import ACSurface
import AppKit
import Foundation

extension KeyStroke {
    /// The modifiers in the order the Mac's menus show them (⌃⌥⇧⌘), then the key.
    var title: String {
        let g = modifierGlyphs
        return g.hasSuffix("fn") ? g + " " + EditorKeys.name(key) : g + EditorKeys.name(key)
    }

    var modifierGlyphs: String {
        var s = ""
        if modifiers.contains(.function) { s += "fn" }
        if modifiers.contains(.control) { s += "⌃" }
        if modifiers.contains(.option) { s += "⌥" }
        if modifiers.contains(.shift) { s += "⇧" }
        if modifiers.contains(.command) { s += "⌘" }
        return s
    }
}

extension Trigger {
    var title: String {
        func times(_ n: Int, _ word: String) -> String {
            switch n {
            case 1: return word
            case 2: return "Double " + word.lowercased()
            case 3: return "Triple " + word.lowercased()
            default: return "\(word) ×\(n)"
            }
        }
        func fingers(_ n: Int) -> String { n <= 1 ? "" : " with \(n) fingers" }
        switch self {
        case .touchDown: return "Touch down"
        case .touchUp: return "Lift off"
        case .tap(let c, let f): return times(c, "Tap") + fingers(f)
        case .knock(let c): return times(c, "Knock")
        case .hold(let f): return "Hold" + fingers(f)
        case .swipe(let d, let f): return "Swipe \(d.rawValue)" + fingers(f)
        case .pinch: return "Pinch"
        case .rotate: return "Two-finger turn"
        case .slide: return "Slide"
        case .turn: return "Turn"
        case .move: return "Move"
        case .placed: return "Put on the desk"
        case .removed: return "Taken off the desk"
        }
    }

    /// An SF Symbol for the trigger, for rows.
    var editorSymbol: String {
        switch self {
        case .touchDown: return "hand.point.down"
        case .touchUp: return "hand.point.up"
        case .tap: return "hand.tap"
        case .knock: return "waveform"
        case .hold: return "hand.raised"
        case .swipe(let d, _):
            switch d { case .left: return "arrow.left"; case .right: return "arrow.right"; case .up: return "arrow.up"; case .down: return "arrow.down" }
        case .pinch: return "arrow.down.right.and.arrow.up.left"
        case .rotate, .turn: return "arrow.clockwise"
        case .slide: return "slider.horizontal.below.rectangle"
        case .move: return "arrow.up.and.down.and.arrow.left.and.right"
        case .placed: return "square.and.arrow.down"
        case .removed: return "square.and.arrow.up"
        }
    }
}

extension Action {
    var title: String {
        switch self {
        case .none: return "Nothing"
        case .key(let k): return k.title
        case .keys(let ks): return ks.isEmpty ? "No keys" : ks.map(\.title).joined(separator: " then ")
        case .type(let s): return "Type " + EditorText.quoted(s, limit: 24)
        case .click(let b, let n):
            let base: String
            switch b { case .left: base = "Click"; case .right: base = "Right-click"; case .middle: base = "Middle-click" }
            if b == .left { return n == 2 ? "Double-click" : n == 3 ? "Triple-click" : (n > 3 ? "Click ×\(n)" : base) }
            return n > 1 ? "\(base) ×\(n)" : base
        case .launch(let id): return "Open " + EditorApps.name(id)
        case .openURL(let s):
            let host = URL(string: s)?.host
            return "Open " + (host.map { EditorText.oneLine($0, limit: 28) } ?? EditorText.quoted(s, limit: 28))
        case .media(let m): return m.title
        case .system(let s): return s.title
        case .volume(let st): return st.title("Volume")
        case .brightness(let st): return st.title("Brightness")
        case .shortcut(let s): return "Run shortcut " + EditorText.quoted(s)
        case .appleScript(let s): return "Run AppleScript " + EditorText.quoted(s)
        case .shell(let s): return "Run " + EditorText.quoted(s)
        case .workspace(let n): return "Switch to " + EditorText.quoted(n, limit: 24)
        case .canvas(let c): return c.title
        case .sound(let n): return "Sound " + EditorText.quoted(n, limit: 16)
        }
    }
}

extension Action.Media {
    var title: String {
        switch self { case .playPause: return "Play/Pause"; case .next: return "Next track"; case .previous: return "Previous track" }
    }
}

extension Action.SystemAction {
    var title: String {
        switch self {
        case .missionControl: return "Mission Control"
        case .appExpose: return "App Exposé"
        case .showDesktop: return "Show Desktop"
        case .launchpad: return "Launchpad"
        case .nextSpace: return "Next Space"
        case .previousSpace: return "Previous Space"
        case .spotlight: return "Spotlight"
        case .lockScreen: return "Lock Screen"
        case .screenshot: return "Screenshot"
        }
    }
}

extension Action.Step {
    func title(_ setting: String) -> String {
        switch self {
        case .up(let n): return "\(setting) up" + (n > 1 ? " ×\(n)" : "")
        case .down(let n): return "\(setting) down" + (n > 1 ? " ×\(n)" : "")
        case .toggleMute: return setting == "Volume" ? "Mute" : "\(setting) off/on"
        }
    }
}

extension Action.CanvasAction {
    var title: String {
        switch self {
        case .undo: return "Canvas: undo"
        case .redo: return "Canvas: redo"
        case .clear: return "Canvas: clear"
        case .tool(let t): return "Canvas tool: " + EditorText.oneLine(t, limit: 16)
        case .colour(let r, let g, let b):
            func h(_ v: Double) -> String { String(format: "%02X", Int((min(max(v, 0), 1) * 255).rounded())) }
            return "Canvas colour #" + h(r) + h(g) + h(b)
        case .pickColour: return "Canvas: pick the colour touched"
        }
    }
}

extension Drive {
    var title: String {
        switch self {
        case .volume: return "Volume"
        case .brightness: return "Brightness"
        case .pointer: return "Pointer"
        case .scroll: return "Scroll"
        case .zoom: return "Zoom"
        case .rotation: return "Rotation"
        case .objectSteps(let control): return control.title
        case .keys(let f, let b, _): return "Keys \(f.title) / \(b.title)"
        case .canvasBrushSize: return "Brush size"
        case .canvasOpacity: return "Brush opacity"
        case .canvasHue: return "Colour hue"
        }
    }
}

extension EditorDriveKind {
    var title: String {
        switch self {
        case .objectSteps: return "Apps, windows or shortcuts"
        case .keys: return "Keys, one press per step"
        default: return make(for: .slide).title
        }
    }
}

extension Mapping {
    /// "Double knock → Play/Pause", "Turn → Volume".
    var title: String { trigger.title + " → " + (drives?.title ?? action.title) }
}

/// Applications by bundle identifier: their names, for showing (nothing is opened here).
enum EditorApps {
    static func name(_ bundleID: String) -> String {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            let n = FileManager.default.displayName(atPath: url.path)
            return n.hasSuffix(".app") ? String(n.dropLast(4)) : n
        }
        let last = bundleID.split(separator: ".").last.map(String.init) ?? bundleID
        return last.isEmpty ? "an app" : EditorText.oneLine(last, limit: 28)
    }
}
