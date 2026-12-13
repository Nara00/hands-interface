import ACSurface
import AppKit
import SwiftUI

struct DeskSetupView: View {
    let hub: SurfaceHub
    let setup: DeskSetup
    private var model: SurfaceModel { hub.model }
    private var tint: Color { EditorStyle.thing }
    @State private var monitor: Any?

    private var prompt: String {
        if !hub.status.receiving { return "Connect the iPhone by cable" }
        if hub.status.reframing { return "Hold the tripod still" }
        if !hub.status.tracking || !(hub.status.deskFound || hub.status.deskGuessed) { return "Aim the camera at your desk" }
        return setup.title
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                HStack {
                    Text(prompt).font(EditorStyle.title(22)).lineLimit(2).minimumScaleFactor(0.8)
                    Spacer()
                    Button { model.setup = nil } label: { Label("Exit setup", systemImage: "xmark") }
                        .help("Return to the map with Mac actions off.")
                }
                .padding(.horizontal, 20).frame(height: 62)
                if hub.status.receiving { MapFeedStatus(model: model, hub: hub) }
                EditorDesk(model: model, selection: .constant(setup.selected.map(EditorSelection.object)), tool: .constant(nil),
                           circle: false, quick: nil, sketch: .constant(nil), adjusting: .constant(false))
                    .overlay {
                        if hub.status.reframing || !hub.status.receiving {
                            Label(hub.status.reframing ? "Reframing the desk…" : "Waiting for Desk on iPhone", systemImage: "iphone")
                                .font(EditorStyle.title(17)).padding(22).background(.regularMaterial, in: Capsule())
                        }
                    }
                HStack(spacing: 9) {
                    Image(systemName: "hand.point.up.left.fill").foregroundStyle(tint)
                    Text(instruction).font(EditorStyle.body(15, .semibold))
                    Spacer()
                }
                .padding(.horizontal, 20).frame(height: 54).background(.white.opacity(0.04))
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 10) {
                        EditorBadge(symbol: "hand.tap.fill", tint: tint, size: 40)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Finger setup").font(EditorStyle.title(19))
                            Text("Mac actions paused").font(.callout).foregroundStyle(tint)
                        }
                    }
                    if let message = setup.message {
                        Text(message).font(EditorStyle.body(15, .semibold))
                            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                            .background(tint.opacity(0.13), in: RoundedRectangle(cornerRadius: 12))
                    }
                    Text(setup.help(model)).font(.system(size: 15)).lineSpacing(4)
                    if let selected = setup.selectedObject(model) {
                        object(selected)
                    } else if model.mapObjects.contains(where: \.isAmbiguous) {
                        Label("These objects look alike. Remove one to continue.", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(EditorStyle.warning)
                    } else if hub.status.learning && model.deskImage != nil {
                        Label("Scanning · Keep hands clear for a second", systemImage: "viewfinder").foregroundStyle(tint)
                    } else if model.deskImage == nil {
                        Label("Objects need the iPhone camera preview. Areas work with tracking alone.", systemImage: "video.slash")
                            .foregroundStyle(.secondary)
                    } else if setup.page == .home && hub.needsHandDirection {
                        Label("Point toward the Mac to orient the map.", systemImage: "arrow.up").foregroundStyle(tint)
                    }
                    if let key = setup.forward { Text("Forward    " + key.title).font(EditorStyle.title(18)) }
                    if let shape = setup.shape { Label(EditorGeometry.sizeText(shape), systemImage: "rectangle.dashed").monospacedDigit() }
                    Divider()
                    EditorSectionLabel("Your desk")
                    ForEach(model.workspace.things) { item in
                        entry("cube", item.name, model.workspace.mappings.filter { $0.target == item.id }.map(\.title).joined(separator: "\n"), tint)
                    }
                    ForEach(model.workspace.regions) { region in
                        entry(region.kind.editorSymbol, region.name, DeskAreaChoice.summary(region, in: model.workspace), region.kind.editorTint)
                    }
                    if model.workspace.things.isEmpty && model.workspace.regions.isEmpty {
                        Text("Your controls will appear here.").foregroundStyle(.secondary)
                    }
                    if !setup.history.isEmpty {
                        Button { setup.undo(model) } label: { Label("Undo last edit", systemImage: "arrow.uturn.backward") }
                            .buttonStyle(.borderless).foregroundStyle(tint)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading).padding(20)
            }
            .frame(width: 305).background(Color(red: 0.105, green: 0.115, blue: 0.146))
        }
        .background(Color(red: 0.061, green: 0.071, blue: 0.098))
        .foregroundStyle(.white).environment(\.colorScheme, .dark)
        .onChange(of: setup.page, initial: true) { configureRecorder() }
        .onDisappear { stopRecording() }
    }

    private var instruction: String {
        if hub.setupProgress > 0 { return "Keep four fingers still to return to setup home." }
        if setup.waiting && model.mapTouches.contains(where: \.isDown) { return "Lift your index finger before the next choice." }
        if setup.page == .corners || setup.page == .pick || setup.page == .reposition { return "Hold your index finger still on the desk, then lift." }
        if setup.page == .record { return "Press a shortcut on the Mac keyboard." }
        if setup.page == .finish { return "Hold Go live until the ring fills to enable Mac actions." }
        return "Move your index finger over a tile. Touch and hold briefly to choose."
    }

    private func entry(_ symbol: String, _ title: String, _ detail: String, _ color: Color) -> some View {
        HStack(alignment: .top, spacing: 10) {
            EditorBadge(symbol: symbol, tint: color, size: 32)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(EditorStyle.body(15, .semibold))
                Text(detail).font(.system(size: 13)).foregroundStyle(.secondary)
            }
        }
    }

    private func object(_ object: SurfaceObject) -> some View {
        let name = object.identity.map { model.editorName(target: $0) } ?? model.newObjectName
        return HStack(spacing: 12) {
            if let c = object.colour {
                RoundedRectangle(cornerRadius: 8).fill(Color(red: c.x, green: c.y, blue: c.z))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(.white.opacity(0.28))).frame(width: 36, height: 36)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(name).font(EditorStyle.title(16))
                Text(object.isCovered ? "Covered by hand" : object.angle != nil ? "Turn · Slide · Tap" : "Slide · Tap")
                    .font(.callout).foregroundStyle(tint)
            }
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading).editorCard(highlighted: true, tint: tint)
    }

    private func stopRecording() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    private func configureRecorder() {
        stopRecording()
        guard setup.page == .record, !Dictation.isAutomatedRun else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard setup.page == .record, model.setup === setup else { return event }
            guard !event.isARepeat else { return nil }
            let f = event.modifierFlags
            if event.keyCode == 53 { setup.choose(.cancel, model); return nil }
            setup.record(EditorKeys.stroke(key: event.keyCode, command: f.contains(.command), option: f.contains(.option),
                                          control: f.contains(.control), shift: f.contains(.shift), function: f.contains(.function)), model)
            return nil
        }
    }
}

