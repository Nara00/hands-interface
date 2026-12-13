// The dispatcher's checks: every action and drive carried out on effects that only write down what they were
// asked. Nothing is posted, opened, launched or run, and no setting of this Mac changes.
import ACSurface
import AppKit
import CoreGraphics
import Foundation
import simd

/// What recording effects were asked, and the stand-in state they answer from.
@MainActor final class EffectLog {
    var posted: [CGEvent] = []
    var opened: [URL] = []
    var launched: [String] = []
    var ran: [(executable: String, arguments: [String], input: String?)] = []
    var volume: Double? = 0.5
    var muteToggles = 0
    /// nil: brightness cannot be read (as on Apple Silicon), and the keys are pressed.
    var brightness: Double?
    var pointer: CGPoint? = CGPoint(x: 100, y: 100)
    var screens = [CGRect(x: 0, y: 0, width: 1440, height: 900)]
    var trusted = true
    /// Bundle identifiers that are "installed".
    var installed: Set<String> = ["com.apple.Music", "com.apple.launchpad.launcher"]

    var nothingHappened: Bool { posted.isEmpty && opened.isEmpty && launched.isEmpty && ran.isEmpty && muteToggles == 0 }
    func clear() { posted = []; opened = []; launched = []; ran = []; muteToggles = 0 }
}

extension ActionDispatcher.Effects {
    /// Effects that write into `log` and touch nothing.
    @MainActor static func recording(into log: EffectLog) -> Self {
        Self(post: { log.posted += $0 },
             open: { log.opened.append($0); return true },
             launch: { log.launched.append($0); return log.installed.contains($0) },
             run: { log.ran.append(($0, $1, $2)); return true },
             volume: { log.volume },
             setVolume: { log.volume = $0; return true },
             toggleMute: { log.muteToggles += 1; return true },
             brightness: { log.brightness },
             setBrightness: { v in guard log.brightness != nil else { return false }; log.brightness = v; return true },
             pointer: { log.pointer },
             screens: { log.screens },
             isTrusted: { log.trusted },
             source: nil)
    }
}

/// A canvas that keeps what it is told.
@MainActor private final class StandInCanvas: CanvasControlling {
    var applied: [Action.CanvasAction] = []
    var brushSize = 0.5, opacity = 0.5, hue = 0.5
    func strokeBegan(_ stroke: Int, at p: SIMD2<Double>) {}
    func strokeMoved(_ stroke: Int, to p: SIMD2<Double>) {}
    func strokeEnded(_ stroke: Int) {}
    func hover(at p: SIMD2<Double>?) {}
    func apply(_ action: Action.CanvasAction) { applied.append(action) }
    func setColour(red: Double, green: Double, blue: Double) {}
}

