// The column on the right: with nothing selected, everything on the desk (the regions, the known things, and
// what is on the desk but not yet a control); with a region or a thing selected, what it is and what it does.
import ACSurface
import SwiftUI

struct EditorInspector: View {
    @Bindable var model: SurfaceModel
    @Binding var selection: EditorSelection?
    let authorize: (Mapping) -> Bool

    @State private var expanded: String?

    private var locked: Bool { model.workspace.isLocked }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                switch resolved {
                case .region(let id)?:
                    if let r = model.workspace.regions.first(where: { $0.id == id }) { regionPane(r) }
                case .thing(let id)?:
                    if let t = model.workspace.things.first(where: { $0.id == id }) { thingPane(t) }
                case .object(let id)?:
                    if let o = model.frame.objects.first(where: { $0.id == id }) { objectPane(o) }
                case nil:
                    overview
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.never)
        .onChange(of: selection) { _, _ in expanded = nil }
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

    // MARK: - everything

    @ViewBuilder private var overview: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("This desk").font(EditorStyle.title(24))
            Text("Select a control on the desk or below to set what it does.").font(EditorStyle.body(14)).foregroundStyle(EditorStyle.dim)
                .fixedSize(horizontal: false, vertical: true)
        }
        let ws = model.workspace
        VStack(alignment: .leading, spacing: 8) {
            EditorSectionLabel("Controls", trailing: ws.regions.isEmpty ? nil : "\(ws.regions.count)")
            if ws.regions.isEmpty {
                Text(locked ? "None, and the workspace is locked." : "None yet. Pick a kind above the desk and drag on the desk.")
                    .font(EditorStyle.body(14)).foregroundStyle(EditorStyle.dim)
                    .padding(14).frame(maxWidth: .infinity, alignment: .leading).editorCard()
                if !locked {
                    // (a desk to start from, so that a first try does not begin with drawing)
                    EditorPill(title: "Lay out a starter desk", symbol: "square.grid.2x2", tint: EditorStyle.thing, filled: true, size: 16) { model.layStarter() }
                        .help("Add a button, volume slider and canvas near your hand, plus a trackpad if needed.")
                    Text(model.wholeDeskIsTrackpad
                         ? "The bare desk is already a trackpad: touch it and the pointer moves. This adds a button (tap it, or knock twice), a volume slider and a canvas, next to your hand if it is on the desk."
                         : "A trackpad, a button for a tap and a double knock, a volume slider and a canvas, next to your hand if it is on the desk.")
                        .font(EditorStyle.body(12)).foregroundStyle(EditorStyle.dim).fixedSize(horizontal: false, vertical: true)
                }
            }
            ForEach(ws.regions) { r in
                ListRow(symbol: r.kind.editorSymbol, tint: r.kind.editorTint, title: r.name, subtitle: subtitle(r), dimmed: !r.isEnabled) { selection = .region(r.id) }
            }
        }
        if !ws.things.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                EditorSectionLabel("Things", trailing: "\(ws.things.count)")
                ForEach(ws.things) { t in
                    let here = model.frame.objects.contains { $0.identity == t.id }
                    ListRow(symbol: "cube", tint: EditorStyle.thing, title: t.name,
                            subtitle: (here ? "On the desk" : "Away") + " · " + count(target: t.id), dimmed: !here) { selection = .thing(t.id) }
                }
            }
        }
        let unknown = model.unknownObjects
        if !unknown.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                EditorSectionLabel("On the desk now, not yet a control")
                ForEach(unknown) { o in EditorAdoptCard(model: model, object: o, selection: $selection) }
            }
        }
    }

    private func count(target: String) -> String {
        let n = model.workspace.mappings.filter { $0.target == target }.count
        return n == 0 ? "does nothing yet" : n == 1 ? "1 action" : "\(n) actions"
    }

    private func subtitle(_ r: Region) -> String {
        var s = r.kind.editorTitle
        if let t = r.attachedTo { s += " on " + model.editorName(target: t) }
        s += " · " + count(target: r.id)
        if !r.isEnabled { s += " · off" }
        return s
    }

    private func back() -> some View {
        Button { selection = nil } label: {
            Label("Everything on the desk", systemImage: "chevron.left").font(EditorStyle.body(14, .semibold)).foregroundStyle(EditorStyle.dim)
        }
        .buttonStyle(.plain)
        .help("Return to the list of all controls and things on the desk.")
    }

    // MARK: - a region

    @ViewBuilder private func regionPane(_ r: Region) -> some View {
        back()
        HStack(spacing: 12) {
            EditorBadge(symbol: r.kind.editorSymbol, tint: r.kind.editorTint, size: 46)
            VStack(alignment: .leading, spacing: 4) {
                EditorField(placeholder: "Name", text: Binding(get: { r.name }, set: { v in
                    if let i = model.workspace.regions.firstIndex(where: { $0.id == r.id }) { model.workspace.regions[i].name = v }
                }), size: 19)
                .help("Change this control’s name on the map and in the list.")
                Text(r.kind.editorTitle.uppercased() + " · " + EditorGeometry.sizeText(r.shape)).font(EditorStyle.caption).tracking(1).foregroundStyle(r.kind.editorTint)
            }
        }
        Text(r.kind.editorBlurb).font(EditorStyle.body(14)).foregroundStyle(EditorStyle.dim).fixedSize(horizontal: false, vertical: true)

        VStack(spacing: 0) {
            SettingRow(label: "On") {
                EditorSwitch(isOn: r.isEnabled, tint: r.kind.editorTint) { editRegion(r.id) { $0.isEnabled.toggle() } }
                    .help("Turn this control on or off without removing its actions.")
            }
            Divider().overlay(EditorStyle.hairline)
            SettingRow(label: "Priority") {
                HStack(spacing: 6) {
                    EditorPill(title: "−", tint: r.kind.editorTint) { editRegion(r.id) { $0.priority -= 1 } }
                        .help("Lower priority to let other controls take overlapping touches first.")
                    Text("\(r.priority)").font(EditorStyle.body(18, .bold)).monospacedDigit().frame(minWidth: 30)
                    EditorPill(title: "+", tint: r.kind.editorTint) { editRegion(r.id) { $0.priority += 1 } }
                        .help("Raise priority to take touches before overlapping controls.")
                }
            }
            Divider().overlay(EditorStyle.hairline)
            SettingRow(label: "Belongs to") {
                EditorPillMenu(title: r.attachedTo.map { model.editorName(target: $0) } ?? "The desk", symbol: r.attachedTo == nil ? "rectangle" : "cube",
                         tint: r.attachedTo == nil ? .white : EditorStyle.thing) {
                    Button("The desk (stays where it is)") { model.editorAttach(region: r.id, to: nil) }
                        .help("Keep this control where it is on the desk.")
                    if !model.workspace.things.isEmpty { Divider() }
                    ForEach(model.workspace.things) { t in
                        Button("\(t.name) (moves with it)") { model.editorAttach(region: r.id, to: t.id) }
                            .help("Move this control with \(t.name).")
                    }
                }
                .disabled(locked)
                .help("Keep the control in place or attach it to a named object.")
            }
            Divider().overlay(EditorStyle.hairline)
            SettingRow(label: "") {
                DeleteButton(title: "Delete this control", disabled: locked) { model.editorDeleteRegion(r.id); selection = nil }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 4)
        .editorCard()

        mappings(target: r.id, kind: .region(r.kind), tint: r.kind.editorTint, note: note(r.kind))
    }

    private func note(_ k: Region.Kind) -> String? {
        switch k {
        case .trackpad: return "Pointer, click, scroll and zoom come with it. Add three- and four-finger gestures of your own."
        case .canvas: return "Drawing comes with it."
        case .slider, .pad: return "Slide: what the finger's place drives."
        case .button: return nil
        }
    }

    private func editRegion(_ id: String, _ f: (inout Region) -> Void) {
        guard let i = model.workspace.regions.firstIndex(where: { $0.id == id }) else { return }
        f(&model.workspace.regions[i])
    }

    // MARK: - a thing

    @ViewBuilder private func thingPane(_ t: Thing) -> some View {
        let seen = model.frame.objects.first { $0.identity == t.id }
        back()
        HStack(spacing: 12) {
            EditorBadge(symbol: "cube", tint: EditorStyle.thing, size: 46)
            VStack(alignment: .leading, spacing: 4) {
                EditorField(placeholder: "Name", text: Binding(get: { t.name }, set: { v in
                    if let i = model.workspace.things.firstIndex(where: { $0.id == t.id }) { model.workspace.things[i].name = v }
                }), size: 19)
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
                EditorSectionLabel("Controls on it")
                ForEach(attached) { r in
                    ListRow(symbol: r.kind.editorSymbol, tint: r.kind.editorTint, title: r.name, subtitle: r.kind.editorTitle, dimmed: !r.isEnabled) { selection = .region(r.id) }
                }
            }
        }
        mappings(target: t.id, kind: .thing, tint: EditorStyle.thing, note: "Turn it, move it, tap it, knock beside it, put it down or take it away.")
        DeleteButton(title: "Forget this thing", disabled: locked) { model.editorDeleteThing(t.id); selection = nil }
    }

    // MARK: - something not known

    @ViewBuilder private func objectPane(_ o: SurfaceObject) -> some View {
        back()
        Text("Something on the desk").font(EditorStyle.title(22))
        EditorAdoptCard(model: model, object: o, selection: $selection)
    }

    // MARK: - what it does

    @ViewBuilder private func mappings(target: String, kind: EditorTarget, tint: Color, note: String?) -> some View {
        let ms = model.workspace.mappings.filter { $0.target == target }
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("What it does").font(EditorStyle.title(20))
                Spacer()
                EditorPill(title: "Add", symbol: "plus", tint: tint, filled: true) {
                    let m = EditorRules.newMapping(target: target, kind: kind)
                    model.workspace.mappings.append(m)
                    withAnimation(.snappy(duration: 0.2)) { expanded = m.id }
                }
                .disabled(locked)
                .opacity(locked ? 0.4 : 1)
                .help("Choose what gesture to watch for and what it should do.")
            }
            if let note { Text(note).font(EditorStyle.body(13)).foregroundStyle(EditorStyle.dim).fixedSize(horizontal: false, vertical: true) }
            if locked {
                Label("Locked: unlock the workspace to change what things do.", systemImage: "lock.fill")
                    .font(EditorStyle.body(13, .semibold)).foregroundStyle(EditorStyle.warning)
            }
            if ms.isEmpty {
                Text("Nothing yet.").font(EditorStyle.body(15)).foregroundStyle(EditorStyle.dim)
                    .padding(14).frame(maxWidth: .infinity, alignment: .leading).editorCard()
            }
            ForEach(ms) { m in
                EditorMappingCard(model: model, mappingID: m.id, target: kind, tint: tint, expanded: $expanded, authorize: authorize)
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
                    Text("Unknown thing").font(EditorStyle.body(16, .bold)).italic()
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
            EditorField(placeholder: "Give it a name", text: $name, size: 16) { adopt() }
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
            EditorPill(title: "Make it a control", symbol: "plus.viewfinder", tint: EditorStyle.thing, filled: true, size: 16) { adopt() }
                .disabled(!canAdopt)
                .opacity(canAdopt ? 1 : 0.4)
                .help("Remember the named object so you can give it actions.")
            if model.workspace.isLocked {
                Label("The workspace is locked.", systemImage: "lock.fill").font(EditorStyle.body(12, .semibold)).foregroundStyle(EditorStyle.warning)
            }
        }
        .padding(14)
        .editorCard(highlighted: selected, tint: .white)
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canAdopt: Bool { !trimmed.isEmpty && !model.workspace.isLocked }

    private func adopt() {
        guard canAdopt, let t = model.adopt(objectID: object.id, name: trimmed) else { return }
        selection = .thing(t.id)
    }
}
