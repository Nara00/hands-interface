import AppKit
import MetalKit
import QuartzCore
import SceneKit
import SwiftUI
import os

/// The one clock of the app. Fires once per display refresh on the main thread: the model samples the
/// hands for the moment the frame being prepared will be seen and steps the visible demo, then the
/// Metal-backed scene views render that same state. Nothing else advances demo state while the window is
/// visible, so the update and the picture cannot drift against each other.
@MainActor final class FrameClock: NSObject {
    static let shared = FrameClock()
    weak var model: AppModel?
    private var link: CADisplayLink?
    private let hosts = NSHashTable<SceneHostView>.weakObjects()

    /// When the frame now being prepared is due on the display (host clock, seconds), and the refresh interval.
    private(set) var target = 0.0
    private(set) var interval = 1.0 / 60
    private(set) var lastFire = 0.0

    /// Intervals between fires, for the frame log: a healthy 120 Hz display gives 8.3 ms every time.
    private(set) var fires = 0
    private(set) var longIntervals = 0
    private(set) var worstInterval = 0.0

    func attach(to view: NSView) {
        link?.invalidate()
        let l = view.displayLink(target: self, selector: #selector(fire(_:)))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        l.add(to: .main, forMode: .common)
        link = l
    }

    /// While the hand acts on the Mac's desktop this app is usually NOT in front: its window is covered by the
    /// app being used, hidden or minimised, and the view's display link stops firing then. A second link, on
    /// the screen instead of the view, steps the model on every refresh the view's link missed (nothing is
    /// drawn: there is nobody to draw for), and the system is asked not to nap the app meanwhile.
    func keepAwake(_ on: Bool) {
        guard on != (awake != nil) else { return }
        if on {
            awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "A hand is controlling the Mac")
            let l = (NSScreen.main ?? NSScreen.screens.first)?.displayLink(target: self, selector: #selector(fireCovered(_:)))
            l?.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            l?.add(to: .main, forMode: .common)
            screenLink = l
        } else {
            if let awake { ProcessInfo.processInfo.endActivity(awake) }
            awake = nil
            screenLink?.invalidate(); screenLink = nil
        }
    }
    private var awake: NSObjectProtocol?
    private var screenLink: CADisplayLink?
    /// The screen's link is stepping the model where the view's does not (the 60 Hz stand-in timer stays out).
    var isKeptAwake: Bool { screenLink != nil }
    /// Refreshes the model was stepped on by the screen's link because the view's was not firing.
    private(set) var coveredFires = 0

    @objc private func fireCovered(_ l: CADisplayLink) {
        let now = hostNow()
        guard now - lastFire > interval * 1.5 else { return }
        coveredFires += 1
        model?.tick(now)
    }

    func register(_ host: SceneHostView) { hosts.add(host) }

    /// The SceneKit view being drawn, if the visible screen has one.
    var visibleScene: SceneHostView? { hosts.allObjects.first { $0.window != nil && !$0.isHiddenOrHasHiddenAncestor } }

    var isRunning: Bool { hostNow() - lastFire < 0.1 }

    @objc private func fire(_ l: CADisplayLink) {
        let now = hostNow()
        if lastFire > 0 {
            let dt = now - lastFire
            fires += 1
            if dt > interval * 1.5 { longIntervals += 1 }
            if fires > 120 { worstInterval = max(worstInterval, dt) }
        }
        target = l.targetTimestamp
        interval = min(max(l.targetTimestamp - l.timestamp, 1.0 / 240), 1.0 / 30)
        if debugReplay, lastFire > 0, now - lastFire > interval * 1.5 {
            dlog(String(format: "FRAME late: %.1f ms since the last fire (fire %d); the last tick took %.1f ms, the last draw %.1f ms", (now - lastFire) * 1000, fires, lastTickMs, lastDrawMs))
        }
        lastFire = now
        model?.tick(now)
        let ticked = hostNow()
        // (the host's own frame method: the inherited `MTKView.draw()` is framework code with its own ideas
        // about drawables, and nothing here bounds what it does)
        for h in hosts.allObjects {
            if h.window != nil && !h.isHiddenOrHasHiddenAncestor { h.drawFrame(fire: fires) } else { h.releaseDrawable() }
        }
        lastTickMs = (ticked - now) * 1000
        lastDrawMs = (hostNow() - ticked) * 1000
        if debugReplay, lastTickMs + lastDrawMs > 6 { dlog(String(format: "FRAME slow: tick %.1f ms, draw %.1f ms (fire %d)", lastTickMs, lastDrawMs, fires)) }
    }
    /// How long the last fire spent stepping the demos and drawing the scenes (for the debug log).
    private var lastTickMs = 0.0, lastDrawMs = 0.0

    /// The time a scene is rendered at. It advances with the moment the frame being prepared is due on the
    /// display, so physics and actions move by one refresh per frame however late in the frame the draw
    /// happens (with the wall clock when the display link is not firing). It never runs backwards: when the
    /// link starts firing again, or is replaced by another window's, its target can lie behind a draw already
    /// made on the wall clock. And it never jumps: after an outage (the window was covered, the app was
    /// stopped in a debugger, a frame took a second) it moves on by `maxSceneStep` at most, the same limit the
    /// 3D demos' own step has (`SceneDemos`: 0.05 s), so SceneKit does not advance its physics by the whole
    /// outage at once, nor by twice what the demos advanced by (review 06, finding 23; review 07). It is therefore a clock of its own, not
    /// the host's: compare it only with itself.
    var sceneTime: Double {
        let real = isRunning && target > 0 ? target : CACurrentMediaTime()
        if lastReal == 0 { lastReal = real; scene = real }
        if real > lastReal { scene += min(real - lastReal, Self.maxSceneStep); lastReal = real }
        return scene
    }
    static let maxSceneStep = 0.05
    private var lastReal = 0.0, scene = 0.0

    /// The presentation time of the first frame that can still show state computed at `now`.
    func nextPresentation(after now: Double) -> Double {
        guard target > 0, isRunning else { return now + interval }
        return target + max(((now - target) / interval).rounded(.up), 0) * interval
    }
}

/// Puts the frame clock on the window's display. Invisible; one instance at the root of the window.
struct FrameClockHost: NSViewRepresentable {
    final class V: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { FrameClock.shared.attach(to: self) }
        }
    }
    func makeNSView(context: Context) -> V { V(frame: .zero) }
    func updateNSView(_ v: V, context: Context) {}
}

