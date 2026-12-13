// Surface Mode in the application: what arrives from a phone that looks at the desk becomes fingers on the
// desk, what the fingers do becomes events, the workspace turns events into commands, and the commands are
// carried out. Each of those steps is somebody else's (`ACSurface`, `ActionDispatcher`, `CanvasModel`); this
// is the wiring between them, and the two rules that belong to the application:
//
//   - NOTHING REACHES THE SYSTEM UNLESS THE PERSON ARMED IT. Until then (and always when the frames come from
//     a stand-in) everything is shown and logged and nothing is posted. The canvas, the app's own sounds and
//     switching workspace are the app's own business and always happen.
//   - WHAT MAY RUN IS DECIDED ON THIS MAC (`SurfaceModel.mayRun`), not by the workspace file.
//
// Nothing here has been fed by a phone yet: the check at the end drives it with packets made from a
// synthetic camera, and that is all that is known.
import ACSurface
import ACSurfaceVision
import ACWire
import AppKit
import Foundation
import Observation
import simd

@MainActor @Observable final class SurfaceHub {
    /// What the sensor says about itself, for the person setting it up.
    // Observe the fields separately. A millimetre of height jitter must not
    // invalidate the entire editor or recompute the imported action list.
    @Observable final class Status {
        var receiving = false
        /// The phone knows where it is (its world tracking is working normally).
        var tracking = false
        var reframing = false
        var learning = true
        /// The desk is a plane the phone found and follows; or only guessed from the depth in the middle.
        var deskFound = false
        var deskGuessed = false
        var hasDepth = false
        var cameraHeight = 0.0
        /// How far below the horizon the phone looks, degrees.
        var lookingDown = 0.0
        var hands = 0
        var packetsPerSecond = 0
    }

    let model: SurfaceModel
    let canvas = CanvasModel()
    @ObservationIgnored let dispatcher: ActionDispatcher
    private(set) var status = Status()
    @ObservationIgnored var setupAvailable = false
    @ObservationIgnored var revealSetup: (() -> Void)?
    @ObservationIgnored var showStep: ((String, String) -> Void)?
    @ObservationIgnored private var setupHold = DeskSetupHold()
    @ObservationIgnored private var setupWasActive = false
    @ObservationIgnored private var openedSetup = false
    private(set) var setupProgress = 0.0

    func offerSetup() {
        setupAvailable = true
        guard !openedSetup, status.receiving, !standIn else { return }
        openedSetup = true
        let requested = ProcessInfo.processInfo.environment["AIRCONTROL_DESK_SETUP"] == "1"
        if requested || (!Dictation.isAutomatedRun && model.workspace.things.isEmpty && model.workspace.regions.isEmpty) {
            beginSetup()
        }
    }

    func beginSetup() {
        guard !model.workspace.isLocked, marking == nil, model.setup == nil else { return }
        model.isArmed = false
        model.fingerPlacement = nil
        resetContacts()
        engine = MappingEngine()
        interactor = SurfaceInteractor(tuning: interactor.tuning)
        setupWasActive = true
        model.setup = DeskSetup()
        revealSetup?()
        if !finder.isLearning && model.workspace.things.isEmpty && objects.isEmpty { finder.relearn() }
    }

    /// Where the person sits: 0 behind the phone (it looks the way they look), 2 facing it, 1 and 3 beside it.
    private(set) var quarterTurns = 0
    /// Where the person sits is read from their hand (on a desk it points away from its owner) until they say.
    var seatIsAutomatic: Bool { tuning.seat == -1 }
    private(set) var seatFound = false
    private(set) var fineAngle = 0.0
    private(set) var alignedByHand = false
    private(set) var edgeAngle: Double?
    @ObservationIgnored private var consensus = DeskEdgeConsensus()
    @ObservationIgnored private var appliedAngle = 0.0
    @ObservationIgnored private var lastEdgeTime = -Double.infinity
    @ObservationIgnored private var handAngle: Double?
    @ObservationIgnored private var initialAxes: DeskFrame?
    var needsHandDirection: Bool { seatIsAutomatic && !registered && !alignedByHand && !seatFound }
    var orientationLabel: String {
        if registered { return "Saved marks" }
        if alignedByHand { return "Manual alignment" }
        if !seatIsAutomatic { return "Fixed seat" }
        if !seatFound { return edgeAngle == nil ? "Finding your side" : "Edge found" }
        return edgeAngle == nil ? "Hand direction" : "Desk aligned"
    }
    @ObservationIgnored private var handPointing = SIMD3<Double>.zero
    @ObservationIgnored private var handPointingFrames = 0
    /// The phone's own picture as it last sent it: what the person aims the phone by.
    private(set) var phonePicture: CGImage?
    /// The frames come from something that is not the desk (this Mac's own trackpad): nothing is carried out.
    var standIn = false
    /// Where the desk's trackpad has put a pointer that is only shown (0...1 across and down a screen).
    private(set) var ghost = SIMD2(0.5, 0.5)
    /// The person is touching the desk's two marks: to set them (the regions are where they should be), or to
    /// find the desk again by them (the phone was moved). While this lasts, touches do nothing else.
    enum Marking: Equatable { case setting, finding, direction }
    private(set) var marking: Marking?
    private(set) var marked: [SIMD2<Double>] = []
    /// The app's own feedback: "tick", "click".
    @ObservationIgnored var playSound: ((String) -> Void)?
    @ObservationIgnored var microphone: DeskMicrophone?

