import ACInteraction
import ACWire
import AppKit
import Foundation
import Observation

enum Screen: String, CaseIterable, Identifiable {
    case home, live, board, object, physics, targets, paint, particles, water, instrument, map, reader, controls, surface
    var id: String { rawValue }
    var title: String {
        switch self {
        case .home: return "Home"
        case .live: return "Live"
        case .board: return "Drag board"
        case .object: return "3D object"
        case .physics: return "Physics"
        case .targets: return "Targets"
        case .paint: return "Air paint"
        case .particles: return "Particles"
        case .water: return "Water"
        case .instrument: return "Instrument"
        case .map: return "Map"
        case .reader: return "Reader"
        case .controls: return "Controls"
        case .surface: return "Desk"
        }
    }
    var symbol: String {
        switch self {
        case .home: return "square.grid.2x2"
        case .live: return "hand.raised.fingers.spread"
        case .board: return "rectangle.on.rectangle.angled"
        case .object: return "cube.transparent"
        case .physics: return "circle.grid.cross"
        case .targets: return "scope"
        case .paint: return "paintbrush.pointed"
        case .particles: return "sparkles"
        case .water: return "drop"
        case .instrument: return "waveform"
        case .map: return "map"
        case .reader: return "doc.text"
        case .controls: return "switch.2"
        case .surface: return "rectangle.and.hand.point.up.left"
        }
    }
    var subtitle: String {
        switch self {
        case .home: return "Point at one and pinch"
        case .live: return "Camera, skeleton and pinch state"
        case .board: return "Pinch to grab, throw, two hands to scale & rotate"
        case .object: return "Pinch-drag to spin, two hands to scale, roll and pan"
        case .physics: return "Grab a ball and throw it at the wall"
        case .targets: return "Point and pinch: a Fitts-style pointing test"
        case .paint: return "Pinch to draw; hold a fist to clear"
        case .particles: return "Run your fingers through it · pinch to gather, let go to burst · swipe for a wake"
        case .water: return "Put your hands in the water"
        case .instrument: return "Play the air"
        case .map: return "Grab the map and move it; two hands to zoom and turn"
        case .reader: return "Grab the page to scroll it, pinch to mark it, speak a note"
        case .controls: return "The app's switches, as buttons a hand can press"
        case .surface: return "A phone looks at the desk: draw what each part of it does"
        }
    }
}

/// The app's switches as the Controls screen offers them: the same ones as the toolbar's panels, whose rows are
/// made for a mouse. The first row is what the hands do on this Mac (`SystemPointer`): the hand on the Mac at all,
/// and then what it does there, a switch each; the rest are the Feel panel's comparisons.
enum AppSwitch: String, CaseIterable {
    case pointer, handPoints, scroll, clicks, pulls, dictate, sounds, window, readAhead, steady, filter, pinchRule, tiltFree
    var title: String {
        switch self {
        case .pointer: "Hand on Mac"
        case .handPoints: "Hand points"
        case .scroll: "Pinch scrolls"
        case .clicks: "Pinch clicks"
        case .pulls: "Fist: desktops"
        case .dictate: "Dictate"
        case .sounds: "Sounds"
        case .window: "Window"
        case .readAhead: "Read ahead"
        case .steady: "Steady"
        case .filter: "New filter"
        case .pinchRule: "New pinch"
        case .tiltFree: "Tilt-free"
        }
    }
    var symbol: String {
        switch self {
        case .pointer: "hand.point.up.left.fill"
        case .handPoints: "cursorarrow.motionlines"
        case .scroll: "arrow.up.arrow.down"
        case .clicks: "cursorarrow.click.2"
        case .pulls: "rectangle.split.3x1.fill"
        case .dictate: "mic.fill"
        case .sounds: "speaker.wave.2.fill"
        case .window: "macwindow"
        case .readAhead: "forward.end.fill"
        case .steady: "scope"
        case .filter: "waveform.path"
        case .pinchRule: "hand.pinch.fill"
        case .tiltFree: "arrow.up.and.down"
        }
    }
    /// What the switch does, in a sentence or two: shown on the Controls screen while it is pointed at.
    var detail: String {
        switch self {
        case .pointer: "Your hand acts on the real Mac, in any app, not only in this window. It is the master switch of this row. Escape stops it."
        case .handPoints: "The Mac's pointer follows your hand. Off: the trackpad keeps the pointer, and your hand scrolls, clicks or pulls wherever it already is."
        case .scroll: "Pinch and move to scroll what is under the pointer, like two fingers on a trackpad. Let go while moving and it glides on."
        case .clicks: "A quick pinch is a click where the pointer is. Pinch, hold still for a moment, then move: a drag."
        case .pulls: "Close a fist, hold it still, pull, then open. Left or right: another desktop. Up: Mission Control. Down: this app's windows."
        case .dictate: "Click in a text field of any app with a pinch, then speak: your words are written there when you stop. Recognised on this Mac only."
        case .sounds: "Ticks and clicks when you pinch, grab, let go, or move through a menu."
        case .window: "The 3D screens are drawn from where your head is, seen by the Mac's camera, so the scene has depth behind the glass."
        case .readAhead: "The pointer is drawn where your hand will be when you see the frame, to hide the delay. Off: where the camera last saw it."
        case .steady: "A hand at rest holds the pointer still. Off: the pointer follows every tremble."
        case .filter: "The newer smoothing of the pointer, which follows slow movement closely. Off: the earlier smoothing, to compare."
        case .pinchRule: "A pinch lets go as soon as the fingers open a little, and a closing fist is not a click. Scrolling and clicking on the Mac need it."
        case .tiltFree: "Tilting or closing the hand does not read as moving it up or down. Off: height from the palm's apparent size alone."
        }
    }
}

