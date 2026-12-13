import ACWire
import AVFoundation
import SceneKit
import SwiftUI

/// Wraps a demo: publishes the canvas size, feeds the mouse fallback, and draws the always-visible hand
/// overlay (pointers on the canvas + a small "what the sensor sees" inset).
struct DemoContainer<Content: View, Chrome: View>: View {
    @Environment(AppModel.self) private var model
    var showPointers = true
    @ViewBuilder var content: Content
    /// Buttons and labels above the mouse catcher (so they stay clickable with the mouse fallback on).
    @ViewBuilder var chrome: Chrome

    var body: some View {
        GeometryReader { geo in
            ZStack {
                content
                TimelineView(.animation) { tl in
                    Canvas { ctx, size in
                        model.canvasSize = size
                        if showPointers {
                            let t = tl.date.timeIntervalSinceReferenceDate
                            for p in model.input.pointers { HandDrawing.pointer(ctx, p, size: size, time: t) }
                        }
                    }
                }
                .allowsHitTesting(false)
                MouseCatcher()
                chrome
                VStack {
                    Spacer()
                    HStack(alignment: .bottom) {
                        Spacer()
                        SensorInset().frame(width: 232, height: 150)
                    }
                }
                .padding(16)
                .allowsHitTesting(false)
                // The desktop panel takes over when another app covers the window.
                if !model.handMenuOnDesktop {
                    HandMenuOverlay(menu: model.handMenu).allowsHitTesting(false)
                }
            }
            .onAppear { model.canvasSize = geo.size }
            .onChange(of: geo.size) { _, s in model.canvasSize = s }
        }
    }
}

extension DemoContainer where Chrome == EmptyView {
    init(showPointers: Bool = true, @ViewBuilder content: () -> Content) {
        self.showPointers = showPointers
        self.content = content()
        self.chrome = EmptyView()
    }
}

/// Mouse fallback input: only active when the toggle is on.
struct MouseCatcher: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        GeometryReader { geo in
            Color.clear
                .contentShape(Rectangle())
                .onContinuousHover(coordinateSpace: .local) { phase in
                    switch phase {
                    case .active(let p): model.mouse.pos = norm(p, geo.size)
                    case .ended: if !model.mouse.down { model.mouse.pos = nil }
                    }
                }
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .local)
                        .onChanged { v in
                            model.mouse.pos = norm(v.location, geo.size)
                            model.mouse.option = NSEvent.modifierFlags.contains(.option)
                            if !model.mouse.down { model.mouse.down = true; model.mouse.downCount += 1 }
                        }
                        .onEnded { v in
                            model.mouse.pos = norm(v.location, geo.size)
                            model.mouse.down = false
                            model.mouse.upCount += 1
                        }
                )
                .allowsHitTesting(model.mouseEnabled)
        }
    }

    private func norm(_ p: CGPoint, _ s: CGSize) -> CGPoint { CGPoint(x: p.x / max(s.width, 1), y: p.y / max(s.height, 1)) }
}

/// The hands as the sensor sees them, oriented like the screen (mapping without margins), with the active
/// area drawn as a frame: shows what the system sees in every demo.
struct SensorInset: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        TimelineView(.animation) { tl in
            Canvas { ctx, size in
                _ = tl.date  // redraw every frame: the canvas reads per-frame model state
                let rect = CGRect(origin: .zero, size: size).insetBy(dx: 1, dy: 1)
                let m = model.mapping
                // active area
                let a = CGRect(x: rect.minX + rect.width * m.areaX0, y: rect.minY + rect.height * m.areaY0,
                               width: rect.width * (m.areaX1 - m.areaX0), height: rect.height * (m.areaY1 - m.areaY0))
                ctx.stroke(Path(roundedRect: a, cornerRadius: 6), with: .color(.white.opacity(0.18)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                let hands = model.snapshot?.frame?.hands ?? []
                let fresh = hostNow() - (model.snapshot?.lastPacketHostTime ?? 0) < 0.5
                if !fresh || hands.isEmpty {
                    ctx.draw(Text(model.sourceKind == .replay && model.replay.packetCount == 0 ? "loading…" : "no hands")
                        .font(.system(size: 11, weight: .medium, design: .rounded)).foregroundColor(.white.opacity(0.4)),
                             at: CGPoint(x: size.width / 2, y: size.height / 2))
                }
                for h in fresh ? hands : [] {
                    HandDrawing.skeleton(ctx, hand: h.hand, color: Theme.hand(right: h.isRight), scale: 0.5, pinching: h.isPinching) { p in
                        let o = m.orient(p)
                        return CGPoint(x: rect.minX + o.x * rect.width, y: rect.minY + o.y * rect.height)
                    }
                }
            }
        }
        .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(alignment: .topLeading) {
            Text("SENSOR").font(.system(size: 9, weight: .bold, design: .rounded)).tracking(1.5)
                .foregroundStyle(.white.opacity(0.45)).padding(8)
        }
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.stroke))
    }
}

// MARK: - AppKit-backed views

final class PlayerNSView: NSView {
    let playerLayer = AVPlayerLayer()
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer = CALayer()
        layer?.backgroundColor = NSColor.black.cgColor
        playerLayer.videoGravity = .resizeAspect
        layer?.addSublayer(playerLayer)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        CATransaction.commit()
    }
}

struct PlayerView: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> PlayerNSView { let v = PlayerNSView(); v.playerLayer.player = player; return v }
    func updateNSView(_ v: PlayerNSView, context: Context) { if v.playerLayer.player !== player { v.playerLayer.player = player } }
}

final class CameraPreviewNSView: NSView {
    let preview = AVCaptureVideoPreviewLayer()
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer = CALayer()
        layer?.backgroundColor = NSColor.black.cgColor
        preview.videoGravity = .resizeAspect
        layer?.addSublayer(preview)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        preview.frame = bounds
        if let c = preview.connection, c.isVideoMirroringSupported {
            c.automaticallyAdjustsVideoMirroring = false
            c.isVideoMirrored = true
        }
        CATransaction.commit()
    }
}

struct CameraPreviewView: NSViewRepresentable {
    let session: AVCaptureSession
    func makeNSView(context: Context) -> CameraPreviewNSView { let v = CameraPreviewNSView(); v.preview.session = session; return v }
    func updateNSView(_ v: CameraPreviewNSView, context: Context) { v.needsLayout = true }
}

/// A SceneKit scene on the app's frame clock (see `SceneHostView`). `onView` receives the `SceneCanvas` the
/// scene is drawn through: `bounds`, `projectPoint`, `unprojectPoint` and `hitTest` in points, as on an SCNView.
struct SceneKitView: NSViewRepresentable {
    let scene: SCNScene
    let camera: SCNNode
    /// "Screen as a window": the plane that stays put on screen when the head moves (see `HeadProjection`).
    var windowPlane = HeadProjection.Plane.through(.zero)
    var onView: ((SceneCanvas) -> Void)?

    func makeNSView(context: Context) -> NSView {
        guard let v = SceneHostView(scene: scene, camera: camera) else {
            let label = NSTextField(labelWithString: "This screen needs a Metal device, and this Mac reports none.")
            label.alignment = .center
            return label
        }
        v.head.plane = windowPlane
        onView?(v.canvas)
        return v
    }

    func updateNSView(_ view: NSView, context: Context) {
        guard let v = view as? SceneHostView else { return }
        v.set(scene: scene, camera: camera); v.head.plane = windowPlane
    }
}