extension ActionDispatcher {
    /// Every action kind and drive on recording effects, read back as AppKit would see the events.
    @MainActor static func selfCheck() -> [String: Any] {
        var out: [String: Any] = [:]
        var ok = true
        func check(_ name: String, _ pass: Bool, _ seen: Any = "") { out[name] = ["pass": pass, "seen": "\(seen)"]; ok = ok && pass }
        let log = EffectLog()
        let d = ActionDispatcher(effects: .recording(into: log))
        d.systemEvents = { standardSystemEvents($0, settings: [:], source: nil) }     // the system's shortcuts, not this Mac's
        let canvas = StandInCanvas()
        d.canvas = canvas
        var workspaces: [String] = [], sounds: [String] = []
        d.onWorkspace = { workspaces.append($0) }
        d.onSound = { sounds.append($0) }
        func ns() -> [NSEvent] { log.posted.compactMap { NSEvent(cgEvent: $0) } }
        func run(_ a: Action, authorized: Bool = false) -> ActionOutcome { log.clear(); return d.perform(a, authorized: authorized) }
        let near: (Double, Double) -> Bool = { abs($0 - $1) < 1e-9 }

        // keys
        var r = run(.key(KeyStroke(key: 40, modifiers: [.command, .shift])))
        var e = ns()
        check("key", r == .done && e.count == 2 && e[0].type == .keyDown && e[1].type == .keyUp && e.allSatisfy {
            $0.keyCode == 40 && $0.modifierFlags.contains([.command, .shift]) && !$0.modifierFlags.contains(.option) },
              e.map { "\($0.type.rawValue):\($0.keyCode):\($0.modifierFlags.rawValue)" })
        r = run(.keys([KeyStroke(key: 0, modifiers: [.command]), KeyStroke(key: 9, modifiers: [.command, .option])]))
        e = ns()
        check("keys", r == .done && e.map(\.keyCode) == [0, 0, 9, 9] && e[2].modifierFlags.contains(.option) && !e[0].modifierFlags.contains(.option),
              e.map(\.keyCode))
        let text = "Hé ✓😀"
        r = run(.type(text))
        e = ns()
        let typed = e.filter { $0.type == .keyDown }.compactMap(\.characters).joined()
        check("type", r == .done && typed == text && e.count == 2 * text.count, typed)

        // clicks at the pointer, with their click count
        r = run(.click(.left, count: 2))
        e = ns()
        check("doubleClick", r == .done && e.map(\.type) == [.leftMouseDown, .leftMouseUp, .leftMouseDown, .leftMouseUp]
                  && e.map(\.clickCount) == [1, 1, 2, 2] && log.posted.allSatisfy { $0.location == CGPoint(x: 100, y: 100) },
              e.map { "\($0.type.rawValue)x\($0.clickCount)" })
        r = run(.click(.right, count: 1)); e = ns()
        let right = r == .done && e.map(\.type) == [.rightMouseDown, .rightMouseUp]
        r = run(.click(.middle, count: 1)); e = ns()
        check("otherButtons", right && r == .done && e.map(\.type) == [.otherMouseDown, .otherMouseUp] && e.allSatisfy { $0.buttonNumber == 2 },
              e.map { "\($0.type.rawValue)b\($0.buttonNumber)" })

        // applications and URLs
        r = run(.launch(bundleID: "com.apple.Music"))
        let launched = r == .done && log.launched == ["com.apple.Music"]
        r = run(.launch(bundleID: "com.example.nothing"))
        check("launch", launched && r == .failed("no application com.example.nothing"), "\(log.launched) \(r)")
        // A web page opens. Anything else (a file can be a program; many schemes run things) is the person's to
        // allow, like a script: `Action.needsAuthorization` says so, and this dispatcher holds to it.
        let opens: [(String, Bool)] = [("https://example.com/a?b=1", true), ("file:///Users/someone/notes.txt", false), ("spotify:track:42", false)]
        let openedOK = opens.allSatisfy { u, free in
            let o = run(.openURL(u))
            let alone = free ? (o == .done && log.opened.map(\.absoluteString) == [u]) : (o == .refused("not authorised") && log.opened.isEmpty)
            return alone && run(.openURL(u), authorized: true) == .done && log.opened.map(\.absoluteString) == [u]
        }
        check("openURL", openedOK, opens.map { "\($0.0)\($0.1 ? "" : " (with a yes)")" })
        let bad = ["not a url", "", "https://", "http:///path", "file://", "1abc:thing", "ht tp://x.com", "mailto:"]
        let refusedBad = bad.map { u -> String in let o = run(.openURL(u)); return o != .done && log.opened.isEmpty ? "" : "\(u) → \(o)" }.filter { !$0.isEmpty }
        check("openURLRefusesMalformed", refusedBad.isEmpty, refusedBad.isEmpty ? "\(bad.count) refused" : refusedBad.joined(separator: "; "))
        // a URL that would run something: like a shell command, never from a file or a note without the yes
        let running = ["shortcuts://run-shortcut?name=Wipe", "file:///Users/someone/Desktop/go.command", "file:///Applications/Calculator.app",
                       "ssh://host", "file:///tmp/install.pkg"]
        let unauth = running.allSatisfy { if case .refused = run(.openURL($0)) { return log.opened.isEmpty }; return false }
        let auth = running.allSatisfy { run(.openURL($0), authorized: true) == .done && log.opened.count == 1 }
        check("openURLThatRunsNeedsAuthorisation", unauth && auth, "refused without: \(unauth), opened with: \(auth)")

        // media keys: system-defined, subtype 8, the key in data1's high half, down then up
        var media: [String] = []
        let mediaOK = Action.Media.allCases.allSatisfy { m in
            let o = run(.media(m)); let ev = ns()
            media.append(ev.map { "\($0.type.rawValue)/\($0.subtype.rawValue)/\($0.data1 >> 16)/\(($0.data1 >> 8) & 0xFF)" }.joined(separator: " "))
            return o == .done && ev.count == 2 && ev.allSatisfy { $0.type == .systemDefined && $0.subtype.rawValue == 8 && Int32($0.data1 >> 16) == mediaKey(m) }
                && (ev[0].data1 >> 8) & 0xFF == 0xA && (ev[1].data1 >> 8) & 0xFF == 0xB
        }
        check("media", mediaOK && mediaKey(.playPause) == 16 && mediaKey(.next) == 17 && mediaKey(.previous) == 18, media)

        // volume: a sixteenth a step, on the sixteenths, clamped at both ends; mute
        log.volume = 0.5
        _ = run(.volume(.up(1))); let up1 = log.volume
        _ = run(.volume(.down(3))); let down3 = log.volume
        log.volume = 0.97; _ = run(.volume(.up(2))); let top = log.volume
        log.volume = 0.05; _ = run(.volume(.down(4))); let bottom = log.volume
        r = run(.volume(.toggleMute))
        check("volumeSteps", up1.map { near($0, 9.0 / 16) } == true && down3.map { near($0, 6.0 / 16) } == true && top == 1 && bottom == 0
                  && r == .done && log.muteToggles == 1 && log.posted.isEmpty,
              "\(up1 ?? -1) \(down3 ?? -1) \(top ?? -1) \(bottom ?? -1) mute \(log.muteToggles)")
        log.volume = nil
        r = run(.volume(.up(1)))
        check("volumeWithoutDevice", r == .failed("the output has no volume control"), r)
        log.volume = 0.5

        // brightness: by the keys when it cannot be read (Apple Silicon), set when it can
        log.brightness = nil
        r = run(.brightness(.down(2))); e = ns()
        let byKeys = r == .done && e.count == 4 && e.allSatisfy { $0.type == .systemDefined && Int32($0.data1 >> 16) == nxBrightnessDown }
        log.brightness = 0.5
        r = run(.brightness(.up(1)))
        check("brightness", byKeys && r == .done && log.posted.isEmpty && log.brightness.map { near($0, 9.0 / 16) } == true,
              "keys \(byKeys), set \(log.brightness ?? -1)")
        log.brightness = nil

        // system actions: the system's shortcuts; Launchpad (none) by its app
        var sys: [String] = []
        let expect: [Action.SystemAction: (UInt16, NSEvent.ModifierFlags)] = [
            .missionControl: (126, .control), .appExpose: (125, .control), .nextSpace: (124, .control), .previousSpace: (123, .control),
            .showDesktop: (103, .function), .spotlight: (49, .command), .lockScreen: (12, [.control, .command]), .screenshot: (20, [.command, .shift])]
        let sysOK = expect.allSatisfy { a, k in
            let o = run(.system(a)); let ev = ns()
            sys.append("\(a.rawValue):\(ev.first?.keyCode ?? 999)")
            return o == .done && ev.count == 2 && ev.allSatisfy { $0.keyCode == k.0 && $0.modifierFlags.contains(k.1) }
        }
        r = run(.system(.launchpad))
        check("system", sysOK && r == .done && log.launched == ["com.apple.launchpad.launcher"] && log.posted.isEmpty, sys.sorted())
        // the person's own Mission Control shortcut wins, and one switched off is not pressed
        let own = standardSystemEvents(.missionControl, settings: ["32": ["enabled": true, "value": ["parameters": [65535, 99, 8_388_608]]]], source: nil)
        let off = standardSystemEvents(.nextSpace, settings: ["81": ["enabled": false]], source: nil)
        check("systemOwnShortcut", own?.first?.getIntegerValueField(.keyboardEventKeycode) == 99 && off == nil,
              "\(own?.first?.getIntegerValueField(.keyboardEventKeycode) ?? -1) \(String(describing: off))")

        // code somebody wrote: refused without the yes, for each of the three, and nothing run
        let code: [Action] = [.shortcut("Wipe"), .appleScript("do shell script \"rm -rf ~\""), .shell("rm -rf ~")]
        var refusals: [String] = []
        for a in code {
            let o = run(a, authorized: false)
            refusals.append("\(o)")
            check("refused_\(a.kindName)", o == .refused("not authorised") && log.nothingHappened, o)
        }
        // and with it: recorded exactly (an argument array; the AppleScript on stdin; the shell line whole)
        _ = run(.shortcut("Focus; rm -rf ~"), authorized: true)
        let sc = log.ran.first
        check("shortcutAuthorised", log.ran.count == 1 && sc?.executable == "/usr/bin/shortcuts" && sc?.arguments == ["run", "Focus; rm -rf ~"] && sc?.input == nil,
              String(describing: sc))
        _ = run(.appleScript("tell application \"Music\" to playpause"), authorized: true)
        let asr = log.ran.first
        check("appleScriptAuthorised", log.ran.count == 1 && asr?.executable == "/usr/bin/osascript" && asr?.arguments == []
                  && asr?.input == "tell application \"Music\" to playpause", String(describing: asr))
        _ = run(.shell("say 'hi' && open -a Notes"), authorized: true)
        let sh = log.ran.first
        check("shellAuthorised", log.ran.count == 1 && sh?.executable == "/bin/zsh" && sh?.arguments == ["-c", "say 'hi' && open -a Notes"],
              String(describing: sh))

        // the app's own hooks; the canvas; none
        let w = run(.workspace("Music")), so = run(.sound("tick"))
        let c1 = run(.canvas(.undo)), c2 = run(.canvas(.pickColour)), c3 = run(.canvas(.colour(red: 1, green: 0, blue: 0)))
        let n = run(.none)
        check("hooksAndCanvas", [w, so, c1, c2, c3, n].allSatisfy { $0 == .done } && workspaces == ["Music"] && sounds == ["tick"]
                  && canvas.applied == [.undo, .colour(red: 1, green: 0, blue: 0)] && log.nothingHappened,
              "\(workspaces) \(sounds) \(canvas.applied)")

        // no Accessibility: refused, nothing posted, for every action that posts; the rest still work
        log.trusted = false
        let posting: [Action] = [.key(KeyStroke(key: 0)), .keys([KeyStroke(key: 0)]), .type("a"), .click(.left, count: 1), .media(.next),
                                 .system(.missionControl), .brightness(.up(1))]
        let noAX = posting.map { run($0) }
        let volumeStill = run(.volume(.up(1)))
        check("noAccessibilityRefused", noAX.allSatisfy { $0 == .refused("Accessibility is off") } && log.posted.isEmpty && volumeStill == .done,
              noAX.map { "\($0)" })
        log.clear()
        d.drive(.pointer, change: SIMD2(10, 0), place: nil, phase: .changed)
        d.drive(.scroll, change: SIMD2(0, 10), place: nil, phase: .changed)
        check("noAccessibilityDrives", log.posted.isEmpty && d.lastDrive == .refused("Accessibility is off"), d.lastDrive)
        log.trusted = true

        // DRIVES
        // volume: a place sets, a change adds, clamped at both ends
        log.volume = 0.5
        d.drive(.volume, change: SIMD2(0.1, 0), place: nil, phase: .changed); let added = log.volume
        d.drive(.volume, change: .zero, place: 0.25, phase: .changed); let placed = log.volume
        d.drive(.volume, change: SIMD2(5, 0), place: nil, phase: .changed); let high = log.volume
        d.drive(.volume, change: SIMD2(-5, 0), place: nil, phase: .changed); let low = log.volume
        d.drive(.volume, change: .zero, place: 1.7, phase: .changed); let placedHigh = log.volume
        check("driveVolumeClamped", added.map { near($0, 0.6) } == true && placed == 0.25 && high == 1 && low == 0 && placedHigh == 1,
              "\(added ?? -1) \(placed ?? -1) \(high ?? -1) \(low ?? -1) \(placedHigh ?? -1)")
        // brightness by keys: a sixteenth a press, the rest carried; places by their differences
        log.brightness = nil; log.clear()
        d.drive(.brightness, change: SIMD2(0.1, 0), place: nil, phase: .began)        // 1.6 presses: 1
        d.drive(.brightness, change: SIMD2(0.1, 0), place: nil, phase: .changed)      // 1.6 + 0.6: 2
        let upPresses = ns().filter { $0.data1 >> 16 == nxBrightnessUp && ($0.data1 >> 8) & 0xFF == 0xA }.count
        log.clear()
        d.drive(.brightness, change: .zero, place: 0.8, phase: .began)                // anchors
        d.drive(.brightness, change: .zero, place: 0.55, phase: .changed)             // -0.25: 4 presses down
        let downPresses = ns().filter { $0.data1 >> 16 == nxBrightnessDown && ($0.data1 >> 8) & 0xFF == 0xA }.count
        log.brightness = 0.3
        d.drive(.brightness, change: .zero, place: 0.7, phase: .began)
        check("driveBrightness", upPresses == 3 && downPresses == 4 && log.brightness == 0.7, "up \(upPresses) down \(downPresses) set \(log.brightness ?? -1)")
        log.brightness = nil
        // pointer: from where it is, kept on the screens
        log.clear(); log.pointer = CGPoint(x: 100, y: 100)
        d.drive(.pointer, change: SIMD2(30, -20), place: nil, phase: .changed)
        let moved = log.posted.first?.location
        log.clear(); log.pointer = CGPoint(x: 1430, y: 5)
        d.drive(.pointer, change: SIMD2(500, -300), place: nil, phase: .changed)
        let edge = log.posted.first?.location
        check("drivePointer", moved == CGPoint(x: 130, y: 80) && log.posted.first?.type == .mouseMoved && edge == CGPoint(x: 1439, y: 0),
              "\(String(describing: moved)) \(String(describing: edge))")
        // scroll: the phases a trackpad sends, slow movement carried
        log.clear()
        d.drive(.scroll, change: .zero, place: nil, phase: .began)
        for _ in 0..<5 { d.drive(.scroll, change: SIMD2(0, 0.5), place: nil, phase: .changed) }
        d.drive(.scroll, change: .zero, place: nil, phase: .ended)
        e = ns()
        let phases = e.map(\.phase)
        let total = e.map(\.scrollingDeltaY).reduce(0, +)
        check("driveScroll", phases.first == .began && phases.last == .ended && phases.dropFirst().dropLast().allSatisfy { $0 == .changed }
                  && e.allSatisfy(\.hasPreciseScrollingDeltas) && (total == 2 || total == 3),
              "\(phases.map(\.rawValue)) total \(total)")
        // zoom: Command-plus per 20 % zoomed in, Command-minus per 20 % out, the rest carried
        log.clear()
        d.drive(.zoom, change: SIMD2(0.1, 0), place: nil, phase: .began)
        let zoomFirst = log.posted.count
        d.drive(.zoom, change: SIMD2(0.1, 0), place: nil, phase: .changed)             // 1.21: one press
        e = ns()
        let plus = e.count == 2 && e[0].keyCode == 24 && e[0].modifierFlags.contains(.command)
        log.clear()
        d.drive(.zoom, change: SIMD2(-0.5, 0), place: nil, phase: .changed)            // 1.008 x 0.5: three steps out
        e = ns()
        check("driveZoomFallback", zoomFirst == 0 && plus && e.filter { $0.type == .keyDown }.count == 3 && e.allSatisfy { $0.keyCode == 27 },
              "first \(zoomFirst), plus \(plus), minus \(e.filter { $0.type == .keyDown }.count)")
        var hookSaw: [(Double, InteractionEvent.Phase)] = []
        d.zoomEvents = { hookSaw.append(($0, $1)); return [] }
        d.drive(.zoom, change: SIMD2(0.05, 0), place: nil, phase: .changed)
        d.zoomEvents = nil
        // rotation: nothing without a hook (no public keyboard way), the hook when there is one
        log.clear()
        d.drive(.rotation, change: SIMD2(0.3, 0), place: nil, phase: .changed)
        let rotNone = log.posted.isEmpty && d.lastDrive == .failed("no public way to rotate")
        d.rotationEvents = { r, _ in keyEvents(KeyStroke(key: r > 0 ? 30 : 33, modifiers: [.command]), source: nil) }
        d.drive(.rotation, change: SIMD2(0.3, 0), place: nil, phase: .changed)
        check("driveZoomRotationHooks", hookSaw.count == 1 && hookSaw[0].0 == 0.05 && rotNone && ns().first?.keyCode == 30,
              "zoom hook \(hookSaw.count), rotation none \(rotNone)")
        d.rotationEvents = nil
        // a jog dial: 2.6 presses asked over three frames gives 2 at once, the rest carried; negative is the other key
        let jog = Drive.keys(forward: KeyStroke(key: 124), back: KeyStroke(key: 123), per: 0.3)
        log.clear()
        var pressesSoFar: [Int] = []
        func downs() -> [UInt16] { ns().filter { $0.type == .keyDown }.map(\.keyCode) }
        d.drive(jog, change: SIMD2(1.3, 0), place: nil, phase: .began); pressesSoFar.append(downs().count)   // 1, carry .3
        d.drive(jog, change: SIMD2(1.3, 0), place: nil, phase: .changed); pressesSoFar.append(downs().count) // 2, carry .6
        d.drive(jog, change: SIMD2(0.4, 0), place: nil, phase: .changed); pressesSoFar.append(downs().count) // 3, carry 0
        let forward = downs()
        log.clear()
        d.drive(jog, change: SIMD2(-0.7, 0), place: nil, phase: .changed)
        d.drive(jog, change: SIMD2(-0.7, 0), place: nil, phase: .changed)
        let back = downs()
        log.clear()
        d.drive(jog, change: SIMD2(0.9, 0), place: nil, phase: .began)                 // a new gesture forgets the old carry
        d.drive(jog, change: .zero, place: nil, phase: .ended)
        check("driveKeysCarried", pressesSoFar == [1, 2, 3] && forward == [124, 124, 124] && back == [123] && log.posted.isEmpty,
              "\(pressesSoFar) \(forward) \(back) then \(log.posted.count)")
        d.effects.runningApps = { (["com.apple.Music", "com.apple.launchpad.launcher", "third"], "third") }
        d.drive(.objectSteps(ObjectSteps(.apps, trigger: .turn)), change: SIMD2(1, 0), place: nil, phase: .changed)
        d.drive(.objectSteps(ObjectSteps(.apps, trigger: .turn)), change: SIMD2(-1, 0), place: nil, phase: .changed)
        check("objectSwitchWraps", log.launched == ["com.apple.Music", "com.apple.launchpad.launcher"] && log.posted.isEmpty)
        log.clear()
        // The window key is the Mac's own, here a Spanish keyboard's (key 39), not the US layout's 50.
        d.windowKey = { EditorKeys.nextWindow(back: $0, settings: ["27": ["enabled": true, "value": ["parameters": [65535, 39, 1_048_576]]]]) }
        d.drive(.objectSteps(ObjectSteps(.windows, trigger: .turn)), change: SIMD2(-1, 0), place: nil, phase: .changed)
        check("objectWindowBack", downs() == [39] && ns().allSatisfy { $0.modifierFlags.contains([.command, .shift]) }, downs())
        log.clear()
        d.drive(.objectSteps(ObjectSteps(.numbers(count: 5), trigger: .move)), change: SIMD2(1, 0), place: 5, phase: .changed)
        check("objectNumberStep", downs() == [23] && ns().allSatisfy { $0.modifierFlags.contains(.command) })
        log.clear()
        // the canvas's settings: a place sets, a change adds, clamped; the hue goes round
        canvas.brushSize = 0.5; canvas.opacity = 0.5; canvas.hue = 0.9
        d.drive(.canvasBrushSize, change: SIMD2(0.2, 0), place: nil, phase: .changed)
        d.drive(.canvasOpacity, change: .zero, place: 0.3, phase: .changed)
        d.drive(.canvasHue, change: SIMD2(0.2, 0), place: nil, phase: .changed)
        let mid = (canvas.brushSize, canvas.opacity, canvas.hue)
        d.drive(.canvasBrushSize, change: SIMD2(3, 0), place: nil, phase: .changed)
        d.drive(.canvasOpacity, change: SIMD2(-3, 0), place: nil, phase: .changed)
        check("driveCanvas", near(mid.0, 0.7) && mid.1 == 0.3 && near(mid.2, 0.1) && canvas.brushSize == 1 && canvas.opacity == 0,
              "\(mid) \(canvas.brushSize) \(canvas.opacity)")

        check("refusalsSeen", refusals.count == 3, refusals)
        out["pass"] = ok
        return out
    }
}

private extension Action {
    var kindName: String {
        switch self {
        case .shortcut: "shortcut"
        case .appleScript: "appleScript"
        case .shell: "shell"
        default: "other"
        }
    }
}