/// A rendered scene addressed in the canvas's own units: POINTS, origin bottom-left, y up, depth 0...1 in z.
/// These are the conventions of `SCNView` on macOS, so code written against an `SCNView` keeps working
/// (`bounds`, `projectPoint`, `unprojectPoint`, `hitTest`). The renderer itself works in drawable pixels.
/// Checked offscreen on 2026-12-08: a hand-driven `SCNRenderer` advances physics and actions in
/// `render(atTime:)`, projects with the origin at the bottom left, and hit-tests at projected coordinates.
/// Use on the main thread only (the demos' `step` runs there); the host keeps `bounds` and the scale current.
final class SceneCanvas {
    let renderer: SCNRenderer
    fileprivate init(renderer: SCNRenderer) { self.renderer = renderer }

    /// The view's rectangle in points.
    fileprivate(set) var bounds = CGRect.zero
    /// Drawable pixels per point, on each axis: they differ for the one frame drawn into a drawable that was
    /// asked for before the view changed shape.
    fileprivate var scale = CGSize(width: 2, height: 2)

    func projectPoint(_ p: SCNVector3) -> SCNVector3 {
        let q = renderer.projectPoint(p)
        return SCNVector3(q.x / scale.width, q.y / scale.height, q.z)
    }

    func unprojectPoint(_ p: SCNVector3) -> SCNVector3 {
        renderer.unprojectPoint(SCNVector3(p.x * scale.width, p.y * scale.height, p.z))
    }

    func hitTest(_ point: CGPoint, options: [SCNHitTestOption: Any]? = nil) -> [SCNHitTestResult] {
        renderer.hitTest(CGPoint(x: point.x * scale.width, y: point.y * scale.height), options: options)
    }
}

/// A SceneKit scene drawn by hand, once per frame-clock fire, right after the demos have stepped. Physics,
/// actions and particle systems advance inside `render(atTime:)`, so they run on the same clock.
final class SceneHostView: MTKView, MTKViewDelegate {
    let renderer: SCNRenderer
    private(set) var canvas: SceneCanvas!
    private let queue: MTLCommandQueue
    /// "Screen as a window": draws from the viewer's head when that mode is on (see `HeadProjection`).
    let head = HeadProjection()

    /// Pixels per point of the display this view is on.
    var scale: CGFloat { window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2 }