    let posts = DeskPostHistory()
    var tuning: DeskTuning {
        didSet {
            guard tuning != oldValue else { return }
            // A pad copies its settings on landing. Retire it without treating the edit as a lift.
            cancelTrackpads()
            // Raising the threshold past a hovering tip is not a new landing either.
            if tuning.downMM > oldValue.downMM {
                let t = tuning.contact
                for tip in model.frame.touches where !tip.isDown {
                    let down = (estimator.restHeight(of: tip.id) ?? t.restHeight) + t.downMargin
                    if let h = tip.height, h <= down { waitingForLift.insert(tip.id) }
                }
            }
            if tuning.seat != oldValue.seat { forgetTheSeat(); fineAngle = 0 }
            applyTuning()
            model.savedDeskTuning = tuning
        }
    }
    @ObservationIgnored private var waitingForLift: Set<Int> = []
    @ObservationIgnored private var estimator = ContactEstimator()
    /// The bare desk as a trackpad: under every control (the largest thing there is takes a touch last).
    static let wholeDesk = Region(id: "the-whole-desk", name: "The desk", kind: .trackpad, shape: .rect(centre: .zero, size: SIMD2(8, 8), angle: 0), priority: -1000)
    @ObservationIgnored private var interactor = SurfaceInteractor()
    @ObservationIgnored private var engine = MappingEngine()
    @ObservationIgnored private var deskFrame: DeskFrame?
    @ObservationIgnored private var frameTurns = 0
    @ObservationIgnored private var registered = false
    @ObservationIgnored private var wasDown: Set<Int> = []
    @ObservationIgnored private var markedAt = -Double.infinity
    @ObservationIgnored private(set) var lastView: SurfaceView?
    @ObservationIgnored private var lastTouches: [SurfaceTouch] = []
    @ObservationIgnored private var heard: [SoundOnset] = []
    @ObservationIgnored private var held: Action.MouseButton?
    @ObservationIgnored private var recentMoves: [(time: Double, from: CGPoint, to: CGPoint)] = []
    @ObservationIgnored private var scrollCarry = CGVector.zero
    @ObservationIgnored private var warnedUntrusted = false
    @ObservationIgnored private var packets = 0
    /// When the phone's last packet arrived (this Mac's clock), the number it carried, and the time of the last frame.
    @ObservationIgnored private var arrivedAt: Double?
    @ObservationIgnored private var lastSeq: UInt32?
    @ObservationIgnored private var lastCapture: UInt64 = 0
    @ObservationIgnored private var steppedAt: Double?
    @ObservationIgnored private var packetsSince = 0.0
    @ObservationIgnored private var extentAt = -Double.infinity
    @ObservationIgnored private var pictureAt = -Double.infinity
    @ObservationIgnored private var lastPreviewAt: Double?
    @ObservationIgnored private var processingPreview = false
    // things on the desk: found in the phone's pictures (a few a second), carried into every frame between them
    @ObservationIgnored private var tripod = TripodMotion()
    @ObservationIgnored private var resumeAfter = -Double.infinity
    @ObservationIgnored private var finder = ObjectFinder()
    @ObservationIgnored private var tracker = ObjectTracker()
    @ObservationIgnored private var objects: [SurfaceObject] = []
    @ObservationIgnored private var lastHands: [SurfaceHand] = []
    /// The application in front, for conditions. The checks set it.
    @ObservationIgnored var frontApp: () -> String? = { NSWorkspace.shared.frontmostApplication?.bundleIdentifier }

    init(model: SurfaceModel, effects: ActionDispatcher.Effects) {
        self.model = model
        tuning = model.savedDeskTuning
        dispatcher = ActionDispatcher(effects: effects)
        applyTuning()
        dispatcher.effects.post = { [posts] events in effects.post(events); posts.record(events) }
        dispatcher.canvas = canvas
        dispatcher.systemEvents = { DeskGestures.systemAction($0) ?? ActionDispatcher.standardSystemEvents($0, settings: DeskEvents.hotKeys(), source: effects.source) }
        dispatcher.onSound = { [weak self] name in self?.sound(name) }
        dispatcher.onWorkspace = { [weak self] name in
            guard let self else { return }
            if !self.model.load(name) { self.model.note(.note, "No workspace called \(name)") }
        }
        // what a thing looked like when it was made a control, for knowing it again
        model.appearanceOf = { [weak self] id in self?.tracker.setupAppearance(of: id)?.encoded() }
        model.canvasStrokes = { [weak self] in (self?.canvas.strokes ?? []) + (self?.canvas.liveStrokes ?? []) }
    }

    private func applyTuning() {
        interactor.tuning.trackpad = tuning.trackpad
        estimator.tuning = tuning.contact
        if !seatIsAutomatic { quarterTurns = tuning.seat }
    }

    // MARK: from the phone

