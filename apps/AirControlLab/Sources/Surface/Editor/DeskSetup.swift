import AppKit
import ACSurface
import Foundation
import Observation
import simd

/// The setup owns the desk while visible. A control is added in one edit,
/// only after both the physical target and its behaviour have been chosen.
@MainActor @Observable final class DeskSetup {
    enum Page: Equatable {
        case home, objects, corners, areaAction, gesture, motion, windowApp, tap, numbers, record, finish
        case pick, edit, reposition, confirmRemoval
    }
    enum Choice: String {
        case area = "Add area", object = "Objects", finish = "Finish"
        case turn = "Turn", move = "Slide", tap = "Tap", next = "Next object", back = "Back"
        case apps = "Switch apps", windows = "App windows", numbers = "⌘ + number", keys = "Shortcut"
        /// Whose windows an object steps through: the app in front, or one app the object is bound to.
        case front = "Front app", chrome = "Chrome", iterm = "iTerm", cursor = "Cursor"
        case play = "Play / Pause", desktop = "Desktop", volume = "Volume", mute = "Mute", trackpad = "Trackpad"
        case undo = "Undo last", preview = "Preview", start = "Go live", cancel = "Cancel"
        case three = "⌘1 – 3", five = "⌘1 – 5", nine = "⌘1 – 9"
        case pad = "Bare desk", pick = "Edit control", reposition = "Move", resize = "Resize"
        case remove = "Remove", confirm = "Remove it", toggle = "Enable"
        var symbol: String {
            switch self {
            case .pick: "slider.horizontal.3"
            case .reposition: "arrow.up.and.down.and.arrow.left.and.right"
            case .resize: "arrow.up.left.and.arrow.down.right"
            case .remove, .confirm: "trash"
            case .toggle: "power"
            case .area: "rectangle.dashed"
            case .object: "cube"
            case .finish: "checkmark.circle"
            case .turn: "arrow.clockwise"
            case .move: "arrow.left.and.right"
            case .tap: "hand.tap.fill"
            case .next: "forward.end"
            case .back, .cancel: "chevron.left"
            case .apps: "square.stack.3d.up"
            case .windows, .front: "macwindow.on.rectangle"
            case .chrome, .iterm, .cursor: "macwindow"
            case .numbers, .three, .five, .nine: "number"
            case .keys: "keyboard"
            case .play: "playpause.fill"
            case .desktop: "desktopcomputer"
            case .volume: "speaker.wave.2.fill"
            case .mute: "speaker.slash.fill"
            case .trackpad, .pad: "cursorarrow"
            case .undo: "arrow.uturn.backward"
            case .preview: "eye"
            case .start: "bolt.fill"
            }
        }
    }

    /// The apps an object can be bound to, by bundle identifier: one object per app, each a dial for that
    /// app's windows. A fixed short list because the choices are tiles touched on the desk (six at most).
    static let dialApps: [Choice: String] = [.chrome: "com.google.Chrome", .iterm: "com.googlecode.iterm2",
                                             .cursor: "com.todesktop.230313mzl4w4u92"]

    private(set) var page = Page.home
    private(set) var selected: Int?
    private(set) var region: Region?
    private(set) var boundID: String?
    private(set) var trigger: Trigger = .turn
    private(set) var corner: EditorPoint?
    private(set) var shape: ACSurface.Shape?
    private(set) var forward: KeyStroke?
    private(set) var message: String?
    private(set) var progress = 0.0
    private(set) var hovered: Int?
    private(set) var waiting = true
    private(set) var history: [Workspace] = []
    @ObservationIgnored private var press = DeskSetupPress()
    @ObservationIgnored private var offered = Set<Int>()
    @ObservationIgnored private var lastChoice = -Double.infinity
    private var objectOrder = [Int]()

    var choices: [Choice] {
        switch page {
        case .home: return [.area, .object, .finish]
        case .objects: return [.back]
        case .corners: return []
        case .areaAction: return [.play, .volume, .trackpad, .desktop, .keys, .back]
        case .gesture: return [.turn, .move, .tap, .next, .back] + (boundID == nil ? [] : [.remove])
        case .motion: return [.apps, .windows, .numbers, .keys, .volume, .back]
        case .windowApp: return [.front, .chrome, .iterm, .cursor, .back]
        case .tap: return [.play, .mute, .desktop, .keys, .back]
        case .numbers: return [.three, .five, .nine, .back]
        case .record: return [.cancel]
        case .finish: return [.preview, .start, .undo, .pad, .back, .pick]
        case .pick, .reposition: return []
        case .edit: return [.reposition, .resize, .toggle, .remove, .back]
        case .confirmRemoval: return [.back, .confirm]
        }
    }