    // Resolution that follows the GPU. A frame that takes the GPU longer than the refresh interval is shown a
    // refresh late, and the next ones queue behind it: the hand is then seen 8 ms or more later than it could
    // be, which costs more than a little sharpness does. So the scene is rendered at a fraction of the
    // display's pixels, lowered a step when the GPU has been close to the interval for a few frames and
    // raised again, slowly, when it has room. Measured on the Physics room (2200x1374 pixels, 4x MSAA, mirror
    // floor): 6 to 7.5 ms of GPU per frame at full resolution, of the 8.3 ms a 120 Hz display allows.
    /// Fraction of the display's pixels per point (in each direction) the scene is rendered at.
    private(set) var renderScale: CGFloat = 1
    static let minRenderScale: CGFloat = 0.5
    /// Fractions of the refresh interval: above the first for `slowFrames` frames the resolution goes down a
    /// step, below the second for `fastFrames` frames in a row it goes up one.
    static let gpuHigh = 0.70, gpuLow = 0.42, slowFrames = 10, fastFrames = 240
    private var over = 0, under = 0
    private(set) var gpuMs = 0.0
    private(set) var scaleChanges = 0

    // Never wait for a drawable on the main thread (review 06, finding 10; review 07, finding 6). The layer has
    // three drawables; asking for one when none is free blocks until the display gives one back, up to a
    // second, and with it everything else the frame clock does: the demos' step, the release of a pinch, the
    // Mac's pointer. So the drawable is never asked for here. It is asked for on a queue of its own, one frame
    // ahead (`prefetch`), and a frame that finds none ready is not drawn at all: SceneKit's clock is the frame
    // clock's, so the next frame drawn advances the scene by the time that passed. The view's own
    // `currentDrawable` and `currentRenderPassDescriptor` (which ask on the calling thread) are not used: the
    // multisample and depth targets are this class's own, made to the size of the drawable it was given.
    // On top of that, no more than two frames are with the GPU at once: with two unfinished a third would
    // only queue behind them.
    /// Frames handed to the GPU whose work has not finished.
    private let inFlight = OSAllocatedUnfairLock(initialState: 0)
    static let maxInFlight = 2
    /// Frames not drawn because the GPU was still busy with the two before.
    private(set) var skippedDraws = 0
    /// Frames not drawn because no drawable was ready (the display had not given one back yet).
    private(set) var framesWithoutDrawable = 0
    /// The drawable asked for ahead of time, and whether one is being asked for.
    private final class Ready: @unchecked Sendable {
        private let lock = NSLock()
        private var drawable: CAMetalDrawable?
        private var asking = false
        private var generation = 0
        /// The generation to ask under, or nil if nobody should ask (somebody is, or one is waiting).
        func begin() -> Int? { lock.lock(); defer { lock.unlock() }; if asking || drawable != nil { return nil }; asking = true; return generation }
        /// The answer to a request made under `g`. One made before `discard()` is dropped (given back to the layer).
        /// False: the request was made before a `discard()`, and its answer is nobody's.
        @discardableResult
        func put(_ d: CAMetalDrawable?, _ g: Int) -> Bool {
            lock.lock(); defer { lock.unlock() }
            asking = false
            guard g == generation else { return false }
            drawable = d
            return true
        }
        func take() -> CAMetalDrawable? { lock.lock(); defer { lock.unlock() }; let d = drawable; drawable = nil; return d }
        /// Gives back what is waiting, and whatever a request still under way brings.
        func discard() { lock.lock(); drawable = nil; generation += 1; lock.unlock() }
        /// For the check: one is waiting; a request is under way.
        var state: (waiting: Bool, asking: Bool) { lock.lock(); defer { lock.unlock() }; return (drawable != nil, asking) }
        /// Requests made under an earlier number have been given up.
        var current: Int { lock.lock(); defer { lock.unlock() }; return generation }
    }
    /// Frames handed to the GPU with a drawable to present.
    private(set) var framesDrawn = 0
    /// The size, in pixels, of the drawable the last frame was drawn into.
    var drawnPixels: (width: Int, height: Int) { (colorTarget?.width ?? 0, colorTarget?.height ?? 0) }
    private let ready = Ready()
    /// One queue per view: a request that waits for one layer does not hold up another view's.
    private let drawableQueue = DispatchQueue(label: "lab.scene.drawable", qos: .userInteractive)
    private var colorTarget: MTLTexture?, depthTarget: MTLTexture?
    /// Consecutive requests the layer answered with nothing (its one-second timeout): the scene is blank meanwhile.
    private(set) var drawableTimeouts = 0