    /// One packet from a phone in Surface Mode, with its capture time on this Mac's clock (seconds).
    func ingest(_ p: SurfacePacket, hostTime: Double, arrived: Double = CACurrentMediaTime()) {
        // The phone's app started again (its packets count from the beginning): the world its camera is placed
        // in is another one, and a frame kept from before would put every region somewhere else.
        if let l = lastSeq {
            let advance = Int32(bitPattern: p.seq &- l)
            if advance <= 0 {
                // A delayed datagram can also have a much smaller sequence number. The phone's
                // monotonic capture clock continues across app restarts. Synthetic checks may omit it.
                guard !status.receiving || (advance < -30 && (p.captureTimeNs == 0 || p.captureTimeNs > lastCapture)) else { return }
                newSender()
            }
        }
        lastSeq = p.seq
        lastCapture = p.captureTimeNs
        arrivedAt = arrived
        packets += 1
        if hostTime - packetsSince >= 1 {
            status.packetsPerSecond = packets
            packets = 0; packetsSince = hostTime
        }
        status.receiving = true
        status.tracking = p.flags.contains(.tracking)
        status.deskFound = p.flags.contains(.planeTracked)
        status.deskGuessed = p.flags.contains(.planeFromDepth)
        status.hasDepth = p.flags.contains(.hasDepth)
        status.hands = p.hands.count
        // (how far down the phone looks is known before any desk is: the phone's world is level with gravity)
        if p.camera.count == 4 {
            let back = SIMD3(Double(p.camera[2].x), Double(p.camera[2].y), Double(p.camera[2].z))
            if simd_length(back) > 0.5 { status.lookingDown = asin(max(-1, min(1, back.y / simd_length(back)))) * 180 / .pi }
        }
        // (the packet's own reading of itself, shared with `acsurface-dump`: a recording worked through off
        // line sees what this saw)
        // Packets without a usable plane still keep the quiet-phone watchdog alive.
        guard let view = p.view, status.tracking else {
            if lastView != nil {
                resetForMotion()
                extentAt = -.infinity
            }
            lastView = nil
            resetContacts()
            return
        }
        switch tripod.observe(view, time: hostTime) {
        case .moving:
            if !status.reframing {
                resetForMotion()
                status.reframing = true
                model.note(.note, "Camera moving", "Desk controls paused")
            }
            lastView = nil
            heard = []
            return
        case .settled:
            status.reframing = false
            extentAt = -.infinity
            model.note(.note, "Camera steady", "View adjusted")
        case .steady:
            status.reframing = false
        }
        if resumeAfter == .infinity { resumeAfter = hostTime + 2.5 }
        // The desk's frame: fixed in the world while the phone knows where it is (a nudged phone does not move
        // the regions), and simply under the phone when it does not, or when the person changed sides.
        // (a frame found again by its marks is kept through a moment of lost tracking: it was the person's doing)
        // The first picture in a new frame needs its own bounds before the empty desk is learnt.
        let turning = frameTurns != quarterTurns || appliedAngle != fineAngle
        if deskFrame == nil || turning { extentAt = -.infinity }
        if turning {
            waitingForLift.formUnion(wasDown)
            resetContacts()
            forgetTheDesk()
            // Turn about the existing origin, even if the desk was located by its marks.
            let delta = fineAngle - appliedAngle - Double(quarterTurns - frameTurns) * .pi / 2
            deskFrame = deskFrame?.aligned(by: delta)
            frameTurns = quarterTurns
            appliedAngle = fineAngle
            model.autoFit.reset()
        }
        if deskFrame == nil {
            initialAxes = DeskFrame.under(view)
            deskFrame = initialAxes?.aligned(by: fineAngle - Double(quarterTurns) * .pi / 2)
            registered = false
        }
        guard var frame = deskFrame else { resetContacts(); return }
        // (the phone refines the plane by millimetres as it sees more of it: heights are above the plane of NOW)
        frame.up = view.normal
        frame.origin -= view.normal * view.height(of: frame.origin)
        deskFrame = frame
        lastView = view
        status.cameraHeight = view.height
        status.lookingDown = view.elevation * 180 / .pi
        // The piece of desk in view, in whole centimetres, and changed only when it really has (the phone
        // refines its plane by millimetres all the time): the empty-desk model lives on this grid.
        if hostTime - extentAt >= 1, let e = frame.extent(seenBy: view) {
            extentAt = hostTime
            let lo = (e.lo * 100).rounded(.down) / 100, hi = (e.hi * 100).rounded(.up) / 100
            if turning || simd_reduce_max(simd_abs(lo - model.extent.lo)) > 0.03 || simd_reduce_max(simd_abs(hi - model.extent.hi)) > 0.03 {
                model.show(extent: lo, hi)
                forgetTheDesk(keepBackground: !turning)
                // (`AIRCONTROL_STARTER=1`, for a snapshot of an automated run: the starter desk, as soon as there is a desk)
                if ProcessInfo.processInfo.environment["AIRCONTROL_STARTER"] == "1" { model.layStarter() }
            }
            model.deskPhoto.checkCrop(in: DeskArea(lo: lo, hi: hi), projection: frame.pictureFromDesk(view), pixels: view.size)
        }
        let placed = SurfaceGeometry.place(p.observations, view: view, frame: frame)
        if mayAlign, !seatFound, status.tracking { findSeat(placed.hands, frame: frame) }
        step(time: hostTime, touches: placed.touches, hands: placed.hands)
    }

