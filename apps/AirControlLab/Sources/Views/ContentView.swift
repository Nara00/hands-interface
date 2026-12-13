import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            Sidebar()
                .navigationSplitViewColumnWidth(min: 210, ideal: 230, max: 280)
        } detail: {
            VStack(spacing: 0) {
                ZStack {
                    // the map view waits here, loaded, until its screen takes it (`MapDemo.preload`)
                    if model.preparingDemos {
                        MapParking(demo: model.map)
                        ScreenWarmUp()
                    }
                    Theme.bg
                    // (no cross-fade: for its quarter second both screens were drawn, and it cost late frames: ledger A-5)
                    Self.view(for: model.screen)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .id(model.screen)
                }
                if model.screen != .surface { BottomBar() }
            }
            .background(Theme.bg)
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    Toggle(isOn: $model.mouseEnabled) { Label("Mouse fallback", systemImage: "cursorarrow.click.2") }
                        .help("Mouse = cursor, button = pinch, ⌥-drag = two hands")
                    Button { model.showPointerPanel.toggle() } label: {
                        Label("Mac pointer", systemImage: model.pointerControl ? "hand.point.up.left.fill" : "hand.point.up.left")
                    }
                    .help("Let a hand move the real Mac pointer")
                    .popover(isPresented: $model.showPointerPanel, arrowEdge: .bottom) { PointerPanel().padding(18).frame(width: 380).toggleStyle(RowSwitch()) }
                    Button { model.showFeelPanel.toggle() } label: { Label("Feel", systemImage: "waveform.path") }
                        .help("Switch the pointer and pinch behaviours on and off to compare them")
                        .popover(isPresented: $model.showFeelPanel, arrowEdge: .bottom) { FeelPanel().padding(18).frame(width: 380).toggleStyle(RowSwitch()) }
                    Button { model.showSettings.toggle() } label: { Label("Mapping", systemImage: "slider.horizontal.3") }
                        .help("Image → screen mapping")
                        .popover(isPresented: $model.showSettings, arrowEdge: .bottom) { MappingSettings().padding(18).frame(width: 380).toggleStyle(RowSwitch()) }
                }
            }
            .navigationTitle(model.screen.title)
        }
        .preferredColorScheme(.dark)
        .background(FrameClockHost().frame(width: 0, height: 0))
    }

    @ViewBuilder static func view(for screen: Screen) -> some View {
        switch screen {
        case .home: HomeView()
        case .live: LiveView()
        case .board: BoardView()
        case .object: ObjectView()
        case .physics: PhysicsView()
        case .targets: TargetsView()
        case .paint: PaintView()
        case .particles: ParticlesView()
        case .water: WaterView()
        case .instrument: InstrumentView()
        case .map: MapScreenView()
        case .reader: ReaderScreenView()
        case .controls: ControlsView()
        case .surface: SurfaceScreenView()
        }
    }
}

/// Every screen, built and drawn once at launch where nobody sees it (under the opaque cover, where the map
/// view waits), one after another for a tenth of a second each, and then nothing. A screen's first showing pays
/// for what the process loads once: SwiftUI's code and layouts for its views, its symbol images, text, layer
/// contents, the first frame of its Metal or SceneKit view. Before this, that was paid on the frame a hand
/// opened the screen (ledger A-5). It starts once the 3D scenes' own warm-up is done (`Stage.warmUp`), so their
/// views find SceneKit's shaders built, and skips the screen on show. Nothing is stepped: the demos do not move.
private struct ScreenWarmUp: View {
    @Environment(AppModel.self) private var model
    /// The screen being shown here, by its place in `Screen.allCases`; nil before the start.
    @State private var next: Int?

    var body: some View {
        ZStack {
            if let i = next, i < Screen.allCases.count, model.screen != .surface,
               Screen.allCases[i] != model.screen, Screen.allCases[i] != .surface {
                ContentView.view(for: Screen.allCases[i]).id(i)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: model.scenesWarmed, initial: true) { _, warmed in if warmed, next == nil { show(0) } }
    }

    private func show(_ i: Int) {
        next = i
        guard i < Screen.allCases.count else { dlog("WARM screens done"); return }
        dlog("WARM screen \(Screen.allCases[i].rawValue)\(Screen.allCases[i] == model.screen ? " (on show: skipped)" : "")")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { show(i + 1) }
    }
}

struct Sidebar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        List(selection: Binding(get: { model.screen }, set: { if let s = $0 { model.screen = s } })) {
            Section("Air Control Lab") {
                ForEach(Screen.allCases) { s in
                    Label(s.title, systemImage: s.symbol).tag(s)
                }
            }
            Section("Hands from") {
                ForEach(SourceKind.allCases) { k in
                    Button { model.selectSource(k) } label: {
                        HStack {
                            Label(k.title, systemImage: k.symbol)
                            Spacer()
                            if model.sourceKind == k { Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.pinch) }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            SourceStatusCard().padding(12)
        }
    }
}

struct SourceStatusCard: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
            let s = model.stats
            let live = s.packetsPerSecond > 1
            // (a phone that looks at the desk sends no hands in the air: it is the hub that knows of it)
            let desk = model.surface.status
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Circle().fill(live || desk.receiving ? Theme.pinch : Color.orange).frame(width: 8, height: 8)
                        .shadow(color: live || desk.receiving ? Theme.pinch : .orange, radius: 4)
                    Text(live ? String(format: "%.0f packets/s · %d hand%@", s.packetsPerSecond, s.hands, s.hands == 1 ? "" : "s")
                         : (desk.receiving ? "Desk · \(desk.packetsPerSecond) tracking frames/s" : "no packets"))
                        .font(.caption.monospacedDigit())
                }
                Text(model.source.status).font(.caption2).foregroundStyle(.secondary).lineLimit(3)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
        }
    }
}