    /// The view is not being drawn (hidden, out of its window, no size): a drawable kept for it would be one
    /// of the layer's three held for nothing (review 08, finding 10).
    func releaseDrawable() { ready.discard() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { ready.discard() }
    }

    override func viewDidHide() {
        super.viewDidHide()
        ready.discard()
    }
    /// The old way (the view's own drawable, asked for on the main thread), to compare against: `AIRCONTROL_SCENE_SYNC=1`.
    private let synchronousDrawable = ProcessInfo.processInfo.environment["AIRCONTROL_SCENE_SYNC"] == "1"

    /// Asks for the next drawable off the main thread, unless one is waiting or being asked for.
    private func prefetch() {
        guard let layer = layer as? CAMetalLayer, let generation = ready.begin() else { return }
        let ready = self.ready
        drawableQueue.async { [weak self] in
            // may wait here, up to the layer's own timeout; the drawable itself goes no further than the slot
            let (got, current): (Bool, Bool) = { let d = layer.nextDrawable(); return (d != nil, ready.put(d, generation)) }()
            // (an answer to a request that was given up meanwhile says nothing about the scene on screen: asked
            // again when the note is made, which is later still: review 10, finding 14)
            if current { DispatchQueue.main.async { if ready.current == generation { self?.noteDrawable(got: got) } } }
        }
    }

    /// What the layer answered. Nothing, several times running, is a scene that stays blank: said once, in the log.
    private func noteDrawable(got: Bool) {
        if got {
            if drawableTimeouts >= 3 { NSLog("AirControlLab: the scene has a drawable again") }
            drawableTimeouts = 0
        } else {
            drawableTimeouts += 1
            if drawableTimeouts == 3 { NSLog("AirControlLab: the display has given the scene no drawable for three requests") }
        }
    }