/// The application state. Per-frame state (input, demos) is not observed: views redraw from a display-rate
/// timeline and read it directly. `tick` runs once per display frame on the main thread.
@MainActor @Observable final class AppModel {
    var screen: Screen = .home {
        didSet {
            guard screen != oldValue else { return }
            if oldValue == .surface { prepareDemos() }
            if oldValue == .home { launcher.cancel() }
            if oldValue == .controls { switches.cancel() }
            // the demo that is no longer shown stops receiving input: what it held is let go, and a menu
            // choice made for it is not carried over to the next one
            demo(oldValue)?.cancelInteraction()
            handMenu.cancelPending()
            // nor is a pinch: one that is held, or still waiting to be delivered, ends with the old screen
            tracker.dropGestures()
        }
    }
    private(set) var sourceKind: SourceKind = .replay
    var mouseEnabled = false
    var showSettings = false
    /// Hand drives the real macOS pointer (see `SystemPointer`). Off by default; live sources only.
    var pointerControl = false {
        didSet {
            guard pointerControl != oldValue else { return }
            handMenu.cancelPending()
            if pointerControl != systemPointer.isEnabled { systemPointer.setEnabled(pointerControl); syncPointer() }
            destinationMayHaveChanged()
        }
    }
    var pointerClicks = false { didSet { syncDesk() } }
    /// A pinch that moves scrolls what is under the pointer, as two fingers on a trackpad do (`DeskDriver`).
    var pointerScroll = false { didSet { syncDesk() } }
    /// A fist pulls the desktop: the next one, the one before, Mission Control, the app's windows.
    var pointerPulls = false { didSet { syncDesk() } }
    /// The hand moves the pointer. Off: the mouse or trackpad keeps it and the hand only gestures where it is.
    var handPoints = true { didSet { syncDesk() } }
    /// After a click of the hand in a text field of any app, listen and write what is said there (`DeskDictation`).
    var dictateOnClick = false { didSet { deskDictation.isOn = dictateOnClick } }
    @ObservationIgnored let deskDictation = DeskDictation()
    /// The hand clicks on the desktop only under pinch rule 2: what makes a desktop click safe (nothing is
    /// pressed before the pinch is past being taken back, nothing is held or clicked by fingers nobody saw) is
    /// that rule's; rule 1 commits on the frame it begins (review 07, finding 2).
    /// Scrolling waits for the same commit, so it is that rule's too.
    private func syncDesk() {
        systemPointer.does = .init(clicks: pointerClicks && pinchRuleTwo, scrolls: pointerScroll && pinchRuleTwo, pulls: pointerPulls, points: handPoints)
        destinationMayHaveChanged()
    }
    var showPointerPanel = false
    /// `AIRCONTROL_COVER_AT`: the clock is kept awake as if the hand were on the Mac (a replay never is), so
    /// that an automated run can count frames while the window is hidden (`Automation`).
    /// (`AIRCONTROL_COVER_PLAIN` leaves it as it is without a hand on the Mac, for the comparison.)
    @ObservationIgnored let keepAwakeForTest = ProcessInfo.processInfo.environment["AIRCONTROL_COVER_AT"] != nil
        && ProcessInfo.processInfo.environment["AIRCONTROL_COVER_PLAIN"] == nil
    private(set) var pointerStatus = "Off"
    /// Pinches change hands between the demo and the desktop (see `route`): one that is held, or still waiting
    /// to be delivered, ends here, and what the demo held is let go. No pinch is ever finished by the other one.
    /// Only when they really change hands (review 07, finding 13): switching the pointer on to move it without
    /// clicking, scrolling or the fist leaves the pinches with the demo, and what it holds stays held. Looked at after every change
    /// of a switch and on every frame, because the pointer can switch itself off (Escape, the trackpad).
    private func destinationMayHaveChanged() {
        let desktop = systemPointer.isEnabled && systemPointer.does.takesHands && sourceKind != .replay
        guard desktop != desktopHadThePinches else { return }
        desktopHadThePinches = desktop
        actions?.cancelInteraction()
        // When they changed hands: now, if a switch was just changed; but when the pointer switched itself off
        // (Escape, the trackpad, between two frames), then. A pinch begun after that is the demo's (review 10,
        // finding 3: dated from the frame that noticed, it was dropped as the desktop's).
        let now = hostNow()
        let at = !desktop && !systemPointer.isEnabled && systemPointer.switchedAt > lastDestinationChange ? min(systemPointer.switchedAt, now) : now
        lastDestinationChange = at
        tracker.dropGestures(at: at)
    }
    @ObservationIgnored private var lastDestinationChange = -Double.infinity
    @ObservationIgnored private var desktopHadThePinches = false
    var mappings: [SourceKind: ImageMapping] = [:]

