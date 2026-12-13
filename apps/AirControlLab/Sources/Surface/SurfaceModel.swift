// The desk as the application holds it: the workspace being used and edited, the latest frame from whichever
// source is on, and what the frame's events did. Views read this; sources call `ingest`.
import ACSurface
import ACWire
import AppKit
import CryptoKit
import Foundation
import Observation
import simd

@MainActor @Observable final class SurfaceModel {
    /// The arrangement in use. Editing it takes effect on the next frame; `save()` writes it to its file.
    var workspace = Workspace(name: "Desk")
    private var savedLayout = Workspace(name: "Desk")
    private var currentFile: URL?
    private(set) var layoutGeneration = 0

    func startLayout(named name: String) {
        fingerPlacement = nil
        layoutGeneration += 1
        autoFit.reset()
        workspace = Workspace(name: name)
        savedLayout = workspace
        currentFile = nil
        unaccepted = []
    }
    @ObservationIgnored let autoFit = DeskAutoFit()
    var hasUnsavedLayout: Bool { workspace != savedLayout }
    /// The names of the workspaces saved on this Mac.
    private(set) var profiles: [String] = []

    /// The latest frame.
    private(set) var frame = SurfaceFrame(time: 0)
    // A tracking timestamp advances even on an empty desk. Only invalidate
    // the map and object list when their visible inputs actually change.
    private(set) var mapTouches: [SurfaceTouch] = []
    private(set) var mapObjects: [SurfaceObject] = []
    struct IndexFocus: Equatable {
        let target: String
        let touching: Bool
    }
    private(set) var indexFocus: IndexFocus?

    func clearMapInput() {
        mapTouches = []
        mapObjects = []
        indexFocus = nil
    }
    /// Where each enabled region is on this frame: its own shape for a place on the desk, moved and turned
    /// with its thing for one that is attached (absent while the thing is away).
    private(set) var regionsNow: [String: Shape] = [:]
    /// The part of the desk the sensor sees, metres, workspace frame (x right, y away from the person).
    private(set) var extent: (lo: SIMD2<Double>, hi: SIMD2<Double>) = (SIMD2(-0.30, 0.0), SIMD2(0.30, 0.45))
    /// The editor's crop has its own grid. The object finder still uses the full extent.
    var deskPhoto = EditorDeskPhoto()
    // Only the visible Clean view needs Vision person segmentation.
    @ObservationIgnored var cleanRequested = false
    var deskImage: CGImage? { deskPhoto.live?.image }
    /// What just happened, newest last, at most `logLimit` lines.
    private(set) var log: [SurfaceLogLine] = []
    static let logLimit = 60

    /// Mappings are carried out. Off: they are only written to the log (every automated run; the app turns it
    /// on for a person: what is put on the desk works at once, which is what the first person to try it expected).
    var fingerPlacement: FingerPlacement?
    var isArmed = false { didSet { if isArmed { fingerPlacement = nil } } }
    /// The bare desk is a trackpad: a touch that lands on no control moves the pointer. Nothing has to be drawn
    /// for the desk to do something. (The app turns it on for a person.)
    var wholeDeskIsTrackpad = false
    /// What has been drawn on the canvas, for showing it where it was drawn: on the desk.
    @ObservationIgnored var canvasStrokes: () -> [CanvasStroke] = { [] }

    /// Cups with a spoon on the lid as dials for the windows of an app (`CupDials`): they look at every frame.
    @ObservationIgnored let cupDials: CupDials
    /// Carries out an action that came from no mapping (the cup dials). The hub sets it to its own dispatcher,
    /// behind the same "armed" switch as the mappings; until then nothing is carried out.
    @ObservationIgnored var carryOut: ((Action) -> Bool)?

