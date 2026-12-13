import AppKit
import ApplicationServices

/// Speaking into the text field the hand has just clicked in, in any app (the owner's ask after the live
/// session of 2026-12-09: dictation in text inputs, by itself, when you click in one).
///
/// Off by default, and only while the hand clicks on the Mac's desktop (`SystemPointer`). After a click of
/// the hand (not a drag) the element that has the keyboard is asked for through Accessibility; if it takes
/// text and is not a password field, dictation starts (`Dictation`: recognised on this Mac, never sent
/// anywhere). What is heard is shown in a small bubble by the pointer and is put into the field ONCE, when
/// the person has been silent for `silence` seconds: as the field's selected text, through Accessibility, so
/// it goes in at the caret. Nothing is typed key by key, and nothing is written into a field that no longer
/// has the keyboard.
/// It ends without writing when nothing is heard for `patience` seconds, when the hand presses again, when
/// hand control of the pointer stops (Escape, the trackpad), or when the switch goes off.
///
/// NEVER TRIED on a real desktop. Known limit: apps that do not let Accessibility set the selected text
/// (some web and Electron text boxes) get nothing, and the bubble says so.
@MainActor @Observable final class DeskDictation {
    /// A text field somewhere on the desktop. `token` tells two apart for the scripted checks.
    struct Target: @unchecked Sendable, Equatable {
        var element: AXUIElement?
        var token = 0
        static func == (a: Target, b: Target) -> Bool {
            if let x = a.element, let y = b.element { return CFEqual(x, y) }
            return a.element == nil && b.element == nil && a.token == b.token
        }
    }

    /// What is asked of the desktop, so that the checks can stand in for it. All three are called off the main
    /// thread (an app that does not answer holds an Accessibility call for its whole timeout).
    struct Desk: Sendable {
        /// The element that has the keyboard, if it takes text. Never a password field, never this app's own.
        var focusedText: @Sendable () -> Target?
        /// Puts `text` in at that element's caret. False: it would not take it.
        var insert: @Sendable (Target, String) -> Bool
    }

    enum Phase: Equatable { case idle, looking, listening(Target) }

    static let settle = 0.15, silence = 1.5, patience = 6.0

    /// The switch (the pointer's popover).
    var isOn = false { didSet { if !isOn { cancel() } } }
    private(set) var phase = Phase.idle
    /// What the bubble by the pointer says, or nil for no bubble.
    private(set) var bubble: String?
    @ObservationIgnored private var text = ""
    @ObservationIgnored private var final = false
    @ObservationIgnored private var lookAt = 0.0
    @ObservationIgnored private var since = 0.0
    @ObservationIgnored private var lastChange = 0.0
    @ObservationIgnored private var bubbleUntil = 0.0
    @ObservationIgnored private var clock = 0.0
    /// Bumped whenever what is under way is given up: answers that come back for an earlier round are dropped.
    @ObservationIgnored private var round = 0
    @ObservationIgnored private let desk: Desk
    @ObservationIgnored private let speech: SpeechRecognizing
    @ObservationIgnored private let queue = DispatchQueue(label: "lab.deskdictation", qos: .userInitiated)
    @ObservationIgnored private let inline: Bool
    @ObservationIgnored private lazy var panel = BubblePanel()

    /// `desk` and `speech` nil: the real desktop and the real recogniser. With stand-ins the desk is asked on
    /// the calling thread (a check reads the result at once) and no bubble window is made.
    init(desk: Desk? = nil, speech: SpeechRecognizing? = nil) {
        self.desk = desk ?? Desk(focusedText: Self.focusedText, insert: Self.insert)
        self.speech = speech ?? Dictation.shared
        inline = desk != nil
    }

    /// The hand let go of a click on the desktop (`moved`: pixels between its press and its release).
    func clicked(moved: CGFloat, now: Double) {
        guard isOn else { return }
        cancel()
        guard moved <= 12 else { return }       // a drag selects or moves something: not a place to write
        phase = .looking
        lookAt = now + Self.settle              // the app under the click takes the keyboard a moment later
    }

    /// The hand pressed the button again: whatever was under way is given up, nothing is written.
    func pressed() { if phase != .idle { cancel() } }

    /// Gives up what is under way. Nothing is written.
    func cancel() {
        round += 1
        if case .listening = phase { speech.stop() }
        phase = .idle; text = ""; final = false
        say(nil)
    }

