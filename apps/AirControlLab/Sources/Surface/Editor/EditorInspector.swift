// The selection in the desk editor. A gesture and an action are chosen together so the desk never
// performs a placeholder action while the person is deciding what a new area should do.
import ACSurface
import SwiftUI

struct EditorInspector: View {
    @Bindable var model: SurfaceModel
    @Binding var selection: EditorSelection?
    let authorize: (Mapping) -> Bool

    @Environment(\.undoManager) private var undoManager
    @State private var expanded: String?
    @State private var adding = false

    private var locked: Bool { model.workspace.isLocked }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                switch resolved {
                case .region(let id)?:
                    if let r = model.workspace.regions.first(where: { $0.id == id }) { regionPane(r) }
                case .thing(let id)?:
                    if let t = model.workspace.things.first(where: { $0.id == id }) { thingPane(t) }
                case .object(let id)?:
                    if let o = model.frame.objects.first(where: { $0.id == id }) { objectPane(o) }
                case nil:
                    EmptyView()
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .id(resolved)
        .onChange(of: resolved, initial: true) { _, current in
            expanded = nil
            adding = false
            if current != selection { selection = current }
        }
    }

    /// The selection if it still exists (a workspace loaded, a thing gone, an object recognised).
    private var resolved: EditorSelection? {
        switch selection {
        case .region(let id)?: return model.workspace.regions.contains { $0.id == id } ? selection : nil
        case .thing(let id)?: return model.workspace.things.contains { $0.id == id } ? selection : nil
        case .object(let id)?:
            guard let o = model.frame.objects.first(where: { $0.id == id }) else { return nil }
            if let known = o.identity, model.workspace.things.contains(where: { $0.id == known }) { return .thing(known) }
            return selection
        case nil: return nil
        }
    }

    // MARK: - a region

