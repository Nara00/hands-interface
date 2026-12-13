// The edits the editor makes to the workspace, in one place: where a region is shown now, deleting, attaching
// to a thing. Each writes `model.workspace` and nothing else.
import ACSurface
import CoreGraphics
import Foundation
import simd

/// What is selected in the editor.
enum EditorSelection: Hashable {
    case region(String)
    case thing(String)
    /// Something on the desk the workspace does not know yet (`SurfaceObject.id`).
    case object(Int)
}

extension SurfaceModel {
    /// How a known thing lies now against where it was when its regions were drawn; nil while it is away.
    func editorPose(thing id: String) -> EditorThingPose? {
        guard let t = workspace.things.first(where: { $0.id == id }),
              let o = frame.objects.first(where: { $0.identity == id }) else { return nil }
        return EditorThingPose(home: t.homeCentre, homeAngle: t.homeAngle, centre: o.centre, angle: o.angle)
    }

    /// Where a region is drawn: a place on the desk where it was drawn; one that belongs to a thing where the
    /// engine put it on this frame (`regionsNow`), or where the thing's pose puts it while it is being edited.
    /// `away`: its thing is not on the desk, so it is shown where it was drawn.
    func editorShape(_ r: Region, editing: Bool = false) -> (shape: ACSurface.Shape, away: Bool) {
        guard let thing = r.attachedTo else { return (r.shape, false) }
        if !editing, let now = regionsNow[r.id] { return (now, false) }
        if let pose = editorPose(thing: thing) { return (pose.apply(r.shape), false) }
        return (r.shape, true)
    }

    /// Writes a region's shape given where it should be drawn NOW (undoing its thing's move, if it has one).
    func editorSetShape(region id: String, display s: ACSurface.Shape, pose: EditorThingPose?) {
        guard let i = workspace.regions.firstIndex(where: { $0.id == id }) else { return }
        workspace.regions[i].shape = pose?.invert(s) ?? s
    }

    var deskArea: DeskArea {
        deskPhoto.area(for: workspace.deskArea) ?? DeskArea(lo: extent.lo, hi: extent.hi)
    }

    func editorSetArea(_ area: DeskArea?, undoManager: UndoManager? = nil) {
        guard !workspace.isLocked else { return }
        let before = workspace
        workspace.deskArea = area
        editorRemember(before, "Crop Desk", undoManager)
    }

    /// Every pixel of the inscribed crop is in view, including black paper and
    /// pixels still waiting for a clear picture. Both count as usable desk.
    func editorFootprint() -> DeskFootprint {
        let area = deskArea
        // Without JPEGs the desk bounds can include unreachable corners of the camera view.
        let visible = deskPhoto.visible
        return DeskFootprint(lo: area.lo, hi: area.hi, visible: visible?.contains(area) == false ? visible?.vertices : nil)
    }

    /// The app an "App windows" rule belongs to, by bundle identifier; nil: the windows of whatever app is in
    /// front. Bound means two rules on the same gesture: this one counts steps only while the app is in front,
    /// and a companion with no condition brings the app forward when another one is.
    func editorBoundApp(_ m: Mapping) -> String? {
        guard let app = m.conditions.app, case .objectSteps(let steps)? = m.drives, steps.output == .windows,
              workspace.mappings.contains(where: { Self.bringsForward($0, for: m) && $0.action == .launch(bundleID: app) }) else { return nil }
        return app
    }

    private static func bringsForward(_ other: Mapping, for m: Mapping) -> Bool {
        guard other.id != m.id, other.target == m.target, other.trigger == m.trigger, other.drives == nil,
              other.conditions == Condition(), case .launch = other.action else { return false }
        return true
    }

