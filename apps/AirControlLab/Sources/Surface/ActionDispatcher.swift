// The one place where what a mapping asks for happens on this Mac. Every side effect goes through `Effects`, a
// value of closures: `Effects.live` is the real desktop, `Effects.recording(into:)` only writes down what it was
// asked (every check uses that one; nothing an automated run does reaches the desktop). The caller chooses: there
// is no default.
//
// What is public and what is not (no private framework is linked):
// * keys, typing, clicks, the pointer, scrolling, the media keys: CGEvents posted to the HID tap (Accessibility);
// * volume and mute: CoreAudio on the default output device (public; no permission);
// * brightness: there is NO public API that sets the built-in display of an Apple Silicon Mac (IOKit's
//   `IODisplaySetFloatParameter` finds no `IODisplayConnect` service there; the frameworks that can are private).
//   So it is the brightness keys' system-defined events, one sixteenth of the range a press, as the keyboard does;
//   IOKit is tried first, for the Macs where it still answers (Intel with a built-in display);
// * shortcuts, AppleScript and shell commands: a process, by argument array, never a shell line built here, and
//   only with the person's yes on the mapping (`authorized`). That rule is the security boundary of the feature.
import ACSurface
import AppKit
import ApplicationServices
import AudioToolbox
import CoreAudio
import CoreGraphics
import Foundation
import IOKit
import IOKit.graphics
import UniformTypeIdentifiers
import simd

@MainActor final class ActionDispatcher: ActionPerforming {
    /// Everything the dispatcher asks of the Mac.
    struct Effects {
        /// Posts events to the HID tap, in order.
        var post: ([CGEvent]) -> Void
        /// Opens a URL with its default handler (false: nothing would open it).
        var open: (URL) -> Bool
        /// Opens an application by bundle identifier (false: not installed).
        var launch: (String) -> Bool
        /// Starts a process with exactly these arguments, `input` on its standard input (false: it could not start).
        var run: (_ executable: String, _ arguments: [String], _ input: String?) -> Bool
        /// The default output device's volume, 0...1 (nil: no device, or it has no volume control).
        var volume: () -> Double?
        var setVolume: (Double) -> Bool
        var toggleMute: () -> Bool
        /// The built-in display's brightness, 0...1, where a public API answers (nil: it does not; keys are used).
        var brightness: () -> Double?
        var setBrightness: (Double) -> Bool
        /// Where the pointer is, global display coordinates (y down).
        var pointer: () -> CGPoint?
        /// The displays, global display coordinates.
        var screens: () -> [CGRect]
        /// Whether this app may post events (Accessibility). Must never raise the permission prompt.
        var isTrusted: () -> Bool
        /// The source events are made with (nil in the checks).
        var source: CGEventSource?
        /// Running regular apps, in stable order, and the frontmost bundle.
        var runningApps: () -> ([String], String?) = { ([], nil) }
    }

    var effects: Effects
    /// The events of a system action (nil: no way to do it). By default the person's own shortcuts where
    /// `DeskEvents` reads them (Mission Control, App Exposé, the Spaces) and the system's defaults for the rest.
    var systemEvents: (Action.SystemAction) -> [CGEvent]?
    /// A zoom by `ratio` (0.05: 5 % bigger) in a gesture's phase. Nil: Command-plus or Command-minus per 20 %.
    var zoomEvents: ((Double, InteractionEvent.Phase) -> [CGEvent])?
    /// A rotation by radians. Nil: nothing (there is no public keyboard equivalent).
    var rotationEvents: ((Double, InteractionEvent.Phase) -> [CGEvent])?
    /// The key that goes to the app in front's next window (`back`: the one before): this Mac's own shortcut,
    /// which sits on a different key on every keyboard layout. The checks give their own.
    var windowKey: (_ back: Bool) -> KeyStroke = { EditorKeys.nextWindow(back: $0) }
    var onWorkspace: ((String) -> Void)?
    var onSound: ((String) -> Void)?
    weak var canvas: CanvasControlling?
    /// What the last `drive` did, for the log ("Accessibility is off", "no public way to rotate").
    private(set) var lastDrive: ActionOutcome = .done