    @ViewBuilder private func regionPane(_ r: Region) -> some View {
        let tint = r.kind.editorTint
        HStack(spacing: 10) {
            EditorBadge(symbol: r.kind.editorSymbol, tint: tint, size: 40)
            VStack(alignment: .leading, spacing: 4) {
                EditorField(placeholder: "Area name", text: Binding(get: { r.name }, set: { name in
                    editRegion(r.id) { $0.name = name }
                }), size: 16)
                .accessibilityLabel("Area name")
                Text(r.kind.editorTitle + " · " + EditorGeometry.sizeText(r.shape))
                    .font(EditorStyle.body(12, .semibold)).foregroundStyle(tint)
            }
            Toggle("Enable area", isOn: Binding(get: { r.isEnabled }, set: { on in
                editRegion(r.id) { $0.isEnabled = on }
            }))
            .labelsHidden().toggleStyle(.switch).tint(tint)
            .help("Pause this area without losing its actions.")
        }
        .disabled(locked)

        if !r.isEnabled {
            Label("This area is off.", systemImage: "pause.circle")
                .font(EditorStyle.body(13)).foregroundStyle(EditorStyle.warning)
        }
        if let builtIn = builtIn(r.kind) {
            Label(builtIn, systemImage: r.kind == .canvas ? "pencil.tip" : "hand.tap")
                .font(EditorStyle.body(14)).foregroundStyle(.white.opacity(0.9))
                .fixedSize(horizontal: false, vertical: true)
                .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .background(tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
        }

        mappings(target: r.id, kind: .region(r.kind), tint: tint)
        Divider()
        DisclosureGroup {
            VStack(spacing: 6) {
                SettingRow(label: "Priority") {
                    Stepper("\(r.priority)", value: Binding(get: { r.priority }, set: { value in
                        editRegion(r.id) { $0.priority = value }
                    }))
                    .fixedSize()
                }
                Text("If areas overlap, the higher number gets the touch first.")
                    .font(EditorStyle.body(12)).foregroundStyle(EditorStyle.dim)
                    .fixedSize(horizontal: false, vertical: true)
                if !model.workspace.things.isEmpty || r.attachedTo != nil {
                    SettingRow(label: "Move with") {
                        Menu {
                            Button("Fixed on desk") { model.editorAttach(region: r.id, to: nil) }
                            ForEach(model.workspace.things) { t in
                                Button(t.name) { model.editorAttach(region: r.id, to: t.id) }
                            }
                        } label: {
                            Text(r.attachedTo.map { model.editorName(target: $0) } ?? "Fixed on desk")
                                .lineLimit(1).truncationMode(.middle)
                        }
                        .frame(maxWidth: 158)
                    }
                }
            }
            .disabled(locked)
        } label: {
            Text("Area settings").font(EditorStyle.body(14, .semibold))
        }
        DeleteButton(title: "Delete area", disabled: locked) { model.editorDeleteRegion(r.id, undoManager: undoManager); selection = nil }
    }

    private func builtIn(_ kind: Region.Kind) -> String? {
        switch kind {
        case .trackpad: return "Slide one finger to move the pointer. Tap to click or use two fingers to scroll."
        case .canvas: return "Draw with your fingertip inside this area. Open Canvas to see the full drawing."
        default: return nil
        }
    }

    private func editRegion(_ id: String, _ f: (inout Region) -> Void) {
        guard !locked, let i = model.workspace.regions.firstIndex(where: { $0.id == id }) else { return }
        f(&model.workspace.regions[i])
    }

    // MARK: - a thing

    @ViewBuilder private func thingPane(_ t: Thing) -> some View {
        let seen = model.frame.objects.first { $0.identity == t.id }
        HStack(spacing: 12) {
            EditorBadge(symbol: "cube", tint: EditorStyle.thing, size: 46)
            VStack(alignment: .leading, spacing: 4) {
                EditorField(placeholder: "Name", text: Binding(get: { t.name }, set: { v in
                    if !locked, let i = model.workspace.things.firstIndex(where: { $0.id == t.id }) { model.workspace.things[i].name = v }
                }), size: 19)
                .disabled(locked)
                .help("Change the name used for this object in the workspace.")
                Text(seen == nil ? "AWAY FROM THE DESK" : (seen!.isCovered ? "ON THE DESK · COVERED" : "ON THE DESK NOW"))
                    .font(EditorStyle.caption).tracking(1).foregroundStyle(seen == nil ? EditorStyle.dim : EditorStyle.thing)
            }
        }
        if let text = t.text, !EditorText.oneLine(text).isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                EditorSectionLabel("Written on it")
                Text(EditorText.quoted(text, limit: 80)).font(EditorStyle.body(16, .semibold)).foregroundStyle(.white.opacity(0.85))
                Text("Read from the desk. Shown, never run.").font(EditorStyle.body(12)).foregroundStyle(EditorStyle.dim)
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading).editorCard()
        }
        let attached = model.workspace.regions.filter { $0.attachedTo == t.id }
        if !attached.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                EditorSectionLabel("Areas on this object")
                ForEach(attached) { r in
                    ListRow(symbol: r.kind.editorSymbol, tint: r.kind.editorTint, title: r.name, subtitle: r.kind.editorTitle, dimmed: !r.isEnabled) { selection = .region(r.id) }
                }
            }
        }
        mappings(target: t.id, kind: .thing, tint: EditorStyle.thing)
        DeleteButton(title: "Forget object", disabled: locked) { model.editorDeleteThing(t.id); selection = nil }
    }

    // MARK: - something not known

    @ViewBuilder private func objectPane(_ o: SurfaceObject) -> some View {
        Text("Something on the desk").font(EditorStyle.title(22))
        EditorAdoptCard(model: model, object: o, selection: $selection)
    }

    // MARK: - what it does

    @ViewBuilder private func mappings(target: String, kind: EditorTarget, tint: Color) -> some View {
        let ms = model.workspace.mappings.filter { $0.target == target }
        let builtIn = kind == .region(.canvas) || kind == .region(.trackpad)
        let showPicker = !locked && (adding || (ms.isEmpty && !builtIn))
        VStack(alignment: .leading, spacing: 10) {
            if locked {
                Label("Unlock the workspace to edit actions.", systemImage: "lock.fill")
                    .font(EditorStyle.body(13)).foregroundStyle(EditorStyle.warning)
            }
            if !ms.isEmpty {
                EditorSectionLabel("Actions")
                ForEach(ms) { m in
                    EditorMappingCard(model: model, mappingID: m.id, target: kind, tint: tint, expanded: $expanded, authorize: authorize)
                }
            }
            if showPicker {
                InspectorActionPicker(target: target, kind: kind, used: ms.map(\.trigger), profiles: model.profiles, tint: tint) { item, edit in
                    guard !locked else { return }
                    model.workspace.mappings.append(item)
                    adding = false
                    expanded = edit ? item.id : nil
                }
            }
            if !locked && (!ms.isEmpty || builtIn) {
                Button {
                    expanded = nil
                    adding.toggle()
                } label: {
                    Label(adding ? "Cancel" : "Add action", systemImage: adding ? "xmark" : "plus")
                        .font(EditorStyle.body(14, .semibold))
                        .foregroundStyle(tint)
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .background(tint.opacity(0.11), in: RoundedRectangle(cornerRadius: 9))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// A row of a list that selects something.
private struct ListRow: View {
    let symbol: String
    let tint: Color
    let title: String
    let subtitle: String
    var dimmed = false
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                EditorBadge(symbol: symbol, tint: tint, size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title.isEmpty ? "Untitled" : title).font(EditorStyle.body(17, .bold)).foregroundStyle(.white).lineLimit(1)
                    Text(subtitle).font(EditorStyle.body(13)).foregroundStyle(EditorStyle.dim).lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.system(size: 12, weight: .bold)).foregroundStyle(EditorStyle.dim)
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .opacity(dimmed ? 0.55 : 1)
            .contentShape(Rectangle())
            .editorCard(highlighted: hover, tint: tint)
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help("Select \(title.isEmpty ? "this item" : title) to see its settings and actions.")
    }
}

/// A label and its control, on one line.
private struct SettingRow<Content: View>: View {
    let label: String
    @ViewBuilder var content: Content
    var body: some View {
        HStack {
            Text(label).font(EditorStyle.body(15, .semibold)).foregroundStyle(.white.opacity(0.8))
            Spacer()
            content
        }
        .frame(minHeight: 46)
    }
}

/// Delete in two presses: the first asks, the second does it.
private struct DeleteButton: View {
    let title: String
    let disabled: Bool
    let action: () -> Void
    @State private var asking = false

    var body: some View {
        HStack(spacing: 8) {
            if asking {
                EditorPill(title: "Cancel", tint: .white) { asking = false }
                    .help("Keep this item and its actions.")
                EditorPill(title: "Yes, delete", symbol: "trash", tint: EditorStyle.danger, filled: true) { asking = false; action() }
                    .help("Remove this item and its actions from the workspace.")
            } else {
                EditorPill(title: title, symbol: "trash", tint: EditorStyle.danger) { asking = true }
                    .help("Ask for confirmation before removing this item and its actions.")
            }
        }
        .disabled(disabled)
        .opacity(disabled ? 0.4 : 1)
    }
}

/// Something seen on the desk that the workspace does not know: name it, and it becomes a control.
struct EditorAdoptCard: View {
    @Bindable var model: SurfaceModel
    let object: SurfaceObject
    @Binding var selection: EditorSelection?
    @State private var name = ""

    var body: some View {
        let suggestion = EditorText.suggestedName(object.text)
        let selected = selection == .object(object.id)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                EditorBadge(symbol: "questionmark.square.dashed", tint: .white, size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(object.isAmbiguous ? "Look-alike object" : object.canSelect ? "Ready to add" : "Scanning…").font(EditorStyle.body(16, .bold)).italic()
                    if let text = object.text, !EditorText.oneLine(text).isEmpty {
                        Text(EditorText.quoted(text, limit: 34)).font(EditorStyle.body(14)).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
                    } else {
                        Text(object.isCovered ? "Covered by a hand" : "Nothing written on it").font(EditorStyle.body(13)).foregroundStyle(EditorStyle.dim)
                    }
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
            .onTapGesture { selection = .object(object.id) }
            .help("Select this object on the desk map.")
            EditorField(placeholder: model.newObjectName, text: $name, size: 16) { adopt() }
                .help("Name this object and press Return to make it a control.")
            if let suggestion, name != suggestion {
                Button { name = suggestion } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "text.badge.plus").font(.system(size: 12, weight: .semibold))
                        Text("Suggested from what is written on it: ").font(EditorStyle.body(12))
                            + Text(EditorText.quoted(suggestion, limit: 24)).font(EditorStyle.body(12, .bold))
                    }
                    .foregroundStyle(EditorStyle.thing)
                    .lineLimit(2)
                }
                .buttonStyle(.plain)
                .help("Use the writing on the object as its name. This text is never run.")
            }
            EditorPill(title: "Add object", symbol: "plus.viewfinder", tint: EditorStyle.thing, filled: true, size: 16) { adopt() }
                .disabled(!canAdopt)
                .opacity(canAdopt ? 1 : 0.4)
                .help("Remember the named object so you can give it actions.")
            if canAdopt {
                // One question instead of add, new rule, gesture, adjust, app.
                EditorSectionLabel("When turned")
                if object.angle == nil {
                    Label("No direction is seen on it, so a turn cannot be read. Put a strip or a line across it.", systemImage: "exclamationmark.triangle")
                        .font(EditorStyle.body(12, .semibold)).foregroundStyle(EditorStyle.warning).fixedSize(horizontal: false, vertical: true)
                } else {
                    EditorPillMenu(title: "Choose what it does", symbol: "dial.medium", tint: EditorStyle.thing, size: 15) {
                        Section("The windows of") {
                            ForEach(EditorApp.running()) { a in
                                Button(a.name) { dial(.windows(app: a.id, name: a.name)) }
                            }
                            Button("Choose from Applications…") {
                                if let id = EditorApp.choose() { dial(.windows(app: id, name: EditorApps.name(id))) }
                            }
                        }
                        Divider()
                        Button("Switch between open apps") { dial(.apps) }
                        Button("Command + 1 to 5") { dial(.numbers) }
                    }
                    .help("Add this object as a dial in one step. For an app: with another app in front the turn brings it forward, then each 25° is its next window.")
                }
            }
            if model.workspace.isLocked {
                Label("The workspace is locked.", systemImage: "lock.fill").font(EditorStyle.body(12, .semibold)).foregroundStyle(EditorStyle.warning)
            }
        }
        .padding(14)
        .editorCard(highlighted: selected, tint: .white)
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canAdopt: Bool { object.canSelect && !model.workspace.isLocked }

    private func dial(_ choice: EditorDial) {
        guard canAdopt, let t = model.editorMakeDial(objectID: object.id, choice) else { return }
        selection = .thing(t.id)
    }

    private func adopt() {
        guard canAdopt, let t = model.adopt(objectID: object.id, name: trimmed.isEmpty ? model.newObjectName : trimmed) else { return }
        selection = .thing(t.id)
    }
}