    /// A picture from the phone (a few a second): the desk seen from straight above, for the editor to draw on,
    /// and what has been put on it.
    func picture(_ image: CGImage, hostTime: Double = CACurrentMediaTime(), asynchronous: Bool = false) {
        guard status.receiving else { return }
        phonePicture = image
        lastPreviewAt = hostTime
        guard !processingPreview, let view = lastView, let frame = deskFrame else { return }
        let extent = model.extent
        let scale = simd_double3x3(diagonal: SIMD3(Double(image.width) / view.size.x, Double(image.height) / view.size.y, 1))
        let projection = (scale * frame.pictureFromDesk(view)).inverse
        let hands = lastHands
        let photo = model.deskPhoto
        let estimate = canEstimateEdge && hostTime - lastEdgeTime >= 0.22
        // Use a fresh rectifier for each picture. Only this worker writes its
        // pixels, and the main thread owns it from delivery onwards.
        let prepare = { () -> (DeskRectifier, DeskImage, Double?)? in
            guard let rectifier = DeskRectifier(homography: projection, lo: extent.lo, hi: extent.hi),
                  let desk = rectifier.rectify(image) else { return nil }
            return (rectifier, desk, estimate ? desk.deskEdgeAngle() : nil)
        }
        let deliver: @MainActor ((DeskRectifier, DeskImage, Double?)?) -> Void = { [weak self] result in
            guard let self else { return }
            self.processingPreview = false
            // A sender change, new crop frame or manual turn invalidates work in flight.
            guard self.model.deskPhoto === photo, let (rectifier, desk, angle) = result else { return }
            if estimate && self.canEstimateEdge {
                self.lastEdgeTime = hostTime
                if let edge = self.consensus.observe(angle.map { $0 + self.appliedAngle }) {
                    self.edgeAngle = edge
                    self.resolveHeading()
                }
            }
            let excluded = ObjectFinder.exclusions(for: hands, lo: desk.lo, hi: desk.hi)
            self.tracker.things = self.model.workspace.things
            // Reading four rotations of a blank card delayed setup by seconds.
            // Keep OCR for existing paper bindings that actually use text.
            self.tracker.settings.readsText = self.model.workspace.things.contains { $0.text != nil } ||
                (self.model.setup == nil && self.model.workspace.things.isEmpty)
            self.finder.findInitialControls = !self.model.workspace.things.isEmpty || self.model.setup != nil
            let found = self.finder.update(desk: desk, hands: excluded, time: hostTime)
            if self.status.learning != self.finder.isLearning { self.status.learning = self.finder.isLearning }
            self.objects = self.tracker.update(found: found, hands: excluded, time: hostTime, view: rectifier)
            if hostTime - self.pictureAt >= 0.25 {
                self.pictureAt = hostTime
                photo.update(image, rectifier: rectifier, overview: desk, hands: excluded,
                             requested: self.model.workspace.deskArea, cleanRequested: self.model.cleanRequested)
            }
        }
        // Deterministic offline checks consume the same result synchronously.
        guard asynchronous else { deliver(prepare()); return }
        processingPreview = true
        DispatchQueue.global(qos: .userInitiated).async {
            let result = prepare()
            DispatchQueue.main.async { deliver(result) }
        }
    }

    private var canEstimateEdge: Bool {
        mayAlign && edgeAngle == nil && status.tracking && frameTurns == quarterTurns && fineAngle == appliedAngle
    }

    /// The desk under the picture is another one (the frame moved, or the piece in view changed): what the
    /// empty desk looked like must be learnt again, and nothing seen before is where it was.
    // Keep the world basis, so moving the camera does not move a button.
    // Discard any in-flight picture, gesture and deferred double-tap decision.
    private func resetForMotion() {
        waitingForLift.formUnion(wasDown)
        resetContacts()
        engine = MappingEngine()
        lastHands = []
        lastTouches = []
        heard = []
        marked = []
        handPointing = .zero
        handPointingFrames = 0
        consensus = DeskEdgeConsensus()
        model.autoFit.reset()
        model.clearMapInput()
        forgetTheDesk(keepBackground: true)
        resumeAfter = .infinity
    }

    private func forgetTheDesk(keepBackground: Bool = false) {
        model.fingerPlacement = nil
        model.setup?.cameraChanged()
        model.clearMapInput()
        model.deskPhoto = EditorDeskPhoto()
        pictureAt = -.infinity
        if !keepBackground { finder.relearn() }
        status.learning = finder.isLearning
        tracker = ObjectTracker()
        objects = []
        interactor.forgetObjects()
    }

    /// Tracking and JPEGs arrive independently. A tracking-only session must
    /// not keep a frozen preview or let the old picture drive object actions.
    private func clearPreview() {
        phonePicture = nil
        lastPreviewAt = nil
        consensus = DeskEdgeConsensus()
        forgetTheDesk()
        extentAt = -.infinity
    }

    /// "The desk is empty now": learn it again (after the light changed, or things were left on it when it was learnt).
    func relearnDesk() {
        forgetTheDesk()
        model.note(.note, "Learning the empty desk again")
    }

    /// Keep a deliberate alignment stable while editing. A steady hand tells
    /// which way is away from the person, even when previews are unavailable.
    private var mayAlign: Bool {
        let canTurn = model.setup.map { $0.page == .home || $0.page == .objects || $0.page == .gesture } ?? true
        return canTurn && seatIsAutomatic && !registered && !alignedByHand && marking == nil && model.fingerPlacement == nil
    }

    private func findSeat(_ hands: [SurfaceHand], frame: DeskFrame) {
        guard let axes = initialAxes else { return }
        for h in hands {
            let d = frame.world(h.knuckle) - frame.world(h.wrist ?? h.palm)
            guard simd_length(d) > 0.02 else { continue }
            handPointing += simd_normalize(d)
            handPointingFrames += 1
        }
        guard handPointingFrames >= 20 else { return }
        guard simd_length(handPointing) > 0.85 * Double(handPointingFrames) else {
            handPointing = .zero
            handPointingFrames = 0
            return
        }
        let way = SIMD2(simd_dot(handPointing, axes.x), simd_dot(handPointing, axes.y))
        handAngle = DeskFrame.heading(away: way, edge: nil)
        seatFound = handAngle != nil
        resolveHeading()
    }