    /// Once per displayed frame.
    func update(now: Double) {
        clock = now
        if bubble != nil, bubbleUntil > 0, now >= bubbleUntil { say(nil) }
        switch phase {
        case .idle: break
        case .looking:
            guard now >= lookAt else { return }
            lookAt = .infinity
            let r = round, desk = desk
            ask({ desk.focusedText() }) { [weak self] target in
                guard let self, self.round == r, self.phase == .looking else { return }
                guard let target else { self.phase = .idle; return }
                self.listen(to: target)
            }
        case .listening(let target):
            if text.isEmpty {
                if now - since > Self.patience { cancel() }
            } else if final || now - lastChange > Self.silence {
                write(text, to: target)
            }
        }
    }

    private func listen(to target: Target) {
        phase = .listening(target)
        text = ""; final = false; since = clock; lastChange = clock
        say("Listening…")
        let r = round
        speech.start { [weak self] heard, isFinal in
            guard let self, self.round == r, case .listening = self.phase else { return }
            if heard != self.text { self.text = heard; self.lastChange = self.clock; self.say(heard) }
            if isFinal { self.final = true }
        }
        // (the recogniser can refuse at once: no permission, no on-device model for the language)
        if case .unavailable(let why) = speech.state { cancel(); say(why, for: 4) }
    }

    private func write(_ words: String, to target: Target) {
        round += 1
        speech.stop()
        phase = .idle; text = ""; final = false
        let r = round, desk = desk
        ask({ desk.focusedText() == target && desk.insert(target, words) }) { [weak self] done in
            guard let self, self.round == r else { return }
            self.say(done ? "✓ " + words : "This field would not take the text", for: done ? 1.2 : 4)
        }
    }

    private func ask<T: Sendable>(_ work: @escaping @Sendable () -> T, then: @escaping @MainActor (T) -> Void) {
        if inline { then(work()); return }
        queue.async { let v = work(); DispatchQueue.main.async { MainActor.assumeIsolated { then(v) } } }
    }

    private func say(_ s: String?, for seconds: Double = 0) {
        if bubble != s { bubble = s }
        bubbleUntil = s != nil && seconds > 0 ? clock + seconds : 0
        if !inline { panel.show(s) }
    }

    // MARK: the real desktop

    nonisolated private static func focusedElement() -> AXUIElement? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.3)
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &v) == .success, let v,
              CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        let e = v as! AXUIElement
        AXUIElementSetMessagingTimeout(e, 0.3)
        return e
    }

    nonisolated private static let focusedText: @Sendable () -> Target? = {
        guard let e = focusedElement() else { return nil }
        func string(_ attribute: String) -> String? {
            var v: CFTypeRef?
            return AXUIElementCopyAttributeValue(e, attribute as CFString, &v) == .success ? v as? String : nil
        }
        // a field that takes typed text, and never a password
        guard ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"].contains(string(kAXRoleAttribute) ?? ""),
              string(kAXSubroleAttribute) != "AXSecureTextField" else { return nil }
        var settable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(e, kAXSelectedTextAttribute as CFString, &settable) == .success, settable.boolValue else { return nil }
        var pid: pid_t = 0
        guard AXUIElementGetPid(e, &pid) == .success, pid != getpid() else { return nil }
        return Target(element: e)
    }

    nonisolated private static let insert: @Sendable (Target, String) -> Bool = { target, words in
        guard let e = target.element else { return false }
        return AXUIElementSetAttributeValue(e, kAXSelectedTextAttribute as CFString, words as CFString) == .success
    }
}

/// The bubble by the pointer: a small window that takes neither the keyboard nor the mouse.
@MainActor private final class BubblePanel {
    private var panel: NSPanel?
    private let label = NSTextField(labelWithString: "")

    func show(_ text: String?) {
        guard let text else { panel?.orderOut(nil); return }
        if panel == nil {
            let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
            p.level = .statusBar
            p.isOpaque = false
            p.backgroundColor = .clear
            p.ignoresMouseEvents = true
            p.hidesOnDeactivate = false       // a panel hides when its app is not in front, and this one is for when it is not
            p.hasShadow = true
            p.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
            let box = NSVisualEffectView()
            box.material = .hudWindow; box.state = .active
            box.wantsLayer = true; box.layer?.cornerRadius = 12; box.layer?.masksToBounds = true
            label.font = .systemFont(ofSize: 15, weight: .medium)
            label.textColor = .white
            label.lineBreakMode = .byTruncatingHead         // the newest words stay in sight
            label.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(label)
            NSLayoutConstraint.activate([label.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 14),
                                         label.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -14),
                                         label.centerYAnchor.constraint(equalTo: box.centerYAnchor)])
            p.contentView = box
            panel = p
        }
        label.stringValue = "🎙 " + text
        let width = min(max(label.intrinsicContentSize.width + 28, 140), 520)
        let at = NSEvent.mouseLocation
        panel?.setFrame(NSRect(x: at.x + 18, y: at.y - 52, width: width, height: 36), display: true)
        panel?.orderFrontRegardless()
    }
}