    var title: String {
        switch page {
        case .home: "Place an object or add an area"
        case .objects: "Place an object and lift your hand"
        case .corners: corner == nil ? "Touch the first corner" : "Touch the opposite corner"
        case .pick: "Touch the area or object to edit"
        case .edit: "Edit " + (region?.name ?? "area")
        case .reposition: "Touch the new centre"
        case .confirmRemoval: "Remove this control and its actions?"
        case .areaAction: "What should this area do?"
        case .gesture: "How will you use this object?"
        case .motion: trigger == .turn ? "What should turning do?" : "What should sliding do?"
        case .windowApp: "Whose windows?"
        case .tap: "What should a tap do?"
        case .numbers: "Choose the shortcut range"
        case .record: trigger == .turn || trigger == .move ? (forward == nil ? "Press the forward shortcut" : "Press the back shortcut") : "Press your shortcut"
        case .finish: "Ready to try your desk?"
        }
    }

    func help(_ model: SurfaceModel) -> String {
        switch page {
        case .home: return "Place a flat, contrasting object. Touch an existing control to edit it."
        case .pick: return "Touch any control on the map. Hold four fingers down to cancel."
        case .edit: return "Move the centre with one touch or resize with two new corners. The actions stay the same."
        case .reposition: return "Touch the new centre with your index finger. Hold four fingers down to cancel."
        case .confirmRemoval: return "This removes its actions too. Hold Remove it to confirm."
        case .objects: return "Leave a gap around the object. Use a colourful card or a lid with a clear pattern."
        case .corners: return "Hold one index finger still, then lift. Hold four fingers down to cancel."
        case .areaAction: return "Volume follows the long side of your area. Shortcut records a key combination."
        case .gesture:
            if selectedObject(model)?.angle == nil { return "Rotation is unclear. Slide or tap this object, or try a longer card." }
            return "Turn clockwise to advance, slide horizontally or tap the object like a button."
        case .motion: return (trigger == .turn ? "Turn 25° per step. " : "Slide 4 cm per step. ") + "App windows goes through one app's windows. Shortcut records both directions."
        case .windowApp:
            // The key is this Mac's own: it moves with the keyboard layout.
            return "Front app: the windows of whatever app is in front (\(EditorKeys.nextWindow().title) and \(EditorKeys.nextWindow(back: true).title)). "
                + "An app's name binds this object to it: the first step brings that app forward, the next ones go through its windows."
        case .tap: return "Tap once and lift your finger. Use Shortcut to record a keyboard combination."
        case .numbers: return "Starts at ⌘1. Each step picks the next or previous number and wraps at the ends."
        case .record: return "Press the keys on your Mac. Esc cancels recording."
        case .finish: return "Preview keeps Mac actions off. Go live saves your layout and enables Mac actions. Hold four fingers to return."
        }
    }

    func selectedObject(_ model: SurfaceModel) -> SurfaceObject? {
        model.mapObjects.first { $0.id == selected }
    }

    func enabled(_ choice: Choice, _ model: SurfaceModel) -> Bool {
        switch choice {
        case .turn: return selectedObject(model)?.angle != nil
        case .undo: return !history.isEmpty
        case .next: return objectOrder.count > 1
        case .pick: return !model.workspace.things.isEmpty || !model.workspace.regions.isEmpty
        case .resize, .reposition: return region?.attachedTo == nil
        case .start: return !Dictation.isAutomatedRun
        default: return true
        }
    }

    private func go(_ destination: Page, _ text: String? = nil) {
        page = destination
        message = text
        // A physical choice already latched the press. A keyboard shortcut
        // can finish with the hand off the desk, ready for the next touch.
        if press.progress > 0 { press = DeskSetupPress() }
        hovered = nil
        progress = 0
        waiting = press.waitingForLift
        forward = nil
        if destination == .home {
            selected = nil
            boundID = nil
            region = nil
            corner = nil
            shape = nil
        }
    }

    func cameraChanged() {
        press = DeskSetupPress()
        offered.removeAll()
        objectOrder.removeAll()
        go(.home, "View changed. Lift your fingers to continue.")
    }

    func undo(_ model: SurfaceModel) {
        guard model.setup === self, !model.workspace.isLocked, let previous = history.popLast() else { return }
        model.workspace = previous
        go(.home, "Undid the last edit.")
    }

