import ACSurface
import AppKit
import Carbon
import CoreGraphics
import Foundation

/// The events the desk's trackpad gestures become: the system's actions (Mission Control, a Space over, Show
/// Desktop...), zoom and rotation. Made apart from posting them, like `DeskEvents`, so that they can be looked
/// at without touching the desktop. Nothing here posts an event.
///
/// Two ways for each: the PUBLIC one (the person's own keyboard shortcuts, read from their settings; instant:
/// the system plays its whole animation at once) and, for zoom, rotation and the Dock's swipes, the gesture
/// events a real trackpad sends (they follow the fingers), which rest on UNDOCUMENTED event types and fields and
/// are built only when `allowUndocumentedEvents` says so. See docs/research/notes/macos-gesture-synthesis.md.
enum DeskGestures {
    typealias Shortcut = DeskEvents.Shortcut

    // MARK: - The system's actions, by the person's own shortcuts (public)

    /// The key pair that does `a` ON THIS MAC, or nil where there is none: the person switched that shortcut
    /// off under System Settings › Keyboard › Keyboard Shortcuts, or the system has none by default (Launchpad).
    /// `settings` is the `AppleSymbolicHotKeys` dictionary of `com.apple.symbolichotkeys`, as for
    /// `DeskEvents.shortcut` (passed in by the checks).
    static func systemAction(_ a: Action.SystemAction, settings: [String: Any]? = DeskEvents.hotKeys(),
                             source: CGEventSource? = nil) -> [CGEvent]? {
        shortcut(for: a, settings: settings).map { DeskEvents.keys($0, source: source) }
    }

    /// The shortcut behind `systemAction`.
    static func shortcut(for a: Action.SystemAction, settings: [String: Any]? = DeskEvents.hotKeys()) -> Shortcut? {
        // Lock Screen lives in the Apple menu, not among the symbolic hot keys: Control-Command-Q, always.
        guard let (id, standard) = hotKey(of: a) else { return Shortcut(key: 12, flags: [.maskControl, .maskCommand]) }
        return hotKey(id, standard: standard, settings: settings)
    }

    /// The symbolic hot key of each action and the system's own shortcut for it. Numbers: CGSInternal's
    /// `CGSHotKeys.h` (28, 32, 33, 36, 64, 79, 81) and Mac Mouse Fix's `Constants.h` (160, Launchpad); the
    /// defaults are those of System Settings on a Mac nobody has changed.
    static func hotKey(of a: Action.SystemAction) -> (id: Int, standard: Shortcut?)? {
        let controlFn: CGEventFlags = [.maskControl, .maskSecondaryFn]   // arrows carry the function flag
        return switch a {
        case .missionControl: (32, Shortcut(key: 126, flags: controlFn))           // Control ↑
        case .appExpose: (33, Shortcut(key: 125, flags: controlFn))                // Control ↓
        case .showDesktop: (36, Shortcut(key: 103, flags: [.maskSecondaryFn]))     // F11
        case .launchpad: (160, nil)                                                 // no shortcut by default
        case .nextSpace: (81, Shortcut(key: 124, flags: controlFn))                // move right a space: Control →
        case .previousSpace: (79, Shortcut(key: 123, flags: controlFn))            // move left a space: Control ←
        case .spotlight: (64, Shortcut(key: 49, flags: [.maskCommand]))            // Command-Space
        case .screenshot: (28, Shortcut(key: 20, flags: [.maskCommand, .maskShift])) // whole screen to a file: ⇧⌘3
        case .lockScreen: nil
        }
    }

    /// One symbolic hot key as this Mac has it: the system's where nothing was changed, the person's where one
    /// was set, nil where it is switched off. The same reading as `DeskEvents.shortcut`, for any number.
    static func hotKey(_ id: Int, standard: Shortcut?, settings: [String: Any]?) -> Shortcut? {
        guard let entry = settings?["\(id)"] as? [String: Any] else { return standard }
        if let on = entry["enabled"] as? Bool, !on { return nil }
        guard let p = (entry["value"] as? [String: Any])?["parameters"] as? [Int], p.count >= 3, p[1] != 65535 else { return standard }
        return Shortcut(key: CGKeyCode(p[1]), flags: CGEventFlags(rawValue: UInt64(p[2])))
    }

    // MARK: - Zoom and rotation by keys (public)

    /// A continuous amount turned into whole steps: every `per` of it is one step, what is left over waits for
    /// the next call, so a slow gesture is not lost and a fast one sends several.
    struct Detents: Equatable {
        var per: Double
        private(set) var held = 0.0
        init(per: Double) { self.per = per }
        /// Steps to send now, + or -.
        mutating func add(_ amount: Double) -> Int {
            held += amount
            let n = Int((held / per).rounded(.towardZero))
            held -= Double(n) * per
            return n
        }
        mutating func reset() { held = 0 }
    }

