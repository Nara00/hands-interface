import ACSurface
import SwiftUI

/// One tool places one area. Selecting something always returns the map to normal editing.
struct WorkspaceEditorView: View {
    @Bindable var model: SurfaceModel
    var hub: SurfaceHub? = nil
    var authorize: (Mapping) -> Bool
    @State private var selection: EditorSelection?
    @State private var tool: Region.Kind?
    @State private var circle = false
    @State private var adding = false
    @Environment(\.undoManager) private var undoManager

    private var receiving: Bool { hub?.status.receiving == true }
    private var canPlace: Bool {
        guard let hub else { return false }
        return receiving && hub.status.tracking && (hub.status.deskFound || hub.status.deskGuessed) && hub.marking == nil && !locked
    }

    private var empty: Bool { model.workspace.regions.isEmpty && model.workspace.things.isEmpty }
    private var locked: Bool { model.workspace.isLocked }

    private func browse() {
        selection = nil
        adding = false
        tool = nil
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                if model.fingerPlacement != nil {
                    Label("Touch the desk to mark a spot", systemImage: "hand.tap.fill")
                        .font(EditorStyle.body(16, .bold)).foregroundStyle(Theme.accent).frame(height: 62)
                } else if let tool {
                    PlacementBar(kind: tool, circle: $circle) { self.tool = nil }
                } else {
                    WorkspaceBar(model: model, reset: browse)
                }
                if receiving, let hub {
                    MapFeedStatus(model: model, hub: hub)
                }
                EditorDesk(model: model, selection: $selection, tool: $tool, circle: circle)
                    .allowsHitTesting(model.fingerPlacement == nil)
                    .overlay {
                        if empty && !locked && tool == nil && model.deskImage == nil && model.frame.hands.isEmpty {
                            EmptyMapHint().allowsHitTesting(false)
                        }
                    }
                DeskActivityBar(model: model)
            }
            .background(Color(red: 0.061, green: 0.071, blue: 0.098))
            Divider()
            VStack(spacing: 0) {
                if let placement = model.fingerPlacement {
                    FingerPlacementPanel(model: model, placement: placement) { id in
                        selection = .region(id)
                        tool = nil
                        adding = false
                    }
                } else if selection != nil {
                    backBar
                    if canPlace, case .region(let id)? = selection,
                       let region = model.workspace.regions.first(where: { $0.id == id }), region.attachedTo == nil {
                        fingerButton(region.kind, existing: region)
                            .padding(.horizontal, 16).padding(.top, 10)
                    }
                    EditorInspector(model: model, selection: $selection, authorize: authorize)
                } else {
                    areaBrowser
                }
            }
            .frame(width: 334)
            .frame(maxHeight: .infinity, alignment: .top)
            .background(Color(red: 0.105, green: 0.115, blue: 0.146))
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .onAppear { model.refreshProfiles() }
        .onDisappear { model.fingerPlacement = nil }
        .onChange(of: canPlace) { if !canPlace { model.fingerPlacement = nil } }
        .background {
            if let hub {
                DeskFitObserver(hub: hub, idle: selection == nil && tool == nil && !adding)
            }
        }
        .onChange(of: selection) {
            if selection != nil { adding = false; tool = nil }
        }
        .onChange(of: locked) { adding = false; tool = nil }
    }

    private func fingerButton(_ kind: Region.Kind, existing: Region? = nil) -> some View {
        Button {
            model.startPlacing(kind, circle: circle, existing: existing)
        } label: {
            Label(existing == nil ? "Place with my finger" : "Move to my fingertip", systemImage: "hand.tap.fill")
                .font(EditorStyle.body(15, .semibold)).frame(maxWidth: .infinity, minHeight: 28)
        }
        .controlSize(.large).buttonStyle(.borderedProminent)
        .help("Pause Mac actions and touch your physical desk to mark the centre.")
    }

    private var backBar: some View {
        HStack {
            Button(action: browse) { Label("All areas", systemImage: "chevron.left") }
            Spacer()
            if !locked {
                Button { selection = nil; adding = true } label: { Label("Add area", systemImage: "plus") }
            }
        }
        .buttonStyle(.plain).font(EditorStyle.body(14, .semibold)).foregroundStyle(Theme.accent)
        .padding(.horizontal, 16).frame(height: 48).background(.black.opacity(0.1))
    }

    private var hasClippedAreas: Bool {
        let footprint = model.editorFootprint()
        return model.workspace.regions.contains { !footprint.contains(model.editorShape($0).shape) }
    }

    private var areaBrowser: some View {
        let library = !locked && (empty || adding)
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text(library ? "Add an area" : "Your areas").font(EditorStyle.title(21))
                    Spacer()
                    if !empty && !locked {
                        Button {
                            if adding { browse() } else { adding = true }
                        } label: {
                            Label(adding ? "All areas" : "Add area", systemImage: adding ? "list.bullet" : "plus")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                    }
                }
                if library {
                    if let tool, canPlace { fingerButton(tool) }
                    Text(canPlace ? "Choose a type, then place it with your finger or draw it on the map." :
                            "Drag a type onto the map, or select one and draw its outline.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    VStack(spacing: 8) {
                        ForEach(DeskAreaChoice.all, id: \.kind) { choice in
                            let kind = choice.kind
                            Button { tool = tool == kind ? nil : kind } label: {
                                AreaRow(symbol: kind.editorSymbol, tint: kind.editorTint,
                                        title: kind.editorTitle, subtitle: choice.detail,
                                        selected: tool == kind, accessory: tool == kind ? "checkmark.circle.fill" : "plus")
                            }
                            .buttonStyle(.plain)
                            .draggable("aircontrol.area.\(kind.rawValue)") {
                                Label(kind.editorTitle, systemImage: kind.editorSymbol)
                                    .padding(12).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                            }
                            .help(kind.editorBlurb)
                        }
                    }
                    if empty {
                        Divider()
                        Button {
                            model.layStarter()
                            browse()
                        } label: {
                            Label("Use starter layout", systemImage: "rectangle.3.group")
                                .font(EditorStyle.body(15, .bold)).frame(maxWidth: .infinity).frame(height: 42)
                                .background(Theme.accent, in: RoundedRectangle(cornerRadius: 10))
                                .foregroundStyle(.black.opacity(0.9))
                        }
                        .buttonStyle(.plain)
                        Text("Start with play/pause, a volume slider and a drawing canvas. Move them to fit your desk.")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    if hasClippedAreas {
                        if canPlace {
                            Text("Keep the phone still and lift your fingers. The layout will fit automatically.")
                                .foregroundStyle(EditorStyle.warning).fixedSize(horizontal: false, vertical: true)
                        }
                        Button {
                            if locked { model.workspace.isLocked = false }
                            else { model.editorBringControls(undoManager: undoManager) }
                        } label: {
                            Label(locked ? "Unlock to adjust areas" : "Fit now",
                                  systemImage: locked ? "lock.open" : "arrow.down.right.and.arrow.up.left")
                                .frame(maxWidth: .infinity)
                        }
                        .controlSize(.large)
                        .help(locked ? "Unlock the layout before moving areas." : "Move the layout onto the visible desk. Press ⌘Z to undo.")
                    }
                    Text(locked ? "Unlock the layout to edit." : canPlace ? "Choose an area below to move it with your finger or change its action." : "Select an area to set its actions. Drag it on the map to move it.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    VStack(spacing: 8) {
                        ForEach(model.workspace.regions) { region in
                            Button { selection = .region(region.id) } label: {
                                AreaRow(symbol: region.kind.editorSymbol, tint: region.kind.editorTint,
                                        title: region.name, subtitle: DeskAreaChoice.summary(region, in: model.workspace))
                                    .opacity(region.isEnabled ? 1 : 0.65)
                            }.buttonStyle(.plain)
                        }
                    }
                }
                if !adding {
                    DeskObjects(model: model, selection: $selection)
                }
            }
            .font(.system(size: 14)).padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .id(library)
    }
}