    /// Per drive: what is left of a whole key press or a zoom step, carried to the next frame of the gesture.
    private var carry: [Drive: Double] = [:]
    /// Per drive: the previous place of the gesture (brightness by keys moves by differences of places).
    private var lastPlace: [Drive: Double] = [:]
    private var scrollCarry = CGVector.zero

    /// Volume and brightness move by this much a step, as the keyboard's keys do.
    static let step = 1.0 / 16
    /// The keyboard fallback for zoom: one Command-plus or Command-minus per this ratio.
    static let zoomPerPress = 1.2

    init(effects: Effects) {
        self.effects = effects
        let source = effects.source
        systemEvents = { Self.standardSystemEvents($0, settings: DeskEvents.hotKeys(), source: source) }
    }

    // MARK: - Actions

    @discardableResult func perform(_ action: Action, authorized: Bool) -> ActionOutcome {
        // Code somebody wrote runs only with the person's yes on the mapping: nothing below is reached without it.
        if action.needsAuthorization, !authorized { return .refused("not authorised") }
        let s = effects.source
        switch action {
        case .none:
            return .done
        case .key(let k):
            return post(Self.keyEvents(k, source: s))
        case .keys(let ks):
            return post(ks.flatMap { Self.keyEvents($0, source: s) })
        case .type(let text):
            return post(Self.typeEvents(text, source: s))
        case .click(let button, let count):
            guard effects.isTrusted() else { return .refused("Accessibility is off") }
            guard let p = effects.pointer() else { return .failed("the pointer's place is unknown") }
            return post(Self.clickEvents(button, count: count, at: p, source: s))
        case .launch(let id):
            return effects.launch(id) ? .done : .failed("no application \(id)")
        case .openURL(let text):
            switch Self.checkURL(text) {
            case .bad(let why): return .refused(why)
            case .needsAuthorization(let url):
                guard authorized else { return .refused("not authorised: \(url.scheme ?? "") can run code") }
                return effects.open(url) ? .done : .failed("nothing opens \(text)")
            case .fine(let url):
                return effects.open(url) ? .done : .failed("nothing opens \(text)")
            }
        case .media(let m):
            return post(Self.systemKeyEvents(Self.mediaKey(m)))
        case .volume(let step):
            if case .toggleMute = step { return effects.toggleMute() ? .done : .failed("the output cannot be muted") }
            guard let v = effects.volume() else { return .failed("the output has no volume control") }
            return effects.setVolume(Self.stepped(v, by: Self.steps(step))) ? .done : .failed("the volume could not be set")
        case .brightness(let step):
            if case .toggleMute = step { return .failed("brightness has no mute") }
            let n = Self.steps(step)
            if let b = effects.brightness(), effects.setBrightness(Self.stepped(b, by: n)) { return .done }
            return post(brightnessPresses(n))
        case .system(let a):
            if let events = systemEvents(a) { return post(events) }
            if a == .launchpad { return effects.launch("com.apple.launchpad.launcher") ? .done : .failed("no Launchpad on this Mac") }
            return .failed("\(a.rawValue): no shortcut (switched off in System Settings › Keyboard › Keyboard Shortcuts)")
        case .shortcut(let name):
            guard !name.isEmpty else { return .failed("no shortcut name") }
            return effects.run("/usr/bin/shortcuts", ["run", name], nil) ? .done : .failed("shortcuts could not start")
        case .appleScript(let source):
            // osascript with no arguments reads the script from its standard input
            return effects.run("/usr/bin/osascript", [], source) ? .done : .failed("osascript could not start")
        case .shell(let command):
            return effects.run("/bin/zsh", ["-c", command], nil) ? .done : .failed("zsh could not start")
        case .workspace(let name):
            guard let onWorkspace else { return .failed("no workspaces here") }
            onWorkspace(name); return .done
        case .sound(let name):
            guard let onSound else { return .failed("no sounds here") }
            onSound(name); return .done
        case .canvas(let a):
            if case .pickColour = a { return .done }        // the caller looks the colour up and calls `setColour`
            guard let canvas else { return .failed("no canvas") }
            canvas.apply(a); return .done
        }
    }

