import AppKit
import CoreGraphics
import Foundation

/// The events the desk driver's actions become, made apart from posting them so that they can be looked at
/// without touching the desktop.
enum DeskEvents {
    /// One scroll event as a trackpad sends it: continuous (points, not lines), with the finger phase or the
    /// momentum phase set. Apps tell a trackpad from a wheel by these fields, and only a phased scroll gets
    /// rubber-banding, snapping and the browser's swipe back. `d` in points, +y content down, +x content right.
    /// Whole points go into the event; what is left over waits in `carry` for the next one, so slow scrolling
    /// is not lost to rounding.
    static func scroll(_ phase: DeskDriver.ScrollPhase, _ d: CGVector, carry: inout CGVector, source: CGEventSource?) -> CGEvent? {
        let total = CGVector(dx: d.dx + carry.dx, dy: d.dy + carry.dy)
        let whole = CGVector(dx: total.dx.rounded(.towardZero), dy: total.dy.rounded(.towardZero))
        carry = CGVector(dx: total.dx - whole.dx, dy: total.dy - whole.dy)
        if phase == .ended || phase == .coastEnded { carry = .zero }
        guard let e = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2,
                              wheel1: Int32(whole.dy), wheel2: Int32(whole.dx), wheel3: 0) else { return nil }
        // CGScrollPhase: began 1, changed 2, ended 4. CGMomentumScrollPhase: begin 1, continue 2, end 3.
        let (finger, momentum): (Int64, Int64) = switch phase {
        case .began: (1, 0)
        case .changed: (2, 0)
        case .ended: (4, 0)
        case .coastBegan: (0, 1)
        case .coast: (0, 2)
        case .coastEnded: (0, 3)
        }
        e.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        e.setIntegerValueField(.scrollWheelEventScrollPhase, value: finger)
        e.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
        return e
    }

    /// A key with its modifiers, pressed and let go.
    struct Shortcut: Equatable { var key: CGKeyCode; var flags: CGEventFlags }

    /// The keys that switch desktop and open Mission Control ON THIS MAC: what the person has set under
    /// System Settings › Keyboard › Keyboard Shortcuts › Mission Control, or the system's own (Control with an
    /// arrow) where nothing was changed. Nil: that shortcut is switched off there. `settings` is the
    /// `AppleSymbolicHotKeys` dictionary of `com.apple.symbolichotkeys` (passed in by the checks).
    static func shortcut(for way: DeskActivity.Direction, settings: [String: Any]? = hotKeys()) -> Shortcut? {
        // Pulling the desktop to the left brings in the one on its right, as a swipe does.
        let (id, arrow): (Int, CGKeyCode) = switch way {
        case .left: (81, 124)       // move right a space: Control →
        case .right: (79, 123)      // move left a space: Control ←
        case .up: (32, 126)         // Mission Control: Control ↑
        case .down: (33, 125)       // application windows: Control ↓
        }
        // control, and the function flag every arrow key carries
        let standard = Shortcut(key: arrow, flags: [.maskControl, .maskSecondaryFn])
        guard let entry = settings?["\(id)"] as? [String: Any] else { return standard }
        if let on = entry["enabled"] as? Bool, !on { return nil }
        guard let p = (entry["value"] as? [String: Any])?["parameters"] as? [Int], p.count >= 3, p[1] != 65535 else { return standard }
        return Shortcut(key: CGKeyCode(p[1]), flags: CGEventFlags(rawValue: UInt64(p[2])))
    }

    static func hotKeys() -> [String: Any]? {
        CFPreferencesCopyAppValue("AppleSymbolicHotKeys" as CFString, "com.apple.symbolichotkeys" as CFString) as? [String: Any]
    }

    /// The two events of a shortcut: the key down and the key up, both with the modifiers.
    static func keys(_ s: Shortcut, source: CGEventSource?) -> [CGEvent] {
        [true, false].compactMap { down in
            let e = CGEvent(keyboardEventSource: source, virtualKey: s.key, keyDown: down)
            e?.flags = s.flags
            return e
        }
    }

    /// The events as AppKit will hand them to an app, without posting any: the phases arrive as a trackpad's,
    /// the amounts are exact, slow scrolling is carried, and the shortcuts are the system's or the person's.
    @MainActor static func selfCheck() -> [String: Any] {
        var out: [String: Any] = [:]
        var ok = true
        func check(_ name: String, _ pass: Bool, _ seen: Any = "") { out[name] = ["pass": pass, "seen": "\(seen)"]; ok = ok && pass }
        var carry = CGVector.zero
        func made(_ phase: DeskDriver.ScrollPhase, _ dx: Double, _ dy: Double) -> NSEvent? {
            scroll(phase, CGVector(dx: dx, dy: dy), carry: &carry, source: nil).flatMap { NSEvent(cgEvent: $0) }
        }
        let began = made(.began, 0, 0), changed = made(.changed, 0, -12), ended = made(.ended, 0, 0)
        check("fingerPhases", began?.phase == .began && changed?.phase == .changed && ended?.phase == .ended
                  && [began, changed, ended].allSatisfy { $0?.momentumPhase == [] },
              "\(began?.phase.rawValue ?? 99) \(changed?.phase.rawValue ?? 99) \(ended?.phase.rawValue ?? 99)")
        let c1 = made(.coastBegan, 0, -30), c2 = made(.coast, 0, -20), c3 = made(.coastEnded, 0, 0)
        check("coastPhases", c1?.momentumPhase == .began && c2?.momentumPhase == .changed && c3?.momentumPhase == .ended
                  && [c1, c2, c3].allSatisfy { $0?.phase == [] },
              "\(c1?.momentumPhase.rawValue ?? 99) \(c2?.momentumPhase.rawValue ?? 99) \(c3?.momentumPhase.rawValue ?? 99)")
        check("precisePoints", changed?.hasPreciseScrollingDeltas == true && changed?.scrollingDeltaY == -12 && changed?.scrollingDeltaX == 0,
              "precise \(changed?.hasPreciseScrollingDeltas ?? false) dy \(changed?.scrollingDeltaY ?? 99) dx \(changed?.scrollingDeltaX ?? 99)")
        let side = made(.changed, 7, 0)
        check("sideways", side?.scrollingDeltaX == 7 && side?.scrollingDeltaY == 0, "dx \(side?.scrollingDeltaX ?? 99) dy \(side?.scrollingDeltaY ?? 99)")
        // ten events of 0.4 points are four points, not none
        carry = .zero
        let slow = (0..<10).compactMap { _ in made(.changed, 0, 0.4)?.scrollingDeltaY }.reduce(0, +)
        check("slowScrollCarried", slow == 4 || slow == 3, slow)        // (0.4 x 10 in binary is a hair under 4)
        // the shortcuts: the system's where nothing is set, the person's where one is, none where switched off
        let system = shortcut(for: .left, settings: [:]), bare = shortcut(for: .right, settings: ["79": ["enabled": true]])
        check("systemShortcuts", system == Shortcut(key: 124, flags: [.maskControl, .maskSecondaryFn])
                  && bare == Shortcut(key: 123, flags: [.maskControl, .maskSecondaryFn])
                  && shortcut(for: .up, settings: nil)?.key == 126 && shortcut(for: .down, settings: nil)?.key == 125,
              "\(String(describing: system)) \(String(describing: bare))")
        let own = shortcut(for: .up, settings: ["32": ["enabled": true, "value": ["parameters": [65535, 99, 8_388_608], "type": "standard"]]])
        check("ownShortcut", own == Shortcut(key: 99, flags: CGEventFlags(rawValue: 8_388_608)), String(describing: own))
        check("switchedOffShortcut", shortcut(for: .left, settings: ["81": ["enabled": false]]) == nil)
        let k = keys(Shortcut(key: 124, flags: [.maskControl, .maskSecondaryFn]), source: nil)
        check("keyDownThenUp", k.count == 2 && k[0].type == .keyDown && k[1].type == .keyUp
                  && k.allSatisfy { $0.getIntegerValueField(.keyboardEventKeycode) == 124 && $0.flags.contains(.maskControl) },
              k.map { "\($0.type.rawValue)" }.joined(separator: " "))
        out["pass"] = ok
        return out
    }
}
