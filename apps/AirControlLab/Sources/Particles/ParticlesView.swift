import AppKit
import QuartzCore
import SwiftUI
import simd

struct ParticlesView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        DemoContainer {
            ZStack {
                Color.black
                if model.particles.usesMetal {
                    ParticlesMetalView(demo: model.particles)
                } else {
                    ParticlesFallbackView(demo: model.particles)
                }
                HintLine(hint: model.particles.hint)
            }
        } chrome: {
            DemoHeader(screen: .particles) {
                Button { model.particles.perform(ParticlesDemo.paletteItem) } label: { Label("Colour", systemImage: "paintpalette") }
                Button { model.particles.reset() } label: { Label("Reset", systemImage: "arrow.counterclockwise") }
            }
        }
    }
}

/// One quiet line at the bottom while no hand is in view.
private struct HintLine: View {
    let hint: ParticlesHint
    var body: some View {
        VStack {
            Spacer()
            Text("Move your hand through the light  ·  pinch to gather  ·  let go to burst")
                .font(.system(size: 14, weight: .medium, design: .rounded))
                .foregroundStyle(.white.opacity(0.42))
                .padding(.bottom, 34)
        }
        .opacity(hint.visible ? 1 : 0)
        .animation(.easeInOut(duration: 0.6), value: hint.visible)
        .allowsHitTesting(false)
    }
}

/// A layer-hosting view whose CAMetalLayer the demo draws into from `step` (no display link of its own).
final class ParticlesLayerView: NSView {
    let metalLayer = CAMetalLayer()
    override init(frame: NSRect) {
        super.init(frame: frame)
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.framebufferOnly = true
        metalLayer.isOpaque = true
        metalLayer.maximumDrawableCount = 3
        metalLayer.displaySyncEnabled = true
        metalLayer.allowsNextDrawableTimeout = true
        metalLayer.backgroundColor = NSColor.black.cgColor
        layer = metalLayer
        wantsLayer = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        resize()
    }
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        resize()
    }
    private func resize() {
        let s = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        CATransaction.begin(); CATransaction.setDisableActions(true)
        metalLayer.contentsScale = s
        metalLayer.drawableSize = CGSize(width: max(bounds.width * s, 1), height: max(bounds.height * s, 1))
        CATransaction.commit()
    }
}

struct ParticlesMetalView: NSViewRepresentable {
    let demo: ParticlesDemo
    func makeNSView(context: Context) -> ParticlesLayerView {
        let v = ParticlesLayerView(frame: .zero)
        demo.attach(v.metalLayer)
        return v
    }
    func updateNSView(_ v: ParticlesLayerView, context: Context) { demo.attach(v.metalLayer) }
    static func dismantleNSView(_ v: ParticlesLayerView, coordinator: ()) {
        DispatchQueue.main.async { }
        // the demo holds the layer weakly; nothing else to release
    }
}

/// Without Metal: the CPU field drawn as dots, coloured by speed.
private struct ParticlesFallbackView: View {
    let demo: ParticlesDemo
    var body: some View {
        TimelineView(.animation) { tl in
            Canvas { ctx, _ in
                _ = tl.date
                guard let cpu = demo.cpu else { return }
                var g = ctx
                g.blendMode = .plusLighter
                let stops = ParticlesDemo.palettes[demo.paletteIndex].stops
                var buckets = [Path](repeating: Path(), count: 5)
                for q in cpu.ps {
                    let e = min(simd_length(q.vel) / 900 + q.heat * 0.5, 0.999)
                    buckets[Int(e * 5)].addEllipse(in: CGRect(x: CGFloat(q.pos.x) - 1.5, y: CGFloat(q.pos.y) - 1.5, width: 3, height: 3))
                }
                for (i, path) in buckets.enumerated() {
                    let s = stops[min(i, stops.count - 1)]
                    g.fill(path, with: .color(Color(red: Double(s.x), green: Double(s.y), blue: Double(s.z)).opacity(0.5 + 0.1 * Double(i))))
                }
            }
        }
    }
}