    /// Posts, if this app may: otherwise refused and nothing posted.
    private func post(_ events: [CGEvent]) -> ActionOutcome {
        guard effects.isTrusted() else { return .refused("Accessibility is off") }
        guard !events.isEmpty else { return .failed("the events could not be made") }
        effects.post(events)
        return .done
    }

    private func brightnessPresses(_ n: Int) -> [CGEvent] {
        (0..<abs(n)).flatMap { _ in Self.systemKeyEvents(n > 0 ? Self.nxBrightnessUp : Self.nxBrightnessDown) }
    }

    // MARK: - Drives

    func drive(_ drive: Drive, change: SIMD2<Double>, place: Double?, phase: InteractionEvent.Phase) {
        if phase == .began { carry[drive] = nil; lastPlace[drive] = nil; if drive == .scroll { scrollCarry = .zero } }
        defer { if phase == .ended || phase == .cancelled { carry[drive] = nil; lastPlace[drive] = nil } }
        lastDrive = .done
        let s = effects.source
        switch drive {
        case .volume:
            guard let v = effects.volume() else { lastDrive = .failed("the output has no volume control"); return }
            let to = Self.clamp(place ?? v + change.x)
            if to != v, !effects.setVolume(to) { lastDrive = .failed("the volume could not be set") }
        case .brightness:
            if let b = effects.brightness() {
                let to = Self.clamp(place ?? b + change.x)
                if to != b, effects.setBrightness(to) { return }
                if to == b { return }
            }
            // By keys: the brightness cannot be read, so a place moves it by its difference from the previous
            // place of the same gesture (the first place of a gesture only anchors it).
            var d = change.x
            if let place { d = lastPlace[drive].map { place - $0 } ?? 0; lastPlace[drive] = place }
            let n = take(d / Self.step, for: drive)
            if n != 0 { lastDrive = post(brightnessPresses(n)) }
        case .pointer:
            guard change != .zero else { return }
            guard effects.isTrusted() else { lastDrive = .refused("Accessibility is off"); return }
            guard let p = effects.pointer() else { lastDrive = .failed("the pointer's place is unknown"); return }
            let to = Self.clampToScreens(CGPoint(x: p.x + change.x, y: p.y + change.y), from: p, screens: effects.screens())
            if let e = CGEvent(mouseEventSource: s, mouseType: .mouseMoved, mouseCursorPosition: to, mouseButton: .left) {
                e.setIntegerValueField(.mouseEventDeltaX, value: Int64((to.x - p.x).rounded()))
                e.setIntegerValueField(.mouseEventDeltaY, value: Int64((to.y - p.y).rounded()))
                lastDrive = post([e])
            }
        case .scroll:
            // (x, y) in points, +y the content down, +x the content right (`DeskEvents.scroll`'s sense)
            let phases: [DeskDriver.ScrollPhase] = switch phase {
            case .began: [.began]
            case .changed: [.changed]
            case .ended, .cancelled: [.ended]
            case .once: [.began, .changed, .ended]
            }
            let events = phases.compactMap { ph in
                DeskEvents.scroll(ph, ph == .changed || phases.count == 1 ? CGVector(dx: change.x, dy: change.y) : .zero,
                                  carry: &scrollCarry, source: s)
            }
            lastDrive = post(events)
        case .zoom:
            if let zoomEvents {
                let events = zoomEvents(change.x, phase)
                if !events.isEmpty { lastDrive = post(events) }
                return
            }
            // Command-plus / Command-minus for every 20 % the gesture has zoomed, the rest carried.
            var acc = (carry[drive] ?? 1) * max(1 + change.x, 0.01)
            var presses: [CGEvent] = []
            while acc >= Self.zoomPerPress - 1e-9 { acc /= Self.zoomPerPress; presses += Self.keyEvents(KeyStroke(key: 24, modifiers: [.command]), source: s) }
            while acc <= 1 / Self.zoomPerPress + 1e-9 { acc *= Self.zoomPerPress; presses += Self.keyEvents(KeyStroke(key: 27, modifiers: [.command]), source: s) }
            carry[drive] = acc
            if !presses.isEmpty { lastDrive = post(presses) }
        case .rotation:
            guard let rotationEvents else { if change.x != 0 { lastDrive = .failed("no public way to rotate") }; return }
            let events = rotationEvents(change.x, phase)
            if !events.isEmpty { lastDrive = post(events) }
        case .objectSteps(let steps):
            guard phase == .changed, abs(change.x) == 1 else { return }
            if steps.output == .apps {
                let (apps, current) = effects.runningApps()
                guard apps.count > 1, let current, let index = apps.firstIndex(of: current) else {
                    lastDrive = .failed("Open two apps to switch between them")
                    return
                }
                // Never leave Command held while waiting for the next camera frame.
                let destination = apps[(index + (change.x > 0 ? 1 : -1) + apps.count) % apps.count]
                if !effects.launch(destination) { lastDrive = .failed("Could not activate the app") }
            } else if let key = steps.output == .windows ? windowKey(change.x < 0)
                        : steps.stroke(forward: change.x > 0, number: place.flatMap(Int.init(exactly:))) {
                lastDrive = post(Self.keyEvents(key, source: s))
            } else { lastDrive = .failed("Invalid object shortcut") }
        case .keys(let forward, let back, _):
            // `change.x` is already in presses (the curve divided by `per`): whole presses now, the rest carried.
            let n = take(change.x, for: drive)
            if n != 0 { lastDrive = post((0..<abs(n)).flatMap { _ in Self.keyEvents(n > 0 ? forward : back, source: s) }) }
        case .canvasBrushSize, .canvasOpacity, .canvasHue:
            guard let canvas else { lastDrive = .failed("no canvas"); return }
            switch drive {
            case .canvasBrushSize: canvas.brushSize = Self.clamp(place ?? canvas.brushSize + change.x)
            case .canvasOpacity: canvas.opacity = Self.clamp(place ?? canvas.opacity + change.x)
            default:
                // the hue goes round: a dial turned past red comes back to red
                let h = place ?? canvas.hue + change.x
                canvas.hue = place != nil ? Self.clamp(h) : h - h.rounded(.down)
            }
        }
    }