/// Quick choices pair a concrete action with the gesture shown directly above them.
/// Opening the picker never changes a live workspace.
private struct InspectorActionPicker: View {
    let target: String
    let kind: EditorTarget
    let used: [Trigger]
    let profiles: [String]
    let tint: Color
    let add: (Mapping, Bool) -> Void
    @State private var chosen: Trigger?

    struct Choice {
        let title: String
        let icon: String
        var action: Action = .none
        var drive: EditorDriveKind? = nil
        var steps: ObjectSteps.Output? = nil

        func mapping(_ target: String, _ trigger: Trigger) -> Mapping {
            let preset = steps.map { Drive.objectSteps(ObjectSteps($0, trigger: trigger)) }
            return Mapping(target: target, trigger: trigger, action: action, drives: preset ?? drive?.make(for: trigger),
                    curve: EditorRules.defaultCurve(for: trigger))
        }
    }

    static func initial(_ kind: EditorTarget, used: [Trigger]) -> Trigger {
        let options = EditorRules.triggers(for: kind)
        let preferred: Trigger
        switch kind {
        case .region(.trackpad): preferred = .swipe(.up, fingers: 3)
        case .region(.canvas): preferred = .knock(count: 2)
        case .region(.slider), .region(.pad): preferred = .slide
        case .region(.button): preferred = .tap(count: 1, fingers: 1)
        case .thing: preferred = .turn
        }
        guard used.contains(preferred) else { return preferred }
        return options.first { !used.contains($0) } ?? preferred
    }