/// Follow the sensor clock. A publisher created by the editor restarts on
/// each tracking update, so it may never fire while a phone is connected.
private struct DeskFitObserver: View {
    let hub: SurfaceHub
    let idle: Bool
    @Environment(\.undoManager) private var undoManager

    var body: some View {
        Color.clear
            .onChange(of: floor(hub.model.frame.time * 8)) {
                hub.model.autoFit.update(hub, idle: idle, undoManager: undoManager)
            }
    }
}

private struct MapFeedStatus: View {
    let model: SurfaceModel
    let hub: SurfaceHub
    var body: some View {
        HStack(spacing: 7) {
            if model.deskImage == nil {
                Label("Camera preview off", systemImage: "video.slash")

            } else {
                Label("Camera connected", systemImage: "video.fill")
            }
            Spacer(minLength: 2)
            DeskDirectionMenu(hub: hub)
            Spacer(minLength: 2)
            Circle().stroke(Color.cyan, lineWidth: 2).frame(width: 10, height: 10)
            Text("Index")
            Circle().fill(Theme.pinch).frame(width: 10, height: 10)
            Text("Touch")
        }
        .lineLimit(1).font(.system(size: 12, weight: .medium))
        .padding(.horizontal, 18).padding(.bottom, 6)
    }
}