    /// The multisample colour and depth targets for a drawable of this size (made again when it changes).
    private func targets(width: Int, height: Int) -> (color: MTLTexture, depth: MTLTexture)? {
        if let c = colorTarget, let d = depthTarget, c.width == width, c.height == height, c.pixelFormat == colorPixelFormat,
           d.pixelFormat == depthStencilPixelFormat, c.sampleCount == sampleCount, d.sampleCount == sampleCount { return (c, d) }
        guard let device else { return nil }
        let cd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: colorPixelFormat, width: width, height: height, mipmapped: false)
        cd.textureType = .type2DMultisample; cd.sampleCount = sampleCount; cd.usage = .renderTarget; cd.storageMode = .private
        let dd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: depthStencilPixelFormat, width: width, height: height, mipmapped: false)
        dd.textureType = .type2DMultisample; dd.sampleCount = sampleCount; dd.usage = .renderTarget; dd.storageMode = .private
        guard let c = device.makeTexture(descriptor: cd), let d = device.makeTexture(descriptor: dd) else { return nil }
        colorTarget = c; depthTarget = d
        return (c, d)
    }

    /// The GPU time of one finished frame, on the main thread.
    private func noteGPU(_ ms: Double) {
        guard ms.isFinite, ms > 0 else { return }
        gpuMs += (ms - gpuMs) * (gpuMs == 0 ? 1 : 0.1)
        let interval = FrameClock.shared.interval * 1000
        if ms > Self.gpuHigh * interval { over += 1 } else { over = max(over - 1, 0) }
        if ms < Self.gpuLow * interval { under += 1 } else { under = 0 }
        if over >= Self.slowFrames, renderScale > Self.minRenderScale {
            renderScale = max(Self.minRenderScale, renderScale * 0.85)
            over = 0; under = 0; scaleChanges += 1
            dlog(String(format: "SCALE down to %.2f (GPU %.1f ms)", renderScale, ms))
        } else if under >= Self.fastFrames, renderScale < 1 {
            // a step up costs about a third more pixels: only with that much room
            renderScale = min(1, renderScale / 0.9)
            over = 0; under = 0; scaleChanges += 1
            dlog(String(format: "SCALE up to %.2f (GPU %.1f ms)", renderScale, ms))
        }
    }

    /// Nil on a machine without a Metal device (or one that will not give a command queue): the caller shows
    /// a line of text instead of a scene.
    init?(scene: SCNScene, camera: SCNNode) {
        guard let device = MTLCreateSystemDefaultDevice(), let q = device.makeCommandQueue() else { return nil }
        renderer = SCNRenderer(device: device, options: nil)
        queue = q
        super.init(frame: .zero, device: device)
        renderer.scene = scene
        renderer.pointOfView = camera
        renderer.autoenablesDefaultLighting = false
        colorPixelFormat = .bgra8Unorm_srgb
        depthStencilPixelFormat = .depth32Float
        sampleCount = 4
        clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        isPaused = true                 // drawn by the frame clock, not by the view's own timer
        enableSetNeedsDisplay = false
        autoResizeDrawable = false      // the drawable's size is set in `draw` (see `renderScale`)
        delegate = self
        canvas = SceneCanvas(renderer: renderer)
        FrameClock.shared.register(self)
    }

    @available(*, unavailable) required init(coder: NSCoder) { fatalError("not used") }

    func set(scene: SCNScene, camera: SCNNode) {
        if renderer.scene !== scene { renderer.scene = scene }
        if renderer.pointOfView !== camera { renderer.pointOfView = camera }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    /// AppKit asking the view to draw (it is never asked to by this app): the same frame, by the same rule.
    func draw(in view: MTKView) {
        guard window != nil, !isHiddenOrHasHiddenAncestor else { ready.discard(); return }
        drawFrame(fire: nil)
    }
    /// The fire of the display whose frame was last handed to the GPU, and when.
    private var submittedFire = -1, submittedAt = 0.0
    /// Frames asked for, by either entry, that passed the rule below (handed to the GPU or not).
    private(set) var framesAttempted = 0
    /// Drawables found waiting that were not this view's layer's (given back, not drawn into).
    private(set) var foreignDrawables = 0

    /// One frame, for one fire of the display: THE way in for both callers (review 10, finding 14: the frame
    /// clock and AppKit each had their own, and what one had done was not what the other asked about).
    /// `fire`: the frame clock's fire this is for; nil when AppKit asks. A fire whose frame is with the GPU is
    /// not drawn again, whoever asks; a fire whose frame could NOT be drawn (no drawable ready, the GPU busy,
    /// no size) is not used up by the attempt. While the clock is not firing its number stands still and says
    /// nothing: AppKit is then given a frame per refresh at most. Returns whether a frame went to the GPU.
    @discardableResult
    func drawFrame(fire: Int? = nil) -> Bool {
        let clock = FrameClock.shared
        let f = fire ?? clock.fires
        if fire != nil || clock.isRunning { guard f != submittedFire else { return false } }
        else { guard hostNow() - submittedAt >= 1.0 / 120 else { return false } }
        framesAttempted += 1
        guard render() else { return false }
        submittedFire = f; submittedAt = hostNow()
        framesDrawn += 1
        return true
    }

    /// Draws the scene into the drawable that is waiting, if everything a frame needs is there. False: nothing
    /// was handed to the GPU.
    private func render() -> Bool {
        canvas.bounds = bounds
        // A view with no size is not being drawn, whatever the GPU is doing: it gives back what waits before
        // anything else is asked. (This used to come after the GPU's admission below: with two frames still in
        // flight the drawable asked for the frame before was kept by a view that had no size. Seen once in
        // eight runs of `sceneView.aViewWithoutSizeKeepsNothing`, with another process loading the GPU.)
        guard bounds.width > 1, bounds.height > 1 else { ready.discard(); return false }
        guard inFlight.withLock({ $0 }) < Self.maxInFlight else {
            skippedDraws += 1
            dlog("DRAW skipped (fire \(FrameClock.shared.fires)): the GPU still has \(Self.maxInFlight) frames")
            return false
        }
        let t0 = hostNow()
        // the drawable: the view's size in the display's pixels, times the fraction the GPU can keep up with
        let wanted = CGSize(width: max((bounds.width * scale * renderScale).rounded(), 1), height: max((bounds.height * scale * renderScale).rounded(), 1))
        if drawableSize != wanted { drawableSize = wanted }
        // The layer is told directly as well: the view passes its `drawableSize` on to the layer when the view
        // itself draws, and this view never does (the frame clock calls `drawFrame`). Without this a resized
        // view, or a changed `renderScale`, kept getting drawables of the old size (found by
        // `sceneView.aChangeOfShapeIsMappedPerAxis`).
        if let layer = layer as? CAMetalLayer, layer.drawableSize != wanted { layer.drawableSize = wanted }
        guard drawableSize.width > 1, drawableSize.height > 1, bounds.width > 1, bounds.height > 1 else { ready.discard(); return false }
        let drawable: CAMetalDrawable, pass: MTLRenderPassDescriptor
        if synchronousDrawable {
            guard let p = currentRenderPassDescriptor, let d = currentDrawable else { return false }
            drawable = d; pass = p
        } else {
            // the one asked for a frame ago; none ready: this frame is not drawn, and nothing waits for it
            guard let d = ready.take() else {
                framesWithoutDrawable += 1
                prefetch()
                dlog("DRAW skipped (fire \(FrameClock.shared.fires)): no drawable ready")
                return false
            }
            // It must be this view's own layer's (a layer replaced by one of the same size would otherwise be
            // handed a frame for the old one: nothing tells the two apart but being the same object).
            guard d.layer === layer else {
                foreignDrawables += 1
                ready.discard(); prefetch()
                return false
            }
            // It has the size the layer had when it was asked for, which after a resize (or a change of
            // `renderScale`) is the size of a frame ago: the scene is drawn at the drawable's own size, and
            // the layer stretches that one frame.
            guard let t = targets(width: d.texture.width, height: d.texture.height) else { prefetch(); return false }
            let p = MTLRenderPassDescriptor()
            p.colorAttachments[0].texture = t.color
            p.colorAttachments[0].resolveTexture = d.texture
            p.colorAttachments[0].loadAction = .clear
            p.colorAttachments[0].storeAction = .multisampleResolve
            p.colorAttachments[0].clearColor = clearColor
            p.depthAttachment.texture = t.depth
            p.depthAttachment.loadAction = .clear
            p.depthAttachment.storeAction = .dontCare
            p.depthAttachment.clearDepth = 1
            drawable = d; pass = p
        }
        let pixels = CGSize(width: drawable.texture.width, height: drawable.texture.height)
        // the canvas works in points; the renderer in the drawable's pixels
        canvas.scale = CGSize(width: bounds.width > 0 ? pixels.width / bounds.width : scale,
                              height: bounds.height > 0 ? pixels.height / bounds.height : scale)
        guard let commands = queue.makeCommandBuffer() else { return false }
        let t1 = hostNow()
        head.apply(renderer: renderer, view: self, drawableSize: pixels,
                   presentation: FrameClock.shared.nextPresentation(after: hostNow()) + HeadCoupling.displayLatency)
        renderer.render(atTime: FrameClock.shared.sceneTime, viewport: CGRect(origin: .zero, size: pixels),
                        commandBuffer: commands, passDescriptor: pass)
        // where a slow frame went: waiting for a drawable, SceneKit's own work on this thread, or the GPU
        let t2 = hostNow()
        let fire = FrameClock.shared.fires
        if debugReplay, t2 - t0 > 0.005 { dlog(String(format: "DRAW fire %d: drawable %.1f ms, scene %.1f ms", fire, (t1 - t0) * 1000, (t2 - t1) * 1000)) }
        inFlight.withLock { $0 += 1 }
        let pending = inFlight
        commands.addCompletedHandler { [weak self] b in
            pending.withLock { $0 -= 1 }
            let gpu = (b.gpuEndTime - b.gpuStartTime) * 1000
            if debugReplay, gpu > 6 { dlog(String(format: "GPU fire %d: %.1f ms", fire, gpu)) }
            DispatchQueue.main.async { self?.noteGPU(gpu) }
        }
        commands.present(drawable)
        commands.commit()
        // the next frame's drawable, asked for now and elsewhere
        if !synchronousDrawable { prefetch() }
        return true
    }
}

