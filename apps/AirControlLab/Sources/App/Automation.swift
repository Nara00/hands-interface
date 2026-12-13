import AppKit
import ScreenCaptureKit
import SceneKit

/// `--snapshot <png> --after <s> [--stats <json>] [--quit]`: writes a PNG of the app's own window.
/// ScreenCaptureKit's current-process content (macOS 14.4+) needs no screen-recording permission for our own
/// windows and captures everything (video layer, SceneKit, Canvas). Fallback: AppKit's view caching, with
/// SceneKit views composited from `SCNView.snapshot()`.
/// Main-thread hops use GCD, not Swift concurrency (see README, "Known issues").
@MainActor enum Automation {
    private static var scheduled = false

    static func schedule(model: AppModel) {
        let o = LaunchOptions.current
        guard let out = o.snapshot, !scheduled else { return }
        scheduled = true
        log("snapshot: scheduled in \(o.after) s")
        // An occluded window gets no display updates (TimelineView pauses): keep ours in front while automating.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            for w in NSApp.windows where w.isVisible && w.frame.width > 400 {
                w.level = .floating
                w.orderFrontRegardless()
            }
        }
        // `AIRCONTROL_COVER_AT=<seconds>[,<seconds>]`: the app is hidden at the first time and shown again at
        // the second (as when the person works in another app), and the clock's counts at both moments go to
        // the log: with the hand on the Mac the model must go on being stepped while nothing is shown.
        let cover = (ProcessInfo.processInfo.environment["AIRCONTROL_COVER_AT"] ?? "").split(separator: ",").compactMap { Double($0) }
        if let hideAt = cover.first {
            func note(_ what: String) {
                let c = FrameClock.shared
                log("cover: \(what) at \(String(format: "%.2f", hostNow())) s: view fires \(c.fires), covered fires \(c.coveredFires), model ticks \(model.ticks)")
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + hideAt) { note("hiding"); NSApp.hide(nil) }
            if cover.count > 1 {
                DispatchQueue.main.asyncAfter(deadline: .now() + cover[1]) { note("showing"); NSApp.unhide(nil); NSApp.activate(ignoringOtherApps: true) }
                DispatchQueue.main.asyncAfter(deadline: .now() + cover[1] + 1) { note("shown for a second") }
            }
        }
        for step in o.then {
            DispatchQueue.main.asyncAfter(deadline: .now() + max(step.at, 0)) {
                // (with the host time the debug log's lines start with, to find the late fires that follow)
                log(String(format: "screen: %@ at %.3f", step.screen.rawValue, hostNow())); model.screen = step.screen
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + max(o.after, 0)) {
            capture(model: model, out: out, options: o)
        }
    }

    private static func capture(model: AppModel, out: URL, options o: LaunchOptions) {
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil && $0.frame.width > 400 }) else {
            log("snapshot: no window")
            if o.quit { NSApp.terminate(nil) }
            return
        }
        captureSCK(window) { image in
            var method = "screencapturekit"
            var image = image
            if image == nil { method = "cacheDisplay"; image = captureAppKit(window) }
            if let image, let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) {
                try? FileManager.default.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
                do { try data.write(to: out); log("snapshot: wrote \(out.path) (\(image.width)x\(image.height), \(method))") } catch { log("snapshot: \(error)") }
            } else {
                log("snapshot: capture failed")
            }
            if let statsURL = o.stats {
                let enc = JSONEncoder()
                enc.outputFormatting = [.prettyPrinted, .sortedKeys]
                // the frame clock since launch: how many refreshes it fired on, how many came more than half a
                // refresh late (a dropped frame), the longest wait after the first second
                // sceneGpuMs / sceneRenderScale: the visible SceneKit view's GPU time per frame (smoothed) and the
                // fraction of the display's resolution it has settled on (absent on screens without one)
                struct Frames: Encodable { var fires: Int; var late: Int; var worstMs: Double; var refreshMs: Double
                                           var sceneGpuMs: Double?; var sceneRenderScale: Double?; var sceneScaleChanges: Int?
                                           /// frames the SceneKit view did not draw because the GPU still had two (it never waits)
                                           var sceneSkippedDraws: Int?
                                           /// frames it did not draw because no drawable was ready (asked for off the main thread)
                                           var sceneFramesWithoutDrawable: Int?
                                           /// the pixels the scene was last drawn at, and the view's size in points
                                           var sceneDrawnPixels: String?
                                           var sceneViewPoints: String? }
                struct Out: Encodable { var source: String; var screen: String; var status: String; var stats: SourceStats; var pointers: Int; var frames: Frames
                                        /// the Feel panel's switches this run was made with (they are not the engine's defaults)
                                        var feel: [String: Bool] }
                let clock = FrameClock.shared
                let payload = Out(source: model.sourceKind.rawValue, screen: model.screen.rawValue, status: model.source.status, stats: model.stats,
                                  pointers: model.input.pointers.count,
                                  frames: Frames(fires: clock.fires, late: clock.longIntervals, worstMs: (clock.worstInterval * 10000).rounded() / 10,
                                                 refreshMs: (clock.interval * 10000).rounded() / 10,
                                                 sceneGpuMs: clock.visibleScene.map { ($0.gpuMs * 100).rounded() / 100 },
                                                 sceneRenderScale: clock.visibleScene.map { (Double($0.renderScale) * 100).rounded() / 100 },
                                                 sceneScaleChanges: clock.visibleScene?.scaleChanges,
                                                 sceneSkippedDraws: clock.visibleScene?.skippedDraws,
                                                 sceneFramesWithoutDrawable: clock.visibleScene?.framesWithoutDrawable,
                                                 sceneDrawnPixels: clock.visibleScene.map { "\($0.drawnPixels.width)x\($0.drawnPixels.height)" },
                                                 sceneViewPoints: clock.visibleScene.map { "\(Int($0.bounds.width))x\(Int($0.bounds.height))" }),
                                  feel: model.feel)
                try? enc.encode(payload).write(to: statsURL)
                log("stats: wrote \(statsURL.path)")
            }
            if o.quit { NSApp.terminate(nil) }
        }
    }

    static func log(_ s: String) { FileHandle.standardError.write((s + "\n").data(using: .utf8)!) }

    /// Completion on the main queue; nil after 5 s or on any error.
    private static func captureSCK(_ window: NSWindow, done: @escaping (CGImage?) -> Void) {
        guard #available(macOS 14.4, *) else { done(nil); return }
        var finished = false
        func finish(_ img: CGImage?) { DispatchQueue.main.async { if !finished { finished = true; done(img) } } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { if !finished { log("snapshot: ScreenCaptureKit timed out"); finished = true; done(nil) } }
        let windowID = CGWindowID(window.windowNumber)
        let scale = window.backingScaleFactor
        SCShareableContent.getCurrentProcessShareableContent { content, error in
            guard let content, let w = content.windows.first(where: { $0.windowID == windowID }) else {
                log("snapshot: window not in current-process content (\(error?.localizedDescription ?? "not listed"))")
                finish(nil); return
            }
            let filter = SCContentFilter(desktopIndependentWindow: w)
            let cfg = SCStreamConfiguration()
            cfg.width = Int(w.frame.width * scale)
            cfg.height = Int(w.frame.height * scale)
            cfg.showsCursor = false
            SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg) { img, error in
                if let error { log("snapshot: ScreenCaptureKit failed: \(error.localizedDescription)") }
                finish(img)
            }
        }
    }

    private static func captureAppKit(_ window: NSWindow) -> CGImage? {
        guard let view = window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let base = rep.cgImage else { return nil }
        // SceneKit content is not part of the cached display: draw each SCNView's own snapshot on top
        let w = base.width, h = base.height
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return base }
        ctx.draw(base, in: CGRect(x: 0, y: 0, width: w, height: h))
        let sx = CGFloat(w) / view.bounds.width, sy = CGFloat(h) / view.bounds.height
        func walk(_ v: NSView) {
            if let s = v as? SCNView, let img = s.snapshot().cgImage(forProposedRect: nil, context: nil, hints: nil) {
                let r = s.convert(s.bounds, to: view)
                ctx.draw(img, in: CGRect(x: r.minX * sx, y: r.minY * sy, width: r.width * sx, height: r.height * sy))
            }
            v.subviews.forEach(walk)
        }
        walk(view)
        return ctx.makeImage()
    }
}