    private func resolveHeading() {
        let away = handAngle ?? 0
        let angle = DeskFrame.heading(away: SIMD2(-sin(away), cos(away)), edge: edgeAngle) ?? away
        setHeading(angle)
    }

    private func setHeading(_ angle: Double) {
        let turns = Int((-angle / (.pi / 2)).rounded())
        quarterTurns = (turns % 4 + 4) % 4
        fineAngle = angle + Double(turns) * .pi / 2
        model.note(.note, orientationLabel, "Your side is at the bottom of the map")
    }

    func flipDesk() {
        guard marking == nil else { return }
        alignedByHand = true
        registered = false
        setHeading(fineAngle - Double(quarterTurns) * .pi / 2 + .pi)
    }

    func detectDirection() {
        if !seatIsAutomatic { tuning.seat = -1 }
        forgetTheSeat()
        registered = false
        reanchor()
        model.note(.note, "Point your fingers toward the Mac")
    }

    private func forgetTheSeat() {
        seatFound = false
        alignedByHand = false
        handPointing = .zero
        handPointingFrames = 0
        handAngle = nil
        edgeAngle = nil
        consensus = DeskEdgeConsensus()
        lastEdgeTime = -.infinity
    }

    /// The packets now come from another run of the phone's app, or from another phone (the listener says so
    /// when the connection is a new one; a packet number that starts over says so too): nothing kept from
    /// before is in its world.
    func newSender() {
        if registered { model.note(.note, "The phone started again", "if it was moved, find the desk again by its marks") }
        resetContacts()
        deskFrame = nil
        registered = false
        lastSeq = nil
        tripod = TripodMotion()
        status.reframing = false
        resumeAfter = -.infinity
        engine = MappingEngine()
        model.clearMapInput()
        lastView = nil
        clearPreview()
        model.autoFit.reset()
        waitingForLift.removeAll()
        wasDown.removeAll()
        forgetTheSeat()
        if seatIsAutomatic { quarterTurns = 0 }
        else { quarterTurns = tuning.seat }
        fineAngle = 0
        marking = nil
        marked = []
    }

    /// Asked a few times a second: a phone that has sent nothing for half a second is gone.
    func watch(now: Double = CACurrentMediaTime()) {
        if !armed, held != nil { cancelTrackpads() }
        if let lastPreviewAt, now - lastPreviewAt > 2 { clearPreview() }
        guard status.receiving, let a = arrivedAt, now - a > 0.5 else { return }
        lost(quietFor: now - a)
    }

    /// The phone has stopped sending. What its fingers were holding is let go: a button held by a finger that
    /// can no longer be seen to lift would stay down. The frames with no fingers are as late as they really
    /// are, so that a finger which vanished is not taken for a tap. The desk's frame is kept: if the phone
    /// comes back from the same run of its app (a gap in the network), its world is the same one.
    func lost(quietFor quiet: Double = 0.5) {
        guard status.receiving else { return }
        cancelTrackpads()
        clearPreview()
        if let t = steppedAt { for k in 0..<4 { step(time: t + max(quiet, 0.5) + Double(k) * 0.1, touches: [], hands: []) } }
        status = Status()
        model.note(.note, "The phone stopped sending")
    }

    /// Sounds the microphones heard begin, with their times on the clock the frames use.
    func hear(_ onsets: [SoundOnset]) { heard += onsets }

    /// The numbers the contact decision goes by (for showing them).
    var contactTuning: ContactEstimator.Tuning { estimator.tuning }

    /// "Lay your hand flat on the desk": the fingers seen now are resting.
    func learnRest() {
        estimator.learnRest(from: lastTouches, time: model.frame.time)
        model.note(.note, "Resting heights learnt", "\(lastTouches.filter { $0.height != nil }.count) fingers")
    }

    /// The desk's frame is laid under the phone again, where it is now.
    func reanchor() { tripod = TripodMotion(); resetContacts(); deskFrame = nil; registered = false; forgetTheDesk() }

    /// The next two touches on the desk are its two marks.
    func mark(_ what: Marking?) {
        if what != nil { resetContacts(); model.fingerPlacement = nil }
        if what == .direction { model.isArmed = false }
        marking = what
        marked = []
        if what == .finding, model.workspace.marks?.count != 2 { marking = nil; model.note(.refused, "Find the desk by its marks", "no marks were set for this workspace") }
        else if what == .direction { model.note(.note, "Touch the left end of a straight edge, then the right end") }
        else if let what { model.note(.note, what == .setting ? "Touch the desk's first mark, then the second" : "Touch the first mark, then the second, as when they were set") }
    }