    /// Where the workspaces are kept. The checks pass a temporary folder.
    let folder: URL
    private let defaults: UserDefaults?
    private static let lastWorkspaceKey = "surface.lastWorkspace"
    private static let tuningKey = "surface.deskTuning.v1"
    var savedDeskTuning: DeskTuning {
        get {
            guard let data = defaults?.data(forKey: Self.tuningKey),
                  let tuning = try? JSONDecoder().decode(DeskTuning.self, from: data), tuning.valid else { return DeskTuning() }
            return tuning
        }
        set { defaults?.set(try? JSONEncoder().encode(newValue), forKey: Self.tuningKey) }
    }
    /// What the person has allowed on this Mac. The checks pass one that keeps nothing.
    var trust: SurfaceTrust
    /// The mappings that came from a file this Mac has not accepted (by their marks): shown, never carried
    /// out, until the person accepts the file or changes the mapping (a changed mapping is their own).
    private(set) var unaccepted: Set<String> = []

    init(folder: URL? = nil, defaults: UserDefaults? = .standard) {
        self.folder = folder ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AirControlLab/workspaces", isDirectory: true)
        self.defaults = defaults
        self.trust = SurfaceTrust(defaults: defaults)
        cupDials = CupDials(defaults: defaults)
        cupDials.perform = { [weak self] in self?.carryOut?($0) ?? false }
        cupDials.note = { [weak self] text, detail in self?.note(.action, text, detail) }
    }

    /// May this mapping be carried out, and if not, why in a few words. What a workspace FILE says about
    /// authorisation is never what decides: a file can be written by anybody.
    func mayRun(_ m: Mapping) -> (ok: Bool, why: String) {
        let mark = SurfaceTrust.mark(m)
        if unaccepted.contains(mark) { return (false, "from a file this Mac has not accepted") }
        if m.action.needsAuthorization, !trust.holds(mark) { return (false, "not authorised on this Mac") }
        return (true, "")
    }

    /// The person's yes to one mapping that runs code, given in the editor after seeing exactly what will run.
    @discardableResult func authorize(_ m: Mapping) -> Bool {
        guard !workspace.isLocked else { return false }
        let mark = SurfaceTrust.mark(m)
        trust.grant(mark)
        unaccepted.remove(mark)
        return true
    }

    /// "I have looked at this file": its mappings that run no code are the person's own from now on. The
    /// ones that run code still need their own yes, one by one.
    func acceptLoaded() {
        for m in workspace.mappings where !m.action.needsAuthorization { trust.grant(SurfaceTrust.mark(m)) }
        unaccepted = unaccepted.filter { mark in workspace.mappings.contains { SurfaceTrust.mark($0) == mark && $0.action.needsAuthorization } }
    }

    /// The things on the desk the workspace does not know yet: what "make this a control" is offered for.
    var unknownObjects: [SurfaceObject] { mapObjects.filter { $0.identity == nil } }

    /// What an object on the desk looks like, for knowing it again (the object tracker's own description).
    @ObservationIgnored var appearanceOf: ((Int) -> Data?)?

    /// A seen object becomes a thing of the workspace, with nothing mapped to it yet. Nil when the workspace
    /// is locked or the object is gone.
    @discardableResult func adopt(objectID: Int, name: String) -> Thing? {
        guard !workspace.isLocked, let o = frame.objects.first(where: { $0.id == objectID }) else { return nil }
        let thing = Thing(name: name, appearance: appearanceOf?(objectID) ?? Data(), text: o.text, homeCentre: o.centre, homeAngle: o.angle ?? 0)
        workspace.things.append(thing)
        return thing
    }

    func note(_ kind: SurfaceLogLine.Kind, _ text: String, _ detail: String = "", time: Double? = nil) {
        // (before the phone's first frame there is no frame time: the clock the frames will be on, so that the
        // line's age is right once they come; it read "2076 min ago" for a line a second old)
        let t = time ?? (frame.time > 0 ? frame.time : Double(wireNowNs()) * 1e-9)
        log.append(SurfaceLogLine(id: (log.last?.id ?? 0) + 1, time: t, kind: kind, text: text, detail: detail))
        if log.count > Self.logLimit { log.removeFirst(log.count - Self.logLimit) }
    }