extension DeskDictation {
    /// The rules above on a scripted desk and a scripted recogniser: a click in a text field is listened to
    /// and written once after the silence; a click elsewhere, a drag, a field that lost the keyboard, a second
    /// press and the switch going off write nothing.
    static func selfCheck() -> [String: Any] {
        var out: [String: Any] = [:]
        func check(_ name: String, _ pass: Bool, _ seen: Any) { out[name] = ["pass": pass, "seen": "\(seen)"] }
        final class Mic: SpeechRecognizing {
            var state = DictationState.idle
            var onText: ((String, Bool) -> Void)?
            var starts = 0, stops = 0
            func start(onText: @escaping (String, Bool) -> Void) { starts += 1; self.onText = onText }
            func stop() { stops += 1; onText = nil }
        }
        final class Room: @unchecked Sendable { var focus: Target? = Target(token: 1); var written: [String] = []; var takes = true }
        func make() -> (DeskDictation, Mic, Room) {
            let mic = Mic(), room = Room()
            let d = DeskDictation(desk: Desk(focusedText: { room.focus }, insert: { _, s in if room.takes { room.written.append(s) }; return room.takes }),
                                  speech: mic)
            d.isOn = true
            return (d, mic, room)
        }
        func run(_ d: DeskDictation, from a: Double, to b: Double) { var t = a; while t <= b + 1e-9 { d.update(now: t); t += 1.0 / 60 } }

        do {
            let (d, mic, room) = make()
            d.clicked(moved: 2, now: 0); run(d, from: 0, to: 0.3)
            let listening = d.phase == .listening(Target(token: 1)) && mic.starts == 1
            mic.onText?("hola", false); run(d, from: 0.3, to: 1.0)
            mic.onText?("hola mundo", false); run(d, from: 1.0, to: 2.0)
            let early = room.written
            run(d, from: 2.0, to: 2.7)
            check("aClickInATextFieldIsHeardAndWrittenOnce", listening && early.isEmpty && room.written == ["hola mundo"] && d.phase == .idle && mic.stops >= 1,
                  "listening \(listening) before the silence \(early) written \(room.written)")
        }
        do {
            let (d, mic, room) = make()
            room.focus = nil
            d.clicked(moved: 2, now: 0); run(d, from: 0, to: 1)
            let nowhere = mic.starts == 0 && d.phase == .idle
            room.focus = Target(token: 1)
            d.clicked(moved: 60, now: 1); run(d, from: 1, to: 2)
            check("aClickElsewhereAndADragAreNotListenedTo", nowhere && mic.starts == 0 && room.written.isEmpty, "starts \(mic.starts)")
        }
        do {
            let (d, mic, room) = make()
            d.clicked(moved: 0, now: 0); run(d, from: 0, to: 0.3)
            mic.onText?("uno", false)
            room.focus = Target(token: 2)                       // the keyboard is somewhere else by the time it is written
            run(d, from: 0.3, to: 2.5)
            let moved = room.written
            d.clicked(moved: 0, now: 3); run(d, from: 3, to: 3.3)
            mic.onText?("dos", false); d.pressed(); run(d, from: 3.3, to: 6)
            let pressed = room.written
            d.clicked(moved: 0, now: 6); run(d, from: 6, to: 6.3)
            mic.onText?("tres", false); d.isOn = false; run(d, from: 6.3, to: 9)
            check("aFieldThatLostTheKeyboardASecondPressAndTheSwitchWriteNothing", moved.isEmpty && pressed.isEmpty && room.written.isEmpty && d.phase == .idle,
                  "after the focus moved \(moved) after a press \(pressed) after the switch \(room.written)")
        }
        do {
            let (d, mic, room) = make()
            d.clicked(moved: 0, now: 0); run(d, from: 0, to: 0.3)
            run(d, from: 0.3, to: 7)
            check("nothingHeardEndsByItself", d.phase == .idle && mic.stops >= 1 && room.written.isEmpty, "phase \(d.phase) stops \(mic.stops)")
        }
        out["pass"] = !out.values.contains { ($0 as? [String: Any])?["pass"] as? Bool == false }
        return out
    }
}