    /// A pinch turned into Command-plus / Command-minus presses: one for every `ratio` the fingers have spread or
    /// closed. Fed the magnification a trackpad reports (the scale goes ×(1 + m)), so it counts in logarithms and
    /// spreading then closing by the same amount gives back as many steps as it took.
    struct ZoomSteps: Equatable {
        private var detents: Detents
        /// About one browser zoom step (Safari and Chrome step by 10–25 %).
        init(ratio: Double = 1.15) { detents = Detents(per: log(ratio)) }
        mutating func add(magnification m: Double) -> Int { detents.add(log1p(max(m, -0.99))) }
        mutating func reset() { detents.reset() }
    }

    /// Command-plus (`steps` > 0) or Command-minus, `|steps|` times, with the keys of the person's keyboard
    /// layout (`zoomShortcuts`).
    static func zoomKeys(_ steps: Int, keys: (zoomIn: Shortcut, zoomOut: Shortcut) = ansiZoomKeys, source: CGEventSource? = nil) -> [CGEvent] {
        let s = steps > 0 ? keys.zoomIn : keys.zoomOut
        return (0..<abs(steps)).flatMap { _ in DeskEvents.keys(s, source: source) }
    }

    /// Command with the key left of Delete and the one left of that, on a US keyboard: "=" and "-".
    static let ansiZoomKeys = (zoomIn: Shortcut(key: 24, flags: [.maskCommand]), zoomOut: Shortcut(key: 27, flags: [.maskCommand]))

    /// The zoom keys of the keyboard layout in use: menus match "Command +" by the character a key types, and a
    /// key code is a place on the keyboard, so on a Spanish layout "+" is not where a US "=" is. Takes the key
    /// that types "+" without Shift, else "=", else the US key; "-" the same way.
    @MainActor static func zoomShortcuts() -> (zoomIn: Shortcut, zoomOut: Shortcut) { zoomShortcuts(layout: currentLayout()) }

    static func zoomShortcuts(layout: Data?) -> (zoomIn: Shortcut, zoomOut: Shortcut) {
        guard let layout else { return ansiZoomKeys }
        let plus = keyCode(typing: "+", layout: layout) ?? keyCode(typing: "=", layout: layout) ?? ansiZoomKeys.zoomIn.key
        let minus = keyCode(typing: "-", layout: layout) ?? ansiZoomKeys.zoomOut.key
        return (Shortcut(key: plus, flags: [.maskCommand]), Shortcut(key: minus, flags: [.maskCommand]))
    }