/// Transport for the replay, and the status of the other sources.
struct BottomBar: View {
    @Environment(AppModel.self) private var model
    @State private var scrubbing: Double?

    var body: some View {
        HStack(spacing: 14) {
            switch model.sourceKind {
            case .replay: replayControls
            case .camera, .network:
                Image(systemName: model.sourceKind.symbol).foregroundStyle(.secondary)
                Text(model.source.status).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 52)
        .background(.bar)
    }

    @ViewBuilder private var replayControls: some View {
        let r = model.replay
        Button { r.togglePlay() } label: {
            Image(systemName: r.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 16, weight: .semibold)).frame(width: 28)
        }
        .buttonStyle(.borderless)
        .keyboardShortcut(.space, modifiers: [])
        Picker("Speed", selection: Binding(get: { r.rate }, set: { r.setRate($0) })) {
            Text("1×").tag(1.0); Text("0.5×").tag(0.5); Text("0.25×").tag(0.25)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(width: 150)
        TimelineView(.periodic(from: .now, by: 1.0 / 30)) { _ in
            let now = scrubbing ?? r.currentTime()
            HStack(spacing: 10) {
                Text(timeString(now)).font(.system(.callout, design: .monospaced)).frame(width: 64, alignment: .trailing)
                Slider(value: Binding(get: { scrubbing ?? r.currentTime() }, set: { v in scrubbing = v; r.seek(to: v) }),
                       in: 0...max(r.duration, 0.1)) { editing in if !editing { scrubbing = nil } }
                    .controlSize(.small)
                Text(timeString(r.duration)).font(.system(.callout, design: .monospaced)).foregroundStyle(.secondary)
            }
        }
        Menu {
            ForEach(RepoLocator.takes, id: \.self) { t in
                Button(t.lastPathComponent) { r.load(t) }
            }
            Divider()
            Button("Choose folder…") { chooseFolder() }
        } label: {
            Label(r.folder?.lastPathComponent ?? "Take", systemImage: "film")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    private func chooseFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.message = "Choose a take folder containing track.acrec (and optionally video.mp4)"
        if p.runModal() == .OK, let u = p.url { model.replay.load(u) }
    }

    private func timeString(_ t: Double) -> String {
        let t = max(0, t)
        return String(format: "%d:%05.2f", Int(t) / 60, t.truncatingRemainder(dividingBy: 60))
    }
}

struct MappingSettings: View {
    @Environment(AppModel.self) private var model

    private func areaSlider(_ name: String, _ v: Binding<Double>, _ range: ClosedRange<Double>) -> some View {
        HStack {
            Text(name).font(.caption).frame(width: 46, alignment: .leading)
            Slider(value: v, in: range)
            Text(String(format: "%.2f", v.wrappedValue)).font(.caption.monospacedDigit()).frame(width: 36)
        }
    }

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 12) {
            Text("Image → screen").font(.headline)
            Text("How the sensor image maps onto the demos, for the \(model.sourceKind.title) source. The picture in Live always shows the raw image.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Toggle("Flip horizontally", isOn: $model.mapping.flipX)
            Toggle("Flip vertically", isOn: $model.mapping.flipY)
            Toggle("Swap x and y", isOn: $model.mapping.swapXY)
            Text("Active area (fills the screen)").font(.subheadline.bold())
            VStack(alignment: .leading, spacing: 2) {
                areaSlider("Left", $model.mapping.areaX0, 0...0.45)
                areaSlider("Right", $model.mapping.areaX1, 0.55...1)
                areaSlider("Top", $model.mapping.areaY0, 0...0.45)
                areaSlider("Bottom", $model.mapping.areaY1, 0.55...1)
            }
            HStack {
                Button("Defaults") { model.resetMapping() }
                Spacer()
            }
        }
    }
}

/// A switch as a whole row to click, 46 points tall: the panels' switches are also used with the pointer a hand
/// moves, and a checkbox is too small a target for it (pointing in the air is about two thirds as precise as a mouse).
struct RowSwitch: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View { Row(configuration: configuration) }