struct DeskAreaChoice {
    let kind: Region.Kind
    let detail: String
    static let all = [
        Self(kind: .button, detail: "Tap or knock to run an action"),
        Self(kind: .trackpad, detail: "Move, click and scroll"),
        Self(kind: .slider, detail: "Adjust volume or brightness"),
        Self(kind: .canvas, detail: "Draw with a fingertip"),
        Self(kind: .pad, detail: "Control two values with X and Y")
    ]

    static func summary(_ area: Region, in workspace: Workspace) -> String {
        guard area.isEnabled else { return "Disabled" }
        let mappings = workspace.mappings.filter { $0.target == area.id }
        if let first = mappings.first {
            return first.title + (mappings.count > 1 ? "  +\(mappings.count - 1)" : "")
        }
        switch area.kind {
        case .trackpad: return "Move, click and scroll"
        case .canvas: return "Draw on canvas"
        default: return "Choose an action"
        }
    }
}

private struct AreaRow: View {
    let symbol: String
    let tint: Color
    let title: String
    let subtitle: String
    var selected = false
    var accessory = "chevron.right"
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 11) {
            EditorBadge(symbol: symbol, tint: tint, size: 36)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(EditorStyle.body(15, .bold))
                Text(subtitle).font(.system(size: 12.5)).foregroundStyle(.white.opacity(0.67))
            }
            .lineLimit(1)
            Spacer(minLength: 2)
            Image(systemName: accessory).font(.system(size: 14, weight: .semibold))
                .foregroundStyle(selected || hovering ? tint : .white.opacity(0.47))
        }
        .padding(11)
        .background(selected ? tint.opacity(0.15) : Color.white.opacity(hovering ? 0.095 : 0.035),
                    in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(selected || hovering ? tint.opacity(0.72) : .white.opacity(0.08)))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }
}

private struct DeskObjects: View {
    let model: SurfaceModel
    @Binding var selection: EditorSelection?
    var body: some View {
        if !model.workspace.things.isEmpty {
            EditorSectionLabel("Objects")
            ForEach(model.workspace.things) { item in
                let here = model.frame.objects.contains { $0.identity == item.id }
                Button { selection = .thing(item.id) } label: {
                    AreaRow(symbol: "cube", tint: EditorStyle.thing, title: item.name,
                            subtitle: here ? "On the desk" : "Away")
                }.buttonStyle(.plain)
            }
        }
        if !model.unknownObjects.isEmpty {
            DisclosureGroup("Detected objects (\(model.unknownObjects.count))") {
                ForEach(model.unknownObjects) { object in
                    EditorAdoptCard(model: model, object: object, selection: $selection)
                }
            }
        }
    }
}

private struct PlacementBar: View {
    let kind: Region.Kind
    @Binding var circle: Bool
    let cancel: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            EditorBadge(symbol: kind.editorSymbol, tint: kind.editorTint, size: 32)
            VStack(alignment: .leading, spacing: 1) {
                Text("Place \(kind.editorTitle.lowercased())").font(EditorStyle.title(16))
                Text("Click to place or drag to size").foregroundStyle(.secondary)
            }
            Spacer(minLength: 2)
            Picker("Shape", selection: $circle) {
                Image(systemName: "rectangle").tag(false).accessibilityLabel("Rectangle")
                Image(systemName: "circle").tag(true).accessibilityLabel("Circle")
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 92)
            Button("Cancel", action: cancel).controlSize(.large)
        }
        .lineLimit(1).padding(.horizontal, 18).frame(height: 62)
        .background(kind.editorTint.opacity(0.08))
    }
}

private struct EmptyMapHint: View {
    var body: some View {
        VStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 12).fill(Theme.accent.opacity(0.1))
                RoundedRectangle(cornerRadius: 12)
                    .stroke(Theme.accent, style: StrokeStyle(lineWidth: 1.6, dash: [5, 4]))
                Image(systemName: "plus").font(.system(size: 23, weight: .medium)).foregroundStyle(Theme.accent)
                Image(systemName: "cursorarrow").font(.system(size: 32, weight: .bold))
                    .foregroundStyle(.white).shadow(radius: 3).offset(x: 44, y: 24)
            }
            .frame(width: 100, height: 62).padding(.bottom, 12)
            Text("Where should your first area go?").font(EditorStyle.title(20))
            Text("Drag an area here or try the starter layout.")
                .foregroundStyle(.secondary).font(.system(size: 14))
        }
        .multilineTextAlignment(.center)
        .accessibilityHidden(true)
    }
}