    private func marks(_ touches: [SurfaceTouch], time t: Double) {
        let landed = touches.filter { $0.isDown && !wasDown.contains($0.id) }
        guard let touch = landed.first(where: { $0.finger == .index }) ?? landed.first, t - markedAt > 0.4,
              marked.allSatisfy({ simd_distance($0, touch.at) > 0.03 }) else { return }
        if marking == .direction, let left = marked.first, simd_distance(left, touch.at) < 0.10 {
            model.note(.note, "Touch at least 10 cm farther to the right")
            return
        }
        marked.append(touch.at)
        markedAt = t
        sound("tick")
        guard marked.count == 2, let what = marking else { return }
        marking = nil
        switch what {
        case .direction:
            let right = marked[1] - marked[0]
            alignedByHand = true
            registered = false
            setHeading(appliedAngle - Double(frameTurns) * .pi / 2 + atan2(right.y, right.x))
        case .setting:
            model.workspace.marks = marked
            model.note(.note, "The desk's marks are set", String(format: "%.0f cm apart", simd_distance(marked[0], marked[1]) * 100))
        case .finding:
            if let kept = model.workspace.marks, kept.count == 2, let found = deskFrame?.registered(seen: (marked[0], marked[1]), kept: (kept[0], kept[1])) {
                resetContacts()
                deskFrame = found
                registered = true
                extentAt = -.infinity
                forgetTheDesk()
                model.note(.note, "The desk was found again by its marks")
            } else {
                model.note(.refused, "Find the desk by its marks", "those two touches are not as far apart as the marks were")
            }
        }
        marked = []
    }

    // MARK: one frame, from any source

    func step(time t: Double, touches: [SurfaceTouch], hands: [SurfaceHand] = [], objects given: [SurfaceObject]? = nil) {
        if !armed, held != nil { cancelTrackpads() }
        steppedAt = t
        lastTouches = touches
        lastHands = hands
        let objects = given ?? self.objects
        let onsets = heard
        heard = []
        let decided = estimator.step(time: t, touches: touches, onsets: onsets)
        let frame = SurfaceFrame(time: t, touches: decided, hands: hands, objects: objects, onsets: onsets)
        defer { wasDown = Set(decided.filter(\.isDown).map(\.id)) }
        if setupAvailable && !model.workspace.isLocked && marking == nil && model.fingerPlacement == nil && !standIn {
            let held = setupHold.update(decided, time: t)
            if setupProgress != setupHold.progress { setupProgress = setupHold.progress }
            if held {
                if let setup = model.setup { setup.cancel() }
                else { beginSetup() }
                setupHold = DeskSetupHold()
            }
            if setupProgress > 0 && model.setup == nil {
                // Do not turn the setup hold into a tap, drag or a deferred
                // shortcut before the four fingers have finished the hold.
                waitingForLift.formUnion(decided.filter(\.isDown).map(\.id))
                cancelTrackpads()
                for end in interactor.cancelRegionContacts() { seen(end, workspace: model.workspace) }
                engine = MappingEngine()
                model.show(frame: frame, regionsNow: model.regionsNow)
                return
            }
        } else if setupProgress != 0 {
            setupProgress = 0
            setupHold = DeskSetupHold()
        }
        if let setup = model.setup {
            waitingForLift.formUnion(decided.filter(\.isDown).map(\.id))
            model.show(frame: frame, regionsNow: [:])
            if setupProgress == 0 { setup.observe(model, frame: frame) }
            return
        }
        if setupWasActive {
            setupWasActive = false
            engine = MappingEngine()
            interactor = SurfaceInteractor(tuning: interactor.tuning)
            resumeAfter = t + 2.5
        }
        // Confirming or cancelling with a finger still down must not turn
        // that editor contact into a new stroke, tap or trackpad press.
        if marking != nil || model.fingerPlacement != nil {
            waitingForLift.formUnion(decided.filter(\.isDown).map(\.id))
        }
        if marking != nil {
            marks(decided, time: t)
            model.show(frame: frame, regionsNow: model.regionsNow)
            return
        }
        var workspace = model.workspace
        if model.wholeDeskIsTrackpad { workspace.regions.append(Self.wholeDesk) }
        var input = frame
        // A placement touch belongs only to the editor, even over the drawing canvas.
        if model.fingerPlacement != nil { input.touches = []; input.onsets = [] }
        if !waitingForLift.isEmpty {
            // A tip reclassified by a tuning edit is still up during the landing dwell.
            // Keep it out of the pad until it actually rises or leaves the picture.
            let tuning = estimator.tuning
            waitingForLift.formIntersection(decided.filter {
                let rest = estimator.restHeight(of: $0.id) ?? tuning.restHeight
                return $0.isDown || ($0.height ?? -.infinity) < rest + tuning.upMargin
            }.map(\.id))
            input.touches.removeAll { waitingForLift.contains($0.id) }
        }
        let out = interactor.step(input, workspace: workspace)
        // A stationary object returning in a new picture is not a placement.
        let events = t < resumeAfter ? out.events.filter { $0.trigger != .placed } : out.events
        let commands = engine.step(time: t, events: events, workspace: workspace, context: Context(frontApp: frontApp(), thingsPresent: out.present))
        model.show(frame: frame, regionsNow: out.regionsNow, indexTargets: out.indexTargets)
        // Finish old strokes before undo or clear. A colour picked in this picture belongs to
        // a stroke starting in it, even when the drawing finger was reported first.
        for e in events where e.trigger != .slide || e.phase != .began { seen(e, workspace: workspace) }
        for o in out.trackpad { pad(o.event) }
        for c in commands { carry(c, frame: frame, workspace: workspace) }
        for e in out.events where e.trigger == .slide && e.phase == .began { seen(e, workspace: workspace) }
    }