    /// Binds an "App windows" rule to one app, or (nil) frees it again. An object still called "Object 3"
    /// takes the app's name, so the map, the Objects line and Activity say "Chrome" instead of a number.
    func editorBindWindows(_ mappingID: String, to app: String?, appName: String? = nil) {
        guard !workspace.isLocked, let m = workspace.mappings.first(where: { $0.id == mappingID }),
              case .objectSteps(let steps)? = m.drives, steps.output == .windows else { return }
        workspace.mappings.removeAll { Self.bringsForward($0, for: m) }
        guard let i = workspace.mappings.firstIndex(where: { $0.id == mappingID }) else { return }
        workspace.mappings[i].conditions.app = app
        guard let app else { return }
        workspace.mappings.insert(Mapping(target: m.target, trigger: m.trigger, action: .launch(bundleID: app)), at: i + 1)
        if let t = workspace.things.firstIndex(where: { $0.id == m.target }), let appName, !appName.isEmpty,
           workspace.things[t].name.range(of: #"^Object \d+$"#, options: .regularExpression) != nil,
           !workspace.things.contains(where: { $0.name == appName }) {
            workspace.things[t].name = appName
        }
    }

    /// "When turned": a seen object becomes a named control with its Turn rule (and, for an app's windows, the
    /// binding to that app) in one choice from its card; by hand it was seven clicks. Nil, and nothing
    /// changed, when the object cannot be added or shows no direction a turn could be read from.
    @discardableResult func editorMakeDial(objectID: Int, _ dial: EditorDial) -> Thing? {
        var name = newObjectName
        if case .windows(_, let app) = dial, !app.isEmpty, !workspace.things.contains(where: { $0.name == app }) { name = app }
        guard mapObjects.first(where: { $0.id == objectID })?.angle != nil, let thing = adopt(objectID: objectID, name: name) else { return nil }
        let output: ObjectSteps.Output
        switch dial {
        case .windows: output = .windows
        case .apps: output = .apps
        case .numbers: output = .numbers(count: 5)
        }
        let rule = Mapping(target: thing.id, trigger: .turn, action: .none, drives: .objectSteps(ObjectSteps(output, trigger: .turn)),
                           curve: EditorRules.defaultCurve(for: .turn))
        workspace.mappings.append(rule)
        if case .windows(let app, _) = dial { editorBindWindows(rule.id, to: app) }
        return thing
    }

    // MARK: the place for objects

    /// The place marked for objects, where it is now; nil: none, the whole desk counts.
    func objectZoneShape(regionsNow: [String: ACSurface.Shape]? = nil) -> ACSurface.Shape? {
        guard let id = workspace.objectZone, let region = workspace.regions.first(where: { $0.id == id }) else { return nil }
        return (regionsNow ?? self.regionsNow)[id] ?? region.shape
    }

    /// The found things the screen shows, offers and counts. A control the person already named counts
    /// wherever it is; anything else only inside the marked place, so the laptop, a glass and her own arms
    /// at the trackpad are never outlined, offered or counted as look-alikes on screen.
    static func objectsShown(_ found: [SurfaceObject], zone: ACSurface.Shape?) -> [SurfaceObject] {
        guard let zone else { return found }
        return found.filter { $0.identity != nil || zone.contains($0.centre) }
    }

    /// Marks a place for objects: an area in the middle of the desk in view, a third of it each way, to be
    /// dragged and resized with the mouse like any other. Returns its id (the one there already, if any).
    @discardableResult func editorMarkObjectZone(undoManager: UndoManager? = nil) -> String? {
        if let id = workspace.objectZone, workspace.regions.contains(where: { $0.id == id }) { return id }
        guard !workspace.isLocked else { return nil }
        let before = workspace, area = deskArea
        let size = simd_clamp((area.hi - area.lo) * 0.5, SIMD2(0.12, 0.10), SIMD2(0.36, 0.26))
        let region = Region(name: editorFreshName(.button, preferred: "Objects area"), kind: .button,
                            shape: .rect(centre: (area.lo + area.hi) / 2, size: size, angle: 0))
        workspace.regions.append(region)
        workspace.objectZone = region.id
        editorRemember(before, "Mark Objects Area", undoManager)
        return region.id
    }

    /// Objects count on the whole desk again. The area itself stays, to be deleted like any other.
    func editorClearObjectZone(undoManager: UndoManager? = nil) {
        guard !workspace.isLocked, workspace.objectZone != nil else { return }
        let before = workspace
        workspace.objectZone = nil
        editorRemember(before, "Objects On The Whole Desk", undoManager)
    }

    /// The areas the desk in view does not hold whole, by name: what the "outside what the phone sees" row
    /// lists and its button brings back.
    func editorOutOfView() -> [String] {
        let footprint = editorFootprint()
        return workspace.regions.filter { !footprint.contains(editorShape($0).shape) }
            .map { $0.name.isEmpty ? $0.kind.editorTitle : $0.name }
    }

    func editorBringControls(undoManager: UndoManager?) {
        guard !workspace.isLocked else {
            note(.note, "Unlock the workspace to move the controls.")
            return
        }
        let regions = workspace.regions
        let poses = regions.map { $0.attachedTo.flatMap { editorPose(thing: $0) } }
        let displayed = zip(regions, poses).map { $1?.apply($0.shape) ?? $0.shape }
        switch editorFootprint().bring(displayed) {
        case .failure(let reason):
            note(.note, reason.localizedDescription)
        case .success(let moved):
            let stored = zip(moved, poses).map { $1?.invert($0) ?? $0 }
            editorReplaceShapes(stored, undoManager: undoManager)
            note(.note, "Controls moved to your side. Use Save to keep them or ⌘Z to undo.")
        }
    }

    private func editorReplaceShapes(_ shapes: [ACSurface.Shape], undoManager: UndoManager?) {
        let before = workspace.regions.map(\.shape)
        guard before != shapes else { return }
        let name = workspace.name
        let generation = layoutGeneration
        let ids = workspace.regions.map(\.id)
        undoManager?.registerUndo(withTarget: self) { [weak undoManager] model in
            // Undo belongs to this layout. Never write over a newly opened workspace or a later drag.
            guard model.layoutGeneration == generation, !model.workspace.isLocked, model.workspace.name == name,
                  model.workspace.regions.map(\.id) == ids, model.workspace.regions.map(\.shape) == shapes else { return }
            model.editorReplaceShapes(before, undoManager: undoManager)
        }
        undoManager?.setActionName("Move Desk Controls")
        for i in shapes.indices { workspace.regions[i].shape = shapes[i] }
    }

    /// One undo step per edit, even for a drag containing many positions.
    /// Refuse stale undo entries after a file change or an unrelated edit.
    func editorRemember(_ before: Workspace, _ action: String, _ manager: UndoManager?) {
        guard let manager, !workspace.isLocked, before != workspace else { return }
        let after = workspace
        let generation = layoutGeneration
        manager.registerUndo(withTarget: self) { [weak manager] model in
            guard model.layoutGeneration == generation, !model.workspace.isLocked,
                  model.workspace == after, model.fingerPlacement == nil else { return }
            model.workspace = before
            model.editorRemember(after, action, manager)
        }
        manager.setActionName(action)
    }

    func editorDeleteRegion(_ id: String, undoManager: UndoManager? = nil) {
        guard !workspace.isLocked else { return }
        let before = workspace
        defer { editorRemember(before, "Delete Area", undoManager) }
        workspace.regions.removeAll { $0.id == id }
        workspace.mappings.removeAll { $0.target == id }
    }

    /// A thing goes; its mappings with it; its regions stay where they are now, as places on the desk; and no
    /// condition waits for it any more.
    func editorDeleteThing(_ id: String) {
        guard !workspace.isLocked else { return }
        for i in workspace.regions.indices where workspace.regions[i].attachedTo == id {
            workspace.regions[i].shape = editorShape(workspace.regions[i], editing: true).shape
            workspace.regions[i].attachedTo = nil
        }
        workspace.mappings.removeAll { $0.target == id }
        for i in workspace.mappings.indices {
            if workspace.mappings[i].conditions.present == id { workspace.mappings[i].conditions.present = nil }
            if workspace.mappings[i].conditions.absent == id { workspace.mappings[i].conditions.absent = nil }
        }
        workspace.things.removeAll { $0.id == id }
    }

    /// A region becomes part of a thing (stored in the thing's home pose, so it stays where it is drawn now
    /// and then follows the thing), or a place on the desk again (nil).
    func editorAttach(region id: String, to thing: String?) {
        guard let i = workspace.regions.firstIndex(where: { $0.id == id }) else { return }
        let now = editorShape(workspace.regions[i], editing: true).shape
        workspace.regions[i].attachedTo = thing
        if let thing, let pose = editorPose(thing: thing) {
            workspace.regions[i].shape = pose.invert(now)
        } else {
            workspace.regions[i].shape = now
        }
    }

    /// A name not yet used by a region: "Button", "Button 2", ...
    func editorFreshName(_ kind: Region.Kind, preferred: String? = nil) -> String {
        let title = preferred ?? kind.editorTitle
        let used = Set(workspace.regions.map(\.name))
        if !used.contains(title) { return title }
        var n = 2
        while used.contains("\(title) \(n)") { n += 1 }
        return "\(title) \(n)"
    }

    func editorName(target: String) -> String {
        if target == Workspace.everywhere { return "Anywhere" }
        if let r = workspace.regions.first(where: { $0.id == target }) { return r.name }
        if let t = workspace.things.first(where: { $0.id == target }) { return t.name }
        return "?"
    }
}

/// What a seen object does when turned, as offered on its card.
enum EditorDial: Equatable {
    /// One app's windows: the app's bundle identifier and its name (the object takes the name).
    case windows(app: String, name: String)
    /// Through the open apps.
    case apps
    /// Command + 1 to 5.
    case numbers
}