    func cancel() { press = DeskSetupPress(); go(.home) }

    func observe(_ model: SurfaceModel, frame: SurfaceFrame) {
        let area = model.deskArea
        let t = frame.time
        let candidates = SurfaceModel.objectsShown(frame.objects, zone: model.objectZoneShape()).filter { object in
            // (a named control always; a new thing only when it could be one: "Next object" through clutter is no use)
            object.canSelect && (object.identity != nil || ObjectSight.isCandidate(object)) && object.centre.x >= area.lo.x && object.centre.x <= area.hi.x &&
            object.centre.y >= area.lo.y && object.centre.y <= area.hi.y
        }
        let ids = candidates.map(\.id)
        if objectOrder != ids { objectOrder = ids }
        if let selected, !frame.objects.contains(where: { $0.id == selected }) {
            go(.home, "Object out of view. Put it back to try again.")
            return
        }
        if selected == nil && (page == .objects || (page == .home && t - lastChoice > 0.75)),
           let object = candidates.first(where: { page == .objects || ($0.identity == nil && !offered.contains($0.id)) }),
           !frame.touches.contains(where: \.isDown) {
            select(object.id, model)
            return
        }
        let cells = DeskSetupGrid.cells(count: choices.count, in: area)
        let index = frame.touches.first { $0.finger == .index }
        let hit = index.flatMap { DeskSetupGrid.hit($0.at, cells: cells) }
        if hit != hovered { hovered = hit }
        let action = hit.flatMap { choices.indices.contains($0) ? choices[$0] : nil }
        let duration = action == .start || action == .confirm ? 0.7 : 0.16
        let point = press.update(frame.touches, time: t, hold: duration)
        if press.progress != progress { progress = press.progress }
        if press.waitingForLift != waiting { waiting = press.waitingForLift }
        guard let point else { return }
        if let i = DeskSetupGrid.hit(point, cells: cells) {
            choose(choices[i], model)
        } else if page == .corners {
            mark(point, model)
        } else if page == .reposition, let region {
            replaceShape(EditorGeometry.moved(region.shape, by: point - region.shape.centre, snapping: false), model)
        } else if page == .home || page == .objects || page == .pick {
            if let o = frame.objects.first(where: { !$0.isAmbiguous && ACSurface.Shape.polygon($0.outline).contains(point) }) {
                select(o.id, model)
            } else if page != .objects, let target = model.workspace.regions
                .filter({ model.editorShape($0).shape.contains(point) })
                .max(by: { ($0.priority, -EditorGeometry.area($0.shape)) < ($1.priority, -EditorGeometry.area($1.shape)) }) {
                region = target
                go(.edit)
            } else {
                message = page == .home ? "Touch Add area to mark two corners." : "Touch a control inside its outline."
            }
        }
    }

    private func select(_ id: Int, _ model: SurfaceModel) {
        boundID = model.mapObjects.first { $0.id == id }?.identity
        offered.insert(id)
        selected = id
        go(.gesture)
    }

    private func mark(_ point: EditorPoint, _ model: SurfaceModel) {
        let area = model.deskArea
        guard point.x >= area.lo.x, point.x <= area.hi.x, point.y >= area.lo.y, point.y <= area.hi.y else {
            message = "Try again inside the map."
            return
        }
        guard let corner else { self.corner = point; message = nil; return }
        let rect = EditorGeometry.drawn(from: corner, to: point, circle: false, snapping: false)
        guard let rect, simd_reduce_min(simd_abs(point - corner)) >= 0.025, model.editorFootprint().contains(rect) else {
            message = "Choose a corner at least 2.5 cm across and down, inside the map."
            return
        }
        if region != nil { replaceShape(rect, model); return }
        shape = rect
        go(.areaAction)
    }

    private func replaceShape(_ shape: ACSurface.Shape, _ model: SurfaceModel) {
        guard let region, region.attachedTo == nil, !model.workspace.isLocked,
              let index = model.workspace.regions.firstIndex(of: region) else { go(.home); return }
        guard model.editorFootprint().contains(shape) else {
            message = "That would go off the desk. Try closer to the centre."
            return
        }
        history.append(model.workspace)
        model.workspace.regions[index].shape = shape
        go(.home, "Updated · " + region.name)
    }