/// Every tile is drawn in its physical location. The fingertip and hold ring
/// sit above it so feedback remains visible over both dark and light desks.
struct DeskSetupTiles: View {
    let setup: DeskSetup
    let model: SurfaceModel
    let map: EditorDeskMapper

    private func label(_ item: DeskSetup.Choice) -> String {
        if item == .pad { return model.wholeDeskIsTrackpad ? "Trackpad on" : "Trackpad off" }
        if item == .toggle { return setup.region?.isEnabled == true ? "Disable" : "Enable" }
        return item.rawValue
    }

    var body: some View {
        let choices = setup.choices
        let cells = DeskSetupGrid.cells(count: choices.count, in: model.deskArea)
        ForEach(cells.indices, id: \.self) { i in
            let box = map.viewRect(cells[i])
            let item = choices[i]
            let enabled = setup.enabled(item, model)
            let active = setup.hovered == i && enabled
            let tint = item == .start ? Theme.pinch : (item == .confirm || item == .remove ? EditorStyle.danger : EditorStyle.thing)
            Button { setup.choose(item, model) } label: {
                VStack(spacing: 5) {
                    if box.height > 46 {
                        Image(systemName: item.symbol).font(.system(size: min(22, box.height * 0.27), weight: .semibold))
                            .foregroundStyle(tint)
                    }
                    Text(label(item))
                        .font(EditorStyle.body(15, .bold)).lineLimit(1).minimumScaleFactor(0.60)
                }
                .padding(.horizontal, 5)
                .frame(width: box.width, height: box.height)
                .background(Color(red: 0.053, green: 0.086, blue: 0.13).opacity(0.91))
                .background(tint.opacity(0.2))
                .overlay { if active { tint.opacity(0.22) } }
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(tint.opacity(active ? 1 : 0.45), lineWidth: active ? 3 : 1))
                .opacity(enabled ? 1 : 0.42)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(!enabled)
            .position(x: box.midX, y: box.midY)
        }
        if let index = model.mapTouches.first(where: { $0.finger == .index }) {
            let p = map.view(index.at)
            ZStack {
                Circle().fill(.black.opacity(0.68)).frame(width: 32, height: 32)
                Circle().fill(index.isDown ? Theme.pinch : .cyan).frame(width: 14, height: 14)
                Circle().trim(from: 0, to: setup.progress).stroke(.white, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 31, height: 31).position(p).allowsHitTesting(false)
        }
    }
}