    static func choices(_ kind: EditorTarget, _ trigger: Trigger) -> [Choice] {
        if kind == .thing && (trigger == .turn || trigger == .move) {
            return [
                Choice(title: "Switch apps", icon: "square.stack.3d.up", steps: .apps),
                Choice(title: "App windows", icon: "macwindow.on.rectangle", steps: .windows),
                Choice(title: "⌘1 – ⌘5", icon: "number", steps: .numbers(count: 5)),
                Choice(title: "Volume", icon: "speaker.wave.2", drive: .volume)
            ]
        }
        if EditorRules.isContinuous(trigger) {
            let options = EditorRules.drives(for: trigger)
            let quick = [
                Choice(title: "Volume", icon: "speaker.wave.2", drive: .volume),
                Choice(title: "Brightness", icon: "sun.max", drive: .brightness),
                Choice(title: "Brush size", icon: "paintbrush", drive: .canvasBrushSize),
                Choice(title: "Brush colour", icon: "paintpalette", drive: .canvasHue),
                Choice(title: "Pointer", icon: "cursorarrow", drive: .pointer),
                Choice(title: "Scroll", icon: "scroll", drive: .scroll)
            ].filter { $0.drive.map(options.contains) == true }
            return Array(quick.prefix(4))
        }
        switch kind {
        case .region(.canvas):
            return [
                Choice(title: "Undo", icon: "arrow.uturn.backward", action: .canvas(.undo)),
                Choice(title: "Redo", icon: "arrow.uturn.forward", action: .canvas(.redo)),
                Choice(title: "Pen", icon: "pencil", action: .canvas(.tool("pen"))),
                Choice(title: "Eraser", icon: "eraser", action: .canvas(.tool("eraser")))
            ]
        case .region(.trackpad):
            return [
                Choice(title: "Mission Control", icon: "macwindow", action: .system(.missionControl)),
                Choice(title: "Show Desktop", icon: "desktopcomputer", action: .system(.showDesktop)),
                Choice(title: "App Exposé", icon: "rectangle.stack", action: .system(.appExpose)),
                Choice(title: "Spotlight", icon: "magnifyingglass", action: .system(.spotlight))
            ]
        default:
            return [
                Choice(title: "Play / Pause", icon: "playpause.fill", action: .media(.playPause)),
                Choice(title: "Next track", icon: "forward.end.fill", action: .media(.next)),
                Choice(title: "Toggle mute", icon: "speaker.slash", action: .volume(.toggleMute)),
                Choice(title: "Mission Control", icon: "macwindow", action: .system(.missionControl)),
                // The app in front's windows, with this Mac's own shortcut for them (it moves with the layout).
                Choice(title: "Next window", icon: "macwindow.on.rectangle", action: .key(EditorKeys.nextWindow())),
                Choice(title: "Previous window", icon: "rectangle.on.rectangle", action: .key(EditorKeys.nextWindow(back: true)))
            ]
        }
    }