    @ObservationIgnored let pipeline = HandPipeline()
    @ObservationIgnored let replay: ReplaySource
    @ObservationIgnored let camera = CameraSource()
    @ObservationIgnored let network = NetworkSource()
    /// Surface Mode: the desk as an interface. Its effects are the real ones only in a run a person started.
    let surface = SurfaceHub(model: SurfaceModel(defaults: Dictation.isAutomatedRun ? nil : .standard),
                             effects: Dictation.isAutomatedRun ? .recording(into: EffectLog()) : .live)
    @ObservationIgnored private let tracker = InputTracker()
    @ObservationIgnored let systemPointer = SystemPointer()
    @ObservationIgnored private let deskHUD = DeskHUD()
    let handMenu = HandMenu()
    @ObservationIgnored private let desktopMenu = DesktopHandMenu()
    private(set) var handMenuOnDesktop = false
    static let resetItem = MenuItem(id: "shell.reset", title: "Reset", symbol: "arrow.counterclockwise")
    static let homeItem = MenuItem(id: "shell.home", title: "Home", symbol: "square.grid.2x2")
    static let controlMacItem = MenuItem(id: "shell.mac", title: "Control Mac", symbol: "cursorarrow.motionlines")
    static let returnToAppItem = MenuItem(id: "shell.app", title: "Back to app", symbol: "macwindow")
    @ObservationIgnored var mouse = MouseState()
    @ObservationIgnored private(set) var input = InputFrame.empty
    @ObservationIgnored private(set) var snapshot: PipelineSnapshot?
    @ObservationIgnored private(set) var stats = SourceStats()
    @ObservationIgnored private var lastTick = 0.0
    @ObservationIgnored private var lastGeneration = 0
    @ObservationIgnored private var lastProducer = 0
    @ObservationIgnored var canvasSize = CGSize(width: 1280, height: 800)

    /// The Home screen: every other screen as a button a hand presses.
    @ObservationIgnored let launcher = AirControls(edge: .grid(columns: 4), items: Screen.allCases.filter { $0 != .home }.map {
        AirControls.Item(id: $0.rawValue, title: $0.title, symbol: $0.symbol)
    })
    /// The Controls screen: every switch as a button (`AppSwitch`), in two rows of five.
    @ObservationIgnored let switches = AirControls(edge: .grid(columns: 7), items: [])
    @ObservationIgnored let board = BoardDemo()
    @ObservationIgnored let object = ObjectDemo()
    @ObservationIgnored let physics = PhysicsDemo()
    @ObservationIgnored let targets = TargetsDemo()
    @ObservationIgnored let paint = PaintDemo()
    @ObservationIgnored let particles = ParticlesDemo()
    @ObservationIgnored let water = WaterDemo()
    @ObservationIgnored let instrument = InstrumentDemo()
    @ObservationIgnored let map = MapDemo()
    @ObservationIgnored let reader = ReaderDemo()