    func choose(_ choice: Choice, _ model: SurfaceModel) {
        guard model.setup === self, !model.workspace.isLocked, choices.contains(choice), enabled(choice, model) else { return }
        lastChoice = model.frame.time
        switch choice {
        case .area: go(.corners)
        case .object: go(.objects)
        case .next:
            if !objectOrder.isEmpty { select(objectOrder[((objectOrder.firstIndex(of: selected ?? -1) ?? -1) + 1) % objectOrder.count], model) }
        case .finish: go(.finish)
        case .pick: go(.pick)
        case .reposition: go(.reposition)
        case .resize: go(.corners)
        case .toggle:
            guard let region, let i = model.workspace.regions.firstIndex(of: region) else { return }
            history.append(model.workspace)
            model.workspace.regions[i].isEnabled.toggle()
            go(.home, (region.isEnabled ? "Disabled · " : "Enabled · ") + region.name)
        case .remove: go(.confirmRemoval)
        case .confirm:
            if let id = boundID {
                history.append(model.workspace)
                model.editorDeleteThing(id)
            } else if let region {
                history.append(model.workspace)
                model.editorDeleteRegion(region.id)
            }
            go(.home, "Removed control")
        case .back, .cancel:
            switch page {
            case .motion, .tap: go(.gesture)
            case .windowApp: go(.motion)
            case .confirmRemoval: go(region == nil ? .gesture : .edit)
            case .numbers: go(.motion)
            case .record: go(shape != nil ? .areaAction : trigger == .tap(count: 1, fingers: 1) ? .tap : .motion)
            default: go(.home)
            }
        case .turn, .move, .tap:
            trigger = choice == .turn ? .turn : choice == .move ? .move : .tap(count: 1, fingers: 1)
            go(choice == .tap ? .tap : .motion)
        case .apps: steps(.apps, model)
        case .windows: go(.windowApp)
        case .front: steps(.windows, model)
        case .chrome, .iterm, .cursor: steps(.windows, model, app: Self.dialApps[choice], name: choice.rawValue)
        case .numbers:
            go(.numbers)
        case .three, .five, .nine: steps(.numbers(count: choice == .three ? 3 : choice == .five ? 5 : 9), model)
        case .keys:
            if shape != nil { trigger = .tap(count: 1, fingers: 1) }
            go(.record)
        case .play: apply(model, action: .media(.playPause), quick: .play)
        case .mute: apply(model, action: .volume(.toggleMute))
        case .desktop: apply(model, action: .system(.showDesktop), quick: .desktop)
        case .volume: apply(model, drive: .volume, quick: .volume)
        case .trackpad: apply(model, kind: .trackpad)
        case .undo:
            undo(model)
        case .pad:
            model.wholeDeskIsTrackpad.toggle()
            go(.finish, model.wholeDeskIsTrackpad ? "Bare desk is a trackpad." : "Trackpad outside areas is off.")
        case .preview, .start:
            if choice == .start && model.hasUnsavedLayout && !model.save() {
                message = model.log.last?.text ?? "Could not save this layout."
                return
            }
            model.setup = nil
            model.isArmed = choice == .start
            model.note(.note, model.isArmed ? "Desk live" : "Preview only", "Hold four fingers to edit")
        }
    }

    func record(_ key: KeyStroke, _ model: SurfaceModel) {
        guard page == .record, model.setup === self else { return }
        if trigger == .turn || trigger == .move {
            guard let forward else { self.forward = key; return }
            steps(.shortcuts(forward: forward, back: key), model)
        } else {
            apply(model, action: .key(key))
        }
    }

    private func steps(_ output: ObjectSteps.Output, _ model: SurfaceModel, app: String? = nil, name: String = "") {
        apply(model, drive: .objectSteps(ObjectSteps(output, trigger: trigger)), app: app, appName: name)
    }