    private var trigger: Trigger { chosen ?? Self.initial(kind, used: used) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            EditorSectionLabel("Gesture")
            let gestures = EditorRules.triggers(for: kind)
            if gestures.count == 1 {
                Label(trigger.title, systemImage: trigger.editorSymbol)
                    .font(EditorStyle.body(15, .semibold)).foregroundStyle(tint)
            } else {
                Menu {
                    ForEach(gestures, id: \.self) { item in
                        Button { chosen = item } label: {
                            Label(item.title, systemImage: item == trigger ? "checkmark" : item.editorSymbol)
                        }
                    }
                } label: {
                    Label(trigger.title, systemImage: trigger.editorSymbol)
                }
                .controlSize(.large)
                .accessibilityLabel("Choose gesture")
                .accessibilityValue(trigger.title)
            }
            if case .knock = trigger {
                Text("Enable microphone listening for knocks.")
                    .font(EditorStyle.body(12)).foregroundStyle(EditorStyle.dim)
            }
            if used.contains(trigger) {
                Text("Already assigned. Set a condition for a different action on this gesture.")
                    .font(EditorStyle.body(12)).foregroundStyle(EditorStyle.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            EditorSectionLabel(EditorRules.isContinuous(trigger) ? "Adjust with this gesture" : "Choose an action")
                .padding(.top, 4)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                ForEach(Self.choices(kind, trigger), id: \.title) { item in
                    Button {
                        add(item.mapping(target, trigger), used.contains(trigger))
                    } label: {
                        VStack(spacing: 6) {
                            Image(systemName: item.icon).font(.system(size: 17, weight: .semibold)).foregroundStyle(tint)
                            Text(item.title).font(EditorStyle.body(13, .semibold)).lineLimit(1).minimumScaleFactor(0.9)
                        }
                        .frame(maxWidth: .infinity, minHeight: 60)
                        .background(tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(tint.opacity(0.22)))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("\(trigger.title) → \(item.title)")
                }
            }
            if !EditorRules.isContinuous(trigger) {
                EditorKeyRecorder(stroke: nil, tint: tint, placeholder: "Keyboard shortcut") { stroke in
                    add(Mapping(target: target, trigger: trigger, action: .key(stroke)), used.contains(trigger))
                }
                .id(trigger)
            }
            Menu("More actions…") {
                if EditorRules.isContinuous(trigger) {
                    ForEach(EditorRules.drives(for: trigger)) { drive in
                        Button(drive.title) {
                            add(Mapping(target: target, trigger: trigger, drives: drive.make(for: trigger),
                                        curve: EditorRules.defaultCurve(for: trigger)), true)
                        }
                    }
                } else {
                    ForEach(EditorActionKind.groups.indices, id: \.self) { i in
                        let group = EditorActionKind.groups[i]
                        if !group.0.isEmpty {
                            Section(group.0) {
                                ForEach(group.1) { actionKind in
                                    Button {
                                        add(Mapping(target: target, trigger: trigger, action: actionKind.make(profiles: profiles)), true)
                                    } label: { Label(actionKind.title, systemImage: actionKind.symbol) }
                                }
                            }
                        }
                    }
                }
            }
            .controlSize(.large)
        }
    }
}

extension EditorInspector {
    static func selfCheck() -> [String: Any] {
        let kinds = Region.Kind.allCases.map(EditorTarget.region) + [.thing]
        var failures = [String]()
        var checked = 0
        for kind in kinds {
            let offered = EditorRules.triggers(for: kind)
            let first = InspectorActionPicker.initial(kind, used: [])
            let next = InspectorActionPicker.initial(kind, used: [first])
            if !offered.contains(first) || !offered.contains(next) || (offered.count > 1 && first == next) {
                failures.append("Missing or repeated gesture for \(kind)")
            }
            for gesture in offered {
                let choices = InspectorActionPicker.choices(kind, gesture)
                if kind == .region(.button), gesture == .tap(count: 1, fingers: 1),
                   !Set(["Next window", "Previous window"]).isSubset(of: choices.map(\.title)) {
                    failures.append("A tapped button does not offer the app's next and previous window")
                }
                // The grid has two columns: full rows only, and at least two of them.
                if choices.count < 4 || choices.count % 2 != 0 { failures.append("Incomplete choices for \(gesture.title)") }
                for choice in choices {
                    checked += 1
                    let m = choice.mapping("area", gesture)
                    let legal = m.drives.map { EditorRules.drives(for: gesture).contains(EditorDriveKind($0)) } ?? false
                    let usable = EditorRules.isContinuous(gesture) ? (legal && m.action == .none) : (m.drives == nil && m.action != .none)
                    if !usable || m.trigger != gesture || m.target != "area" || m.action.needsAuthorization || m.isAuthorized {
                        failures.append("\(kind) \(gesture.title) \(choice.title)")
                    }
                }
            }
        }
        let restricted: [(Action, String)] = [
            (.openURL("demo://example"), "demo://example"), (.type("one\ntwo"), "one\ntwo"),
            (.shortcut("Example"), "Example"), (.shell("placeholder"), "placeholder"),
            (.appleScript("placeholder"), "placeholder")
        ]
        for (action, text) in restricted {
            let m = Mapping(target: "area", trigger: .touchDown, action: action)
            if !action.needsAuthorization || m.editorPermissionText != text || m.isAuthorized {
                failures.append("Incorrect permission preview for \(action.title)")
            }
        }
        return ["pass": failures.isEmpty, "checked": checked + restricted.count, "failures": failures]
    }
}