    private func name(of target: String, in w: Workspace) -> String {
        if target == Workspace.everywhere { return "the desk" }
        return w.regions.first { $0.id == target }?.name ?? w.things.first { $0.id == target }?.name ?? "something"
    }

    private func seen(_ e: InteractionEvent, workspace w: Workspace) {
        switch e.trigger {
        case .tap, .knock, .hold, .swipe, .placed, .removed:
            model.note(.event, "\(e.trigger.title) on \(name(of: e.target, in: w))", "", time: e.time)
        case .slide:
            // A region may have been removed while its finger was down.
            if e.phase == .ended { canvas.strokeEnded(e.source, at: e.value); return }
            guard let region = w.regions.first(where: { $0.id == e.target }), region.kind == .canvas else { return }
            switch e.phase {
            case .began:
                if canvas.strokes.isEmpty, canvas.liveStrokes.isEmpty {
                    if case .rect(_, let size, _) = region.shape, size.y > 0 { canvas.aspect = size.x / size.y }
                    else { canvas.aspect = 1 }
                }
                canvas.strokeBegan(e.source, at: e.value, time: e.time)
            case .changed: canvas.strokeMoved(e.source, to: e.value, time: e.time)
            default: canvas.strokeEnded(e.source)
            }
        default:
            break
        }
    }

    // MARK: carrying out

    private var armed: Bool { model.isArmed && !standIn && model.setup == nil && !status.reframing }

    private func carry(_ c: MappingEngine.Command, frame: SurfaceFrame, workspace w: Workspace) {
        switch c {
        case .perform(let action, let id, _):
            guard let m = w.mappings.first(where: { $0.id == id }) else { return }
            let may = model.mayRun(m)
            guard may.ok else { model.note(.refused, m.title, may.why); return }
            switch action {
            case .canvas(.pickColour):
                // the colour of what was touched: the thing itself, as it was last seen with no hand over it
                let thing = w.things.first { $0.id == m.target }?.id ?? w.regions.first { $0.id == m.target }?.attachedTo
                // (or, for a place on the desk, the desk's own colour there when no hand was over it: a swatch of
                // coloured paper under a region nobody had to teach)
                let known = frame.objects.first(where: { $0.identity != nil && $0.identity == thing })?.colour
                if let c = known ?? model.regionsNow[m.target].flatMap({ finder.colour(at: $0.centre) }) {
                    canvas.setColour(red: c.x, green: c.y, blue: c.z)
                    model.note(.action, m.title, "")
                } else {
                    model.note(.refused, m.title, "no colour is known for it")
                }
            case .canvas, .workspace, .sound:
                dispatcher.perform(action, authorized: true)
                model.note(.action, m.title, "")
            default:
                guard armed else { model.note(.action, m.title, "shown only"); return }
                switch dispatcher.perform(action, authorized: true) {
                case .done:
                    model.note(.action, m.title, "")
                    if w.things.contains(where: { $0.id == m.target }) {
                        showStep?(name(of: m.target, in: w) + " · " + action.title, m.trigger.editorSymbol)
                    }
                case .refused(let why), .failed(let why): model.note(.refused, m.title, why)
                }
            }
        case .drive(let drive, let change, let place, let phase, let id):
            guard let m = w.mappings.first(where: { $0.id == id }) else { return }
            let may = model.mayRun(m)
            if case .objectSteps(let steps) = drive {
                let label = steps.feedback(forward: change.x > 0, number: place.flatMap(Int.init(exactly:)))
                let line = name(of: m.target, in: w) + " · " + label
                guard may.ok else { model.note(.refused, line, may.why); return }
                guard armed else { model.note(.action, line, "Preview"); return }
                dispatcher.drive(drive, change: change, place: place, phase: phase)
                switch dispatcher.lastDrive {
                case .done:
                    model.note(.action, line)
                    showStep?(line, m.trigger.editorSymbol)
                case .failed(let why), .refused(let why): model.note(.refused, line, why)
                }
                return
            }
            guard may.ok else { return }
            switch drive {
            case .canvasBrushSize, .canvasOpacity, .canvasHue:
                dispatcher.drive(drive, change: change, place: place, phase: phase)
            default:
                if armed { dispatcher.drive(drive, change: change, place: place, phase: phase) }
            }
            if phase == .began { model.note(.action, m.title, armed ? "" : "shown only") }
        case .tick:
            sound("tick")
        case .refused(let id, let reason):
            model.note(.refused, w.mappings.first { $0.id == id }?.title ?? "A mapping", reason)
        }
    }

    private func sound(_ name: String) {
        // (the microphone is told, so that the app's own sound is not heard as a knock)
        let now = CACurrentMediaTime()
        microphone?.expectOwnSound(from: now, to: now + 0.25)
        playSound?(name)
    }

    private func cancelTrackpads() {
        for o in interactor.cancelTrackpads() { pad(o.event) }
        if let held { pad(.button(held, isDown: false, clicks: 1)) }
        recentMoves = []
        scrollCarry = .zero
    }

    /// The position filter and the trackpad must never subtract points in different desk frames.
    private func resetContacts() {
        cancelTrackpads()
        for end in interactor.cancelRegionContacts() { seen(end, workspace: model.workspace) }
        estimator = ContactEstimator(tuning: estimator.tuning)
    }