    /// The keyboard layout in use (`kTISPropertyUnicodeKeyLayoutData`). Text Input Sources wants the main thread.
    @MainActor static func currentLayout() -> Data? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let p = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        return Unmanaged<CFData>.fromOpaque(p).takeUnretainedValue() as Data
    }

    /// The key that types `c` with no modifier on `layout`, leaving out the numeric keypad (65–92), whose keys
    /// menus do not take for the main row's.
    static func keyCode(typing c: Character, layout: Data) -> CGKeyCode? {
        layout.withUnsafeBytes { raw -> CGKeyCode? in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return nil }
            for code in 0..<128 where !(65...92).contains(code) {
                var dead: UInt32 = 0, length = 0
                var chars = [UniChar](repeating: 0, count: 4)
                let status = UCKeyTranslate(base, UInt16(code), UInt16(kUCKeyActionDown), 0, UInt32(LMGetKbdType()),
                                            OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, 4, &length, &chars)
                if status == noErr, length == 1, let u = Unicode.Scalar(chars[0]), Character(u) == c { return CGKeyCode(code) }
            }
            return nil
        }
    }

    /// Rotation has NO public, system-wide fallback: macOS has no "rotate" shortcut. Some apps have their own
    /// (Preview and Photos: Command-R / Command-L turn a quarter), but nothing that works everywhere, so this
    /// is nil. Rotation either rides the undocumented gesture event (`rotate` below) or is the app's own.
    static func publicRotate(degrees: Double) -> [CGEvent]? { nil }

    // MARK: - ⚠️ UNDOCUMENTED: the gesture events a real trackpad sends
    //
    // Nothing in this section is Apple API. CGEventType 29 and 30, and the fields 41, 110–169 and the serialised
    // field 4205 below, were found by people reverse-engineering what a trackpad sends; every number carries its
    // source. They change with macOS releases (the Dock's swipe stopped reading the plain fields on macOS 27).
    // Built only when `allowUndocumentedEvents` is true (or a caller passes `allow: true`); otherwise every
    // builder here returns nil. Read back here with `NSEvent(cgEvent:)` and the fields; NEVER posted here, so
    // whether apps and the Dock react to them is not verified by this file.
    //
    // Sources (read, not copied):
    //  [MMF]  Mac Mouse Fix, Helper/Core/Touch/TouchSimulator.m (magnify, rotate, smart zoom, Dock swipe, both
    //         the pre-27 fields and the macOS 27 HIDEvent), Shared/Constants.h, ModifiedDragOutputThreeFingerSwipe.m
    //  [ISS]  joshuarli/iss iss.c and jurplel/InstantSpaceSwitcher event_serialize.c (macOS 27 Dock swipe as
    //         fields plus a serialised IOHID payload appended as field 4205)
    //  [SR]   Tahul/space-rabbit App/PrivateAPI.swift (names of fields 115, 125, 126, 134, 138, 169)
    //  [HS]   Hammerspoon extensions/eventtap/TouchEvents.c (Calf Trail's TouchEvents: 0x71/0x72 = 113/114,
    //         the same 0x106D = 4205 tag)
    //  [IOHID] IOHIDEventTypes.h (event types 5, 8, 9, 22, 23; phase bits; flavor 3; phase shift 24)

    /// Off unless someone decides otherwise: these events rest on undocumented parts of macOS.
    nonisolated(unsafe) static var allowUndocumentedEvents = false

    /// IOHIDEventPhaseBits [IOHID]: began 1, changed 2, ended 4, cancelled 8. AppKit turns them into
    /// `NSEvent.Phase` began, changed, ended, cancelled (checked below).
    enum Phase: Int64 { case began = 1, changed = 2, ended = 4, cancelled = 8 }

    private static func field(_ n: UInt32) -> CGEventField { CGEventField(rawValue: n)! }
    /// Field 55: the event's real type (`CGEventSetType` writes it) [MMF, WebKit's CoreGraphicsTestSPI.h].
    private static let typeField = field(55)
    /// Field 110: `kCGEventGestureHIDType`, the IOHIDEventType the gesture carries [MMF, ISS, SR].
    private static let hidTypeField = field(110)
    /// Field 132: the gesture's phase, IOHIDEventPhaseBits [MMF, ISS, HS 0x84].
    private static let phaseField = field(132)
    /// Event type 29: NSEventTypeGesture, the envelope of magnify, rotate and smart zoom [MMF, ISS].
    private static let gestureType = CGEventType(rawValue: 29)!
    /// Event type 30: the Dock's control event (kCGSEventDockControl) that carries a Dock swipe [MMF, ISS].
    /// (AppKit reads 30 as NSEventTypeMagnify, so `NSEvent(cgEvent:)` cannot show a Dock swipe.)
    private static let dockControlType = CGEventType(rawValue: 30)!

    /// One step of a pinch, as a trackpad reports it: the scale goes ×(1 + `m`). Apps get `magnify(with:)`.
    static func magnify(_ m: Double, phase: Phase, allow: Bool = allowUndocumentedEvents) -> CGEvent? {
        guard allow, let e = CGEvent(source: nil) else { return nil }
        e.type = gestureType
        e.setIntegerValueField(hidTypeField, value: 8)         // kIOHIDEventTypeZoom [IOHID, MMF]
        e.setIntegerValueField(phaseField, value: phase.rawValue)
        e.setDoubleValueField(field(113), value: m)             // the magnification [MMF, HS 0x71]; kept as a 32-bit float
        return e
    }

    /// One step of a two-finger turn, in degrees, counter-clockwise positive (AppKit's `rotation`).
    static func rotate(_ degrees: Double, phase: Phase, allow: Bool = allowUndocumentedEvents) -> CGEvent? {
        guard allow, let e = CGEvent(source: nil) else { return nil }
        e.type = gestureType
        e.setIntegerValueField(hidTypeField, value: 5)         // kIOHIDEventTypeRotation [IOHID, MMF]
        e.setIntegerValueField(phaseField, value: phase.rawValue)
        e.setDoubleValueField(field(114), value: degrees)       // the rotation in degrees [MMF, HS 0x72]
        return e
    }

    /// A two-finger double tap: smart zoom (Safari zooms to the paragraph, Preview to fit).
    static func smartMagnify(allow: Bool = allowUndocumentedEvents) -> CGEvent? {
        guard allow, let e = CGEvent(source: nil) else { return nil }
        e.type = gestureType
        e.setIntegerValueField(hidTypeField, value: 22)        // kIOHIDEventTypeZoomToggle [IOHID, MMF]
        return e
    }

    /// The three kinds of Dock swipe: `motion` in the event [MMF `MFDockSwipeType`; ISS uses 1 for horizontal].
    /// Horizontal: between Spaces. Vertical: Mission Control (up) and App Exposé (down). Pinch: Launchpad (pinch
    /// in) and Show Desktop (spread). Which sign of `progress` is which way is NOT settled here (see the notes):
    /// the first live test has to say.
    enum DockSwipeMotion: Int64 { case horizontal = 1, vertical = 2, pinch = 3 }

    /// How the Dock wants its swipe: up to macOS 26 it reads the event's fields; from macOS 27 it reads an IOHID
    /// event attached to the CGEvent [MMF issue 1871, MMF and ISS sources].
    enum DockFormat { case fields, hidPayload
        static var thisMac: DockFormat { ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27 ? .hidPayload : .fields }
    }

    /// The Dock's units, so that a swipe follows the fingers [MMF ModifiedDragOutputThreeFingerSwipe.m]: across,
    /// one Space is `1 + 1/(spaces − 1)` of progress (2 with a single Space) over a screen's width plus the 63-point
    /// gap between Spaces; up and down, one screen height is 1.
    static func progressPerPoint(_ motion: DockSwipeMotion, screen: CGSize, spaces: Int) -> Double {
        switch motion {
        case .horizontal: (spaces <= 1 ? 2 : 1 + 1 / Double(spaces - 1)) / (screen.width + 63)
        case .vertical, .pinch: 1 / screen.height
        }
    }

    /// Where a Dock swipe has got to: the progress is the sum of the moves since it began, and lifting the
    /// fingers while moving back toward the start cancels (the Dock returns) [MMF postDockSwipeEventWithDelta].
    struct DockSwipeTrack: Equatable {
        let motion: DockSwipeMotion
        private(set) var progress = 0.0, lastDelta = 0.0, started = false
        init(_ motion: DockSwipeMotion) { self.motion = motion }

        /// The phase and progress to send for a move of `d` (progress units), or nil for a still frame.
        mutating func move(_ d: Double) -> (phase: Phase, progress: Double)? {
            if !started { started = true; progress = d; lastDelta = d; return (.began, progress) }
            guard d != 0 else { return nil }
            progress += d; lastDelta = d
            return (.changed, progress)
        }

        /// The last event: ended, or cancelled when the last move went back toward the start (or `cancel`).
        /// The velocity is the last move ×100, "a rough approximation of how the real values look" [MMF] (MMF
        /// saw ×300 on macOS 27).
        mutating func end(cancel: Bool = false) -> (phase: Phase, progress: Double, velocity: Double) {
            let sign = { (x: Double) in x > 0 ? 1 : x < 0 ? -1 : 0 }
            let phase: Phase = cancel || sign(lastDelta) != sign(progress) ? .cancelled : .ended
            let out = (phase, progress, lastDelta * 100)
            self = DockSwipeTrack(motion)
            return out
        }
    }

    /// The events of one Dock swipe frame, in posting order (send one frame per display frame: a mouse that sent
    /// 19 per 8 ms made the Dock janky [MMF issue 1871]; MMF also re-sends the last frame 0.2 s and 0.5 s later
    /// because the Dock sometimes misses it under load). `velocity` only on ended/cancelled.
    static func dockSwipe(_ motion: DockSwipeMotion, progress: Double, phase: Phase, velocity: Double = 0,
                          format: DockFormat = .thisMac, timestamp: UInt64 = mach_absolute_time(),
                          allow: Bool = allowUndocumentedEvents) -> [CGEvent]? {
        guard allow else { return nil }
        let exit = phase == .ended || phase == .cancelled
        switch format {
        case .fields:
            // [MMF] pre-macOS 27: a type-30 event with the swipe, then a bare type-29 gesture event.
            guard let e30 = CGEvent(source: nil), let e29 = CGEvent(source: nil) else { return nil }
            e30.type = dockControlType
            e30.setIntegerValueField(hidTypeField, value: 23)                 // kIOHIDEventTypeDockSwipe [IOHID]
            e30.setIntegerValueField(phaseField, value: phase.rawValue)
            e30.setIntegerValueField(field(134), value: phase.rawValue)       // the phase again; "not sure if necessary" [MMF]
            e30.setDoubleValueField(field(124), value: progress)              // swipe progress (origin offset) [MMF, ISS]
            // the progress again, as the bits of a 32-bit float in an integer field: "no idea why this is
            // necessary, but it is" [MMF]
            e30.setIntegerValueField(field(135), value: Int64(Float(progress).bitPattern))
            // motion as the bits of a 32-bit float read as a double (1.4e-45 is the float whose bits are 1) [MMF]
            let motionBits = Double(Float(bitPattern: UInt32(motion.rawValue)))
            e30.setDoubleValueField(field(119), value: motionBits)
            e30.setDoubleValueField(field(139), value: motionBits)
            e30.setIntegerValueField(field(123), value: motion.rawValue)      // swipe motion [MMF, ISS]
            e30.setIntegerValueField(field(165), value: motion.rawValue)      // the motion again [MMF]
            e30.setIntegerValueField(field(136), value: 0)                    // 1: "inverted from device" [MMF]
            if exit {
                e30.setDoubleValueField(field(129), value: velocity)          // exit speed x [MMF, ISS]
                e30.setDoubleValueField(field(130), value: velocity)          // exit speed y [MMF, ISS]
            }
            e29.type = gestureType
            for e in [e30, e29] { e.setDoubleValueField(field(41), value: 33231) } // "no idea what this does but it might help" [MMF]
            return [e30, e29]
        case .hidPayload:
            // [ISS] macOS 27: the fields a trackpad's swipe carries, plus the IOHID event the Dock now reads,
            // appended to the serialised event as field 4205; then a bare type-29 companion, without which "the
            // Dock ignores a DockControl event". (MMF attaches the same IOHID event through private SkyLight
            // calls instead; this path needs only the public CGEventCreateData / CGEventCreateFromData.)
            guard let e30 = CGEvent(source: nil), let e29 = CGEvent(source: nil) else { return nil }
            e30.type = dockControlType
            e30.setIntegerValueField(hidTypeField, value: 23)                 // kIOHIDEventTypeDockSwipe [IOHID]
            e30.setIntegerValueField(phaseField, value: phase.rawValue)
            e30.setIntegerValueField(field(123), value: motion.rawValue)      // swipe motion [ISS, SR]
            e30.setDoubleValueField(field(124), value: progress)              // swipe progress [ISS, SR]
            e30.setIntegerValueField(field(134), value: phase.rawValue)       // phase alias [ISS, SR]
            e30.setDoubleValueField(field(138), value: 3)                     // gesture flavor: Dock primary [SR, IOHID]
            e30.setDoubleValueField(field(169), value: Double(timestamp))     // timestamp as a double [ISS, SR]
            e30.setDoubleValueField(field(125), value: 0.1)                   // position x: the Dock drops exact zero [SR, ISS]
            if exit { e30.setDoubleValueField(field(129), value: velocity) }  // only the end carries velocity [ISS]
            guard let augmented = attachDockSwipePayload(e30, motion: motion, progress: progress, phase: phase,
                                                         velocity: exit ? velocity : 0, timestamp: timestamp) else { return nil }
            e29.type = gestureType
            return [augmented, e29]
        }
    }

    /// The IOHID queue element the macOS 27 Dock reads, little-endian and packed [ISS event_serialize.c]:
    /// a 28-byte header (timestamp u64, sender u64, options u32, attribute length u32, event count u32), the
    /// 40-byte Dock swipe event (base: size u32, type u32 = 23, options u32 = phase << 24, depth u8, 3 spare;
    /// position x, y, z i32; swipe mask u32; motion u16; flavor u16 = 3; progress i32), and on the last frame a
    /// 28-byte velocity child (base with type 9 and depth 1; velocity x, y, z i32). Numbers are 16.16 fixed
    /// point; a value too small for it is kept as ±1 so its sign survives [ISS].
    static func dockSwipePayload(motion: DockSwipeMotion, progress: Double, phase: Phase, velocity: Double, timestamp: UInt64) -> Data {
        func fixed(_ v: Double) -> Int32 {
            let x = (v * 65536).rounded(.towardZero)
            let f = x.isNaN ? 0 : Int32(max(min(x, Double(Int32.max)), Double(Int32.min)))
            return f == 0 && v != 0 ? (v > 0 ? 1 : -1) : f
        }
        var d = Data()
        func put<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        let withVelocity = velocity != 0 || phase == .ended
        put(timestamp); put(UInt64(0)); put(UInt32(0)); put(UInt32(0)); put(UInt32(withVelocity ? 2 : 1))
        put(UInt32(40)); put(UInt32(23)); put(UInt32(UInt64(phase.rawValue) << 24)); put(UInt8(0)); put(UInt8(0)); put(UInt8(0)); put(UInt8(0))
        put(fixed(0.1)); put(Int32(0)); put(Int32(0)); put(UInt32(0)); put(UInt16(motion.rawValue)); put(UInt16(3)); put(fixed(progress))
        if withVelocity {
            put(UInt32(28)); put(UInt32(9)); put(UInt32(0)); put(UInt8(1)); put(UInt8(0)); put(UInt8(0)); put(UInt8(0))
            put(fixed(velocity)); put(fixed(velocity)); put(Int32(0))
        }
        return d
    }

    /// The event serialised, the payload appended after a 4-byte tag (its length, then field number 4205 =
    /// 0x106D, both big-endian [ISS; HS writes the same 0x10 0x6D]), and read back into a new event. Nil if
    /// the serialised form is not the version-2 layout this was worked out on.
    private static func attachDockSwipePayload(_ e: CGEvent, motion: DockSwipeMotion, progress: Double, phase: Phase,
                                               velocity: Double, timestamp: UInt64) -> CGEvent? {
        guard let data = e.data as Data?, data.count >= 4, data.prefix(4) == Data([0, 0, 0, 2]) else { return nil }
        let payload = dockSwipePayload(motion: motion, progress: progress, phase: phase, velocity: velocity, timestamp: timestamp)
        var bytes = data
        bytes.append(contentsOf: [UInt8(payload.count >> 8), UInt8(payload.count & 0xFF), 0x10, 0x6D])
        bytes.append(payload)
        return CGEvent(withDataAllocator: nil, data: bytes as CFData)
    }

    // MARK: - Self-check

    /// The events as AppKit will hand them to an app (or, for the Dock's, as their fields read), without posting
    /// any: the system's actions take the system's or the person's shortcuts, zoom steps add up, and the
    /// undocumented gestures carry the type, amount and phase a trackpad's would.
    @MainActor static func selfCheck() -> [String: Any] {
        var out: [String: Any] = [:]
        var ok = true
        func check(_ name: String, _ pass: Bool, _ seen: Any = "") { out[name] = ["pass": pass, "seen": "\(seen)"]; ok = ok && pass }
        func describe(_ s: Shortcut?) -> String { s.map { "\($0.key)/\($0.flags.rawValue)" } ?? "none" }

        // the system's shortcuts where nothing is set; Launchpad has none
        let controlFn: CGEventFlags = [.maskControl, .maskSecondaryFn]
        let expected: [Action.SystemAction: Shortcut?] = [
            .missionControl: Shortcut(key: 126, flags: controlFn), .appExpose: Shortcut(key: 125, flags: controlFn),
            .showDesktop: Shortcut(key: 103, flags: [.maskSecondaryFn]), .launchpad: nil,
            .nextSpace: Shortcut(key: 124, flags: controlFn), .previousSpace: Shortcut(key: 123, flags: controlFn),
            .spotlight: Shortcut(key: 49, flags: [.maskCommand]), .screenshot: Shortcut(key: 20, flags: [.maskCommand, .maskShift]),
            .lockScreen: Shortcut(key: 12, flags: [.maskControl, .maskCommand]),
        ]
        let standard = Action.SystemAction.allCases.map { ($0, shortcut(for: $0, settings: [:])) }
        check("systemShortcuts", standard.allSatisfy { expected[$0.0]! == $0.1 } && standard.count == 9,
              standard.map { "\($0.0.rawValue) \(describe($0.1))" }.joined(separator: ", "))
        // the person's own, switched off, and a Launchpad shortcut someone set
        let own: [String: Any] = [
            "36": ["enabled": true, "value": ["parameters": [65535, 99, 8_388_608], "type": "standard"]],
            "64": ["enabled": false, "value": ["parameters": [32, 49, 1_048_576], "type": "standard"]],
            "160": ["enabled": true, "value": ["parameters": [108, 37, 1_310_720], "type": "standard"]],
            "81": ["enabled": true],
        ]
        let desk = shortcut(for: .showDesktop, settings: own), spot = shortcut(for: .spotlight, settings: own)
        let pad = shortcut(for: .launchpad, settings: own), next = shortcut(for: .nextSpace, settings: own)
        check("ownShortcuts", desk == Shortcut(key: 99, flags: CGEventFlags(rawValue: 8_388_608)) && spot == nil
                  && pad == Shortcut(key: 37, flags: CGEventFlags(rawValue: 1_310_720)) && next == expected[.nextSpace]!
                  && systemAction(.spotlight, settings: own) == nil,
              "desktop \(describe(desk)) spotlight \(describe(spot)) launchpad \(describe(pad)) next \(describe(next))")
        // the same reading as the desk driver's grab gestures
        let changed: [String: Any] = ["32": ["enabled": true, "value": ["parameters": [65535, 99, 8_388_608], "type": "standard"]],
                                      "79": ["enabled": false]]
        let same = [[:], changed].allSatisfy { s in
            shortcut(for: .nextSpace, settings: s) == DeskEvents.shortcut(for: .left, settings: s)
                && shortcut(for: .previousSpace, settings: s) == DeskEvents.shortcut(for: .right, settings: s)
                && shortcut(for: .missionControl, settings: s) == DeskEvents.shortcut(for: .up, settings: s)
                && shortcut(for: .appExpose, settings: s) == DeskEvents.shortcut(for: .down, settings: s)
        }
        check("sameAsDeskEvents", same)
        // the key pair, as an app sees it
        let mc = systemAction(.missionControl, settings: [:]) ?? []
        let seen = mc.compactMap { NSEvent(cgEvent: $0) }
        check("systemActionKeys", seen.count == 2 && seen[0].type == .keyDown && seen[1].type == .keyUp
                  && seen.allSatisfy { $0.keyCode == 126 && $0.modifierFlags.contains(.control) && $0.modifierFlags.contains(.function) },
              seen.map { "\($0.type.rawValue) key \($0.keyCode) flags \($0.modifierFlags.rawValue)" }.joined(separator: "; "))
        // what this Mac's own settings give (read only): every action that has a shortcut makes two events
        let mine = Action.SystemAction.allCases.map { ($0, systemAction($0)) }
        check("thisMac", mine.allSatisfy { $0.1 == nil || $0.1!.count == 2 },
              mine.map { (a, events) in "\(a.rawValue) \(events == nil ? "off" : describe(shortcut(for: a)))" }.joined(separator: ", "))

        // zoom by keys: steps add up in logarithms, slow pinches are kept, opening then closing comes back
        var zoom = ZoomSteps(ratio: 1.15)
        let slow = (0..<10).map { _ in zoom.add(magnification: 0.02) }.reduce(0, +)     // 1.02^10 = 1.219: one step
        let fast = zoom.add(magnification: 0.5)                                          // ×1.5 more, with what was kept: three (1.15³ = 1.52)
        let back = zoom.add(magnification: 1 / 1.5 - 1)                                  // closing by as much: two back, the rest kept
        check("zoomSteps", slow == 1 && fast == 3 && back == -2, "slow \(slow) fast \(fast) back \(back)")
        let plus = zoomKeys(2).compactMap { NSEvent(cgEvent: $0) }, minus = zoomKeys(-1).compactMap { NSEvent(cgEvent: $0) }
        check("zoomKeys", plus.count == 4 && minus.count == 2 && plus.allSatisfy { $0.keyCode == 24 && $0.modifierFlags.contains(.command) }
                  && minus.allSatisfy { $0.keyCode == 27 && $0.modifierFlags.contains(.command) } && zoomKeys(0).isEmpty,
              "in \(plus.map { "\($0.keyCode)" }) out \(minus.map { "\($0.keyCode)" })")
        let layoutKeys = zoomShortcuts()
        check("zoomKeysThisLayout", layoutKeys.zoomIn.flags == .maskCommand && layoutKeys.zoomOut.flags == .maskCommand,
              "in \(layoutKeys.zoomIn.key) out \(layoutKeys.zoomOut.key) (US: 24, 27)")
        check("rotateHasNoPublicWay", publicRotate(degrees: 90) == nil)

        // the undocumented gestures: nothing without the gate
        check("gateShut", magnify(0.1, phase: .changed, allow: false) == nil && rotate(10, phase: .changed, allow: false) == nil
                  && smartMagnify(allow: false) == nil && dockSwipe(.vertical, progress: 0.2, phase: .changed, allow: false) == nil
                  && (allowUndocumentedEvents || magnify(0.1, phase: .changed) == nil))
        // magnify: a magnify event to AppKit, the amount (as a 32-bit float) and the four phases
        let phases: [(Phase, NSEvent.Phase)] = [(.began, .began), (.changed, .changed), (.ended, .ended), (.cancelled, .cancelled)]
        let mags = phases.compactMap { p in magnify(0.25, phase: p.0, allow: true).flatMap { NSEvent(cgEvent: $0) } }
        check("magnify", mags.count == 4 && mags.allSatisfy { $0.type == .magnify && abs($0.magnification - 0.25) < 1e-6 }
                  && zip(mags, phases).allSatisfy { $0.phase == $1.1 },
              mags.map { "type \($0.type.rawValue) m \($0.magnification) phase \($0.phase.rawValue)" }.joined(separator: "; "))
        let rots = phases.compactMap { p in rotate(-12.5, phase: p.0, allow: true).flatMap { NSEvent(cgEvent: $0) } }
        check("rotate", rots.count == 4 && rots.allSatisfy { $0.type == .rotate && abs($0.rotation + 12.5) < 1e-5 }
                  && zip(rots, phases).allSatisfy { $0.phase == $1.1 },
              rots.map { "type \($0.type.rawValue) r \($0.rotation) phase \($0.phase.rawValue)" }.joined(separator: "; "))
        let smart = smartMagnify(allow: true).flatMap { NSEvent(cgEvent: $0) }
        check("smartMagnify", smart?.type == .smartMagnify, smart?.type.rawValue ?? 99)

        // the Dock swipe, pre-27 fields (AppKit reads type 30 as a magnify and logs it, so the fields are read)
        let old = dockSwipe(.vertical, progress: 0.4, phase: .ended, velocity: 12, format: .fields, allow: true) ?? []
        let o = old.first
        check("dockSwipeFields", old.count == 2 && o?.type.rawValue == 30 && old[1].type.rawValue == 29
                  && o?.getIntegerValueField(field(110)) == 23 && o?.getIntegerValueField(field(132)) == 4
                  && o?.getIntegerValueField(field(123)) == 2 && abs((o?.getDoubleValueField(field(124)) ?? 0) - 0.4) < 1e-6
                  && o?.getIntegerValueField(field(135)) == Int64(Float(0.4).bitPattern) && o?.getDoubleValueField(field(129)) == 12,
              o.map { "type \($0.type.rawValue) hid \($0.getIntegerValueField(field(110))) phase \($0.getIntegerValueField(field(132))) motion \($0.getIntegerValueField(field(123))) progress \($0.getDoubleValueField(field(124))) v \($0.getDoubleValueField(field(129)))" } ?? "none")
        // the Dock swipe, macOS 27: the fields survive, and CoreGraphics took the payload in (it drops one it cannot
        // parse) and writes it out again, tag and bytes unchanged, when the event is serialised again (in its own
        // place among the fields, not at the end)
        let stamp: UInt64 = 123_456_789
        let new = dockSwipe(.horizontal, progress: -0.5, phase: .ended, velocity: 30, format: .hidPayload, timestamp: stamp, allow: true) ?? []
        let mid = dockSwipe(.horizontal, progress: 0.25, phase: .changed, format: .hidPayload, timestamp: stamp, allow: true) ?? []
        func tail(_ e: CGEvent?, _ p: Data) -> Bool {
            guard let d = e?.data as Data? else { return false }
            return d.range(of: Data([UInt8(p.count >> 8), UInt8(p.count & 0xFF), 0x10, 0x6D]) + p) != nil
        }
        let pEnd = dockSwipePayload(motion: .horizontal, progress: -0.5, phase: .ended, velocity: 30, timestamp: stamp)
        let pMid = dockSwipePayload(motion: .horizontal, progress: 0.25, phase: .changed, velocity: 0, timestamp: stamp)
        func u32(_ d: Data, _ at: Int) -> UInt32 { d.subdata(in: at..<at + 4).withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self)) } }
        func i32(_ d: Data, _ at: Int) -> Int32 { Int32(bitPattern: u32(d, at)) }
        let n = new.first
        check("dockSwipePayload", new.count == 2 && mid.count == 2 && n?.type.rawValue == 30 && new[1].type.rawValue == 29
                  && n?.getIntegerValueField(field(110)) == 23 && n?.getIntegerValueField(field(132)) == 4
                  && n?.getDoubleValueField(field(138)) == 3 && n?.getDoubleValueField(field(129)) == 30
                  && tail(n, pEnd) && tail(mid.first, pMid)
                  && pEnd.count == 96 && pMid.count == 68 && u32(pEnd, 24) == 2 && u32(pMid, 24) == 1
                  && u32(pEnd, 32) == 23 && u32(pEnd, 36) == 4 << 24 && u32(pMid, 36) == 2 << 24
                  && i32(pEnd, 64) == -32768 && i32(pMid, 64) == 16384 && u32(pEnd, 72) == 9 && i32(pEnd, 84) == 30 << 16,
              "events \(new.count)+\(mid.count) payload \(pEnd.count)/\(pMid.count) bytes, count \(u32(pEnd, 24))/\(u32(pMid, 24)), progress \(i32(pEnd, 64))/\(i32(pMid, 64)), payload kept \(tail(n, pEnd))/\(tail(mid.first, pMid))")
        // following the fingers: progress adds up, a still frame sends nothing, backing off at the end cancels
        var track = DockSwipeTrack(.vertical)
        let a = track.move(0.1), b = track.move(0), c = track.move(0.2)
        let end = track.end()
        var back2 = DockSwipeTrack(.horizontal)
        _ = back2.move(0.3); _ = back2.move(0.2); _ = back2.move(-0.1)
        let cancel = back2.end()
        check("dockSwipeTrack", a?.phase == .began && b == nil && c?.phase == .changed && abs((c?.progress ?? 0) - 0.3) < 1e-9
                  && end.phase == .ended && abs(end.velocity - 20) < 1e-9 && cancel.phase == .cancelled && track.started == false
                  && abs(progressPerPoint(.vertical, screen: CGSize(width: 1000, height: 500), spaces: 3) - 0.002) < 1e-12,
              "\(a?.phase.rawValue ?? 0) \(c?.phase.rawValue ?? 0) end \(end.phase.rawValue) v \(end.velocity) back \(cancel.phase.rawValue)")
        out["pass"] = ok
        return out
    }
}