    /// Adds `amount` to what this drive carried and takes the whole part out (toward zero).
    private func take(_ amount: Double, for drive: Drive) -> Int {
        let total = (carry[drive] ?? 0) + amount
        let whole = (total + (total >= 0 ? 1e-9 : -1e-9)).rounded(.towardZero)
        carry[drive] = total - whole
        return Int(whole)
    }

    // MARK: - Building events (no posting)

    static func flags(_ m: Set<KeyStroke.Modifier>) -> CGEventFlags {
        var f: CGEventFlags = []
        if m.contains(.command) { f.insert(.maskCommand) }
        if m.contains(.option) { f.insert(.maskAlternate) }
        if m.contains(.control) { f.insert(.maskControl) }
        if m.contains(.shift) { f.insert(.maskShift) }
        if m.contains(.function) { f.insert(.maskSecondaryFn) }
        return f
    }

    static func keyEvents(_ k: KeyStroke, source: CGEventSource?) -> [CGEvent] {
        DeskEvents.keys(DeskEvents.Shortcut(key: k.key, flags: flags(k.modifiers)), source: source)
    }

    /// Text as Unicode key events, one character (grapheme) down and up at a time, with no key code meaning.
    static func typeEvents(_ text: String, source: CGEventSource?) -> [CGEvent] {
        text.flatMap { ch -> [CGEvent] in
            let units = Array(String(ch).utf16)
            return [true, false].compactMap { down in
                guard let e = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down) else { return nil }
                e.flags = []
                units.withUnsafeBufferPointer { e.keyboardSetUnicodeString(stringLength: $0.count, unicodeString: $0.baseAddress) }
                return e
            }
        }
    }

    /// `count` presses and releases where the pointer is, the n-th carrying click count n (a double click is
    /// two clicks, the second one counted 2).
    static func clickEvents(_ button: Action.MouseButton, count: Int, at p: CGPoint, source: CGEventSource?) -> [CGEvent] {
        let (down, up, b): (CGEventType, CGEventType, CGMouseButton) = switch button {
        case .left: (.leftMouseDown, .leftMouseUp, .left)
        case .right: (.rightMouseDown, .rightMouseUp, .right)
        case .middle: (.otherMouseDown, .otherMouseUp, .center)
        }
        return (1...max(1, min(count, 3))).flatMap { n in
            [down, up].compactMap { type -> CGEvent? in
                guard let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: p, mouseButton: b) else { return nil }
                e.setIntegerValueField(.mouseEventClickState, value: Int64(n))
                return e
            }
        }
    }

    // NX_KEYTYPE_* of <IOKit/hidsystem/ev_keymap.h>: the special keys of an Apple keyboard.
    static let nxBrightnessUp: Int32 = 2, nxBrightnessDown: Int32 = 3, nxPlay: Int32 = 16, nxNext: Int32 = 17, nxPrevious: Int32 = 18

    static func mediaKey(_ m: Action.Media) -> Int32 {
        switch m { case .playPause: nxPlay; case .next: nxNext; case .previous: nxPrevious }
    }

    /// A special key pressed and let go, as the keyboard sends it: system-defined events of subtype 8 (aux
    /// control buttons), the key in the high 16 bits of data1 and the state (0xA down, 0xB up) in the next 8.
    static func systemKeyEvents(_ key: Int32) -> [CGEvent] {
        [(0xA, 0xA00), (0xB, 0xB00)].compactMap { state, flags in
            NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: NSEvent.ModifierFlags(rawValue: UInt(flags)),
                               timestamp: 0, windowNumber: 0, context: nil, subtype: 8,
                               data1: Int((key << 16) | (Int32(state) << 8)), data2: -1)?.cgEvent
        }
    }

    /// The system actions' keys: the person's own Mission Control, App Exposé and Spaces shortcuts (from the
    /// symbolic hot keys `settings`), the system's defaults for the rest. Nil: switched off, or none exists
    /// (Launchpad has no shortcut by default).
    static func standardSystemEvents(_ a: Action.SystemAction, settings: [String: Any]?, source: CGEventSource?) -> [CGEvent]? {
        let s: DeskEvents.Shortcut? = switch a {
        case .missionControl: DeskEvents.shortcut(for: .up, settings: settings)
        case .appExpose: DeskEvents.shortcut(for: .down, settings: settings)
        case .nextSpace: DeskEvents.shortcut(for: .left, settings: settings)       // Control →
        case .previousSpace: DeskEvents.shortcut(for: .right, settings: settings)  // Control ←
        case .showDesktop: .init(key: 103, flags: [.maskSecondaryFn])              // F11
        case .spotlight: .init(key: 49, flags: [.maskCommand])                     // Command-Space
        case .lockScreen: .init(key: 12, flags: [.maskControl, .maskCommand])      // Control-Command-Q
        case .screenshot: .init(key: 20, flags: [.maskCommand, .maskShift])        // Command-Shift-3
        case .launchpad: nil
        }
        return s.map { DeskEvents.keys($0, source: source) }
    }

    // MARK: - URLs

    enum URLCheck: Equatable { case fine(URL), needsAuthorization(URL), bad(String) }

    /// Schemes whose handler runs something named in the URL: they need the same yes as a shell command.
    static let runningSchemes: Set<String> = ["shortcuts", "workflow", "ssh", "telnet", "sftp", "x-man-page", "applescript", "terminal"]

    /// http and https with a host, file with a path, or another well-formed scheme (an app's own). A file that
    /// would run when opened (an app, a script, a command file, an installer) and the schemes above that run
    /// something need authorisation, like `shell`.
    static func checkURL(_ text: String) -> URLCheck {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, let url = URL(string: t), let scheme = url.scheme?.lowercased(),
              scheme.range(of: "^[a-z][a-z0-9+.-]*$", options: .regularExpression) != nil else { return .bad("not a URL") }
        switch scheme {
        case "http", "https":
            guard let host = url.host, !host.isEmpty else { return .bad("a web address without a host") }
            return .fine(url)
        case "file":
            guard !url.path.isEmpty, url.path != "/" else { return .bad("a file address without a path") }
            let ext = url.pathExtension.lowercased()
            let runs: Set<String> = ["app", "command", "tool", "sh", "zsh", "bash", "csh", "py", "pl", "rb", "workflow", "action",
                                     "scpt", "scptd", "applescript", "terminal", "pkg", "mpkg", "shortcut", "jar", "prefpane", "saver", "osax"]
            if runs.contains(ext) { return .needsAuthorization(url) }
            if let type = UTType(filenameExtension: ext),
               type.conforms(to: .executable) || type.conforms(to: .script) || type.conforms(to: .application) || type.conforms(to: .bundle) {
                return .needsAuthorization(url)
            }
            return .fine(url)
        default:
            // an app's scheme: something after the colon, no spaces
            guard t.count > scheme.count + 1, !t.contains(" ") else { return .bad("not a URL") }
            return runningSchemes.contains(scheme) ? .needsAuthorization(url) : .fine(url)
        }
    }

    // MARK: - Arithmetic

    static func clamp(_ v: Double) -> Double { min(max(v.isFinite ? v : 0, 0), 1) }

    static func steps(_ s: Action.Step) -> Int {
        switch s { case .up(let n): abs(n); case .down(let n): -abs(n); case .toggleMute: 0 }
    }

    /// `n` sixteenths from `v`, on the sixteenths (as the keyboard's keys move it), clamped.
    static func stepped(_ v: Double, by n: Int) -> Double { clamp(((v / step).rounded() + Double(n)) * step) }

    /// `p`, or the nearest point of the screen `from` is on (or of any screen) when `p` is on none.
    static func clampToScreens(_ p: CGPoint, from: CGPoint, screens: [CGRect]) -> CGPoint {
        guard !screens.isEmpty, !screens.contains(where: { $0.contains(p) }) else { return p }
        func inside(_ r: CGRect) -> CGPoint { CGPoint(x: min(max(p.x, r.minX), r.maxX - 1), y: min(max(p.y, r.minY), r.maxY - 1)) }
        if let home = screens.first(where: { $0.contains(from) }) { return inside(home) }
        return screens.map(inside).min { hypot($0.x - p.x, $0.y - p.y) < hypot($1.x - p.x, $1.y - p.y) }!
    }
}

