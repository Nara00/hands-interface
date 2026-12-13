import ACSurface
import SwiftUI

/// One tool places one area. Selecting something always returns the map to normal editing.
struct WorkspaceEditorView: View {
    @Bindable var model: SurfaceModel
    var hub: SurfaceHub? = nil
    var authorize: (Mapping) -> Bool
    @State private var selection: EditorSelection?
    @State private var tool: Region.Kind?
    @State private var quick: QuickArea?
    @State private var sketch: ACSurface.Shape?
    @State private var circle = false
    @State private var adding = false
    @State private var objectsTab = false
    @State private var adjusting = false
    @Environment(\.undoManager) private var undoManager

    private var receiving: Bool { hub?.status.receiving == true }
    private var canPlace: Bool {
        guard let hub else { return false }
        return receiving && !hub.status.reframing && hub.status.tracking && (hub.status.deskFound || hub.status.deskGuessed) && hub.marking == nil && !locked
    }

    private var empty: Bool { model.workspace.regions.isEmpty && model.workspace.things.isEmpty }
    private var locked: Bool { model.workspace.isLocked }

    private func browse() {
        selection = nil
        adjusting = false
        sketch = nil
        adding = false
        quick = nil
        tool = nil
    }

    var body: some View {
        Group {
            if let setup = model.setup, let hub {
                DeskSetupView(hub: hub, setup: setup)
                    .background { DeskFitObserver(hub: hub, idle: setup.page == .home || setup.page == .objects) }
                    .onAppear { browse() }
            } else {
                editor
            }
        }
        .onAppear { hub?.offerSetup() }
        .onChange(of: receiving) { if receiving { hub?.offerSetup() } }
        .onDisappear {
            hub?.setupAvailable = false
            model.setup = nil
        }
        .onChange(of: model.layoutGeneration) { model.setup = nil }
    }