    private struct Row: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            let on = configuration.isOn
            HStack(spacing: 12) {
                configuration.label.font(.system(size: 14, weight: .medium))
                Spacer(minLength: 8)
                Capsule().fill(on ? Theme.accent : Color.white.opacity(0.16))
                    .frame(width: 50, height: 30)
                    .overlay(alignment: on ? .trailing : .leading) { Circle().fill(.white).padding(3) }
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 46)
            .background(Color.white.opacity(on ? 0.10 : 0.05), in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
            .onTapGesture { configuration.isOn.toggle() }
            .opacity(isEnabled ? 1 : 0.4)
            .animation(.easeOut(duration: 0.12), value: on)
            .accessibilityAddTraits(.isButton)
        }
    }
}

/// Switches to compare behaviours with a live hand. Each one turns a single thing on or off.
struct FeelPanel: View {
    @Environment(AppModel.self) private var model

    private func row(_ title: String, _ note: String, _ on: Binding<Bool>) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Toggle(title, isOn: on)
            Text(note).font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 12) {
            Text("Feel").font(.headline)
            Text("Try each switch with your hand and say which way feels better. Changing one restarts hand tracking for a moment.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            row("Read the hand ahead", "On: the pointer is drawn where the hand will be when the frame is seen. Off: where it was when the camera saw it.", $model.leadEnabled)
            row("Steady at rest", "On: a still hand's tremble does not move the pointer. Off: the pointer follows every movement.", $model.steadyAtRest)
            row("New pointer filter", "On: the new filter (follows slow movement closely). Off: the previous smoothing.", $model.kalmanPointer)
            row("New pinch rule", "On: lets go as soon as the fingers open a little. Off: the first rule (lets go only when the hand is wide open).", $model.pinchRuleTwo)
            row("Height ignores tilt", "On: tilting or closing the hand does not read as moving up or down. Off: height from the palm's apparent size alone.", $model.tiltFreeHeight)
            row("Sounds", "Ticks, grabs, releases and impacts.", $model.soundsOn)
            HeadSwitch(head: model.head)
            AirPodsSection(hp: model.headphones)
        }
    }
}

/// AirPods head motion, measured and logged only (see `HeadphoneMotion`). Every control is a hand-sized target.
struct AirPodsSection: View {
    let hp: HeadphoneMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("AirPods (measurement)").font(.subheadline.weight(.semibold)).padding(.top, 4)
            Toggle("Measure AirPods head motion", isOn: Binding(get: { hp.isOn }, set: { if $0 { hp.start() } else { hp.stop() } }))
            if hp.isOn {
                Button { hp.mark() } label: {
                    Text("Mark: looking at the middle of the screen").font(.system(size: 14, weight: .medium))
                        .frame(maxWidth: .infinity, minHeight: 46)
                        .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if !hp.warning.isEmpty {
                Text(hp.warning).font(.caption2).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(Array(hp.lines.enumerated()), id: \.offset) { _, line in
                Text(line).font(.caption2.monospaced()).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Switches for the real-pointer mode. It acts on the whole desktop, so it is explicit about what it does.
struct PointerPanel: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 12) {
            Text("Hand on the Mac").font(.headline)
            Text("Your hand acts on the real desktop, in any app: a quick pinch clicks, a pinch that moves scrolls (and coasts), a pinch held still drags, a fist pulled sideways switches desktop. Works with the Mac camera and iPhone sources, never with Replay. Experimental.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Toggle("My hand acts on the Mac", isOn: $model.pointerControl)
                .disabled(model.sourceKind == .replay)
            Toggle("The hand moves the pointer", isOn: $model.handPoints)
                .disabled(!model.pointerControl)
                .help("Off: the mouse or trackpad keeps the pointer, and the hand scrolls and clicks where it is.")
            Toggle("A pinch that moves scrolls", isOn: $model.pointerScroll)
                .disabled(!model.pointerControl || !model.pinchRuleTwo)
            Toggle("Pinch clicks and drags", isOn: $model.pointerClicks)
                .disabled(!model.pointerControl || !model.pinchRuleTwo)
            Toggle("A fist pulls the desktop: next, previous, Mission Control", isOn: $model.pointerPulls)
                .disabled(!model.pointerControl)
            Toggle("Dictate into the text field I click in", isOn: $model.dictateOnClick)
                .disabled(!model.pointerControl || !model.pointerClicks)
                .help("After a click in a text field, say the text: it is written when you stop speaking. Recognised on this Mac.")
            Text("While the hand scrolls, clicks or pulls on the Mac, the demo on screen gets no hands (the palm-up menu still works). Scrolling and clicking need the new pinch rule (Feel). None of this has run on a real desktop yet: begin with scrolling only, the mouse keeping the pointer, and leave clicks for a window that does not matter.")
                .font(.caption2).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            Text(model.pointerStatus).font(.caption.monospaced()).foregroundStyle(model.pointerControl ? .green : .secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("Stops when you press Escape, when the hands start coming from another source and, while the hand moves the pointer, when you move the mouse or trackpad. Nothing begins while you type. When the hand is lost, or its fingertips leave the camera's view for a moment, it lets the button go. The mouse fallback is off meanwhile. The whole screen is the active area set under Mapping.")
                .font(.caption2).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