    /// A desk to start from: a trackpad, a button that answers a tap and a double knock, a volume slider and a
    /// canvas, the trackpad nearest the person. It is laid towards the middle of the piece of desk the phone
    /// sees (so it is in view wherever the person sits) but no further than some 40 cm from the phone, where
    /// its picture and its depth are at their best. Only for a workspace with nothing on it; nothing in it
    /// runs code, so nothing in it needs a yes. Everything can be moved, changed or thrown away in the editor.
    func layStarter() {
        guard workspace.regions.isEmpty, !workspace.isLocked else { return }
        var c = (extent.lo + extent.hi) / 2
        if simd_length(c) > 0.42 { c = simd_normalize(c) * 0.42 }          // (the frame's origin is under the phone)
        // With a hand on the desk, the controls go round it: where the hand is, is where the person wants them.
        // (the trackpad under the hand, so the rest is laid from 11 cm beyond the palm)
        if let palm = frame.hands.first?.palm { c = palm + SIMD2(0.06, 0.11) }
        func rect(_ dx: Double, _ dy: Double, _ w: Double, _ h: Double) -> Shape { .rect(centre: c + SIMD2(dx, dy), size: SIMD2(w, h), angle: 0) }
        let pad = Region(name: "Trackpad", kind: .trackpad, shape: rect(-0.06, -0.11, 0.18, 0.12))
        let button = Region(name: "Play/Pause", kind: .button, shape: rect(0.105, -0.11, 0.09, 0.09))
        let slider = Region(name: "Volume", kind: .slider, shape: rect(0, 0.01, 0.30, 0.05))
        let canvas = Region(name: "Canvas", kind: .canvas, shape: rect(0, 0.135, 0.30, 0.13))
        // (when the bare desk is a trackpad already, a second one drawn on it would only be in the way)
        var areas = (wholeDeskIsTrackpad ? [] : [pad]) + [button, slider, canvas]
        // A saved crop may be far from the camera's centre. Fit before
        // installing any actions so a tap cannot land on a temporary layout.
        let footprint = editorFootprint()
        if areas.contains(where: { !footprint.contains($0.shape) }) {
            switch footprint.bring(areas.map(\.shape)) {
            case .success(let shapes):
                for i in areas.indices { areas[i].shape = shapes[i] }
            case .failure:
                note(.refused, "Show more desk for the starter layout or add a single quick action.")
                return
            }
        }
        workspace.regions = areas
        workspace.mappings += [
            Mapping(target: button.id, trigger: .tap(count: 1, fingers: 1), action: .media(.playPause)),
            Mapping(target: button.id, trigger: .knock(count: 2), action: .system(.missionControl)),
            Mapping(target: slider.id, trigger: .slide, drives: .volume),
        ]
        note(.note, "A starter desk is laid out")
    }

    // MARK: files

    @discardableResult func openAtLaunch(_ requested: String?) -> Bool {
        guard let name = requested ?? defaults?.string(forKey: Self.lastWorkspaceKey) else { return false }
        guard load(name) else {
            note(.note, "Could not open workspace “\(name)”")
            return false
        }
        return true
    }