// MARK: - The real Mac (compiled; never exercised by an automated run)

extension ActionDispatcher.Effects {
    static var live: Self {
        let source = CGEventSource(stateID: .hidSystemState)
        return Self(
            post: { for e in $0 { e.post(tap: .cghidEventTap) } },
            open: { NSWorkspace.shared.open($0) },
            launch: { id in
                guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return false }
                NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { _, _ in }
                return true
            },
            run: { exe, args, input in
                let p = Process()
                p.executableURL = URL(fileURLWithPath: exe)
                p.arguments = args
                p.standardOutput = FileHandle.nullDevice
                p.standardError = FileHandle.nullDevice
                let pipe = input.map { _ in Pipe() }
                p.standardInput = pipe ?? FileHandle.nullDevice
                do { try p.run() } catch { return false }
                if let pipe, let input {
                    let h = pipe.fileHandleForWriting
                    DispatchQueue.global(qos: .userInitiated).async { h.write(Data(input.utf8)); try? h.close() }
                }
                return true
            },
            volume: { LiveAudio.volume() },
            setVolume: { LiveAudio.setVolume($0) },
            toggleMute: { LiveAudio.toggleMute() },
            brightness: { LiveBrightness.get() },
            setBrightness: { LiveBrightness.set($0) },
            pointer: { CGEvent(source: nil)?.location },
            screens: {
                var ids = [CGDirectDisplayID](repeating: 0, count: 16), n: UInt32 = 0
                guard CGGetActiveDisplayList(16, &ids, &n) == .success else { return [] }
                return ids.prefix(Int(n)).map { CGDisplayBounds($0) }
            },
            // AXIsProcessTrusted only reads; it never shows the system's dialog
            isTrusted: { AXIsProcessTrusted() },
            source: source,
            runningApps: {
                // A fixed order lets a second step keep advancing instead of
                // bouncing between the two most recently activated windows.
                let ids = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.compactMap(\.bundleIdentifier)
                return (Set(ids).sorted(), NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
            })
    }
}