    private var editor: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                if let placement = model.fingerPlacement {
                    Label(placement.instruction, systemImage: "hand.tap.fill")
                        .font(EditorStyle.body(16, .bold)).foregroundStyle(Theme.accent).frame(height: 62)
                } else if let sketch {
                    HStack(spacing: 12) {
                        Image(systemName: "rectangle.dashed").foregroundStyle(Theme.accent)
                        Text(EditorGeometry.sizeText(sketch)).monospacedDigit()
                        Spacer()
                        Button("Cancel", action: browse).keyboardShortcut(.cancelAction)
                    }
                    .font(EditorStyle.body(15, .semibold)).padding(.horizontal, 18).frame(height: 62)
                    .background(Theme.accent.opacity(0.08))
                } else if let tool {
                    PlacementBar(kind: tool, quick: quick, circle: $circle) { self.tool = nil }
                } else {
                    WorkspaceBar(model: model, reset: browse)
                }
                if receiving, let hub {
                    MapFeedStatus(model: model, hub: hub)
                    ObjectSightRow(model: model)
                }
                let lost = model.editorOutOfView()
                if !lost.isEmpty && !adjusting && model.fingerPlacement == nil {
                    OutOfViewRow(names: lost, locked: locked) { model.editorBringControls(undoManager: undoManager) }
                }
                EditorDesk(model: model, selection: $selection, tool: $tool, circle: circle, quick: quick,
                           sketch: $sketch, adjusting: $adjusting)
                    .allowsHitTesting(model.fingerPlacement == nil && hub?.marking == nil)
                    .overlay {
                        if empty && !locked && !adjusting && sketch == nil && tool == nil && model.deskImage == nil && model.mapTouches.isEmpty {
                            EmptyMapHint().allowsHitTesting(false)
                        }
                    }
                DeskActivityBar(model: model)
            }
            .background(Color(red: 0.061, green: 0.071, blue: 0.098))
            Divider()
            VStack(spacing: 0) {
                if let hub, !locked && !adjusting && model.fingerPlacement == nil {
                    Button { browse(); hub.beginSetup() } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "hand.tap.fill").font(.title2)
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Finger setup").font(EditorStyle.title(16))
                                Text("Hold four fingers on the desk").font(.caption)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                        }
                        .padding(12).foregroundStyle(Theme.accent)
                        .background(Theme.accent.opacity(0.11), in: RoundedRectangle(cornerRadius: 12))
                        .overlay(alignment: .bottomLeading) {
                            if hub.setupProgress > 0 { ProgressView(value: hub.setupProgress).progressViewStyle(.linear) }
                        }
                    }
                    .buttonStyle(.plain).padding(.horizontal, 16).padding(.top, 12)
                }
                if let placement = model.fingerPlacement {
                    FingerPlacementPanel(model: model, placement: placement) { id in
                        selection = .region(id)
                        tool = nil
                        adding = false
                    }
                } else if adjusting {
                    VStack(alignment: .leading, spacing: 14) {
                        Label("Work area", systemImage: "crop").font(EditorStyle.title(21))
                        Text("Drag the corners to frame the part of the desk you can comfortably reach.")
                        Text("Drag inside the frame to move it. Choose Fit to camera to go back to automatic framing.")
                            .foregroundStyle(.secondary)
                        Button("Done") { adjusting = false }
                            .buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut(.defaultAction)
                    }
                    .font(.system(size: 14)).fixedSize(horizontal: false, vertical: true)
                    .padding(18).frame(maxWidth: .infinity, alignment: .leading)
                } else if selection != nil {
                    backBar
                    if canPlace, case .region(let id)? = selection,
                       let region = model.workspace.regions.first(where: { $0.id == id }), region.attachedTo == nil {
                        fingerButton(region.kind, existing: region)
                            .padding(.horizontal, 16).padding(.top, 10)
                    }
                    EditorInspector(model: model, selection: $selection, authorize: authorize)
                } else {
                    if !adding && sketch == nil && tool == nil {
                        Picker("Controls", selection: $objectsTab) {
                            Text("Areas · \(model.workspace.regions.count)").tag(false)
                            Text("Objects · \(model.workspace.things.count)").tag(true)
                        }
                        .pickerStyle(.segmented).labelsHidden().controlSize(.large)
                        .padding(.horizontal, 16).padding(.top, 14)
                    }
                    if objectsTab && !adding && sketch == nil && tool == nil {
                        DeskObjects(model: model, selection: $selection)
                    } else {
                        areaBrowser
                    }
                }
            }
            .frame(width: 334)
            .frame(maxHeight: .infinity, alignment: .top)
            .background(Color(red: 0.105, green: 0.115, blue: 0.146))
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .onAppear {
            model.refreshProfiles()
            objectsTab = model.workspace.regions.isEmpty && !model.workspace.things.isEmpty
        }
        .onDisappear { model.fingerPlacement = nil }
        .onChange(of: canPlace) { if !canPlace { model.fingerPlacement = nil } }
        .background {
            if let hub {
                DeskFitObserver(hub: hub, idle: selection == nil && sketch == nil && tool == nil && !adding && !adjusting)
            }
        }
        .onChange(of: selection) {
            if let selection {
                if case .region = selection { objectsTab = false } else { objectsTab = true }
                adding = false; tool = nil; sketch = nil
            }
        }
        .onChange(of: locked) { adding = false; tool = nil; sketch = nil }
        .onChange(of: model.layoutGeneration) { browse() }
        .onChange(of: tool) { if tool == nil { quick = nil } }
    }

    private func fingerButton(_ kind: Region.Kind, existing: Region? = nil) -> some View {
        Button {
            model.startPlacing(kind, circle: circle, existing: existing, quick: existing == nil ? quick : nil)
        } label: {
            Label(existing == nil ? "Place with my finger" : "Move to my fingertip", systemImage: "hand.tap.fill")
                .font(EditorStyle.body(15, .semibold)).frame(maxWidth: .infinity, minHeight: 28)
        }
        .controlSize(.large).buttonStyle(.borderedProminent)
        .help("Pause Mac actions and touch your physical desk to mark the centre.")
    }

    private var backBar: some View {
        HStack {
            Button(action: browse) { Label(objectsTab ? "Objects" : "All areas", systemImage: "chevron.left") }
            Spacer()
            if !locked {
                Button { selection = nil; adding = true } label: { Label("Add area", systemImage: "plus") }
            }
        }
        .buttonStyle(.plain).font(EditorStyle.body(14, .semibold)).foregroundStyle(Theme.accent)
        .padding(.horizontal, 16).frame(height: 48).background(.black.opacity(0.1))
    }

    private func choose(_ kind: Region.Kind, shortcut: QuickArea? = nil) {
        if let sketch {
            guard model.editorFootprint().contains(sketch) else {
                model.note(.refused, "Draw inside the visible desk")
                return
            }
            if let id = model.editorPlace(kind, shape: sketch, quick: shortcut, undoManager: undoManager) {
                browse()
                selection = .region(id)
            }
        } else {
            let deselect = tool == kind && quick == shortcut
            tool = deselect ? nil : kind
            quick = deselect ? nil : shortcut
        }
    }

    private func quickButton(_ item: QuickArea) -> some View {
        let selected = item == quick && tool == item.kind
        let color = item.kind.editorTint
        return Button {
            choose(item.kind, shortcut: item)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: item.symbol).frame(width: 19).foregroundStyle(color)
                Text(item.name).font(EditorStyle.body(13, .semibold)).lineLimit(1).minimumScaleFactor(0.88)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).frame(height: 43)
            .background(color.opacity(selected ? 0.23 : 0.09), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(color.opacity(selected ? 0.9 : 0.23)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .draggable(item.payload) { Label(item.name, systemImage: item.symbol).padding(12).background(.regularMaterial) }
        .help(item.kind == .button ? "Place a button that responds to one tap." : "Place a slider for the Mac volume.")
    }

    private var hasClippedAreas: Bool {
        let footprint = model.editorFootprint()
        return model.workspace.regions.contains { !footprint.contains(model.editorShape($0).shape) }
    }

    private var areaBrowser: some View {
        let library = !locked && (sketch != nil || empty || adding)
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text(sketch != nil ? "Choose an action" : library ? "Add an area" : "Your areas").font(EditorStyle.title(21))
                    Spacer()
                    if !empty && !locked && sketch == nil {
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
                    if let sketch {
                        if model.editorFootprint().contains(sketch) {
                            Text("Pick an action for the outline, or choose a custom area below.")
                                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        } else {
                            Label("Draw again inside the visible desk.", systemImage: "exclamationmark.triangle")
                                .foregroundStyle(EditorStyle.warning)
                        }
                    } else if let tool {
                        if canPlace { fingerButton(tool) }
                        Label("Click the map to place it, or drag to set its size.", systemImage: "cursorarrow")
                            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    } else if empty {
                        if receiving {
                            Label("Draw on the desk or drag a quick action onto it.", systemImage: "cursorarrow")
                                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        Button {
                            let before = model.workspace
                            model.layStarter()
                            model.editorRemember(before, "Add Starter Layout", undoManager)
                            browse()
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "rectangle.3.group.fill").font(.title2)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("Use starter layout").font(EditorStyle.title(16))
                                    Text("Play, volume and canvas").font(.system(size: 12))
                                }
                                Spacer()
                                Image(systemName: "arrow.right")
                            }
                            .padding(14).foregroundStyle(.white)
                            .background(Theme.accent, in: RoundedRectangle(cornerRadius: 12))
                        }
                        .buttonStyle(.plain)
                        .help("Add a working layout. Press ⌘Z to undo.")
                    }
                    EditorSectionLabel("Quick actions")
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                        ForEach(QuickArea.allCases) { item in
                            quickButton(item)
                        }
                    }
                    EditorSectionLabel("Custom areas")
                    VStack(spacing: 8) {
                        ForEach(DeskAreaChoice.all, id: \.kind) { choice in
                            let kind = choice.kind
                            Button {
                                choose(kind)
                            } label: {
                                AreaRow(symbol: kind.editorSymbol, tint: kind.editorTint,
                                        title: kind.editorTitle, subtitle: choice.detail,
                                        selected: tool == kind && quick == nil,
                                        accessory: tool == kind && quick == nil ? "checkmark.circle.fill" : "plus")
                            }
                            .buttonStyle(.plain)
                            .draggable("aircontrol.area.\(kind.rawValue)") {
                                Label(kind.editorTitle, systemImage: kind.editorSymbol)
                                    .padding(12).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                            }
                            .help(kind.editorBlurb)
                        }
                    }
                } else {
                    if hasClippedAreas {
                        if canPlace && !model.workspace.regions.contains(where: { $0.attachedTo != nil }) {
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
                    Text(locked ? "Unlock the layout to edit." : canPlace ? "Draw on empty space to add an area. Select one to move it with your finger." : "Draw on empty space to add an area. Drag an area to move it.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    VStack(spacing: 8) {
                        ForEach(model.workspace.regions) { region in
                            Button { selection = .region(region.id) } label: {
                                AreaRow(symbol: region.kind.editorSymbol, tint: region.kind.editorTint,
                                        title: region.name, subtitle: DeskAreaChoice.summary(region, in: model.workspace),
                                        selected: model.indexFocus?.target == region.id)
                                    .opacity(region.isEnabled ? 1 : 0.65)
                            }.buttonStyle(.plain)
                        }
                    }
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

/// An area drawn where the phone no longer looks (the phone moved, or the work area was cropped) cannot be
/// touched. Say which, in plain words, next to the one action that fixes it.
struct OutOfViewRow: View {
    let names: [String]
    let locked: Bool
    let bring: () -> Void

    static func message(_ names: [String]) -> String {
        let shown = names.prefix(3).joined(separator: ", ") + (names.count > 3 ? " and \(names.count - 3) more" : "")
        return shown + (names.count == 1 ? " is" : " are") + " outside what the phone sees, so touches there do nothing."
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
            Text(Self.message(names)).truncationMode(.middle)
            Spacer(minLength: 4)
            Button("Move areas into view", action: bring)
                .buttonStyle(.bordered).disabled(locked)
                .help(locked ? "Unlock the layout to move its areas."
                             : "Moves every area inside the part of the desk the phone sees. ⌘Z undoes it. Or drag the area yourself, or move the phone.")
        }
        .lineLimit(1).font(.system(size: 13, weight: .semibold)).foregroundStyle(EditorStyle.warning)
        .padding(.horizontal, 18).frame(height: 34).background(EditorStyle.warning.opacity(0.08))
    }
}

struct MapFeedStatus: View {
    let model: SurfaceModel
    let hub: SurfaceHub
    @State private var cameraHelp = false

    var body: some View {
        HStack(spacing: 10) {
            if hub.status.reframing {
                Label("Hold the phone still · Controls paused", systemImage: "camera.metering.center.weighted")
                    .foregroundStyle(EditorStyle.warning)
            } else if model.deskImage == nil {
                Button { cameraHelp = true } label: {
                    Label("Tracking only", systemImage: "video.slash")
                    Image(systemName: "info.circle")
                }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .popover(isPresented: $cameraHelp) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("See your desk").font(EditorStyle.title(18))
                        Text("Enable camera sharing on the iPhone if available. When it sends pictures, they appear here automatically.")
                        Text("You can still place areas by touch. Pick an area and choose Move to my fingertip.")
                            .foregroundStyle(.secondary)
                    }
                    .font(.system(size: 14)).lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                    .padding(18).frame(width: 310)
                }
            } else {
                Label("Camera on", systemImage: "video.fill").foregroundStyle(.secondary)
            }
            DeskDirectionMenu(hub: hub)
            Spacer(minLength: 2)
            if let focus = model.indexFocus {
                let color = focus.touching ? Theme.pinch : Color.cyan
                let name = focus.target == SurfaceHub.wholeDesk.id ? "Trackpad" : model.editorName(target: focus.target)
                Label((focus.touching ? "Touching · " : "Over · ") + name,
                      systemImage: focus.touching ? "hand.tap.fill" : "hand.point.up.left.fill")
                    .foregroundStyle(color).truncationMode(.tail)
            } else if hub.needsHandDirection {
                Label("Point toward the Mac", systemImage: "hand.raised").foregroundStyle(.secondary)
            } else {
                Label(hub.orientationLabel, systemImage: "checkmark.circle.fill").foregroundStyle(Theme.pinch)
            }
        }
        .lineLimit(1).font(.system(size: 12.5, weight: .semibold))
        .padding(.horizontal, 18).frame(height: 30).padding(.bottom, 4)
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

struct DeskObjects: View {
    let model: SurfaceModel
    @Binding var selection: EditorSelection?
    @Environment(\.undoManager) var undoManager
    @State private var others = false
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Object controls").font(EditorStyle.title(21))
                if model.deskImage == nil {
                    Label("Start the iPhone preview to detect objects.", systemImage: "video.slash")
                        .foregroundStyle(.secondary)
                } else if !model.workspace.isLocked {
                    Text("Put a card on the desk and lift your hand. Select it below or hold four fingers for setup.")
                        .foregroundStyle(.secondary)
                }
                if model.deskImage != nil { zone }
                ForEach(model.workspace.things) { item in
                    let object = model.mapObjects.first { $0.identity == item.id }
                    let rules = model.workspace.mappings.filter { $0.target == item.id }
                    Button { selection = .thing(item.id) } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Image(systemName: "cube.fill").foregroundStyle(EditorStyle.thing)
                                Text(item.name).font(EditorStyle.title(16)).lineLimit(1)
                                Spacer()
                                Text(object == nil ? "Away" : object?.isCovered == true ? "Covered" : "In view")
                                    .font(.caption).foregroundStyle(object == nil ? .secondary : EditorStyle.thing)
                                Image(systemName: "chevron.right").font(.caption)
                            }
                            ForEach(rules) { m in
                                Label(m.title, systemImage: m.trigger.editorSymbol)
                                    .font(EditorStyle.body(14, .medium)).lineLimit(2)
                            }
                            if rules.isEmpty { Text("Choose a gesture").foregroundStyle(.secondary) }
                        }
                        .padding(14).editorCard(highlighted: object != nil, tint: EditorStyle.thing)
                    }.buttonStyle(.plain)
                }
                if !model.workspace.isLocked {
                    let seen = model.unknownObjects.filter { $0.isSettled || $0.isAmbiguous }
                    let offered = seen.filter { ObjectSight.isCandidate($0) || selection == .object($0.id) }
                    ForEach(offered) { object in
                        EditorAdoptCard(model: model, object: object, selection: $selection)
                    }
                    // The clutter the finder also outlines (a glass, an edge, where an arm lay): one line, opened on request.
                    if seen.count > offered.count {
                        DisclosureGroup(seen.count - offered.count == 1 ? "1 other thing" : "\(seen.count - offered.count) other things", isExpanded: $others) {
                            VStack(alignment: .leading, spacing: 14) {
                                Text("Too small or too large to be a control. Add one anyway if it is yours.").foregroundStyle(.secondary)
                                ForEach(seen.filter { o in !offered.contains { $0.id == o.id } }) { object in
                                    EditorAdoptCard(model: model, object: object, selection: $selection)
                                }
                            }.padding(.top, 8)
                        }
                        .foregroundStyle(.secondary)
                    }
                }
            }
            .font(.system(size: 14)).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading).padding(18)
        }
    }
}