    /// `app`: the object is bound to that app (bundle identifier). Two rules on the same gesture do it, with
    /// what the mapping engine already has: the steps count only while the app is in front, and with any
    /// other app in front the gesture's start brings it forward.
    private func apply(_ model: SurfaceModel, action: Action = .none, drive: Drive? = nil,
                       quick: QuickArea? = nil, kind: Region.Kind = .button, app: String? = nil, appName: String = "") {
        guard !model.workspace.isLocked, model.setup === self else { return }
        let before = model.workspace
        var result: String
        if let shape {
            guard model.editorFootprint().contains(shape),
                  let id = model.editorPlace(quick?.kind ?? kind, shape: shape, quick: quick) else {
                go(.home, "Area out of view. Mark both corners again.")
                return
            }
            if quick == nil && action != .none {
                model.workspace.mappings.append(Mapping(target: id, trigger: .tap(count: 1, fingers: 1), action: action))
            }
            result = quick?.name ?? (kind == .trackpad ? "Trackpad" : action.title)
        } else {
            guard let object = selectedObject(model), !object.isAmbiguous else {
                go(.home, "Use two objects that look different.")
                return
            }
            guard let id = object.identity ?? model.adopt(objectID: object.id, name: model.newObjectName)?.id else {
                message = "Lift your hand or remove look-alike objects, then try again."
                return
            }
            let mapping = Mapping(target: id, trigger: trigger, action: action, drives: drive,
                                  curve: EditorRules.defaultCurve(for: trigger))
            if let app {
                // This gesture now belongs to the app: whatever it did before goes, in front of any app.
                model.workspace.mappings.removeAll { $0.target == id && $0.trigger == trigger }
                model.workspace.mappings.append(mapping)
                model.editorBindWindows(mapping.id, to: app, appName: appName)
                result = appName + " windows"
            } else {
                let existing = model.workspace.mappings.firstIndex { $0.target == id && $0.trigger == trigger && $0.conditions == Condition() }
                if let existing { model.workspace.mappings[existing] = mapping }
                else { model.workspace.mappings.append(mapping) }
                result = mapping.title
            }
        }
        history.append(before)
        go(.home, "Added · " + result)
        model.note(.note, result, "Added in setup")
    }
}

extension SurfaceObject {
    var canSelect: Bool { isSettled && !isCovered && !isAmbiguous && (identity != nil || hasAppearance) }
}

extension SurfaceModel {
    var newObjectName: String {
        var n = 1
        while workspace.things.contains(where: { $0.name == "Object \(n)" }) { n += 1 }
        return "Object \(n)"
    }
}