    var mapping: ImageMapping {
        get { mappings[sourceKind] ?? Self.defaultMapping(sourceKind) }
        set { mappings[sourceKind] = newValue; newValue.save(for: sourceKind) }
    }

    static func defaultMapping(_ k: SourceKind) -> ImageMapping {
        var m = ImageMapping()
        if k == .camera {
            // the camera source already mirrors picture and landmarks; a webcam sees the hand anywhere in the frame
            m.flipX = false
            m.areaX0 = 0.1; m.areaX1 = 0.9; m.areaY0 = 0.1; m.areaY1 = 0.9
        }
        return m
    }

    var source: any HandSource {
        switch sourceKind {
        case .replay: return replay
        case .camera: return camera
        case .network: return network
        }
    }

    init(options: LaunchOptions = .current) {
        replay = ReplaySource(folder: options.replayFolder ?? RepoLocator.defaultTake)
        for k in SourceKind.allCases { mappings[k] = ImageMapping.load(for: k) ?? Self.defaultMapping(k) }
        let openedWorkspace: Bool
        if ProcessInfo.processInfo.environment["AIRCONTROL_DESK_ADDRESS"] != nil && options.workspace == nil {
            // Rehearsals have their own layout. Never overwrite the last lab experiment.
            let name = "Desk Live"
            openedWorkspace = surface.model.load(name)
            if !openedWorkspace { surface.model.startLayout(named: name) }
        } else {
            openedWorkspace = surface.model.openAtLaunch(options.workspace)
        }
        screen = options.screen ?? (openedWorkspace ? .surface : .home)
        mouseEnabled = options.mouse
        if let r = options.speed { replay.setRate(r) }
        sourceKind = options.source ?? .replay
        applyFeel()         // the engine starts with what the Feel switches say, not with its own defaults
        source.start(pipeline: pipeline)
        FrameClock.shared.model = self
        launcher.onPress = { [weak self] id in if let s = Screen(rawValue: id) { self?.screen = s } }
        // Surface Mode: a phone that looks at the desk talks to the hub (it sends no hands in the air, so the
        // pipeline above never sees it)
        network.onSurface = { [weak self] packet, time in self?.surface.ingest(packet, hostTime: time) }
        network.onSurfacePreview = { [weak self] image in self?.surface.picture(image, asynchronous: true) }
        // (for a person, what is on the desk works at once, and the bare desk is a trackpad; an automated run only shows)
        // (`--desk-off`: a session recorded to study gestures must not move the real pointer)
        surface.model.isArmed = !Dictation.isAutomatedRun && !options.deskOff
        surface.model.wholeDeskIsTrackpad = !Dictation.isAutomatedRun
        network.onSurfaceNew = { [weak self] in self?.surface.newSender() }
        network.onSurfaceIgnored = { [weak self] in self?.surface.model.note(.refused, "Second phone ignored", "one desk at a time") }
        // (a phone that goes quiet lets go of whatever its fingers were holding)
        let watch = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in DispatchQueue.main.async { self?.surface.watch() } }
        RunLoop.main.add(watch, forMode: .common)
        surface.playSound = { name in SoundEngine.shared.play(name == "tick" ? .tick : .select, gain: name == "tick" ? 0.6 : 0.8) }
        if !Dictation.isAutomatedRun {
            let hud = DeskActionHUD()
            surface.showStep = { hud.show($0, symbol: $1) }
            surface.revealSetup = {
                let window = NSApp.windows.first { $0.canBecomeMain && !($0 is NSPanel) }
                if window?.isMiniaturized == true { window?.deminiaturize(nil) }
                NSApp.activate(ignoringOtherApps: true)
                window?.makeKeyAndOrderFront(nil)
            }
        }
        surface.model.refreshProfiles()
        switches.items = switchItems
        switches.onPress = { [weak self] id in if let s = AppSwitch(rawValue: id) { self?.flip(s) } }
        systemPointer.onPress = { [weak self] in self?.deskDictation.pressed() }
        systemPointer.onClick = { [weak self] moved in self?.deskDictation.clicked(moved: moved, now: hostNow()) }
        // (what the hand camera actually holds, not which source is selected: review 10, finding 16)
        head.handCameraInUse = { [weak self] in self?.camera.holdsDevice ?? false }
        // Demo logic keeps running when the window is occluded (the frame clock then pauses): a 60 Hz
        // timer stands in, and stays out of the way while the clock is firing (and while the hand is on the
        // Mac: the screen's own display link steps the model then, `FrameClock.keepAwake`).
        let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            DispatchQueue.main.async { if !FrameClock.shared.isRunning, !FrameClock.shared.isKeptAwake { self?.tick() } }
        }
        RunLoop.main.add(t, forMode: .common)
        // the take asked for at launch is loading: a seek now is where that take starts, and no other
        // (it used to be a poll that seeked whichever take had packets when it woke: review 08, finding 18)
        if let seek = options.seek, sourceKind == .replay { replay.seek(to: seek) }
        if screen != .surface { prepareDemos() }
    }

    // Direct Desk launches need the first camera packets immediately. Wait
    // until leaving Desk to load map tiles, lay out the PDF and warm the demos.
    private(set) var preparingDemos = false
    private func prepareDemos() {
        guard !preparingDemos else { return }
        preparingDemos = true
        map.preload()
        reader.loadDefaultIfNeeded()
        Stage.warmUp([("object", object.scene, object.camera, { [object] in object.setWarm($0) }),
                      ("physics", physics.scene, physics.camera, { [physics] in physics.setWarm($0) })]) { [weak self] in
            self?.scenesWarmed = true
        }
    }
    /// The 3D scenes' launch warm-up has finished: the screens may be built once where nobody sees them
    /// (`ScreenWarmUp`), the 3D ones too, without compiling SceneKit's shaders on the main thread.
    private(set) var scenesWarmed = false

    func selectSource(_ k: SourceKind) {
        guard k != sourceKind else { return }
        source.stop()
        // the hand that was allowed to drive the Mac's pointer came from the old source: it is asked again
        systemPointer.disarm("the hands now come from another source")
        syncPointer()
        pipeline.reset(stats: true, newSource: true)
        tracker.reset()
        sourceKind = k
        source.start(pipeline: pipeline)
    }

    func resetMapping() { mapping = Self.defaultMapping(sourceKind) }

    /// Time between the display starting to show a frame and the eye seeing the change (compositor and
    /// panel), added to the display link's target when the hands are read ahead. NOT MEASURED: one refresh
    /// at 120 Hz is the working assumption for a windowed app.
    @ObservationIgnored var displayLatency = 0.008
    /// Read the hands ahead of their newest sample (see `HandPipeline.drain`). Off: draw the newest sample.
    var leadEnabled = true
    /// A/B switches for a live session (the Feel panel). Each maps to one engine setting.
    var steadyAtRest = true { didSet { applyFeel() } }
    var pinchRuleTwo = true { didSet { applyFeel(); syncDesk() } }
    var kalmanPointer = true { didSet { applyFeel() } }
    var tiltFreeHeight = true { didSet { applyFeel() } }
    var soundsOn = true { didSet { SoundEngine.shared.isMuted = !soundsOn } }
    var showFeelPanel = false
    /// "Screen as a window" (Feel panel): the 3D demos follow the viewer's head (see `HeadCoupling`).
    @ObservationIgnored let head = HeadCoupling.shared
    @ObservationIgnored let headphones = HeadphoneMotion()

    private func applyFeel() {
        let steady = steadyAtRest, two = pinchRuleTwo, kalman = kalmanPointer, tiltFree = tiltFreeHeight
        pipeline.configure { c in
            let d = InteractionEngine.Config()
            c.precisionMovingSpeed = steady ? d.precisionMovingSpeed : 0
            c.pinchRule = two ? .v2 : .v1
            c.cursorFilter = kalman ? .kalman : .oneEuro
            c.spatial.tiltFreeSize = tiltFree
        }
        tracker.reset()
        // on record: what this app runs with is not the engine's defaults (the tilt-free hand size is off there
        // and on here), and a session's numbers mean nothing without it
        dlog("FEEL \(feel.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: " "))")
    }

    /// The Feel panel's switches as they are now, for the stats file and the log.
    var feel: [String: Bool] {
        ["steadyAtRest": steadyAtRest, "pinchRuleTwo": pinchRuleTwo, "kalmanPointer": kalmanPointer, "tiltFreeHeight": tiltFreeHeight,
         "readAhead": leadEnabled, "handOnMac": pointerControl, "handMovesPointer": pointerControl && handPoints,
         "handClicks": pointerClicks && pinchRuleTwo, "handScrolls": pointerScroll && pinchRuleTwo, "fistPullsDesktops": pointerPulls,
         "dictateOnClick": dictateOnClick]
    }

    /// Once per displayed frame (a second call within the same frame does nothing): read the hands for the
    /// moment this frame will be seen, build pointers, step the visible demo. Called by the frame clock, and
    /// by a 60 Hz timer while the clock is not firing (window occluded). Views never call it: they draw what
    /// the last tick left.
    /// Frames stepped since launch (for the automated run that hides the window).
    @ObservationIgnored private(set) var ticks = 0

    func tick(_ now: Double = hostNow()) {
        let clock = FrameClock.shared
        guard now - lastTick > (clock.isRunning ? clock.interval * 0.5 : 0.006) else { return }
        let dt = lastTick == 0 ? 1.0 / 60 : min(now - lastTick, 0.1)
        lastTick = now
        ticks += 1
        // Replay has no latency to make up for, and its timing must stay comparable with the recording.
        let ahead = leadEnabled && sourceKind != .replay
        let s = pipeline.drain(target: ahead ? clock.nextPresentation(after: now) + displayLatency : nil)
        snapshot = s
        stats = s.stats
        if s.generation != lastGeneration {
            // the stream started again (seek, loop, another source, other settings): the tracker ends what was
            // held as cancelled; a menu choice still waiting and anything a demo holds by other means go too
            lastGeneration = s.generation
            handMenu.cancelPending()
            actions?.cancelInteraction()
        }
        if s.producer != lastProducer {
            // the hands are somebody else's now (another phone took over): whoever was allowed to drive the
            // Mac's pointer was the one before
            lastProducer = s.producer
            systemPointer.disarm("the hands now come from another sender")
        }
        // The pinches' destination as it is NOW, before this frame's events are read (review 08, finding 3):
        // the pointer can have switched itself off since the last frame (Escape arrives between two frames),
        // and what was pinched for the desktop until then must not reach the demo with this read.
        destinationMayHaveChanged()
        // The mouse stands in for a hand only while no hand drives the Mac's pointer: the pointer events posted
        // for the hand would come back through the window as the stand-in's own moves and presses.
        // (ages are counted to the same moment the frame is dated with: review 10, section B. Counted to a later
        // reading of the clock, "the frame's time minus the age" put every begin earlier by the work in between)
        input = tracker.update(snapshot: s, mouse: &mouse, mouseEnabled: mouseEnabled && !systemPointer.isEnabled, mapping: mapping, time: now, now: now)
        particles.mapping = mapping          // the field needs every landmark where the canvas shows it
        water.mapping = mapping
        // Live and Desk have no DemoContainer. Other apps can cover the window while the hand drives
        // the Mac. In both cases the ring needs its own display-sized, click-through panel.
        let live = sourceKind != .replay && !Dictation.isAutomatedRun && !HandMenu.scripted
        // A minimized window can leave its app active but without a main window. Keep scripted
        // replays on the app canvas even when a headless run has no front window.
        let inApp = !live || (NSApp.isActive && NSApp.mainWindow?.isVisible == true && NSApp.mainWindow?.isMiniaturized == false)
        let desktop = live && (inApp ? screen == .live || screen == .surface : systemPointer.isEnabled)
        if desktop != handMenuOnDesktop {
            handMenu.cancelPending()
            handMenuOnDesktop = desktop
        }
        let items = Self.palmChoices(screen: screen, demo: actions?.menuItems ?? [], live: live,
                                     controlling: systemPointer.isEnabled, inApp: inApp)
        let frame = desktop ? NSScreen.screens.first?.frame : nil
        let shown = screen
        Self.route(input, menu: handMenu, items: items, dt: dt, size: frame?.size ?? canvasSize, pointer: systemPointer, live: live, now: now,
                   perform: { [weak self] item in
                       if item == Self.controlMacItem || item == Self.returnToAppItem {
                           if live { self?.chooseMacControl(item) }
                       } else if item == Self.homeItem { self?.screen = .home }
                       else if item == Self.resetItem { self?.resetCurrentDemo() } else { self?.actions?.perform(item) }
                   },
                   demo: { [weak self] forDemo in self?.step(shown, input: forDemo, dt: dt, size: self?.canvasSize ?? .zero) })
        desktopMenu.update(handMenu, display: frame)
        syncPointer()       // every frame: the pointer can switch itself off (Escape, the trackpad), and that is a change too
        deskDictation.update(now: now)
    }

    /// Keep the same top target from Home through every demo. Outside our window only the way
    /// back belongs to us. A recorded hand can never grant control of the Mac.
    static func palmChoices(screen: Screen, demo: [MenuItem], live: Bool, controlling: Bool, inApp: Bool) -> [MenuItem] {
        if !inApp { return live && controlling ? [returnToAppItem] : [] }
        var choices = live ? [controlling ? returnToAppItem : controlMacItem] : []
        switch screen {
        case .home: break
        case .live, .surface, .controls: choices.append(homeItem)
        default: choices += demo + [resetItem, homeItem]
        }
        return choices
    }

    private func chooseMacControl(_ item: MenuItem) {
        if item == Self.returnToAppItem {
            pointerControl = false
            let window = NSApp.windows.first { $0.canBecomeMain && !($0 is NSPanel) }
            if window?.isMiniaturized == true { window?.deminiaturize(nil) }
            NSApp.activate(ignoringOtherApps: true)
            window?.makeKeyAndOrderFront(nil)
            return
        }
        guard NSApp.isActive, !systemPointer.isEnabled else { return }
        pointerControl = true
        guard systemPointer.isEnabled else {
            if systemPointer.status == .needsPermission { showPointerPanel = true }
            return
        }
        // Rule two lets a closing fist take back a provisional pinch. Dictation remains separate.
        if !pinchRuleTwo { pinchRuleTwo = true }
        handPoints = true
        pointerClicks = true
        pointerScroll = true
        pointerPulls = true
    }

    /// Who gets one frame's input, in which order. The palm-up menu sees it first and takes what is its own:
    /// a pinch that chooses a menu item belongs to the menu from its first frame to its last, and reaches
    /// nobody else. What the menu leaves has ONE destination for its pinches (review 06, finding 5): the Mac's
    /// desktop while the hand is allowed to click there, the visible demo otherwise. A pinch is never both a
    /// click on the desktop and a grab in the demo; and while the desktop has the pinches the demo is given no
    /// hands at all (review 07, finding 4: given the hands "open", Paint still read a pinch with curled fingers
    /// as a fist and cleared its canvas in the middle of a desktop drag; and a hand hovering is a gesture too,
    /// to the instrument and the water). The Mac pointer is also held still while the menu is open.
    /// Two things are dropped on purpose: with clicks on, a pinch of the hand that is NOT driving the pointer
    /// goes nowhere (one hand clicks, scrolls and pulls; the other one's pinch is not a click somewhere else on the desktop, and
    /// it is not the demo's either); and on the frame the pointer switches itself off (the trackpad took
    /// over, the button was let go by somebody else) that frame's pinch goes nowhere: the demo was already
    /// given no hands for it, and the next frame's routing is the demo's. Static, with its consumers
    /// passed in, so that the self-test runs this very function with a recording desktop and a real demo
    /// (`RoutingSelfCheck`).
    static func route(_ input: InputFrame, menu: HandMenu, items: [MenuItem], dt: Double, size: CGSize, pointer: SystemPointer,
                      live: Bool, now: Double, perform: (MenuItem) -> Void, demo: (InputFrame) -> Void) {
        let wasEnabled = pointer.isEnabled
        let rest = menu.update(input, dt: dt, size: size, items: items, perform: perform)
        // A second hand may be pinching at the instant of the switch. Neither destination owns it.
        let switched = wasEnabled != pointer.isEnabled
        let desktopHasThePinches = pointer.isEnabled && pointer.does.takesHands && live
        demo(desktopHasThePinches || switched ? rest.withoutHands() : rest)
        // always called: a release the desktop is still owed is retried there, switched on or not
        pointer.update(pointers: rest.pointers, live: live, suspended: menu.isOpen || switched, now: now)
    }

    /// Keeps the observed switch and status text in step with the pointer driver (it can switch itself off).
    private func syncPointer() {
        if pointerControl != systemPointer.isEnabled { pointerControl = systemPointer.isEnabled }
        // the hand on the Mac must go on when this window is covered by the app being used
        FrameClock.shared.keepAwake(systemPointer.isEnabled || keepAwakeForTest)
        // the mark beside the Mac's pointer: which gesture the Mac has understood
        if systemPointer.isEnabled, let at = systemPointer.location { deskHUD.show(systemPointer.activity, at: at) } else { deskHUD.close() }
        let t = systemPointer.statusText
        if t != pointerStatus { pointerStatus = t }
        // what was being dictated into another app ends with hand control of the pointer (Escape, the trackpad)
        if !systemPointer.isEnabled, deskDictation.phase != .idle { deskDictation.cancel() }
        destinationMayHaveChanged()
    }

    /// The visible demo's actions, when it offers any (see `DemoActions`).
    var actions: DemoActions? { demo(screen) }

    private func demo(_ screen: Screen) -> DemoActions? {
        let demo: AnyObject? = switch screen {
        case .home, .live, .controls, .surface: nil
        case .board: board
        case .object: object
        case .physics: physics
        case .targets: targets
        case .paint: paint
        case .particles: particles
        case .water: water
        case .instrument: instrument
        case .map: map
        case .reader: reader
        }
        return demo as? DemoActions
    }

    func resetCurrentDemo() { actions?.reset() }

    func step(_ screen: Screen, input: InputFrame, dt: Double, size: CGSize) {
        switch screen {
        case .home: _ = launcher.update(input, size: size)
        case .live: break
        case .board: board.step(input, dt: dt, size: size)
        case .object: object.step(input, dt: dt, size: size)
        case .physics: physics.step(input, dt: dt, size: size)
        case .targets: targets.step(input, dt: dt, size: size)
        case .paint: paint.step(input, dt: dt, size: size)
        case .particles: particles.step(input, dt: dt, size: size)
        case .water: water.step(input, dt: dt, size: size)
        case .instrument: instrument.step(input, dt: dt, size: size)
        case .map: map.step(input, dt: dt, size: size)
        case .reader: reader.step(input, dt: dt, size: size)
        case .surface:
            break       // the desk is its own input: the hands in the air have nothing to do here
        case .controls:
            // (a switch can change by itself: Escape ends the hand's pointer, the head camera can be refused)
            let items = switchItems
            if items != switches.items { switches.items = items }
            _ = switches.update(input, size: size)
        }
    }

    func isOn(_ s: AppSwitch) -> Bool {
        switch s {
        case .pointer: pointerControl
        case .handPoints: pointerControl && handPoints
        case .scroll: pointerControl && pointerScroll && pinchRuleTwo
        case .clicks: pointerControl && pointerClicks && pinchRuleTwo
        case .pulls: pointerControl && pointerPulls
        case .dictate: pointerControl && pointerClicks && pinchRuleTwo && dictateOnClick
        case .sounds: soundsOn
        case .window: head.isOn
        case .readAhead: leadEnabled
        case .steady: steadyAtRest
        case .filter: kalmanPointer
        case .pinchRule: pinchRuleTwo
        case .tiltFree: tiltFreeHeight
        }
    }

    /// A press on the Controls screen. A switch that needs others turns them on with it: everything the hand
    /// does on the Mac needs the hand on the Mac, clicks and scrolling need the new pinch rule, dictation needs
    /// the clicks. Off turns off that switch alone.
    func flip(_ s: AppSwitch) {
        let on = !isOn(s)
        switch s {
        case .pointer: if !on || sourceKind != .replay { pointerControl = on }
        case .handPoints, .scroll, .clicks, .pulls, .dictate:
            if on {
                guard sourceKind != .replay else { return }
                if !pinchRuleTwo, s != .handPoints, s != .pulls { pinchRuleTwo = true }
                pointerControl = true
                if s == .dictate { pointerClicks = true }
            }
            switch s {
            case .handPoints: handPoints = on
            case .scroll: pointerScroll = on
            case .clicks: pointerClicks = on
            case .pulls: pointerPulls = on
            default: dictateOnClick = on
            }
        case .sounds: soundsOn = on
        case .window: head.isOn = on
        case .readAhead: leadEnabled = on
        case .steady: steadyAtRest = on
        case .filter: kalmanPointer = on
        case .pinchRule: pinchRuleTwo = on
        case .tiltFree: tiltFreeHeight = on
        }
    }

    private var switchItems: [AirControls.Item] {
        AppSwitch.allCases.map {
            // the hand takes the real pointer from a live source only (the recording's hands are not here)
            let live = sourceKind != .replay || ![.pointer, .handPoints, .scroll, .clicks, .pulls, .dictate].contains($0)
            return AirControls.Item(id: $0.rawValue, title: $0.title, symbol: $0.symbol, isOn: isOn($0), isEnabled: live)
        }
    }
}

extension ImageMapping {
    static func load(for k: SourceKind) -> ImageMapping? {
        guard let d = UserDefaults.standard.data(forKey: storageKey + "." + k.rawValue) else { return nil }
        return try? JSONDecoder().decode(ImageMapping.self, from: d)
    }
    func save(for k: SourceKind) {
        if let d = try? JSONEncoder().encode(self) { UserDefaults.standard.set(d, forKey: Self.storageKey + "." + k.rawValue) }
    }
}