extension DeskObjects {
    /// Where objects count: the whole desk, or one area marked with the mouse.
    @ViewBuilder var zone: some View {
        let locked = model.workspace.isLocked
        if let id = model.workspace.objectZone, let region = model.workspace.regions.first(where: { $0.id == id }) {
            VStack(alignment: .leading, spacing: 8) {
                Label("Objects count only inside “\(region.name)”", systemImage: "rectangle.dashed")
                    .font(EditorStyle.body(14, .semibold)).foregroundStyle(EditorStyle.thing)
                Text("Anything outside it is ignored: not outlined, not offered. Drag or resize the area on the map.")
                    .foregroundStyle(.secondary)
                HStack {
                    EditorPill(title: "Select the area", symbol: "scope", tint: EditorStyle.thing) { selection = .region(id) }
                        .help("Select the area on the map to move or resize it.")
                    EditorPill(title: "Whole desk", tint: .white) { model.editorClearObjectZone(undoManager: undoManager) }
                        .disabled(locked).help("Let objects count anywhere on the desk again. The area stays until you delete it.")
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                EditorPill(title: "Mark where the objects are", symbol: "rectangle.dashed", tint: EditorStyle.thing, filled: true, size: 15) {
                    if let id = model.editorMarkObjectZone(undoManager: undoManager) { selection = .region(id) }
                }
                .disabled(locked).opacity(locked ? 0.4 : 1)
                .help("Add an area to the map and move it over the place you keep your objects. Things outside it are ignored.")
                Text("For a desk with more on it than your objects: a laptop, a glass, your arms at the trackpad.")
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct PlacementBar: View {
    let kind: Region.Kind
    let quick: QuickArea?
    @Binding var circle: Bool
    let cancel: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            EditorBadge(symbol: quick?.symbol ?? kind.editorSymbol, tint: kind.editorTint, size: 32)
            VStack(alignment: .leading, spacing: 1) {
                Text("Place \(quick?.name ?? kind.editorTitle.lowercased())").font(EditorStyle.title(16))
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
            Text("Draw your first area").font(EditorStyle.title(20))
            Text("Click or drag here, then choose an action.")
                .foregroundStyle(.secondary).font(.system(size: 14))
        }
        .multilineTextAlignment(.center)
        .accessibilityHidden(true)
    }
}