extension DeskSetup {
    static func selfCheck() -> [String: Any] {
        var failures: [String] = []
        func check(_ name: String, _ result: Bool) {
            if !result { failures.append(name) }
        }
        let desk = SurfaceModel(defaults: nil)
        let log = EffectLog()
        let hub = SurfaceHub(model: desk, effects: .recording(into: log))
        desk.wholeDeskIsTrackpad = true
        desk.isArmed = true
        hub.setupAvailable = true
        var time = 0.0
        var objects: [SurfaceObject] = []
        func send(_ tips: [SurfaceTouch], frames: Int) {
            for _ in 0..<frames {
                time += 1.0 / 60
                hub.step(time: time, touches: tips, objects: objects)
            }
        }
        let four = [Finger.index, .middle, .ring, .little].enumerated().map {
            SurfaceTouch(id: $0.offset, finger: $0.element, at: SIMD2(Double($0.offset) * 0.02, 0.2))
        }
        send(four, frames: 82)
        send([], frames: 18)
        guard let setup = desk.setup else { return ["pass": false, "failures": ["fourFingerEntry"]] }
        check("setupPausesActions", !desk.isArmed)
        log.clear()
        func press(_ p: EditorPoint) {
            send([SurfaceTouch(id: 1, at: p)], frames: 24)
            send([], frames: 17)
        }
        func choose(_ c: Choice) {
            guard let index = setup.choices.firstIndex(of: c) else { failures.append(c.rawValue); return }
            let cell = DeskSetupGrid.cells(count: setup.choices.count, in: desk.deskArea)[index]
            press((cell.lo + cell.hi) / 2)
        }
        choose(.area)
        press(SIMD2(-0.11, 0.25))
        press(SIMD2(0.02, 0.34))
        choose(.play)
        check("fingerArea", desk.workspace.regions.count == 1 && desk.workspace.mappings.first?.action == .media(.playPause))
        if let region = desk.workspace.regions.first {
            press(region.shape.centre)
            choose(.reposition)
            press(SIMD2(-0.08, 0.18))
            check("moveKeepsAction", desk.workspace.regions.first?.id == region.id &&
                  desk.workspace.mappings.first?.target == region.id && abs((desk.workspace.regions.first?.shape.centre.y ?? 0) - 0.18) < 0.001)
            choose(.finish)
            choose(.pick)
            press(SIMD2(-0.08, 0.18))
            choose(.resize)
            press(SIMD2(-0.15, 0.2))
            press(SIMD2(0.03, 0.3))
            check("resizeKeepsAction", desk.workspace.regions.count == 1 && desk.workspace.mappings.count == 1 &&
                  desk.workspace.regions.first?.shape.contains(SIMD2(-0.14, 0.21)) == true)
        }
        var card = SurfaceObject(id: 3, outline: [], centre: SIMD2(0.14, 0.34), angle: 0)
        objects = [card]
        send([], frames: 64)
        check("noEmptyAppearance", setup.page == .home && desk.adopt(objectID: 3, name: "Empty") == nil)
        desk.appearanceOf = { _ in Data([1, 2, 3]) }
        card.hasAppearance = true
        objects = [card]
        send([], frames: 12)
        check("objectOffered", setup.page == .gesture)
        choose(.turn)
        choose(.windows)
        choose(.front)
        check("assignedWindowDial", desk.workspace.things.count == 1 &&
              desk.workspace.mappings.last?.drives == .objectSteps(ObjectSteps(.windows, trigger: .turn)))
        card.identity = desk.workspace.things.first?.id
        objects = [card]
        // One object per app: bound to Chrome, a turn with another app in front brings Chrome forward and
        // nothing else; with Chrome in front it steps through its windows. Then back to the front app's.
        do {
            let unbound = desk.workspace
            choose(.object)
            choose(.turn)
            choose(.windows)
            choose(.chrome)
            let chrome = Self.dialApps[.chrome] ?? ""
            let id = card.identity ?? ""
            func turned(front: String) -> [MappingEngine.Command] {
                var engine = MappingEngine()
                let events = [InteractionEvent(target: id, trigger: .turn, phase: .began, time: 1),
                              InteractionEvent(target: id, trigger: .turn, value: SIMD2(-0.6, 0), phase: .changed, time: 1)]
                return engine.step(time: 1, events: events, workspace: desk.workspace, context: Context(frontApp: front))
            }
            let away = turned(front: "com.apple.finder"), there = turned(front: chrome)
            let broughtForward = away.count == 1 && { if case .perform(.launch(bundleID: chrome), _, _)? = away.first { return true }; return false }()
            let stepped = there.count == 1 && { if case .drive(.objectSteps(let s), let change, _, _, _)? = there.first { return s.output == .windows && change.x == 1 }; return false }()
            // The same binding from the editor (a click): freed, the rule works in any app and its companion
            // is gone; bound again to another app, there is one companion, for that app.
            let rule = desk.workspace.mappings.first { $0.target == id && $0.drives != nil && $0.trigger == .turn }
            let named = desk.workspace.things.first?.name == "Chrome" && rule.flatMap(desk.editorBoundApp) == chrome
            desk.editorBindWindows(rule?.id ?? "", to: nil)
            let freed = desk.workspace.mappings.filter { $0.target == id && $0.trigger == .turn }.map(\.conditions.app) == [nil]
            desk.editorBindWindows(rule?.id ?? "", to: "com.googlecode.iterm2", appName: "iTerm")
            let rebound = desk.workspace.mappings.filter { $0.target == id && $0.trigger == .turn }.map(\.action)
                == [.none, .launch(bundleID: "com.googlecode.iterm2")] && desk.workspace.things.first?.name == "Chrome"
            check("objectBoundToOneApp", broughtForward && stepped && setup.message == "Added · Chrome windows" && named && freed && rebound)
            desk.workspace = unbound
        }
        choose(.object)
        choose(.move)
        choose(.numbers)
        choose(.five)
        check("twoGesturesOneObject", desk.workspace.things.count == 1 && desk.workspace.mappings.count == 3)
        choose(.object)
        choose(.tap)
        choose(.keys)
        setup.record(KeyStroke(key: 18, modifiers: [.command]), desk)
        check("tapShortcut", desk.workspace.mappings.last?.action == .key(KeyStroke(key: 18, modifiers: [.command])))
        choose(.finish)
        choose(.preview)
        check("previewIsQuiet", desk.setup == nil && !desk.isArmed && log.nothingHappened)
        send([], frames: 40)
        card.angle = -0.52
        objects = [card]
        send([], frames: 26)
        check("previewReportsTurn", desk.log.contains { $0.text.contains("Next window") && $0.detail == "Preview" } && log.nothingHappened)
        desk.isArmed = true
        card.centre.x += 0.045
        objects = [card]
        send([], frames: 25)
        check("slidePostsOneCommandTwo", log.posted.count == 2 && log.posted.allSatisfy {
            $0.getIntegerValueField(.keyboardEventKeycode) == 19 && $0.flags.contains(.maskCommand)
        })
        hub.beginSetup()
        desk.setup?.cameraChanged()
        check("reframeClearsSelection", desk.setup?.selected == nil && !desk.isArmed)
        return ["pass": failures.isEmpty, "failures": failures]
    }
}