extension SceneHostView {
    /// The life of the drawable asked for ahead of time (review 08, finding 10), on views that are in no
    /// window: the layer still gives drawables, nothing is shown. What it covers: a frame with none ready is
    /// not drawn and waits for nothing; a view told it is not being drawn gives back what waits AND what a
    /// request under way brings; it draws again afterwards; a second view is not held up by the first; after
    /// a change of shape the one frame drawn into the old drawable maps points with a scale per axis and the
    /// next one is square again; the targets follow the drawable. What it does not cover: a real window being
    /// covered, minimised or moved between displays, and what the display does then.
    static func selfCheck() -> [String: Any] {
        var out: [String: Any] = [:]
        var failures: [String] = []
        func check(_ name: String, _ pass: Bool, _ seen: Any) {
            out[name] = ["pass": pass, "seen": "\(seen)"]
            if !pass { failures.append(name) }
        }
        func make() -> SceneHostView? {
            let scene = SCNScene(), camera = SCNNode()
            camera.camera = SCNCamera()
            scene.rootNode.addChildNode(camera)
            guard let v = SceneHostView(scene: scene, camera: camera) else { return nil }
            v.frame = CGRect(x: 0, y: 0, width: 320, height: 200)
            return v
        }
        guard let a = make(), let b = make() else { return ["pass": false, "note": "no Metal device"] }
        // (each call below stands for a fire of the display: the frame clock gives every one its own number)
        var fire = 1_000_000
        func nextFire() -> Int { fire += 1; return fire }
        /// Waits (off the frame path: this is the check, not the app) until the view's request has answered.
        /// (And until the GPU has finished the frames this view gave it: with the GPU loaded by something else a
        /// frame the check expects drawn would be refused as one too many in flight, which is not what is tested.)
        func settle(_ v: SceneHostView, wantWaiting: Bool? = nil) -> (waiting: Bool, asking: Bool) {
            let t0 = hostNow()
            while hostNow() - t0 < 1.5 {
                let s = v.ready.state
                if !s.asking, wantWaiting.map({ $0 == s.waiting }) ?? true, v.inFlight.withLock({ $0 }) == 0 { return s }
                usleep(2000)
            }
            return v.ready.state
        }
        // 1. the first frame has no drawable: not drawn, counted, and one is asked for
        let t0 = hostNow()
        a.drawFrame(fire: nextFire())
        let firstMs = (hostNow() - t0) * 1000
        check("frameWithoutADrawableIsNotDrawnAndDoesNotWait", a.framesDrawn == 0 && a.framesWithoutDrawable == 1 && firstMs < 50,
              "drawn \(a.framesDrawn) without \(a.framesWithoutDrawable) took \(String(format: "%.1f", firstMs)) ms")
        // 2. once it has answered, the next frame is drawn
        let ready1 = settle(a, wantWaiting: true)
        a.drawFrame(fire: nextFire())
        check("nextFrameIsDrawn", ready1.waiting && a.framesDrawn == 1, "waiting \(ready1.waiting) drawn \(a.framesDrawn)")
        // 3. told it is not being drawn while a request is under way (the draw above asked for the next one):
        //    what waits is given back and what the request brings is dropped
        a.releaseDrawable()
        let afterRelease = settle(a)
        usleep(30_000)
        let later = a.ready.state
        check("releaseGivesBackWhatWaitsAndWhatIsOnItsWay", !afterRelease.waiting && !later.waiting && !later.asking, "after \(afterRelease) later \(later)")
        // 4. and it draws again afterwards (one frame without, then with)
        let without = a.framesWithoutDrawable
        a.drawFrame(fire: nextFire())
        let ready2 = settle(a, wantWaiting: true)
        a.drawFrame(fire: nextFire())
        check("drawsAgainAfterARelease", a.framesWithoutDrawable == without + 1 && ready2.waiting && a.framesDrawn == 2,
              "without \(a.framesWithoutDrawable - without) waiting \(ready2.waiting) drawn \(a.framesDrawn)")
        // 5. a second view, while the first one's layer has given out everything it has (its drawables are
        //    held here, unpresented): the second still gets its own and draws
        var hoard: [CAMetalDrawable] = []
        if let layer = a.layer as? CAMetalLayer {
            layer.allowsNextDrawableTimeout = true
            _ = settle(a)
            a.releaseDrawable()
            for _ in 0..<3 { if let d = layer.nextDrawable() { hoard.append(d) } }
        }
        a.drawFrame(fire: nextFire())                                   // asks; its layer has nothing to give for up to a second
        let stuck = a.ready.state
        let tb = hostNow()
        b.drawFrame(fire: nextFire())
        let readyB = settle(b, wantWaiting: true)
        let waitedB = hostNow() - tb
        let stillStuck = a.ready.state.asking
        b.drawFrame(fire: nextFire())
        // (the first view's request waits up to a second for its layer; on one shared queue the second view's
        // would have waited behind it)
        check("aSecondViewIsNotHeldUpByTheFirst", stuck.asking && stillStuck && readyB.waiting && waitedB < 0.4 && b.framesDrawn == 1,
              "first asking \(stuck.asking), still \(stillStuck), hoarded \(hoard.count) | second waiting \(readyB.waiting) after \(String(format: "%.0f", waitedB * 1000)) ms, drawn \(b.framesDrawn)")
        hoard.removeAll()
        a.releaseDrawable()
        _ = settle(a)
        // 6. a change of shape: the frame drawn into the drawable asked for before it has a scale per axis,
        //    its targets are that drawable's size; the frame after is square again and the targets follow
        b.frame = CGRect(x: 0, y: 0, width: 200, height: 320)
        _ = settle(b, wantWaiting: true)
        b.drawFrame(fire: nextFire())
        let stretched = b.canvas.scale, t1 = (b.colorTarget?.width ?? 0, b.colorTarget?.height ?? 0)
        _ = settle(b, wantWaiting: true)
        b.drawFrame(fire: nextFire())
        let square = b.canvas.scale, t2 = (b.colorTarget?.width ?? 0, b.colorTarget?.height ?? 0)
        // (the exact pixels, too: review 10, section B. "Square again" alone is also true of a view that draws one
        // pixel per point throughout, which is the fault this check was written after)
        let want = (Int((200 * b.scale * b.renderScale).rounded()), Int((320 * b.scale * b.renderScale).rounded()))
        check("aChangeOfShapeIsMappedPerAxis",
              abs(stretched.width - stretched.height) > 0.2 && abs(square.width - square.height) < 0.01 && t1.0 > t1.1 && t2.0 < t2.1 && b.framesDrawn == 3
                  && t2 == want && t1 == (want.1, want.0) && abs(square.width - b.scale * b.renderScale) < 0.01,
              "old drawable: scale \(stretched) targets \(t1) | next: scale \(square) targets \(t2), wanted \(want) at \(b.scale) x \(b.renderScale) | drawn \(b.framesDrawn)")
        // 7. no size: nothing is asked for, nothing kept
        b.frame = .zero
        b.drawFrame(fire: nextFire())
        let empty = settle(b)
        check("aViewWithoutSizeKeepsNothing", !empty.waiting && !empty.asking && b.framesDrawn == 3, "\(empty) drawn \(b.framesDrawn)")
        // 8. Review 10, finding 14: one frame per fire, whoever asks, and an attempt that could not draw does
        //    not use the fire up. A fire is drawn; asked again for the same fire (the clock after AppKit, or
        //    the other way round), nothing more is. The next fire finds no drawable ready and draws nothing;
        //    asked again for that same fire once one is there, it draws. AppKit asking a view that is in no
        //    window gives back what waits and draws nothing. And a drawable that is another layer's is not
        //    drawn into.
        b.frame = CGRect(x: 0, y: 0, width: 320, height: 200)
        _ = b.drawFrame(fire: nextFire())
        _ = settle(b, wantWaiting: true)
        let k = nextFire(), before = b.framesDrawn
        let once = b.drawFrame(fire: k), twice = b.drawFrame(fire: k)
        b.releaseDrawable(); _ = settle(b)
        let k2 = nextFire()
        let noDrawable = b.drawFrame(fire: k2)
        _ = settle(b, wantWaiting: true)
        let retried = b.drawFrame(fire: k2), again = b.drawFrame(fire: k2)
        _ = settle(b, wantWaiting: true)
        let drawnSoFar = b.framesDrawn
        b.draw(in: b)
        let appKitOffScreen = b.framesDrawn == drawnSoFar && !b.ready.state.waiting
        _ = settle(b)
        var foreign = false
        if let other = a.layer as? CAMetalLayer, let g = b.ready.begin() {
            b.ready.put(other.nextDrawable(), g)
            let had = b.ready.state.waiting, n = b.framesDrawn
            foreign = had && !b.drawFrame(fire: nextFire()) && b.framesDrawn == n && b.foreignDrawables == 1
        }
        check("oneFramePerFireWhoeverAsks",
              once && !twice && !noDrawable && retried && !again && b.framesDrawn == before + 2 && appKitOffScreen && foreign,
              "a fire: \(once) then \(twice) | no drawable: \(noDrawable), then \(retried), then \(again) | drawn \(b.framesDrawn - before)"
                  + " | AppKit, off screen: \(appKitOffScreen) | another layer's drawable refused: \(foreign)")
        a.releaseDrawable(); b.releaseDrawable()
        out["failures"] = failures
        out["pass"] = failures.isEmpty
        return out
    }
}