    /// Several packets can be delivered before macOS applies the first move. Continue from our
    /// latest destination only while the readback still matches this short chain of moves.
    private func pointer() -> CGPoint? {
        guard let read = dispatcher.effects.pointer() else { return nil }
        let now = CACurrentMediaTime()
        recentMoves.removeAll { now - $0.time > 0.06 }
        func matches(_ p: CGPoint) -> Bool { abs(p.x - read.x) < 1 && abs(p.y - read.y) < 1 }
        if let last = recentMoves.last, matches(last.to) || recentMoves.contains(where: { matches($0.from) }) {
            return last.to
        }
        recentMoves = []
        return read
    }

    /// What the desk's trackpad did, to the system: the same events a trackpad's driver would post.
    private func pad(_ e: TrackpadEvent) {
        if case .move(let d) = e { ghost = simd_clamp(ghost + d / SIMD2(1512, 982), SIMD2(repeating: 0), SIMD2(repeating: 1)) }
        // After disarming, finish only a press this hub actually posted.
        if case .button(let b, false, _) = e {
            guard held == b else { return }
        } else if !armed {
            if case .button(let b, true, let n) = e { model.note(.action, b == .right ? "Secondary click" : (n >= 2 ? "Double click" : "Click"), "shown only") }
            return
        }
        let fx = dispatcher.effects
        guard fx.isTrusted() else {
            if !warnedUntrusted { warnedUntrusted = true; model.note(.refused, "The desk's trackpad", "Accessibility is off") }
            return
        }
        switch e {
        case .move(let d):
            guard let p = pointer() else { return }
            let to = ActionDispatcher.clampToScreens(CGPoint(x: p.x + d.x, y: p.y + d.y), from: p, screens: fx.screens())
            let type: CGEventType = held == .left ? .leftMouseDragged : (held == .right ? .rightMouseDragged : .mouseMoved)
            guard let ev = CGEvent(mouseEventSource: fx.source, mouseType: type, mouseCursorPosition: to, mouseButton: held == .right ? .right : .left) else { return }
            ev.setIntegerValueField(.mouseEventDeltaX, value: Int64(to.x.rounded() - p.x.rounded()))
            ev.setIntegerValueField(.mouseEventDeltaY, value: Int64(to.y.rounded() - p.y.rounded()))
            fx.post([ev])
            recentMoves.append((CACurrentMediaTime(), p, to))
        case .button(let b, let down, let clicks):
            guard let p = pointer() else { return }
            let type: CGEventType
            switch (b, down) {
            case (.left, true): type = .leftMouseDown
            case (.left, false): type = .leftMouseUp
            case (.right, true): type = .rightMouseDown
            case (.right, false): type = .rightMouseUp
            case (.middle, true): type = .otherMouseDown
            case (.middle, false): type = .otherMouseUp
            }
            guard let ev = CGEvent(mouseEventSource: fx.source, mouseType: type, mouseCursorPosition: p, mouseButton: b == .left ? .left : (b == .right ? .right : .center)) else { return }
            ev.setIntegerValueField(.mouseEventClickState, value: Int64(clicks))
            fx.post([ev])
            held = down ? b : nil
            if down { sound("click") }
        case .scroll(let d, let phase):
            let p: DeskDriver.ScrollPhase
            switch phase {
            case .began: p = .began
            case .changed: p = .changed
            case .ended: p = .ended
            case .momentumBegan: p = .coastBegan
            case .momentum: p = .coast
            case .momentumEnded: p = .coastEnded
            }
            if let ev = DeskEvents.scroll(p, CGVector(dx: d.x, dy: d.y), carry: &scrollCarry, source: fx.source) { fx.post([ev]) }
        case .magnify(let m, let phase):
            // the event a trackpad sends, where the person has switched the undocumented events on; the keys otherwise
            if DeskGestures.allowUndocumentedEvents, let ev = DeskGestures.magnify(m, phase: Self.gesture(phase)) {
                fx.post([ev])
            } else {
                dispatcher.drive(.zoom, change: SIMD2(m, 0), place: nil, phase: Self.interaction(phase))
            }
        case .rotate(let r, let phase):
            if DeskGestures.allowUndocumentedEvents, let ev = DeskGestures.rotate(r * 180 / .pi, phase: Self.gesture(phase)) { fx.post([ev]) }
        case .swipe, .tap:
            break       // these are events of the region, for its mappings
        }
    }

    private static func gesture(_ p: TrackpadEvent.Phase) -> DeskGestures.Phase {
        switch p { case .began: return .began; case .changed: return .changed; case .ended: return .ended }
    }

    private static func interaction(_ p: TrackpadEvent.Phase) -> InteractionEvent.Phase {
        switch p { case .began: return .began; case .changed: return .changed; case .ended: return .ended }
    }

    // MARK: the desk's own sounds

    /// Starts listening for taps and knocks. Only ever from the person's own press of a button.
    func listen() {
        guard microphone == nil else { return }
        let mic = DeskMicrophone()
        mic.onOnsets = { [weak self] onsets in
            // the microphone's times are on the clock mach_absolute_time counts; the frames' on the wire's
            let shift = Double(wireNowNs()) * 1e-9 - CACurrentMediaTime()
            self?.hear(onsets.map { var o = $0; o.time += shift; return o })
        }
        do {
            try mic.start()
            microphone = mic
            model.note(.note, "Listening for taps and knocks")
        } catch {
            model.note(.refused, "The microphone", "\(error.localizedDescription)")
        }
    }

    func stopListening() {
        microphone?.stop()
        microphone = nil
    }
}