/// The default output device's volume and mute through public CoreAudio.
private enum LiveAudio {
    static func device() -> AudioObjectID? {
        var dev = AudioObjectID(0), size = UInt32(MemoryLayout<AudioObjectID>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &dev) == noErr, dev != 0 else { return nil }
        return dev
    }

    /// The volume the menu bar shows: the device's virtual main volume (AudioToolbox, public).
    static var volumeAddress = AudioObjectPropertyAddress(mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                                                          mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
    static var muteAddress = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: kAudioDevicePropertyScopeOutput,
                                                        mElement: kAudioObjectPropertyElementMain)

    static func volume() -> Double? {
        guard let dev = device(), AudioObjectHasProperty(dev, &volumeAddress) else { return nil }
        var v = Float32(0), size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(dev, &volumeAddress, 0, nil, &size, &v) == noErr else { return nil }
        return Double(v)
    }

    static func setVolume(_ to: Double) -> Bool {
        guard let dev = device(), AudioObjectHasProperty(dev, &volumeAddress) else { return false }
        var settable: DarwinBoolean = false
        guard AudioObjectIsPropertySettable(dev, &volumeAddress, &settable) == noErr, settable.boolValue else { return false }
        var v = Float32(min(max(to, 0), 1))
        return AudioObjectSetPropertyData(dev, &volumeAddress, 0, nil, UInt32(MemoryLayout<Float32>.size), &v) == noErr
    }