    func refreshProfiles() {
        let names = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil))?
            .filter { $0.pathExtension == "json" }.map { $0.deletingPathExtension().lastPathComponent }.sorted() ?? []
        profiles = names
    }

    private func file(_ name: String) -> URL {
        // a name is a file name here: nothing that could leave the folder
        let safe = name.map { $0.isLetter || $0.isNumber || " -_".contains($0) ? $0 : "_" }
        return folder.appendingPathComponent(String(safe).isEmpty ? "Desk" : String(safe)).appendingPathExtension("json")
    }

    /// Compare the destination on disk. Names like "A/B" and "A:B"
    /// both become A_B.json, and an imported file can have a different title.
    var conflictingLayout: String? {
        let destination = file(workspace.name)
        guard destination != currentFile, FileManager.default.fileExists(atPath: destination.path) else { return nil }
        return destination.deletingPathExtension().lastPathComponent
    }

    @discardableResult func save() -> Bool {
        guard !workspace.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            note(.refused, "Give the layout a name before saving.")
            return false
        }
        if let conflict = conflictingLayout {
            note(.refused, "“\(conflict)” already exists. Choose another layout name.")
            return false
        }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try workspace.encoded().write(to: file(workspace.name), options: .atomic)
            currentFile = file(workspace.name)
            defaults?.set(workspace.name, forKey: Self.lastWorkspaceKey)
            // saved here by the person: what they made or accepted is theirs when the file is read again
            for m in workspace.mappings where !m.action.needsAuthorization && !unaccepted.contains(SurfaceTrust.mark(m)) { trust.grant(SurfaceTrust.mark(m)) }
            savedLayout = workspace
            refreshProfiles()
            return true
        } catch {
            note(.note, "Could not save \(workspace.name)", "\(error.localizedDescription)")
            return false
        }
    }

    /// A workspace read from its file comes in as written, except that its word is not taken for anything:
    /// a mapping is authorised only if this Mac's person authorised exactly that mapping here, and every
    /// mapping this Mac has not seen before is "unaccepted" until the person says otherwise.
    @discardableResult func load(_ name: String) -> Bool {
        guard let data = try? Data(contentsOf: file(name)), var w = try? Workspace.decode(data) else { return false }
        var strange: Set<String> = []
        for i in w.mappings.indices {
            let mark = SurfaceTrust.mark(w.mappings[i])
            let held = trust.holds(mark)
            w.mappings[i].isAuthorized = held && w.mappings[i].action.needsAuthorization
            if !held { strange.insert(mark) }
        }
        fingerPlacement = nil
        layoutGeneration += 1
        autoFit.reset()
        workspace = w
        currentFile = file(name)
        savedLayout = w
        unaccepted = strange
        // A copied file can have a different name from the one written inside it.
        defaults?.set(name, forKey: Self.lastWorkspaceKey)
        return true
    }

    // MARK: frames (filled in by the engine glue)

    func show(frame f: SurfaceFrame, regionsNow r: [String: Shape], indexTargets: [Int: String] = [:]) {
        let index = f.touches.first { $0.isDown && indexTargets[$0.id] != nil }
            ?? f.touches.first { indexTargets[$0.id] != nil }
        let focus = index.flatMap { tip in
            indexTargets[tip.id].map { IndexFocus(target: $0, touching: tip.isDown) }
        }
        if indexFocus != focus { indexFocus = focus }
        frame = f
        if mapTouches != f.touches { mapTouches = f.touches }
        if mapObjects != f.objects { mapObjects = f.objects }
        if regionsNow != r { regionsNow = r }
        if var pending = fingerPlacement, pending.spot == nil {
            pending.observe(f.touches)
            if pending != fingerPlacement { fingerPlacement = pending }
        }
        cupDials.see(f)
    }
    func show(extent lo: SIMD2<Double>, _ hi: SIMD2<Double>) { extent = (lo, hi) }
}

/// What the person has allowed on this Mac, kept apart from any workspace file: a set of marks, each the
/// digest of one mapping's whole meaning (its target, trigger, conditions, action, drive and curve). Change
/// any of those and the mark is another one: an edit needs a fresh yes.
struct SurfaceTrust {
    static let key = "surface.trust.v1"
    private let defaults: UserDefaults?
    private var marks: Set<String>

    /// `defaults` nil: remembered for this run only (the checks).
    init(defaults: UserDefaults? = .standard) {
        self.defaults = defaults
        marks = Set(defaults?.stringArray(forKey: Self.key) ?? [])
    }

    static func mark(_ m: Mapping) -> String {
        var plain = m
        plain.isAuthorized = false
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        let data = (try? e.encode(plain)) ?? Data(m.id.utf8)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    func holds(_ mark: String) -> Bool { marks.contains(mark) }

    mutating func grant(_ mark: String) {
        marks.insert(mark)
        defaults?.set(marks.sorted(), forKey: Self.key)
    }
}