    static func toggleMute() -> Bool {
        guard let dev = device(), AudioObjectHasProperty(dev, &muteAddress) else { return false }
        var m = UInt32(0), size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(dev, &muteAddress, 0, nil, &size, &m) == noErr else { return false }
        m = m == 0 ? 1 : 0
        return AudioObjectSetPropertyData(dev, &muteAddress, 0, nil, size, &m) == noErr
    }
}

/// A display's brightness through public IOKit, where it still answers (an `IODisplayConnect` service: Intel
/// Macs). On Apple Silicon there is none and these give nil and false: the dispatcher presses the keys instead.
private enum LiveBrightness {
    static func service() -> io_service_t? {
        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IODisplayConnect"), &iter) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iter) }
        let s = IOIteratorNext(iter)
        return s == 0 ? nil : s
    }

    static func get() -> Double? {
        guard let s = service() else { return nil }
        defer { IOObjectRelease(s) }
        var v: Float = 0
        return IODisplayGetFloatParameter(s, 0, kIODisplayBrightnessKey as CFString, &v) == kIOReturnSuccess ? Double(v) : nil
    }

    static func set(_ to: Double) -> Bool {
        guard let s = service() else { return false }
        defer { IOObjectRelease(s) }
        return IODisplaySetFloatParameter(s, 0, kIODisplayBrightnessKey as CFString, Float(min(max(to, 0), 1))) == kIOReturnSuccess
    }
}
